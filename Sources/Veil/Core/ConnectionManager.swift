import Foundation
import Observation
import Network

enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case failed(String)

    var label: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .connecting:   return "Connecting…"
        case .connected:    return "Connected"
        case .failed(let m): return "Failed: \(m)"
        }
    }
}

#if os(macOS)
import AppKit
import SystemConfiguration
import VeilHelperKit

/// Top-level coordinator: owns the Veil Core process, the active transport mode
/// (system proxy or TUN), uptime tracking, and logs.
@MainActor
@Observable
final class ConnectionManager {
    private(set) var state: ConnectionState = .disconnected
    private(set) var activeServerID: UUID?
    private var switchingServerID: UUID?

    /// During a switch the current and destination servers are both in use.
    /// A selector group can send traffic to any one of its members.
    var protectedServerIDs: Set<UUID> {
        guard modeLocked else { return [] }
        var ids = Set([activeServerID, activeServer?.id, switchingServerID, settings.chainEntryServerID].compactMap { $0 })
        for group in settings.serverGroups + subscriptionGroups where ids.contains(group.id) {
            ids.formUnion(group.memberIDs)
        }
        return ids
    }
    private(set) var activeServerName: String = ""
    var logs: String = ""
    struct RunningCore: Equatable, Sendable {
        let name: String
        let binary: URL?
    }

    var runningCores: [RunningCore] {
        guard isConnected else { return [] }
        let binary = activeMode == .tun
            ? URL(fileURLWithPath: VeilHelperInfo.veilCorePath)
            : CoreBinary.locate("veil-core")
        return [RunningCore(name: "veil-core", binary: binary)]
    }

    /// Loopback Control API client for the running `veil-core`, or nil when disconnected.
    var controlClient: ControlAPIClient? {
        guard isConnected, let port = activeControlPort else { return nil }
        return ControlAPIClient(port: port, secret: controlSecret)
    }

    /// When the current connection came up. Views render the running clock
    /// from this with `Text(_:style: .timer)`, which the system redraws on its
    /// own — a one-second app timer republished the whole main window every
    /// tick, list and all, for as long as the tunnel was up.
    private(set) var connectedSince: Date?

    var mode: TunnelMode = .systemProxy
    var ports = InboundPorts()
    /// The ordered routing rules to apply on the next (re)connect.
    var routingRules: [RoutingRule] = []
    /// The routing the core that is actually running was built from.
    ///
    /// Only a difference against this means anything: "changes apply on the
    /// next reconnect" is a statement about the live configuration, and
    /// showing it merely because a connection exists tells the user a change
    /// is pending every time they open the routing panes.
    private(set) var appliedRouting: RoutingFingerprint?
    /// Veil Core log verbosity.
    var logLevel: LogLevel = .warning

    /// Auto-reconnect when the link silently dies (NAT/firewall idle timeout).
    var autoReconnect: Bool = true

    /// Everything the profile builder needs that lives in the store. Kept in
    /// sync by `applyStore`, because a profile is no longer built from one
    /// server — it is built from the whole list, the groups and the rules.
    var settings = AppSettings()
    var allServers: [ProxyConfig] = []
    /// Groups the subscriptions' panels declared, alongside the user's own.
    var subscriptionGroups: [ServerGroup] = []

    /// The store this connection reads its profile from. Held weakly and
    /// re-read on every connect, so a rule edited in a sheet takes effect on
    /// the next switch without every call site having to remember to push it.
    private weak var store: ServerStore?

    /// Post a macOS notification on connect / disconnect / reconnect events.
    var notifyOnConnect: Bool = false
    weak var loc: Loc?

    struct NativeCore: Sendable {
        let start: @Sendable (Data, Bool) throws -> Void
        let stop: @Sendable () -> Void
        /// Polls already know the running helper's version. A failed launch
        /// or a clear while disconnected may still have the older daemon.
        let snapshot: @Sendable (_ checkVersion: Bool) -> CoreLogSnapshot?

