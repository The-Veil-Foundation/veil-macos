#if os(macOS)
import AppKit
import Foundation
import Observation
import VeilWidgetShared
import WidgetKit

/// Bridges live app state (`ServerStore`, `ConnectionManager`, `PingTester`)
/// to the macOS Desktop Widget extension (`VeilWidgets.appex`) and executes
/// interactive widget commands silently in the background.
@MainActor
final class WidgetBridge {
    private weak var store: ServerStore?
    private weak var connection: ConnectionManager?
    private weak var pinger: PingTester?
    private weak var loc: Loc?

    private var lastPublished: WidgetSnapshot?
    private var debounceTask: Task<Void, Never>?
    private var isObserving = false

    deinit {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(WidgetShared.commandNotificationName as CFString),
            nil
        )
    }

    nonisolated static func isWidgetURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "veil" else { return false }
        switch url.host?.lowercased() ?? "" {
        case "toggle", "disconnect", "connect":
            return true
        default:
            return false
        }
    }

    func start(store: ServerStore, connection: ConnectionManager, pinger: PingTester, loc: Loc) {
        guard !isObserving else { return }
        self.store = store
        self.connection = connection
        self.pinger = pinger
        self.loc = loc
        self.isObserving = true

        registerDarwinObserver()
        publishNow()
        consumePendingCommand()
        scheduleObservation()
    }

    func handleURL(_ url: URL) {
        guard url.scheme?.lowercased() == "veil" else { return }
        let host = url.host?.lowercased() ?? ""
        switch host {
        case "toggle":
            execute(WidgetCommand(action: .toggle))
        case "disconnect":
            execute(WidgetCommand(action: .disconnect))
        case "connect":
            let id = url.pathComponents.dropFirst().first
            execute(WidgetCommand(action: .connect, serverID: id))
        default:
            break
        }
    }

    // MARK: - Observation -> Snapshot

    private func scheduleObservation() {
        guard isObserving else { return }
        withObservationTracking {
            guard let store, let connection, let pinger else { return }
            _ = connection.state
            _ = connection.activeServerID
            _ = connection.activeServerName
            _ = connection.mode
            _ = connection.connectedSince
            _ = store.selectedServerID
            _ = store.subscriptions
            _ = store.settings.mode
            _ = store.settings.language
            _ = store.settings.nodeAnnotations
            _ = pinger.results
            _ = loc?.language
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isObserving else { return }
                self.scheduleDebouncedPublish()
                self.scheduleObservation()
            }
        }
    }

    private func scheduleDebouncedPublish() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.publishNow()
        }
    }

    func publishNow() {
        guard let store, let connection, let pinger else { return }
        let snapshot = buildSnapshot(store: store, connection: connection, pinger: pinger)
        // Skip redundant disk writes & WidgetKit reloads when nothing visible changed.
        if let prev = lastPublished,
           prev.isConnected == snapshot.isConnected,
           prev.isConnecting == snapshot.isConnecting,
           prev.modeLabel == snapshot.modeLabel,
           prev.activeServerID == snapshot.activeServerID,
           prev.activeServerName == snapshot.activeServerName,
           prev.activeServerFlag == snapshot.activeServerFlag,
           prev.activePingMs == snapshot.activePingMs,
           prev.connectedSince == snapshot.connectedSince,
           prev.totalServers == snapshot.totalServers,
           prev.servers == snapshot.servers,
           prev.strings == snapshot.strings {
            return
        }
        lastPublished = snapshot
        WidgetShared.saveSnapshot(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetShared.widgetKind)
    }

    private func routableServers(in store: ServerStore) -> [ProxyConfig] {
        store.allServers.filter { server in
            // Skip hidden servers and non-routable notice rows.
            if store.settings.nodeAnnotations[server.id]?.hidden == true { return false }
            return !server.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && server.port > 0
        }
    }

    private func buildSnapshot(store: ServerStore,
                               connection: ConnectionManager,
                               pinger: PingTester) -> WidgetSnapshot {
        let t: (String) -> String = { key in self.loc?(key) ?? key }
        let activeID = connection.activeServerID ?? store.selectedServerID
        let all = routableServers(in: store)

        let activeServer = store.server(withID: activeID) ?? all.first
        let activeResolvedID = activeServer?.id
        let activePing: Int? = activeResolvedID.flatMap { pinger.latency(for: $0) ?? nil }
        let (activeFlag, activeDisplayName) = activeServer.map { splitFlagAndName($0, store: store) }
            ?? ("", t("Select a server"))

        // Build quick-switch list (up to 6): active server first, then fastest pinged, then remaining.
        let sorted = all.sorted { a, b in
            if a.id == activeResolvedID { return true }
            if b.id == activeResolvedID { return false }
            let la = (pinger.latency(for: a.id) ?? nil) ?? Int.max
            let lb = (pinger.latency(for: b.id) ?? nil) ?? Int.max
            if la != lb { return la < lb }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        let quickItems: [WidgetSnapshot.ServerItem] = sorted.prefix(6).map { server in
            let (flag, cleanName) = splitFlagAndName(server, store: store)
            let ping: Int? = pinger.latency(for: server.id) ?? nil
            return WidgetSnapshot.ServerItem(
                id: server.id.uuidString,
                name: cleanName,
                flag: flag,
                protocolLabel: server.proto.displayName,
                pingMs: ping,
                isSelected: server.id == activeResolvedID
            )
        }

        let modeLabel = (connection.isConnected ? connection.mode : store.settings.mode) == .tun
            ? t("TUN") : t("Proxy")

        let strings = WidgetStrings(
            connected: t("Connected"),
            connecting: t("Connecting…"),
            disconnected: t("Disconnected"),
            connect: t("Connect"),
            disconnect: t("Disconnect"),
            tapToConnect: t("Tap to connect"),
            ready: t("Ready"),
            addServer: t("Add a server in Veil")
        )

        return WidgetSnapshot(
            isConnected: connection.isConnected,
            isConnecting: connection.state == .connecting,
            modeLabel: modeLabel,
            activeServerID: activeResolvedID?.uuidString,
            activeServerName: activeDisplayName,
            activeServerFlag: activeFlag,
            activePingMs: activePing,
            connectedSince: connection.isConnected ? connection.connectedSince : nil,
            totalServers: all.count,
            servers: quickItems,
            updatedAt: Date(),
            strings: strings
        )
    }

    private func splitFlagAndName(_ server: ProxyConfig, store: ServerStore) -> (flag: String, name: String) {
        let annotation = store.annotation(for: server.id)
        let rawName = annotation.nameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (rawName?.isEmpty == false ? rawName! : server.name)
        let nameCountry = NodeFacets.country(in: displayName, proto: server.proto)
        let code = annotation.exitCountry ?? nameCountry
        let flag = code.map { NodeFacets.flag(for: $0) } ?? ""
        var clean = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let nameFlag = nameCountry.map({ NodeFacets.flag(for: $0) }), !nameFlag.isEmpty, clean.hasPrefix(nameFlag) {
            clean = String(clean.dropFirst(nameFlag.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if !flag.isEmpty, clean.hasPrefix(flag) {
            clean = String(clean.dropFirst(flag.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (flag, clean.isEmpty ? displayName : clean)
    }

    // MARK: - Darwin Command Observer

    private func registerDarwinObserver() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observerPtr, _, _, _ in
                guard let observerPtr else { return }
                let bridge = Unmanaged<WidgetBridge>.fromOpaque(observerPtr).takeUnretainedValue()
                Task { @MainActor in
                    bridge.consumePendingCommand()
                }
            },
            WidgetShared.commandNotificationName as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func consumePendingCommand() {
        guard let cmd = WidgetShared.consumeCommand() else { return }
        execute(cmd)
    }

    private func execute(_ cmd: WidgetCommand) {
        guard let store, let connection else { return }
        let routable = routableServers(in: store)
        switch cmd.action {
        case .toggle:
            if connection.isConnected || connection.state == .connecting {
                connection.disconnect()
            } else {
                let targetID = connection.activeServerID ?? store.selectedServerID
                if let server = store.server(withID: targetID) ?? routable.first {
                    store.select(server.id)
                    connection.connect(to: server)
                }
            }
        case .disconnect:
            if connection.isConnected || connection.state == .connecting {
                connection.disconnect()
            }
        case .connect:
            let parsedID = cmd.serverID.flatMap(UUID.init(uuidString:))
            let target = store.server(withID: parsedID)
                ?? store.server(withID: store.selectedServerID)
                ?? routable.first
            if let server = target {
                store.select(server.id)
                connection.connect(to: server)
            }
        }
        publishNow()
    }
}
#endif
