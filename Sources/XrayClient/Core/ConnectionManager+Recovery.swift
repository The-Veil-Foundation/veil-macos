#if os(macOS)
import AppKit
import Foundation
import Network
import SystemConfiguration

extension ConnectionManager {

    // MARK: - Watchdog / auto-reconnect

    /// Restarts the tunnel for the active server without tearing down the
    /// transport or resetting the uptime clock. Used by the watchdog and by the
    /// localCore.onExit handler when the link dies unexpectedly.
    func reconnect(forceTransportRefresh: Bool = false) {
        guard let server = activeServer else { return }
        isReconnecting = true
        connect(to: server, forceTransportRefresh: forceTransportRefresh)
    }

    /// Read the active engine's failure window over loopback. A second
    /// failure confirms the problem before we restart the core.
    /// When `initialDelay` is set (e.g. after wake or network restore), the
    /// first check runs promptly instead of waiting for the idle interval.
    func startWatchdog(initialDelay: Duration? = nil) {
        stopWatchdog()
        guard autoReconnect, isNetworkSatisfied, !isSleeping else { return }
        watchdogTask = Task { [weak self] in
            var failures = 0
            var pendingInitialDelay = initialDelay
            while !Task.isCancelled {
                let delay: Duration
                let tolerance: Duration
                if let initial = pendingInitialDelay {
                    pendingInitialDelay = nil
                    delay = initial
                    tolerance = .milliseconds(500)
                } else {
                    let interval = failures > 0 ? 10 : (ProcessInfo.processInfo.isLowPowerModeEnabled ? 300 : 180)
                    delay = .seconds(interval)
                    tolerance = .seconds(2)
                }
                do { try await Task.sleep(for: delay, tolerance: tolerance) }
                catch { return }
                guard let self, let client = self.controlClient, !self.isReconnecting else { return }
                let attempt = self.connectionAttempt
                let health = await client.health()
                guard !Task.isCancelled, self.connectionAttempt == attempt, self.isConnected else { continue }
                if health?.ok == true { failures = 0; continue }
                failures += 1
                if failures >= 2 {
                    self.logEvent(.warn, component: .connection,
                                  "core health check failed — reconnecting", attempt: attempt)
                    self.reconnect()
                    return
                }
            }
        }
    }

    func stopWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = nil
    }

    // MARK: - Sleep / network recovery

    func setupNetworkMonitoring() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            // The default route may now run over a different interface, so the
            // cached network-service name is no longer trustworthy.
            SystemProxy.invalidateServiceCache()
            Task { @MainActor in
                self?.handleNetworkChange(satisfied: satisfied)
            }
        }
        let queue = DispatchQueue(label: "localCore.network")
        monitor.start(queue: queue)
        networkMonitor = monitor
        dnsMonitor = PhysicalInterface.observeDNSChanges { [weak self] in
            Task { @MainActor in self?.scheduleNetworkRefresh() }
        }

        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleWillSleep()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleDidWake()
            }
        }
    }

    private func handleNetworkChange(satisfied: Bool) {
        let restored = satisfied && !isNetworkSatisfied
        isNetworkSatisfied = satisfied
        guard satisfied else {
            lastNetwork = nil
            networkRecoveryTask?.cancel()
            stopWatchdog()
            return
        }
        let needsForcedRefresh = restored || lastNetwork == nil
        if needsForcedRefresh { startWatchdog(initialDelay: .seconds(3)) }
        scheduleNetworkRefresh(force: needsForcedRefresh)
    }

    private func handleWillSleep() {
        isSleeping = true
        lastNetwork = nil
        networkRecoveryTask?.cancel()
        stopWatchdog()
    }

    private func handleDidWake() {
        isSleeping = false
        lastNetwork = nil
        startWatchdog(initialDelay: .seconds(3))
        scheduleNetworkRefresh(force: true, delay: .seconds(1))
    }

    /// DNS and path notifications can describe the same transition. Coalesce
    /// them so the core cuts stale pipes only once and ignores its own DNS writes.
    private func scheduleNetworkRefresh(force: Bool = false, delay: Duration = .milliseconds(500)) {
        if force { lastNetwork = nil }
        guard isConnected, isNetworkSatisfied, !isSleeping, let client = controlClient else { return }
        networkRecoveryTask?.cancel()
        let attempt = connectionAttempt
        networkRecoveryTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.connectionAttempt == attempt, self.isConnected else { return }
            let network = PhysicalInterface.snapshot()
            guard self.lastNetwork != network else { return }
            self.lastNetwork = network
            let refreshed = await client.notifyNetworkChanged()
            guard !Task.isCancelled, self.connectionAttempt == attempt, self.isConnected else { return }
            guard refreshed else {
                self.lastNetwork = nil
                self.logEvent(.warn, component: .network,
                              "core could not refresh the network", attempt: attempt)
                if self.autoReconnect { self.reconnect(forceTransportRefresh: true) }
                return
            }
            if self.activeMode == .systemProxy {
                let ports = self.ports
                let result = await Self.onTransport {
                    SystemProxy.enable(socksPort: ports.socks, httpPort: ports.http)
                }
                guard !Task.isCancelled, self.connectionAttempt == attempt, self.isConnected else { return }
                if case .failure(let error) = result {
                    self.degradedReason = error.message
                    if error.rolledBack == false {
                        self.proxyRestoreError = error.rollbackError ?? error.message
                    }
                    self.lastFailure = FailureSnapshot(
                        id: UUID(),
                        timestamp: Date(),
                        attemptID: AppLog.shortID(attempt),
                        mode: self.activeMode,
                        stage: "network-refresh",
                        message: "could not re-apply system proxy",
                        detail: error.message,
                        interface: error.interface,
                        service: error.service,
                        selectionStrategy: error.strategy,
                        rolledBack: error.rolledBack,
                        rollbackError: error.rollbackError,
                        recentLines: self.trailingLines(limit: 20)
                    )
                    self.dismissedFailureID = nil
                    self.logEvent(.error, component: .proxy,
                                  "could not re-apply system proxy after network change",
                                  fields: [
                                      ("stage", error.stage),
                                      ("error", error.message),
                                      ("interface", error.interface ?? "unavailable"),
                                      ("strategy", error.strategy ?? "unavailable"),
                                      ("rolled_back", error.rolledBack.map(String.init) ?? "unknown"),
                                  ],
                                  attempt: attempt)
                    return
                }
                self.degradedReason = nil
            }
            self.logEvent(.info, component: .network,
                          "refreshed routes, DNS and connections", attempt: attempt)
        }
    }
}
#endif