        static let live = Self(
            start: { data, reusing in
                if reusing {
                    try TunManager.reloadNativeCore(config: data)
                } else {
                    try TunManager.startNativeCore(config: data)
                }
            },
            stop: TunManager.stopNativeCore,
            snapshot: { checkVersion in
                guard !checkVersion || PrivilegedHelper.isReady else { return nil }
                return PrivilegedHelper.coreLogSnapshot()
            }
        )
    }

    let nativeCore: NativeCore
    private let localCore = CoreProcess()
    var activeMode: TunnelMode = .systemProxy
    private var transportStarted = false
    var connectionAttempt = UUID()
    // A selector change starts a new connection attempt but keeps the process.
    private var localProcessAttempt: UUID?
    /// Token the local control API is protected with. Random per launch: it is
    /// never persisted, and nothing outside this process needs it to survive a
    /// restart.
    private let controlSecret = UUID().uuidString
    /// Held while a connection is up so App Nap leaves the app — and the cores
    /// it runs as children — alone once the window is closed to the menu bar.
    /// A napped app's timers and pipes are throttled, and with them the
    /// watchdog, the recovery after wake and the system-proxy core's output.
    private var activity: NSObjectProtocol?

    /// Network path monitoring and recovery after sleep / network changes.
    var networkMonitor: NWPathMonitor?
    var dnsMonitor: SCDynamicStore?
    var lastNetwork: PhysicalInterface.Snapshot?
    var networkRecoveryTask: Task<Void, Never>?
    var sleepObserver: NSObjectProtocol?
    var wakeObserver: NSObjectProtocol?
    var isNetworkSatisfied: Bool = true
    var isSleeping: Bool = false

    /// The server we're currently connected to, kept so the watchdog can
    /// transparently restart the tunnel without user input.
    var activeServer: ProxyConfig?
    /// Id → outbound tag for everything the running configuration can be
    /// switched to. A switch to one of them is a selector move, not a restart.
    private var activeSelectableTargets: [UUID: String] = [:]
    /// Loopback port of the running core's control API, or nil when no profile
    /// is up.
    private var activeControlPort: Int?
    var watchdogTask: Task<Void, Never>?
    /// Core output waiting to be shown, and the task that will show it.
    var pendingLog = ""
    var logFlushTask: Task<Void, Never>?

    /// Pulls the root-owned core log into the app's log while TUN mode is up
    /// and someone is looking at it.
    var coreLogTask: Task<Void, Never>?
    /// How many log panes are on screen. The helper's log is only fetched
    /// while this is non-zero: every fetch is an XPC round trip into a root
    /// process, and nobody reads a log with the window closed.
    var logViewers = 0
    var logCursor: CoreLogSnapshot.Cursor?
    var awaitingLogBoundary = false
    var needsLogBaseline = false
    var logClearGeneration: UInt64 = 0

    /// When the current connect attempt began, for the "ready in Ns" log line.
    private var connectStarted: Date?

    /// True while a watchdog-driven reconnect is in flight, so the UI doesn't
    /// flicker through .connecting and the uptime clock isn't reset.
    var isReconnecting = false

    init(nativeCore: NativeCore = .live) {
        self.nativeCore = nativeCore
        localCore.onLog = { [weak self] line in
            Task { @MainActor in self?.appendLog(line) }
        }
        setupNetworkMonitoring()
    }

    private func monitorLocalCoreExit(attempt: UUID) {
        localProcessAttempt = attempt
        localCore.onExit = { [weak self] code in
            Task { @MainActor in
                guard let self, self.localProcessAttempt == attempt,
                      self.state == .connected || self.state == .connecting else { return }
                if self.autoReconnect, self.activeServer != nil {
                    self.logEvent(.warn, component: .core, "core exited — reconnecting",
                                  fields: [("code", String(code))], attempt: attempt)
                    self.reconnect()
                } else {
                    self.fail("core exited (code \(code))", stage: "core-exit",
                              detail: "exit=\(code)")
                }
            }
        }
    }

