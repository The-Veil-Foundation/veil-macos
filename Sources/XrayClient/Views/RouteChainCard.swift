import SwiftUI

/// Compact card directly below `ConnectionHeader` showing the active multi-hop
/// route (`Entry → Exit`, `Entry → Yggdrasil → Exit`, or `Yggdrasil → Exit`).
struct RouteChainCard: View {
    @Environment(\.isAMOLED) private var isAMOLED
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(Loc.self) private var loc

    let onEdit: () -> Void

    private var targetServer: ProxyConfig? {
        if connection.isConnected, let id = connection.activeServerID {
            return store.server(withID: id) ?? store.server(withID: store.selectedServerID)
        }
        return store.server(withID: store.selectedServerID)
    }

    private var entryServer: ProxyConfig? {
        store.chainEntryServer
    }

    private var isYggTarget: Bool {
        targetServer?.isYggdrasilAddress == true
    }

    var shouldShow: Bool {
        entryServer != nil || isYggTarget
    }

    private var yggConfigured: Bool {
        store.settings.yggdrasil.isConfigured
    }

    private var yggUsesEntry: Bool {
        guard yggConfigured, store.settings.yggdrasil.useChainEntry,
              let entry = entryServer,
              let target = targetServer,
              entry.id != target.id,
              store.settings.yggdrasil.hasStreamPeer else { return false }
        return true
    }

    private var isSameAsEntry: Bool {
        guard let entry = entryServer, let target = targetServer else { return false }
        return entry.id == target.id
    }

    private var isUDPExitBlocked: Bool {
        guard let target = targetServer else { return false }
        return (entryServer != nil || (isYggTarget && yggConfigured))
            && !isSameAsEntry
            && !target.supportsChainExit
    }

    private var needsYggdrasilPeers: Bool {
        isYggTarget && !yggConfigured && entryServer == nil
    }

    private var displayName: (ProxyConfig) -> String {
        { server in store.annotation(for: server.id).nameOverride ?? server.name }
    }

    private var hops: [String] {
        guard let target = targetServer else {
            if let entry = entryServer { return [displayName(entry)] }
            return []
        }
        let targetName = displayName(target)
        if isYggTarget && yggConfigured && target.supportsChainExit {
            if yggUsesEntry, let entry = entryServer {
                return [displayName(entry), "Yggdrasil", targetName]
            }
            return ["Yggdrasil", targetName]
        }
        if let entry = entryServer, !isSameAsEntry, target.supportsChainExit {
            return [displayName(entry), targetName]
        }
        return [targetName]
    }

    private var subtitle: String {
        if needsYggdrasilPeers {
            return loc("Configure Yggdrasil peers or an entry server to reach 200::/7 nodes.")
        }
        if isUDPExitBlocked {
            return loc("UDP protocols cannot be a chain exit — connects directly.")
        }
        if isSameAsEntry {
            return loc("Entry server selected directly.")
        }
        if isYggTarget && yggConfigured {
            return yggUsesEntry ? loc("Entry server → Yggdrasil mesh") : loc("Yggdrasil mesh")
        }
        return loc("Node chain")
    }

    private var accentColor: Color {
        if needsYggdrasilPeers || isUDPExitBlocked { return .orange }
        return .accentColor
    }

