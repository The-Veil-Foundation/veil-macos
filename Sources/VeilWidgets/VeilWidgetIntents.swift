import AppIntents
import Foundation
import VeilWidgetShared
import WidgetKit

struct ToggleVeilConnectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Veil VPN"
    static let description = IntentDescription("Connect or disconnect Veil VPN.")

    init() {}

    func perform() async throws -> some IntentResult {
        WidgetShared.writeCommand(WidgetCommand(action: .toggle))
        // Optimistically reflect transitioning state so the widget gives
        // immediate feedback before the host app commits the real snapshot.
        if var snap = WidgetShared.loadSnapshot() {
            if snap.isConnected || snap.isConnecting {
                snap.isConnected = false
                snap.isConnecting = false
                snap.connectedSince = nil
            } else if snap.activeServerID != nil || !snap.servers.isEmpty {
                snap.isConnecting = true
            }
            snap.updatedAt = Date()
            WidgetShared.saveSnapshot(snap)
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

struct SwitchVeilServerIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Veil Server"
    static let description = IntentDescription("Connect Veil VPN to a specific server.")

    @Parameter(title: "Server ID")
    var serverID: String

    init() {
        self.serverID = ""
    }

    init(serverID: String) {
        self.serverID = serverID
    }

    func perform() async throws -> some IntentResult {
        guard !serverID.isEmpty else { return .result() }
        WidgetShared.writeCommand(WidgetCommand(action: .connect, serverID: serverID))
        if var snap = WidgetShared.loadSnapshot(),
           let picked = snap.servers.first(where: { $0.id == serverID }) {
            snap.activeServerID = picked.id
            snap.activeServerName = picked.name
            snap.activeServerFlag = picked.flag
            snap.activePingMs = picked.pingMs
            snap.isConnecting = true
            snap.servers = snap.servers.map { item in
                WidgetSnapshot.ServerItem(
                    id: item.id,
                    name: item.name,
                    flag: item.flag,
                    protocolLabel: item.protocolLabel,
                    pingMs: item.pingMs,
                    isSelected: item.id == serverID
                )
            }
            snap.updatedAt = Date()
            WidgetShared.saveSnapshot(snap)
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