    /// Bounded snapshot of the most recent connection, proxy, or refresh failure.
    /// Kept for the current app session even across retries and noisy core output,
    /// and cleared only when the user explicitly clears logs & diagnostics.
    struct FailureSnapshot: Sendable, Equatable, Identifiable {
        let id: UUID
        let timestamp: Date
        let attemptID: String
        let mode: TunnelMode
        let stage: String
        let message: String
        let detail: String?
        let interface: String?
        let service: String?
        let selectionStrategy: String?
        let rolledBack: Bool?
        let rollbackError: String?
        let recentLines: [String]
    }

    static let maxLifecycleEvents = 100
    static let maxPendingLogBytes = 64_000
    static let trimmedPendingLogBytes = 32_000
    static let maxLogBytes = 64_000
    static let trimmedLogBytes = 48_000

    var lastFailure: FailureSnapshot?
    var dismissedFailureID: UUID?
    var lifecycleEvents: [String] = []
    var droppedLifecycleEvents: Int = 0
    /// Non-nil while connected if a network-change proxy re-apply failed.
    var degradedReason: String?
    /// Non-nil if restoring saved proxy settings after a crash/failure failed.
    var proxyRestoreError: String?
    private(set) var isRestoringProxy = false

    /// Whether the recovered previous-failure notice should remain visible.
    var visiblePreviousFailure: FailureSnapshot? {
        guard isConnected, degradedReason == nil,
              let failure = lastFailure,
              dismissedFailureID != failure.id else { return nil }
        return failure
    }

    func dismissPreviousFailure() {
        dismissedFailureID = lastFailure?.id
    }

    func setProxyRestoreError(_ message: String?) {
        proxyRestoreError = message
    }

    func retryRestoreProxySettings() {
        guard !isRestoringProxy else { return }
        isRestoringProxy = true
        Self.enqueueTransport {
            SystemProxy.restoreAfterCrashDetailed()
        } completion: { [weak self] errors in
            guard let self else { return }
            self.isRestoringProxy = false
            if errors.isEmpty {
                self.proxyRestoreError = nil
                self.logEvent(.info, component: .proxy, "restored saved system proxy settings")
            } else {
                let summary = errors.map(\.message).joined(separator: " | ")
                self.proxyRestoreError = summary
                self.logEvent(.error, component: .proxy, "could not restore system proxy settings",
                              fields: [("error", summary)])
            }
        }
    }

    /// True when the connection is active or attempting to run, regardless of
    /// whether the system proxy became degraded after a network change.
    var isConnected: Bool { state == .connected }
    var modeLocked: Bool { isConnected || state == .connecting }
    var tunActive: Bool { isConnected && activeMode == .tun }

    /// True when the routing has been edited since the running core was
    /// started, so a reconnect would change where traffic goes.
    func hasUnappliedRouting(_ settings: AppSettings) -> Bool {
        guard let appliedRouting else { return false }
        return appliedRouting != settings.routingFingerprint
    }

    /// Reuse the running selector when the target and routing are unchanged.
    func connect(to server: ProxyConfig, forceTransportRefresh: Bool = false) {
        connectionAttempt = UUID()
        switchingServerID = nil
        if let store { applyStore(store) }
        let routingUnchanged = appliedRouting == settings.routingFingerprint
        appliedRouting = settings.routingFingerprint
        if !isReconnecting, !forceTransportRefresh, routingUnchanged, canSelectInsteadOfRestart(server) {
            selectInsteadOfRestart(server)
            return
        }
        restartConnect(to: server, forceTransportRefresh: forceTransportRefresh)
    }

    private func restartConnect(to server: ProxyConfig, forceTransportRefresh: Bool = false) {
        connectWithProfile(to: server, forceTransportRefresh: forceTransportRefresh)
    }

    // MARK: - Switching by selection

    /// True when the running core already carries `server` as a selector
    /// member, so the switch is a `PUT /proxies/proxy`.
    private func canSelectInsteadOfRestart(_ server: ProxyConfig) -> Bool {
        guard isConnected, activeMode == mode,
              activeControlPort != nil else { return false }
        return activeSelectableTargets[server.id] != nil
    }

