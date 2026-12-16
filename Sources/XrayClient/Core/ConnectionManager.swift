import Foundation
import Observation
import Network

// The macOS coordinator drives an out-of-process core plus the system proxy or
// tun2socks. iOS has neither: there the tunnel lives in a NetworkExtension and
// is driven by `TunnelController` (ios/App), which speaks to the provider over
// NETunnelProviderSession. `ConnectionState` is shared by both.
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

/// Top-level coordinator: owns the xray process, the active transport mode
/// (system proxy or TUN), uptime tracking, and logs.
@MainActor
@Observable
final class ConnectionManager {
    private(set) var state: ConnectionState = .disconnected
    private(set) var activeServerID: UUID?
    private(set) var activeServerName: String = ""
    private(set) var logs: String = ""
    struct RunningCore: Equatable, Sendable {
        let name: String
        let binary: URL?
    }

    var runningCores: [RunningCore] {
        guard isConnected else { return [] }
        if activeUsedVeilCore {
            let binary = activeMode == .tun
                ? URL(fileURLWithPath: VeilHelperInfo.veilCorePath)
                : CoreBinary.locate("veil-core")
            return [RunningCore(name: "veil-core", binary: binary)]
        }
        if activeUsedProfile {
            let router = activeMode == .tun
                ? URL(fileURLWithPath: VeilHelperInfo.singBoxPath)
                : CoreBinary.locate(for: .singbox)
            let core = RunningCore(name: "sing-box", binary: router)
            if hasXrayBridges {
                return [core, RunningCore(name: "Xray-core", binary: CoreBinary.locate(for: .xray))]
            }
            return [core]
        }
        guard let engine = activeServer?.engine else { return [] }
        return [RunningCore(name: engine == .singbox ? "sing-box" : "Xray-core",
                            binary: CoreBinary.locate(for: engine))]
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
    /// Xray core log verbosity.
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

    private let nativeCore: NativeCore
    private let xray = XrayProcess()
    private let bridges = BridgeManager()
    private var hasXrayBridges = false
    private var activeMode: TunnelMode = .systemProxy
    /// True when the active connection is a full profile rather than the
    /// single-server + tun2socks path, so teardown knows what to undo.
    private var activeUsedProfile = false
    private var activeUsedVeilCore = false
    private var transportStarted = false
    private var connectionAttempt = UUID()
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
    private var networkMonitor: NWPathMonitor?
    private var dnsMonitor: SCDynamicStore?
    private var nativeDNSRefreshTask: Task<Void, Never>?
    private var activePhysicalDNS: PhysicalInterface.DNSConfiguration?
    private var networkRecoveryTask: Task<Void, Never>?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var isNetworkSatisfied: Bool = true
    private var isSleeping: Bool = false

    /// The server we're currently connected to, kept so the watchdog can
    /// transparently restart the tunnel without user input.
    private var activeServer: ProxyConfig?
    /// Id → outbound tag for everything the running configuration can be
    /// switched to. A switch to one of them is a selector move, not a restart.
    private var activeSelectableTargets: [UUID: String] = [:]
    /// Loopback port of the running core's control API, or nil when no profile
    /// is up.
    private var activeControlPort: Int?
    private var watchdogTask: Task<Void, Never>?
    /// Core output waiting to be shown, and the task that will show it.
    private var pendingLog = ""
    private var logFlushTask: Task<Void, Never>?

    /// Pulls the root-owned core log into the app's log while TUN mode is up
    /// and someone is looking at it.
    private var coreLogTask: Task<Void, Never>?
    /// How many log panes are on screen. The helper's log is only fetched
    /// while this is non-zero: every fetch is an XPC round trip into a root
    /// process, and nobody reads a log with the window closed.
    private var logViewers = 0
    private var logCursor: CoreLogSnapshot.Cursor?
    private var awaitingLogBoundary = false
    private var needsLogBaseline = false
    private(set) var logClearGeneration: UInt64 = 0

    /// When the current connect attempt began, for the "ready in Ns" log line.
    private var connectStarted: Date?

    /// True while a watchdog-driven reconnect is in flight, so the UI doesn't
    /// flicker through .connecting and the uptime clock isn't reset.
    private var isReconnecting = false

    init(nativeCore: NativeCore = .live) {
        self.nativeCore = nativeCore
        xray.onLog = { [weak self] line in
            Task { @MainActor in self?.appendLog(line) }
        }
        setupNetworkMonitoring()
    }

    private func monitorLocalCoreExit(attempt: UUID) {
        xray.onExit = { [weak self] code in
            Task { @MainActor in
                guard let self, self.connectionAttempt == attempt,
                      self.state == .connected || self.state == .connecting else { return }
                if self.autoReconnect, self.activeServer != nil {
                    self.appendLog("[warn] core exited (code \(code)) — reconnecting\n")
                    self.reconnect()
                } else {
                    self.fail("core exited (code \(code))")
                }
            }
        }
    }

    var isConnected: Bool { state == .connected }
    var modeLocked: Bool { isConnected || state == .connecting }
    var tunActive: Bool { isConnected && activeMode == .tun }

    /// True when the routing has been edited since the running core was
    /// started, so a reconnect would change where traffic goes.
    func hasUnappliedRouting(_ settings: AppSettings) -> Bool {
        guard let appliedRouting else { return false }
        return appliedRouting != settings.routingFingerprint
    }

    /// Connect to a server. If already connected, switches by restarting only
    /// xray and re-pinning the route — the transport (TUN/proxy) stays up, so a
    /// switch is sub-second and never re-prompts for a password.
    ///
    /// When the target is already a member of the running configuration, the
    /// switch is a selector move instead: no restart, no route flap, no
    /// dropped connection. Everything else — a mode change, an edited rule, a
    /// node the profile does not carry — still restarts the core.
    func connect(to server: ProxyConfig, forceTransportRefresh: Bool = false) {
        connectionAttempt = UUID()
        if let store { applyStore(store) }
        let routingUnchanged = appliedRouting == settings.routingFingerprint
        appliedRouting = settings.routingFingerprint
        if !forceTransportRefresh, routingUnchanged, canSelectInsteadOfRestart(server) {
            selectInsteadOfRestart(server)
            return
        }
        restartConnect(to: server, forceTransportRefresh: forceTransportRefresh)
    }

    private func restartConnect(to server: ProxyConfig, forceTransportRefresh: Bool = false) {
        if VeilCoreProfileBuilder.canHandle(server: server, rules: settings.effectiveRoutingRules)
            || ConnectionManager.usesProfile(mode: mode, useNativeTun: settings.useNativeTun) {
            connectWithProfile(to: server, forceTransportRefresh: forceTransportRefresh)
        } else {
            connectLegacy(to: server, forceTransportRefresh: forceTransportRefresh)
        }
    }

    // MARK: - Switching by selection

    /// True when the running core already carries `server` as a selector
    /// member, so the switch is a `PUT /proxies/proxy`.
    private func canSelectInsteadOfRestart(_ server: ProxyConfig) -> Bool {
        guard isConnected, activeUsedProfile, activeMode == mode,
              activeControlPort != nil else { return false }
        return activeSelectableTargets[server.id] != nil
    }

    private func selectInsteadOfRestart(_ server: ProxyConfig) {
        guard let port = activeControlPort,
              let tag = activeSelectableTargets[server.id] else { return }
        let attempt = connectionAttempt
        let client = ControlAPIClient(port: port, secret: controlSecret)
        appendLog("[info] switching to \(server.name) (selector)\n")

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
                    self.activeServer = server
                    self.activeServerID = server.id
                    self.activeServerName = server.name
                    self.appendLog("[info] switched to \(server.name)\n")
                }
            } catch {
                await MainActor.run {
                    guard let self, self.connectionAttempt == attempt else { return }
                    self.appendLog("[warn] could not switch by selector "
                                   + "(\(error.localizedDescription)) — restarting the core\n")
                    self.restartConnect(to: server)
                }
            }
        }
    }

    /// Whether this setup is built from the full profile.
    ///
    /// `useNativeTun` governs one thing: who owns the tunnel interface. In
    /// system-proxy mode there is no interface to own, so turning the native
    /// inbound off there used to cost the whole outbound graph — every rule
    /// naming a node or a group silently collapsed onto the single proxy
    /// outbound, which is the "send this domain through the WireGuard peer"
    /// that quietly did nothing.
    nonisolated static func usesProfile(mode: TunnelMode, useNativeTun: Bool) -> Bool {
        mode == .systemProxy || useNativeTun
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

    /// The single-server path: one core, one outbound, tun2socks in front when
    /// the mode is TUN. Kept for anyone who turns the native inbound off.
    private func connectLegacy(to server: ProxyConfig, forceTransportRefresh: Bool = false) {
        let keepTransport = isConnected && activeMode == mode
            && !activeUsedProfile && !forceTransportRefresh

        activeServer = server
        if !keepTransport { teardownTransport() }
        // Not on the main thread: waiting for the old core to release its port
        // is the transport queue's job, and it does exactly that before the
        // replacement starts.
        xray.stop(wait: false)

        guard let binary = CoreBinary.locate(for: server.engine) else {
            let missing = server.engine == .singbox ? "sing-box" : "xray"
            let script = server.engine == .singbox ? "fetch-singbox.sh" : "fetch-xray.sh"
            fail("\(missing) binary not found. Run Scripts/\(script)")
            return
        }
        connectStarted = Date()
        state = .connecting
        if !isReconnecting { logs = ""; pendingLog = "" }
        activeServerName = server.name
        let coreName = server.engine == .singbox ? "sing-box" : "xray"
        appendLog("[info] \(keepTransport ? "switching to" : "starting") \(server.name) (\(mode.title), \(coreName))\n")

        let data: Data
        do {
            switch server.engine {
            case .xray:
                data = try XrayConfigBuilder.jsonData(for: server, ports: ports,
                                                      rules: routingRules,
                                                      logLevel: logLevel.rawValue,
                                                      balancerStrategy: settings.balancerStrategy)
            case .singbox:
                data = try SingBoxConfigBuilder.jsonData(for: server, ports: ports,
                                                         rules: routingRules,
                                                         logLevel: logLevel.rawValue)
            }
        } catch {
            fail(error.localizedDescription)
            return
        }

        let needsGeo = server.engine == .xray && routingRules.contains { rule in
            rule.domains.contains { $0.hasPrefix("geosite:") }
                || rule.ips.contains { $0.hasPrefix("geoip:") }
        }
        let assetDir = needsGeo ? GeoAssetManager.shared.directory : nil
        startLocalCore(data, binary: binary, assetDir: assetDir, server: server,
                       mode: mode, usingProfile: false, reusing: keepTransport)
    }

    // MARK: - Profile path (sing-box owns the routing)

    /// Builds the whole profile and runs it.
    ///
    /// In TUN mode the helper runs the core as root so it can own the
    /// interface — that is the only arrangement in which a `process_name` rule
    /// can match, because tun2socks would have thrown the PID away before the
    /// core ever saw the connection. In system-proxy mode the same profile runs
    /// as the user behind the local SOCKS/HTTP inbounds.
    private func connectWithProfile(to server: ProxyConfig, forceTransportRefresh: Bool) {
        let useVeilCore = VeilCoreProfileBuilder.canHandle(server: server, rules: routingRules)
        let keepTransport = isConnected && activeMode == mode
            && activeUsedProfile && activeUsedVeilCore == useVeilCore && !forceTransportRefresh

        activeServer = server
        if !keepTransport { teardownTransport() }
        stopCoreLogPump()
        // The port has to be free before the replacement binds, and the
        // transport queue waits for that when it starts the new core. Blocking
        // the main thread here for up to half a second is what made a switch
        // feel like the app had stopped.
        xray.stop(wait: false)

        connectStarted = Date()
        state = .connecting
        if !isReconnecting { logs = ""; pendingLog = "" }
        activeServerName = server.name
        let coreLabel = useVeilCore ? "veil-core" : "sing-box"
        appendLog("[info] \(keepTransport ? "switching to" : "starting") \(server.name) (\(mode.title), \(coreLabel))\n")
        if !server.carriesEverything {
            appendLog("[warn] \(server.name) only carries \(server.effectiveAllowedIPs.joined(separator: ", ")) — it is a route to one network, not a way out. Point a rule at it and connect to a server that carries everything.\n")
        }
        if mode == .tun && !settings.dns.enabled {
            appendLog("[warn] DNS handling is off: names are resolved by the network's own resolver, so domains it blocks stay broken inside the tunnel\n")
        }

        let data: Data
        do {
            if useVeilCore {
                let controlPort = settings.clashAPIEnabled
                    ? settings.controlAPIPort
                    : (PortAllocator.free(count: 1, from: 9091).first ?? settings.controlAPIPort)
                activeControlPort = controlPort
                activePhysicalDNS = nil
                hasXrayBridges = false
                bridges.stopAll()
                activeUsedVeilCore = true
                var targets: [UUID: String] = [:]
                for candidate in allServers where VeilCoreProfileBuilder.supports(candidate) {
                    targets[candidate.id] = ProfileTags.server(candidate.id)
                }
                targets[server.id] = ProfileTags.server(server.id)
                activeSelectableTargets = targets
                data = try VeilCoreProfileBuilder.jsonData(
                    active: server,
                    allServers: allServers,
                    settings: settings,
                    ports: ports,
                    includeTun: mode == .tun,
                    controlPort: controlPort,
                    controlSecret: controlSecret,
                    geoDir: GeoAssetManager.shared.directory.path)
            } else {
                activeUsedVeilCore = false
                data = try renderProfile(for: server)
            }
        } catch {
            fail(error.localizedDescription)
            return
        }

        switch mode {
        case .tun:
            startProfileInHelper(data, serverID: server.id, reusing: keepTransport)
        case .systemProxy:
            let binary: URL? = useVeilCore
                ? CoreBinary.locate("veil-core")
                : CoreBinary.locate(for: .singbox)
            guard let binary else {
                fail(useVeilCore
                     ? "veil-core binary not found. Run Scripts/build-veil-core.sh"
                     : "sing-box binary not found. Run Scripts/fetch-singbox.sh")
                return
            }
            startLocalCore(data, binary: binary, server: server, mode: .systemProxy,
                           usingProfile: true, reusing: keepTransport)
        }
    }

    /// Renders the configuration for `server`, starting whatever bridge
    /// processes the profile turns out to need.
    private func renderProfile(for server: ProxyConfig) throws -> Data {
        var input = ProfileAssembler.Input()
        // A group's representative is not a node: its id names the group, and
        // appending it would emit a second outbound for the member it borrowed
        // its address from.
        let namesAGroup = subscriptionGroups.contains { $0.id == server.id }
            || settings.serverGroups.contains { $0.id == server.id }
        let known = namesAGroup || allServers.contains { $0.id == server.id }
        input.servers = known ? allServers : allServers + [server]
        input.settings = settings
        input.activeServerID = server.id
        input.ports = ports
        input.includeTun = (mode == .tun)
        if input.includeTun {
            let physicalDNS = PhysicalInterface.physicalDNS()
            input.physicalResolvers = physicalDNS.resolvers
            input.systemResolvers = physicalDNS.resolvers.isEmpty ? PhysicalInterface.systemResolvers() : physicalDNS.resolvers
            input.systemGateways = PhysicalInterface.systemGateways()
            let dns = settings.dns.sanitized()
            activePhysicalDNS = dns.enabled && dns.servers.contains { $0.kind == .local } ? physicalDNS : nil
        } else {
            activePhysicalDNS = nil
        }
        input.subscriptionGroups = subscriptionGroups
        input.clashSecret = controlSecret
        // The control API is not only for dashboards: the app moves the
        // selector through it to switch servers without restarting the core.
        // With the setting off it still listens, on a private port, so the
        // switch is available either way.
        let controlPort = settings.clashAPIEnabled
            ? settings.controlAPIPort
            : (PortAllocator.free(count: 1, from: 9091).first ?? settings.controlAPIPort)
        input.settings.clashAPIEnabled = true
        input.settings.controlAPIPort = controlPort
        activeControlPort = controlPort
        // In TUN mode the helper picks the cache path itself — it will not open
        // a filename this side chose.
        input.cacheFilePath = mode == .tun ? "" : ProfileAssembler.userCachePath

        // Build the graph once. The bridge list falls out of the profile that
        // is already in hand, and a switch that needs no bridge — the common
        // case — goes straight to encoding instead of building it twice.
        var profile = ProfileAssembler.profile(input)
        let needBridges = SingBoxProfileBuilder.referencedServers(in: profile)
            .filter { SingBoxOutbound.needsXrayBridge($0) }
        if !needBridges.isEmpty {
            appendLog("[info] \(needBridges.count) node(s) need the Xray bridge\n")
            bridges.onLog = { [weak self] line in self?.appendLog(line) }
            profile.bridgePorts = bridges.sync(servers: needBridges,
                                               basePort: ports.socks + 1000,
                                               logLevel: settings.logLevel.rawValue)
        } else {
            profile.bridgePorts = [:]
        }
        hasXrayBridges = !profile.bridgePorts.isEmpty
        activeSelectableTargets = SingBoxProfileBuilder.selectableTargets(in: profile)
        return try SingBoxProfileBuilder.jsonData(profile)
    }

    /// Queue the request before returning to the caller so a subsequent
    /// disconnect queues teardown behind it.
    private func startProfileInHelper(_ data: Data, serverID: UUID, reusing: Bool) {
        let attempt = connectionAttempt
        let core = nativeCore
        let generation = logClearGeneration
        registerTransport(mode: .tun, usingProfile: true)
        Self.enqueueTransport {
            do {
                try core.start(data, reusing)
                return (Result<Void, Error>.success(()), Optional<CoreLogSnapshot>.none)
            } catch {
                return (.failure(error), core.snapshot(true))
            }
        } completion: { [weak self] outcome in
            guard let self, self.isConnecting(attempt) else { return }
            let (result, tail) = outcome
            switch result {
            case .success:
                self.finishConnect(serverID: serverID, mode: .tun)
                let owner = self.activeUsedVeilCore ? "veil-core" : "sing-box"
                self.appendLog("[info] tunnel up (\(owner) owns the interface)\n")
                self.updateCoreLogPump()
            case .failure(let error):
                guard self.logClearGeneration == generation else {
                    // An error may itself contain lines from before Clear.
                    self.fail("The routing core failed to start.")
                    return
                }
                if let tail { self.emitCoreLog(tail) }
                self.fail(error.localizedDescription)
            }
        }
    }

    private func startLocalCore(_ data: Data, binary: URL, assetDir: URL? = nil,
                                server: ProxyConfig, mode: TunnelMode,
                                usingProfile: Bool, reusing: Bool) {
        let attempt = connectionAttempt
        let ports = ports
        // A teardown may still hold the ports. Wait off the main actor and
        // check that this attempt is still current before launching the core.
        Self.enqueueTransport {} completion: { [weak self] _ in
            guard let self, self.isConnecting(attempt) else { return }
            self.monitorLocalCoreExit(attempt: attempt)
            do {
                try self.xray.start(configData: data, binary: binary, assetDir: assetDir)
            } catch {
                self.fail(error.localizedDescription)
                return
            }

            Task {
                let ready = await Self.waitForPort(host: ports.listen, port: ports.socks,
                                                   timeout: usingProfile ? 3.0 : 2.0)
                guard self.isConnecting(attempt), self.xray.isRunning else { return }
                guard ready else {
                    self.xray.stop()
                    self.fail("the core did not start listening")
                    return
                }
                self.bringUpTransport(mode: mode, ports: ports, server: server,
                                      usingProfile: usingProfile, reusing: reusing)
            }
        }
    }

    /// Polls a TCP port until connectable or the timeout elapses.
    private nonisolated static func waitForPort(host: String, port: Int, timeout: TimeInterval) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while ContinuousClock.now < deadline {
            if await PingTester.tcpLatency(host: host, port: port, timeout: 0.25) != nil {
                return true
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    private func isConnecting(_ attempt: UUID) -> Bool {
        connectionAttempt == attempt && state == .connecting
    }

    private func registerTransport(mode: TunnelMode, usingProfile: Bool) {
        activeMode = mode
        activeUsedProfile = usingProfile
        transportStarted = true
    }

    private func bringUpTransport(mode: TunnelMode, ports: InboundPorts, server: ProxyConfig,
                                  usingProfile: Bool, reusing: Bool) {
        let attempt = connectionAttempt
        registerTransport(mode: mode, usingProfile: usingProfile)
        switch mode {
        case .systemProxy:
            if reusing {
                finishConnect(serverID: server.id, mode: mode)
                return
            }
            Self.enqueueTransport {
                SystemProxy.enable(socksPort: ports.socks, httpPort: ports.http)
            } completion: { [weak self] ok in
                guard let self, self.isConnecting(attempt) else { return }
                if ok {
                    self.finishConnect(serverID: server.id, mode: mode)
                    self.appendLog("[info] system proxy enabled\n")
                } else {
                    self.xray.stop()
                    self.fail("could not set system proxy")
                }
            }
        case .tun:
            let socksAddr = "\(ports.listen):\(ports.socks)"
            let hosts = server.allAddresses
            // The helper re-pins the server routes when tun2socks is already up.
            Self.enqueueTransport {
                let ips = Set(hosts.flatMap { TunManager.resolveIPs(host: $0) })
                let result = Result { try TunManager.up(socksAddr: socksAddr, serverIPs: Array(ips)) }
                return (result, ips)
            } completion: { [weak self] outcome in
                guard let self, self.isConnecting(attempt) else { return }
                let (result, ips) = outcome
                switch result {
                case .success:
                    self.finishConnect(serverID: server.id, mode: mode)
                    self.appendLog("[info] TUN \(reusing ? "re-pinned" : "up") (\(ips.joined(separator: ", ")))\n")
                case .failure(let error):
                    self.xray.stop()
                    self.fail(error.localizedDescription)
                }
            }
        }
    }

    private func finishConnect(serverID: UUID, mode: TunnelMode) {
        if let started = connectStarted {
            appendLog(String(format: "[info] ready in %.1fs\n",
                             Date().timeIntervalSince(started)))
            connectStarted = nil
        }
        let wasReconnecting = isReconnecting
        activeServerID = serverID
        activeMode = mode
        state = .connected
        isReconnecting = false
        if connectedSince == nil { connectedSince = Date() }
        holdActivity(ownsChildCore)
        startWatchdog()
        scheduleNativeDNSRefresh()
        if notifyOnConnect {
            let titleKey = wasReconnecting ? "Reconnected" : "Connected"
            NotificationManager.notify(
                title: loc?(titleKey) ?? titleKey,
                body: activeServerName)
        }
    }

    func disconnect() {
        connectionAttempt = UUID()
        networkRecoveryTask?.cancel()
        networkRecoveryTask = nil
        nativeDNSRefreshTask?.cancel()
        nativeDNSRefreshTask = nil
        activePhysicalDNS = nil
        let wasConnected = (state == .connected)
        let name = activeServerName
        stopWatchdog()
        stopCoreLogPump()
        activeServer = nil
        teardownTransport()
        xray.stop()
        activeUsedProfile = false
        activeServerID = nil
        appliedRouting = nil
        activeSelectableTargets = [:]
        activeControlPort = nil
        state = .disconnected
        stopUptime()
        appendLog("[info] disconnected\n")
        holdActivity(false)
        if notifyOnConnect && wasConnected {
            NotificationManager.notify(
                title: loc?("Disconnected") ?? "Disconnected",
                body: name)
        }
    }

    private func teardownTransport() {
        bridges.stopAll()
        guard transportStarted else { return }
        transportStarted = false
        let mode = activeMode
        let usedProfile = activeUsedProfile
        let core = nativeCore
        Self.transportQueue.async {
            switch mode {
            case .systemProxy:
                SystemProxy.disable()
            case .tun:
                if usedProfile {
                    core.stop()
                } else {
                    TunManager.down()
                }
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

    private nonisolated static func enqueueTransport<T: Sendable>(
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

    /// True while this process directly owns a running core or bridge child.
    /// In native TUN mode without Xray bridges the routing core lives inside
    /// the root helper daemon, so the GUI process can safely enter App Nap.
    private var ownsChildCore: Bool {
        !activeUsedProfile || activeMode != .tun || hasXrayBridges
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

    private func fail(_ message: String) {
        teardownTransport()
        stopCoreLogPump()
        isReconnecting = false
        state = .failed(message)
        appendLog("[error] \(message)\n")
        stopUptime()
        holdActivity(false)
    }

    // MARK: - Watchdog / auto-reconnect

    /// Restarts the tunnel for the active server without tearing down the
    /// transport or resetting the uptime clock. Used by the watchdog and by the
    /// xray.onExit handler when the link dies unexpectedly.
    private func reconnect(forceTransportRefresh: Bool = false) {
        guard let server = activeServer else { return }
        isReconnecting = true
        // connect() keeps the transport up when the mode is unchanged, so this
        // just relaunches xray and re-pins the route — sub-second, no prompts.
        connect(to: server, forceTransportRefresh: forceTransportRefresh)
    }

    /// Periodically probes end-to-end connectivity through the SOCKS proxy and
    /// silently reconnects if the link has gone dead (e.g. NAT idle timeout,
    /// where xray stays alive but no traffic flows).
    private func startWatchdog() {
        watchdogTask?.cancel()
        guard autoReconnect else { return }
        let host = ports.listen
        let socksPort = ports.socks
        watchdogTask = Task { [weak self] in
            // Number of consecutive failed probes before forcing a reconnect.
            let maxFailures = 2
            var failures = 0
            while !Task.isCancelled {
                // Each probe is a real connection through the tunnel, and on a
                // laptop every one of them wakes the radio and resets sing-box
                // urltest idle timers. A healthy link is checked every 3 minutes
                // (5 minutes in Low Power Mode) with generous slack so macOS can
                // coalesce wake-ups; after a miss the confirmation comes quickly.
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                let interval: Duration = failures == 0
                    ? .seconds(lowPower ? 300 : 180)
                    : .seconds(10)
                let tolerance: Duration = failures == 0
                    ? .seconds(lowPower ? 60 : 30)
                    : .seconds(2)
                try? await Task.sleep(for: interval, tolerance: tolerance)
                if Task.isCancelled { return }
                guard let self else { return }
                // Only probe while we believe we're connected and idle.
                let busy = await MainActor.run { self.state != .connected || self.isReconnecting }
                if busy { failures = 0; continue }

                let alive = await HealthProbe.throughSocks(host: host, port: socksPort)
                if alive {
                    failures = 0
                    continue
                }
                failures += 1
                if failures >= maxFailures {
                    failures = 0
                    await MainActor.run {
                        guard self.state == .connected, !self.isReconnecting else { return }
                        self.appendLog("[warn] health check failed — reconnecting\n")
                        self.reconnect()
                    }
                }
            }
        }
    }

    private func stopWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = nil
    }

    // MARK: - Core log (TUN mode)

    /// Mirrors the routing core's log into the app's log window.
    ///
    /// In system-proxy mode the core is a child of this process and its output
    /// is piped straight into the log. In TUN mode it is the helper's child and
    /// writes to a root-owned file the app cannot open, so the only thing the
    /// window ever showed was the Xray bridge — a core that came up and then
    /// misbehaved left no trace at all, and "it just does not work" was the
    /// whole of the available evidence. The helper hands out the tail over XPC;
    /// this polls it and prints what is new.
    /// Starts or stops the pump to match whether it is wanted: TUN mode with
    /// the helper's core, and a log pane on screen.
    private func updateCoreLogPump() {
        let wanted = !awaitingLogBoundary && logViewers > 0 && activeUsedProfile && activeMode == .tun
            && state == .connected
        if wanted {
            startCoreLogPump()
        } else {
            // Keep the cursor while paused, so reopening the
            // pane prints only what is new.
            coreLogTask?.cancel()
            coreLogTask = nil
        }
    }

    /// A log pane appeared or went away.
    func setLogVisible(_ visible: Bool) {
        logViewers = max(0, logViewers + (visible ? 1 : -1))
        updateCoreLogPump()
    }

    private func startCoreLogPump() {
        // A server switch restarts the core but keeps the same log; leaving the
        // existing pump alone is what stops the last few lines being reprinted.
        guard coreLogTask == nil else { return }
        let core = nativeCore
        coreLogTask = Task { [weak self] in
            while !Task.isCancelled {
                let generation = self?.logClearGeneration
                let snapshot = await Task.detached(priority: .utility) { core.snapshot(false) }.value
                guard !Task.isCancelled else { return }
                if let self, self.activeMode == .tun, self.logClearGeneration == generation,
                   let snapshot {
                    self.emitCoreLog(snapshot)
                }
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500))
            }
        }
    }

    private func stopCoreLogPump() {
        coreLogTask?.cancel()
        coreLogTask = nil
    }

    private func emitCoreLog(_ snapshot: CoreLogSnapshot) {
        guard !awaitingLogBoundary else { return }
        if needsLogBaseline {
            // The helper was unavailable at Clear. Do not treat its entire
            // history as new output when it returns.
            logCursor = snapshot.cursor
            needsLogBaseline = false
            return
        }
        if let logCursor, logCursor.file == snapshot.cursor.file,
           snapshot.cursor.offset <= logCursor.offset { return }
        for line in snapshot.lines(after: logCursor) { appendLog("[core] \(line)\n") }
        logCursor = snapshot.cursor
    }

    // MARK: - Uptime

    private func stopUptime() {
        connectedSince = nil
    }

    // MARK: - Sleep / network recovery

    private func setupNetworkMonitoring() {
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
        let queue = DispatchQueue(label: "xray.network")
        monitor.start(queue: queue)
        networkMonitor = monitor
        dnsMonitor = PhysicalInterface.observeDNSChanges { [weak self] in
            Task { @MainActor in self?.scheduleNativeDNSRefresh() }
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
        let wasSatisfied = isNetworkSatisfied
        isNetworkSatisfied = satisfied
        if satisfied {
            scheduleNativeDNSRefresh()
            if state == .connected { startWatchdog() }
            if !wasSatisfied && activeServer != nil && !isSleeping {
                appendLog("[info] network connectivity restored\n")
                scheduleRecovery(forceTransportRefresh: true, reason: "network restored", delay: 1.0)
            }
        } else if !isSleeping {
            stopWatchdog()
            appendLog("[info] network connectivity lost\n")
        }
    }

    private func handleWillSleep() {
        isSleeping = true
        stopWatchdog()
        appendLog("[info] system going to sleep\n")
    }

    private func handleDidWake() {
        isSleeping = false
        appendLog("[info] system woke up\n")
        scheduleNativeDNSRefresh()
        scheduleRecovery(forceTransportRefresh: true, reason: "wake", delay: 2.0)
    }

    private func scheduleNativeDNSRefresh() {
        guard state == .connected, activeUsedProfile, activeMode == .tun,
              activePhysicalDNS != nil, isNetworkSatisfied, !isSleeping else { return }
        nativeDNSRefreshTask?.cancel()
        nativeDNSRefreshTask = Task { [weak self] in
            // A service switch updates the global and per-service keys separately.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, self.state == .connected,
                  self.isNetworkSatisfied, !self.isSleeping, let applied = self.activePhysicalDNS,
                  PhysicalInterface.physicalDNS() != applied else { return }
            self.appendLog("[info] physical System DNS changed — refreshing native TUN profile\n")
            self.reconnect()
        }
    }

    private func scheduleRecovery(forceTransportRefresh: Bool, reason: String, delay: TimeInterval) {
        networkRecoveryTask?.cancel()
        networkRecoveryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.performRecovery(forceTransportRefresh: forceTransportRefresh, reason: reason)
            }
        }
    }

    private func performRecovery(forceTransportRefresh: Bool, reason: String) {
        guard autoReconnect, activeServer != nil else { return }
        guard state != .connecting else { return }

        // Asking the helper is an XPC round trip; it is not made on the main
        // thread, which is drawing the menu bar the user just woke up to.
        let askHelper = activeUsedProfile && activeMode == .tun
        Task { [weak self] in
            let running = askHelper
                ? await ConnectionManager.onTransport { TunManager.nativeCoreStatus.running }
                : (self?.xray.isRunning ?? false)
            self?.continueRecovery(coreRunning: running,
                                   forceTransportRefresh: forceTransportRefresh,
                                   reason: reason)
        }
    }

    private func continueRecovery(coreRunning: Bool, forceTransportRefresh: Bool, reason: String) {
        guard autoReconnect, activeServer != nil, state != .connecting else { return }

        // Core died while we were asleep/offline: do a full reconnect. Which
        // process to ask about depends on who is running the core — in TUN mode
        // with the native inbound it belongs to the helper, and `xray` here is
        // idle by design.
        if !coreRunning {
            appendLog("[warn] core not running after \(reason) — reconnecting\n")
            reconnect(forceTransportRefresh: forceTransportRefresh)
            return
        }

        // Core is alive. Re-apply transport in case the primary interface changed.
        if forceTransportRefresh {
            refreshTransport(reason: reason)
        }

        // Verify the tunnel actually works; if not, restart the core.
        let host = ports.listen
        let port = ports.socks
        Task.detached(priority: .userInitiated) { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self else { return }
            let alive = await HealthProbe.throughSocks(host: host, port: port, timeout: 5.0)
            await MainActor.run {
                guard self.state == .connected, !self.isReconnecting else { return }
                if !alive {
                    self.appendLog("[warn] health check failed after \(reason) — reconnecting\n")
                    self.reconnect(forceTransportRefresh: forceTransportRefresh)
                }
            }
        }
    }

    private func refreshTransport(reason: String) {
        guard let server = activeServer else { return }
        let listen = ports.listen
        let socks = ports.socks
        // The native core installs its own routes and re-detects the interface
        // itself; re-pinning is a tun2socks concern and there is nothing to
        // re-apply here.
        if activeUsedProfile && activeMode == .tun {
            appendLog("[info] core keeps its own routes after \(reason)\n")
            return
        }
        switch activeMode {
        case .systemProxy:
            let http = ports.http
            Task { [weak self] in
                let ok = await ConnectionManager.onTransport {
                    SystemProxy.enable(socksPort: socks, httpPort: http)
                }
                self?.appendLog(ok ? "[info] system proxy re-applied after \(reason)\n"
                                   : "[error] could not re-apply system proxy after \(reason)\n")
            }
        case .tun:
            let socksAddr = "\(listen):\(socks)"
            let hosts = server.allAddresses
            Task { [weak self] in
                let result = await ConnectionManager.onTransport {
                    Result {
                        let ips = Set(hosts.flatMap { TunManager.resolveIPs(host: $0) })
                        try TunManager.up(socksAddr: socksAddr, serverIPs: Array(ips))
                    }
                }
                switch result {
                case .success:
                    self?.appendLog("[info] TUN re-pinned after \(reason)\n")
                case .failure(let error):
                    self?.appendLog("[error] TUN re-pin failed after \(reason): \(error.localizedDescription)\n")
                }
            }
        }
    }

    // MARK: - Logs

    /// Clears the in-memory log buffer (does not affect the running core).
    func clearLogs() {
        logs = ""
        pendingLog = ""
        logFlushTask?.cancel()
        logFlushTask = nil
        logClearGeneration &+= 1
        guard mode == .tun || activeMode == .tun || logCursor != nil else { return }
        // Order the boundary before a reconnect requested immediately after Clear.
        // Ignore earlier reads, even if a slow XPC response arrives out of order.
        awaitingLogBoundary = true
        stopCoreLogPump()
        let checkVersion = !tunActive
        let core = nativeCore
        let generation = logClearGeneration
        Self.enqueueTransport({ core.snapshot(checkVersion)?.cursor }) { [weak self] cursor in
            guard let self, self.logClearGeneration == generation else { return }
            // An older cursor cannot cover output written since the last poll.
            self.logCursor = cursor
            self.needsLogBaseline = cursor == nil
            self.awaitingLogBoundary = false
            self.updateCoreLogPump()
        }
    }

    /// Appends a line to the log the UI shows. Anything that runs alongside
    /// the tunnel — the bridges, the control API — reports through here, so
    /// there is one place to look when something misbehaves.
    func appendLog(_ text: String) {
        // A misbehaving core can emit thousands of lines a second. Appending
        // each one straight to `logs` republishes the view that many times and
        // wedges the UI, so lines are collected and flushed five times a
        // second, and a burst is summarised rather than kept.
        pendingLog += ConnectionManager.withoutANSI(text)
        // `utf8.count` is constant time on a native string; `count` walks every
        // grapheme, and this runs once per line the core prints.
        if pendingLog.utf8.count > 64_000 {
            let dropped = pendingLog.utf8.count - 32_000
            pendingLog = "[warn] \(dropped) bytes of core output dropped\n"
                + ConnectionManager.tail(of: pendingLog, bytes: 32_000)
        }
        guard logFlushTask == nil else { return }
        logFlushTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) }
            catch { return }
            self?.flushLog()
        }
    }

    /// Moves whatever the cores printed since the last flush into `logs`.
    /// The same text with terminal colour codes removed.
    ///
    /// sing-box colours its output whether or not anything is attached to a
    /// terminal, and it has no option to stop — the log window is not a
    /// terminal, so the escapes arrive as `[31m` littered through every line.
    nonisolated static func withoutANSI(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var rest = Substring(text)
        while let escape = rest.firstIndex(of: "\u{1B}") {
            out += rest[rest.startIndex..<escape]
            rest = rest[rest.index(after: escape)...]
            guard rest.first == "[" else { continue }
            // CSI: parameter bytes, then one final byte in @ through ~.
            guard let final = rest.dropFirst().firstIndex(where: {
                ("\u{40}"..."\u{7E}").contains($0)
            }) else { return out + rest }
            rest = rest[rest.index(after: final)...]
        }
        return out + rest
    }

    private func flushLog() {
        logFlushTask = nil
        guard !pendingLog.isEmpty else { return }
        var next = logs + pendingLog
        pendingLog = ""
        if next.utf8.count > 20_000 {
            next = ConnectionManager.tail(of: next, bytes: 16_000)
        }
        logs = next
    }

    /// Roughly the last `bytes` of `text`, starting at a line boundary so the
    /// pane never opens on half a line.
    nonisolated static func tail(of text: String, bytes: Int) -> String {
        let utf8 = text.utf8
        guard utf8.count > bytes else { return text }
        var start = utf8.index(utf8.endIndex, offsetBy: -bytes)
        if let newline = utf8[start...].firstIndex(of: UInt8(ascii: "\n")) {
            start = utf8.index(after: newline)
        } else {
            // No newline in reach: step past the continuation bytes of a
            // character the cut landed inside.
            while start < utf8.endIndex, utf8[start] & 0xC0 == 0x80 {
                start = utf8.index(after: start)
            }
        }
        return String(decoding: utf8[start...], as: UTF8.self)
    }
}
#endif