    var body: some View {
        if shouldShow {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(loc("ROUTE"))
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(needsYggdrasilPeers ? loc("Configure") : loc("Edit")) {
                        onEdit()
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(accentColor)
                }

                HStack(spacing: 5) {
                    ForEach(Array(hops.enumerated()), id: \.offset) { index, hop in
                        if index > 0 {
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(verbatim: hop)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(index == 0 && hops.count > 1 ? accentColor : .primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }

                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(needsYggdrasilPeers || isUDPExitBlocked ? accentColor : .secondary)
                    .lineLimit(2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isAMOLED ? Color.white.opacity(0.05) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        (needsYggdrasilPeers || isUDPExitBlocked)
                            ? accentColor.opacity(0.32)
                            : (isAMOLED ? Color.white.opacity(0.11) : Color.primary.opacity(0.08)),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 5)
            .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
        }
    }
}

/// Interactive sheet for configuring the 2-hop Relay chain (`Entry → Exit`)
/// and native Yggdrasil overlay peers.
struct RouteChainSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(PingTester.self) private var pinger
    @Environment(Loc.self) private var loc

    @State private var entryID: UUID?
    @State private var exitID: UUID?
    @State private var yggEnabled: Bool = false
    @State private var yggPeersText: String = ""
    @State private var yggUseChainEntry: Bool = true

    private var servers: [ProxyConfig] {
        store.allServers.filter(\.hasEndpoint)
    }

    private var entryServer: ProxyConfig? {
        entryID.flatMap { id in servers.first { $0.id == id } }
    }

    private var exitServer: ProxyConfig? {
        exitID.flatMap { id in servers.first { $0.id == id } }
    }

    private var parsedPeers: [String] {
        yggPeersText
            .split(whereSeparator: { $0.isNewline || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var invalidPeers: [String] {
        parsedPeers.filter { !YggdrasilSettings.isValidPeerURI($0) }
    }

    private var canSwap: Bool {
        guard let entry = entryServer, let exit = exitServer, entry.id != exit.id else { return false }
        return entry.supportsChainExit
    }

    private var displayName: (ProxyConfig) -> String {
        { server in store.annotation(for: server.id).nameOverride ?? server.name }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(loc("Route & Relay Chain"), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.headline)
                Spacer()
                if entryID != nil {
                    Button(loc("Disable chain")) {
                        entryID = nil
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text(loc("Node chain"))
                    .font(.subheadline.weight(.semibold))
                Text(loc("Route traffic through an entry server (such as a local relay) before reaching the exit server."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                LabeledContent(loc("Entry server")) {
                    Picker("", selection: $entryID) {
                        Text(loc("None (Direct)")).tag(UUID?.none)
                        ForEach(store.subscriptions) { sub in
                            let subServers = sub.servers.filter(\.hasEndpoint)
                            if !subServers.isEmpty {
                                Section(sub.name) {
                                    ForEach(subServers) { server in
                                        Text(verbatim: displayName(server)).tag(Optional(server.id))
                                    }
                                }
                            }
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }

                LabeledContent(loc("Exit server")) {
                    Picker("", selection: $exitID) {
                        Text(loc("Not selected")).tag(UUID?.none)
                        ForEach(store.subscriptions) { sub in
                            let subServers = sub.servers.filter(\.hasEndpoint)
                            if !subServers.isEmpty {
                                Section(sub.name) {
                                    ForEach(subServers) { server in
                                        let suffix = server.supportsChainExit ? "" : " (\(server.proto.rawValue.uppercased()) · UDP)"
                                        Text(verbatim: displayName(server) + suffix).tag(Optional(server.id))
                                    }
                                }
                            }
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }

                if canSwap {
                    HStack {
                        Spacer()
                        Button {
                            let oldEntry = entryID
                            entryID = exitID
                            exitID = oldEntry
                        } label: {
                            Label(loc("Swap entry and exit"), systemImage: "arrow.up.arrow.down")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }
                }

                if let exit = exitServer, entryID != nil, exit.id != entryID, !exit.supportsChainExit {
                    Label(loc("UDP protocols cannot be a chain exit — connects directly."),
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if let entry = entryServer, let exit = exitServer, entry.id == exit.id {
                    Label(loc("Entry server selected directly."), systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle(loc("Yggdrasil (200::/7)"), isOn: $yggEnabled)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(loc("Advanced…")) {
                        saveChanges(reconnect: false)
                        store.requestedSettingsPane = .tunnel
                        openWindow(id: WindowID.settings)
                        dismiss()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }

                Text(loc("Built-in Yggdrasil mesh for servers on 200::/7 IPv6 addresses. Enter one peer URI per line (tls://, tcp://, quic://, ws://, wss://)."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if yggEnabled {
                    TextEditor(text: $yggPeersText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(height: 76)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(invalidPeers.isEmpty ? Color.primary.opacity(0.10) : Color.red.opacity(0.45),
                                              lineWidth: 0.75)
                        )

                    if !invalidPeers.isEmpty {
                        Text(String(format: loc("Invalid peer URI: %@"), invalidPeers[0]))
                            .font(.caption2)
                            .foregroundStyle(.red)
                    } else if parsedPeers.isEmpty {
                        Text(loc("Add at least one peer URI, e.g. tls://peer.example:443"))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }

                    if entryID != nil {
                        Toggle(loc("Dial Yggdrasil peers through entry server"), isOn: $yggUseChainEntry)
                            .font(.caption)
                        if yggUseChainEntry && !parsedPeers.isEmpty
                            && parsedPeers.allSatisfy({ $0.lowercased().hasPrefix("quic://") }) {
                            Text(loc("QUIC peers cannot dial through an entry server; use tls://, tcp://, ws://, or wss:// peers."))
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack {
                Spacer()
                Button(loc("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(loc("Apply")) {
                    saveChanges(reconnect: true)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonBorderShape(.capsule)
                .glassProminentButton()
                .disabled(yggEnabled && !invalidPeers.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 470)
        .onAppear {
            entryID = store.settings.chainEntryServerID
            exitID = store.selectedServerID ?? connection.activeServerID
            yggEnabled = store.settings.yggdrasil.enabled
            yggPeersText = store.settings.yggdrasil.peers.joined(separator: "\n")
            yggUseChainEntry = store.settings.yggdrasil.useChainEntry
        }
    }

    private func saveChanges(reconnect: Bool) {
        let oldEntry = store.settings.chainEntryServerID
        let oldYgg = store.settings.yggdrasil
        store.settings.chainEntryServerID = entryID
        store.settings.yggdrasil.enabled = yggEnabled
        store.settings.yggdrasil.peers = parsedPeers
        store.settings.yggdrasil.useChainEntry = yggUseChainEntry
        store.save()

        let dialChanged = oldEntry != entryID || oldYgg != store.settings.yggdrasil
        pinger.dialContext = VeilCoreProfileBuilder.dialContext(settings: store.settings, allServers: store.allServers)

        if let exitID, exitID != store.selectedServerID {
            store.select(exitID)
        }
        if reconnect && connection.isConnected {
            if let target = exitID.flatMap({ store.server(withID: $0) }) {
                connection.connect(to: target)
            } else if dialChanged {
                connection.reconnectForRoutingChange()
            }
        }
        if dialChanged {
            pinger.clear()
        }
    }
}