    private func selectInsteadOfRestart(_ server: ProxyConfig) {
        guard let port = activeControlPort,
              let tag = activeSelectableTargets[server.id] else { return }
        switchingServerID = server.id
        let attempt = connectionAttempt
        let client = ControlAPIClient(port: port, secret: controlSecret)
        logEvent(.info, component: .connection, "switching server via selector", attempt: attempt)

        Task { [weak self] in
            do {
                try await client.select(tag, in: ProfileTags.defaultSelector)
                // Read it back: a selector that did not move would leave the
                // user on the old server while the UI said otherwise.
                let now = try await client.selected(in: ProfileTags.defaultSelector)
                guard now == tag else { throw ControlAPIClient.Failure.malformedReply }
                await MainActor.run {
                    guard let self, self.connectionAttempt == attempt,
                          self.state == .connected else { return }
                    self.switchingServerID = nil
                    self.activeServer = server
                    self.activeServerID = server.id
                    self.activeServerName = server.name
                    self.logEvent(.info, component: .connection, "switched server", attempt: attempt)
                }
            } catch {
                await MainActor.run {
                    guard let self, self.connectionAttempt == attempt else { return }
                    self.logEvent(.warn, component: .connection,
                                  "selector switch failed — restarting core",
                                  fields: [("error", error.localizedDescription)],
                                  attempt: attempt)
                    self.switchingServerID = nil
                    self.restartConnect(to: server)
                }
            }
        }
    }

    /// Re-reads the routing out of the store and relaunches the core with it.
    ///
    /// Edited rules otherwise reach the connection on the next connect, which
    /// is correct but reads as "the rule did nothing" while the old graph is
    /// still live.
    func reconnectForRoutingChange() {
        guard isConnected, let store else { return }
        applyStore(store)
        reconnect()
    }

    /// Binds the store and takes a first copy of its settings.
    func bind(_ store: ServerStore) {
        self.store = store
        applyStore(store)
    }

    /// Copies the parts of the store the connection needs. Called on every
    /// connect, so a rule edited in a sheet applies on the next switch.
    func applyStore(_ store: ServerStore) {
        settings = store.settings
        allServers = store.allServers
        subscriptionGroups = store.declaredGroups
        mode = store.settings.mode
        logLevel = store.settings.logLevel
        ports.socks = store.settings.socksPort
        ports.http = store.settings.httpPort
        routingRules = store.settings.effectiveRoutingRules
        notifyOnConnect = store.settings.notifyOnConnect
    }

    // MARK: - Profile path (veil-core owns routing and TUN)

    /// Builds the unified `veil-core` configuration and runs it.
    ///
    /// In TUN mode `VeilHelper` runs `veil-core` as root so it can open `utun`
    /// and match process names via Darwin `libproc`. In system-proxy mode the
    /// same `veil-core` binary runs as the user behind local SOCKS/HTTP inbounds.
    private func connectWithProfile(to server: ProxyConfig, forceTransportRefresh: Bool) {
        let keepTransport = isConnected && activeMode == mode
            && !forceTransportRefresh

        networkRecoveryTask?.cancel()
        stopWatchdog()
        activeServer = server
        if !keepTransport { teardownTransport() }
        stopCoreLogPump()
        localProcessAttempt = nil
        localCore.stop(wait: false)

        let attempt = connectionAttempt
        connectStarted = Date()
        state = .connecting
        degradedReason = nil
        if !isReconnecting { logs = ""; pendingLog = "" }
        activeServerName = server.name
        logEvent(.info, component: .connection,
                 keepTransport ? "switching connection" : "starting connection",
                 fields: [("mode", mode.rawValue), ("core", "veil-core")],
                 attempt: attempt)
        if !server.carriesEverything {
            logEvent(.warn, component: .connection,
                     "node only carries restricted allowed IPs",
                     fields: [("allowed_ips", server.effectiveAllowedIPs.joined(separator: ","))],
                     attempt: attempt)
        }
        if mode == .tun && !settings.dns.enabled {
            logEvent(.warn, component: .network,
                     "DNS handling is off; names use the network's own resolver",
                     attempt: attempt)
        }

        let data: Data
        do {
            let controlPort = settings.clashAPIEnabled
                ? settings.controlAPIPort
                : (PortAllocator.free(count: 1, from: 9091).first ?? settings.controlAPIPort)
            activeControlPort = controlPort
            var targets: [UUID: String] = [:]
            for candidate in allServers where VeilCoreProfileBuilder.supports(candidate) {
                targets[candidate.id] = ProfileTags.server(candidate.id)
            }
            targets[server.id] = ProfileTags.server(server.id)
            activeSelectableTargets = targets
            var profileSettings = settings
            profileSettings.serverGroups.append(contentsOf: subscriptionGroups)
            data = try VeilCoreProfileBuilder.jsonData(
                active: server,
                allServers: allServers,
                settings: profileSettings,
                ports: ports,
                includeTun: mode == .tun,
                controlPort: controlPort,
                controlSecret: controlSecret,
                geoDir: GeoAssetManager.shared.directory.path)
        } catch {
            fail(error.localizedDescription)
            return
        }

        switch mode {
        case .tun:
            startProfileInHelper(data, serverID: server.id, reusing: keepTransport)
        case .systemProxy:
            guard let binary = CoreBinary.locate("veil-core") else {
                fail("veil-core binary not found. Run Scripts/build-veil-core.sh")
                return
            }
            startLocalCore(data, binary: binary, server: server, mode: .systemProxy,
                           reusing: keepTransport)
        }
    }

    /// Queue the request before returning to the caller so a subsequent
    /// disconnect queues teardown behind it.
    private func startProfileInHelper(_ data: Data, serverID: UUID, reusing: Bool) {
        let attempt = connectionAttempt
        let core = nativeCore
        let generation = logClearGeneration
        registerTransport(mode: .tun)
        Self.enqueueTransport {
            let beforeStart = reusing ? nil : core.snapshot(false)?.cursor
            do {
                try core.start(data, reusing)
                return (Result<Void, Error>.success(()), beforeStart, Optional<CoreLogSnapshot>.none)
            } catch {
                return (.failure(error), beforeStart, core.snapshot(true))
            }
        } completion: { [weak self] outcome in
            guard let self, self.isConnecting(attempt) else { return }
            let (result, beforeStart, tail) = outcome
            switch result {
            case .success:
                if let beforeStart, self.logClearGeneration == generation, !self.needsLogBaseline {
                    // Skip stale lines left in the persistent helper log from earlier
                    // sessions so a fresh TUN connection only shows its own core output.
                    self.logCursor = beforeStart
                }
                self.finishConnect(serverID: serverID, mode: .tun)
                self.logEvent(.info, component: .helper, "tunnel up (veil-core owns the interface)",
                              attempt: attempt)
                self.updateCoreLogPump()
            case .failure(let error):
                guard self.logClearGeneration == generation else {
                    // An error may itself contain lines from before Clear.
                    self.fail("The routing core failed to start.", stage: "tun")
                    return
                }
                if let beforeStart, self.logCursor == nil, !self.needsLogBaseline {
                    self.logCursor = beforeStart
                }
                if let tail { self.emitCoreLog(tail) }
                self.fail(error.localizedDescription, stage: "tun")
            }
        }
    }

    private func startLocalCore(_ data: Data, binary: URL,
                                server: ProxyConfig, mode: TunnelMode,
                                reusing: Bool) {
        let attempt = connectionAttempt
        let ports = ports
        // A teardown may still hold the ports. Wait off the main actor and
        // check that this attempt is still current before launching the core.
        Self.enqueueTransport {} completion: { [weak self] _ in
            guard let self, self.isConnecting(attempt) else { return }
            self.monitorLocalCoreExit(attempt: attempt)
            do {
                try self.localCore.start(configData: data, binary: binary)
            } catch {
                self.fail(error.localizedDescription, stage: "core-start")
                return
            }

            Task {
                guard let port = self.activeControlPort else { return }
                let client = ControlAPIClient(port: port, secret: self.controlSecret)
                let deadline = ContinuousClock.now.advanced(by: .seconds(3))
                var ready = false
                while self.isConnecting(attempt), self.localCore.isRunning, ContinuousClock.now < deadline {
                    if let health = await client.health(), health.active == ProfileTags.server(server.id) {
                        ready = true
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(40))
                }
                guard self.isConnecting(attempt), self.localCore.isRunning else { return }
                guard ready else {
                    self.localCore.stop()
                    self.fail("the core did not start listening", stage: "core-health")
                    return
                }
                self.bringUpTransport(mode: mode, ports: ports, server: server,
                                      reusing: reusing)
            }
        }
    }

    private func isConnecting(_ attempt: UUID) -> Bool {
        connectionAttempt == attempt && state == .connecting
    }

    private func registerTransport(mode: TunnelMode) {
        activeMode = mode
        transportStarted = true
    }

    private func bringUpTransport(mode: TunnelMode, ports: InboundPorts, server: ProxyConfig,
                                  reusing: Bool) {
        let attempt = connectionAttempt
        registerTransport(mode: mode)
        switch mode {
        case .systemProxy:
            if reusing {
                finishConnect(serverID: server.id, mode: mode)
                return
            }
            Self.enqueueTransport {
                SystemProxy.enable(socksPort: ports.socks, httpPort: ports.http)
            } completion: { [weak self] result in
                guard let self, self.isConnecting(attempt) else { return }
                switch result {
                case .success:
                    self.finishConnect(serverID: server.id, mode: mode)
                    self.logEvent(.info, component: .proxy, "system proxy enabled",
                                  fields: [("socks", String(ports.socks)), ("http", String(ports.http))],
                                  attempt: attempt)
                case .failure(let error):
                    self.localCore.stop()
                    if error.rolledBack == false {
                        self.proxyRestoreError = error.rollbackError ?? error.message
                    }
                    self.logEvent(.error, component: .proxy, "system proxy failed",
                                  fields: [
                                      ("stage", error.stage),
                                      ("error", error.message),
                                      ("interface", error.interface ?? "unavailable"),
                                      ("strategy", error.strategy ?? "unavailable"),
                                      ("rolled_back", error.rolledBack.map(String.init) ?? "unknown"),
                                  ],
                                  attempt: attempt)
                    self.fail("could not set system proxy",
                              stage: error.stage,
                              detail: error.message,
                              interface: error.interface,
                              service: error.service,
                              selectionStrategy: error.strategy,
                              rolledBack: error.rolledBack,
                              rollbackError: error.rollbackError)
                }
            }
        case .tun:
            break
        }
    }

    private func finishConnect(serverID: UUID, mode: TunnelMode) {
        if let started = connectStarted {
            let durationMs = max(0, Int(Date().timeIntervalSince(started) * 1000))
            logEvent(.info, component: .connection, "ready",
                     fields: [("duration_ms", String(durationMs))],
                     attempt: connectionAttempt)
            connectStarted = nil
        }
        let wasReconnecting = isReconnecting
        activeServerID = serverID
        activeMode = mode
        state = .connected
        degradedReason = nil
        isReconnecting = false
        if connectedSince == nil { connectedSince = Date() }
        holdActivity(ownsChildCore)
        startWatchdog()
        lastNetwork = PhysicalInterface.snapshot()
        if notifyOnConnect {
            let titleKey = wasReconnecting ? "Reconnected" : "Connected"
            NotificationManager.notify(
                title: loc?(titleKey) ?? titleKey,
                body: activeServerName)
        }
    }

    func disconnect() {
        connectionAttempt = UUID()
        switchingServerID = nil
        networkRecoveryTask?.cancel()
        networkRecoveryTask = nil
        lastNetwork = nil
        let wasConnected = (state == .connected)
        let name = activeServerName
        stopWatchdog()
        stopCoreLogPump()
        activeServer = nil
        teardownTransport()
        localProcessAttempt = nil
        localCore.stop()
        degradedReason = nil
        activeServerID = nil
        appliedRouting = nil
        activeSelectableTargets = [:]
        activeControlPort = nil
        state = .disconnected
        stopUptime()
        logEvent(.info, component: .connection, "disconnected", attempt: connectionAttempt)
        holdActivity(false)
        if notifyOnConnect && wasConnected {
            NotificationManager.notify(
                title: loc?("Disconnected") ?? "Disconnected",
                body: name)
        }
    }

    private func teardownTransport() {
        guard transportStarted else { return }
        transportStarted = false
        let mode = activeMode
        let core = nativeCore
        Self.transportQueue.async { [weak self] in
            switch mode {
            case .systemProxy:
                let errors = SystemProxy.disableDetailed()
                if !errors.isEmpty {
                    let summary = errors.map(\.message).joined(separator: " | ")
                    Task { @MainActor [weak self] in
                        self?.proxyRestoreError = summary
                        self?.logEvent(.warn, component: .proxy, "could not disable system proxy",
                                       fields: [("error", summary)])
                    }
                }
            case .tun:
                core.stop()
            }
        }
    }

    // MARK: - Transport queue

    /// Every change to the system proxy or to the helper's tunnel runs here,
    /// one at a time and in the order it was asked for. They are subprocesses
    /// and XPC calls that can take seconds; run from unordered detached tasks,
    /// a quick disconnect-then-connect could land the "off" after the "on".
    nonisolated static let transportQueue = DispatchQueue(label: "org.veil.app.transport",
                                                          qos: .userInitiated)

    nonisolated static func enqueueTransport<T: Sendable>(
        _ work: @escaping @Sendable () -> T,
        completion: @escaping @MainActor @Sendable (T) -> Void
    ) {
        transportQueue.async {
            let result = work()
            Task { @MainActor in completion(result) }
        }
    }

    nonisolated static func onTransport<T: Sendable>(
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            transportQueue.async { continuation.resume(returning: work()) }
        }
    }

    /// Blocks until every queued transport change has run. Quitting calls this,
    /// so the proxy settings and routes are restored before the process exits.
    nonisolated static func waitForTransport() {
        transportQueue.sync {}
    }

    // MARK: - App Nap

    /// True while this process directly owns a running child core process.
    /// In TUN mode `veil-core` lives inside `VeilHelper`, so the GUI can safely App Nap.
    private var ownsChildCore: Bool {
        activeMode != .tun
    }

    private func holdActivity(_ hold: Bool) {
        if hold, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep],
                reason: "Veil is carrying a VPN connection")
        } else if !hold, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }

    private func fail(_ message: String,
                      stage: String = "connection",
                      detail: String? = nil,
                      interface: String? = nil,
                      service: String? = nil,
                      selectionStrategy: String? = nil,
                      rolledBack: Bool? = nil,
                      rollbackError: String? = nil) {
        let attempt = connectionAttempt
        let snapshot = FailureSnapshot(
            id: UUID(),
            timestamp: Date(),
            attemptID: AppLog.shortID(attempt),
            mode: mode,
            stage: stage,
            message: message,
            detail: detail,
            interface: interface,
            service: service,
            selectionStrategy: selectionStrategy,
            rolledBack: rolledBack,
            rollbackError: rollbackError,
            recentLines: trailingLines(limit: 20)
        )
        lastFailure = snapshot
        dismissedFailureID = nil
        degradedReason = nil
        teardownTransport()
        stopCoreLogPump()
        isReconnecting = false
        state = .failed(message)
        var fields: [(String, String)] = [("stage", stage)]
        if let detail, !detail.isEmpty { fields.append(("detail", detail)) }
        logEvent(.error, component: .connection, message, fields: fields, attempt: attempt)
        stopUptime()
        holdActivity(false)
    }

    // MARK: - Uptime

    private func stopUptime() {
        connectedSince = nil
    }
}
#endif
