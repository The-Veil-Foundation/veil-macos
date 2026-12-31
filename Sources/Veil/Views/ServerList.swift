import SwiftUI

/// The server list: the sections, the rows, and everything the user can do to
/// arrange them.
///
/// What is shown is decided by `ServerListBuilder`, not here — the same call
/// feeds the keyboard navigation order in `ContentView`, so the two cannot
/// disagree about what is on screen.
struct ServerListView: View {
    /// A remembered selection may be filtered out or inside a collapsed section.
    static func selectedRow(in sections: [ListSection], id: UUID?) -> ProxyConfig? {
        guard let id else { return nil }
        for section in sections where !section.isCollapsed {
            if let row = section.groups.first(where: { $0.id == id })
                ?? section.servers.first(where: { $0.id == id }) { return row }
        }
        return nil
    }

    static func copyLink(for server: ProxyConfig) {
        let link = LinkBuilder.link(for: server)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }

    let sections: [ListSection]
    var selectionMode: Bool = false
    var selectedForDeletion: Binding<Set<UUID>> = .constant([])

    var body: some View {
        ForEach(sections) { section in
            ListSectionView(section: section,
                            selectionMode: selectionMode,
                            selectedForDeletion: selectedForDeletion)
                .transition(.opacity)
        }
    }
}

/// One section of the list. Under subscription grouping it is a source, with
/// the source's traffic, expiry and actions in its header; under the other
/// groupings it is a facet — a country or a tag — and the header is just a name
/// and a count.
struct ListSectionView: View {
    @Environment(\.undoManager) private var undoManager
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(PingTester.self) private var pinger
    @Environment(Loc.self) private var loc
    @Environment(\.openWindow) private var openWindow
    @Environment(\.isAMOLED) private var isAMOLED

    let section: ListSection
    var selectionMode: Bool = false
    var selectedForDeletion: Binding<Set<UUID>> = .constant([])

    @State private var diagnostic: NodeDiagnosticSheet.Request?
    @State private var qrServer: ProxyConfig?
    @State private var pendingDeletion: ProxyConfig?
    @State private var editing: ProxyConfig?
    @State private var showRouteSheet = false
    @State private var dropTargetServerID: UUID?

    /// The subscription this section stands for, when it stands for one.
    private var subscription: Subscription? {
        guard let id = section.subscriptionID else { return nil }
        return store.subscriptions.first { $0.id == id }
    }

    private var isCollapsed: Bool { section.isCollapsed }

    var body: some View {
        // Only the rows stack inside is lazy; keeping the 3-child section
        // shell eager prevents nested-LazyVStack height estimation jumps.
        VStack(alignment: .leading, spacing: 0) {
            if let subscription {
                SubscriptionHeader(subscription: subscription,
                                   count: section.servers.count,
                                   bestLatency: bestLatency)
            } else {
                facetHeader
            }
            if !isCollapsed {
                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(section.groups) { group in
                        groupRow(group)
                            .transition(.opacity)
                    }
                    ForEach(section.servers) { server in
                        serverRow(server)
                            .transition(.opacity)
                    }
                    if section.hiddenCount > 0 {
                        hiddenFooter
                    }
                }
                .padding(.vertical, 5)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(isAMOLED ? 0.05 : 0.035))
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(isAMOLED ? 0.12 : 0.08), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .confirmationDialog(loc("Delete"), isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { server in
            Button(loc("Delete"), role: .destructive) {
                if !connection.protectedServerIDs.contains(server.id) {
                    store.deleteManualServers(ids: [server.id], undoManager: undoManager, action: loc("Delete"))
                }
            }
            Button(loc("Cancel"), role: .cancel) {}
        } message: { server in
            Text(verbatim: server.name)
        }
        .sheet(item: $diagnostic) { request in
            NodeDiagnosticSheet(request: request).amoledSurface()
        }
        .sheet(item: $qrServer) { server in QRDisplaySheet(server: server).amoledSurface() }
        .sheet(item: $editing) { server in
            NodeAnnotationSheet(server: server).amoledSurface()
        }
        .sheet(isPresented: $showRouteSheet) {
            RouteChainSheet().amoledSurface()
        }
    }

    // MARK: - Headers

    private var facetHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                .frame(width: 14)
            HStack(spacing: 6) {
                Text(loc(section.title))
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Text(verbatim: "\(section.servers.count + section.groups.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                if let best = bestLatency {
                    Text(verbatim: "\(best) ms")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help(loc("Fastest server in this group"))
                }
            }
            Spacer(minLength: 4)
            Button {
                pinger.test(section.servers, tunActive: tunActive)
            } label: {
                Image(systemName: "speedometer")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 24)
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(loc("Test ping (group)"))
            .accessibilityLabel(loc("Test ping (group)"))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.15)) { store.toggleFacet(section.id) }
        }
    }

    /// The lowest latency measured in this section, if any answered.
    private var bestLatency: Int? {
        section.servers.compactMap { pinger.latency(for: $0.id) ?? nil }.min()
    }

    // MARK: - Rows

    private func groupRow(_ group: ProxyConfig) -> some View {
        ServerRow(server: group,
                  isSelected: store.selectedServerID == group.id,
                  isActive: connection.activeServerID == group.id,
                  latency: nil,
                  isTesting: false)
            .contentShape(Rectangle())
            .id(group.id)
            .onTapGesture { if !selectionMode { handleTap(group) } }
            .contextMenu {
                Button(connection.isConnected ? loc("Switch here") : loc("Connect")) {
                    store.select(group.id); connection.connect(to: group)
                }
                // A group has no latency of its own: it is whichever member the
                // core finds quickest, so the useful measurement is theirs.
                Button(loc("Test ping")) {
                    let members = store.allGroups.first { $0.id == group.id }?.memberIDs ?? []
                    pinger.test(store.allServers.filter { members.contains($0.id) },
                                tunActive: tunActive)
                }
                // Only the user's own groups are theirs to change: a panel's
                // declared group would be back at the next refresh.
                if store.settings.serverGroups.contains(where: { $0.id == group.id }) {
                    Divider()
                    Button(loc("Edit groups…")) { openGroupsEditor() }
                    Button(loc("Delete group"), role: .destructive) {
                        // By value: reading the row's own binding inside the
                        // removal traps with an exclusivity conflict.
                        let id = group.id
                        store.removeGroup(id: id)
                    }
                }
            }
    }

    /// Opens the Routing window on its groups tab, which is where a group's
    /// membership and kind are edited.
    private func openGroupsEditor() {
        store.requestedSettingsPane = .groups
        openWindow(id: WindowID.settings)
    }

    private func serverRow(_ server: ProxyConfig) -> some View {
        let isActive = connection.activeServerID == server.id
        let isLocked = connection.protectedServerIDs.contains(server.id)
        let annotation = store.annotation(for: server.id)

        return HStack(spacing: 8) {
            if selectionMode {
                // A real checkbox, so selection looks and behaves the way it
                // does everywhere else on the Mac. The active server cannot be
                // picked.
                if isLocked {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                        .help(loc("Connected"))
                        .padding(.leading, 14)
                } else {
                    Toggle("", isOn: Binding(
                        get: { selectedForDeletion.wrappedValue.contains(server.id) },
                        set: { _ in toggleSelection(server.id) }
                    ))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .padding(.leading, 14)
                }
            }
            ServerRow(server: server,
                      isSelected: store.selectedServerID == server.id,
                      isActive: isActive,
                      latency: pinger.latency(for: server.id),
                      isTesting: pinger.isTesting(server.id),
                      pingMode: pinger.mode,
                      annotation: annotation,
                      autoTags: store.settings.autoTags,
                      isChainEntry: store.settings.chainEntryServerID == server.id,
                      isDetectingCountry: pinger.isDetectingCountry(server.id),
                      showExitCountry: store.settings.detectExitCountryOnPing)
        }
        .contentShape(Rectangle())
        .id(server.id)
        .onTapGesture {
            if selectionMode {
                if !isLocked { toggleSelection(server.id) }
            } else { handleTap(server) }
        }
        .overlay(alignment: .top) {
            if dropTargetServerID == server.id {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .padding(.horizontal, 12)
                    .allowsHitTesting(false)
            }
        }
        .draggable(server.id.uuidString) {
            HStack(spacing: 8) {
                Text(annotation.nameOverride ?? server.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if server.hasProbeTarget {
                    Text(verbatim: server.proto.displayName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isAMOLED ? Color.black : Color(nsColor: .windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 0.75)
            )
        }
        .dropDestination(for: String.self) { items, _ in
            withAnimation(.snappy(duration: 0.2)) {
                move(items.compactMap(UUID.init(uuidString:)), before: server.id)
            }
        } isTargeted: { targeted in
            withAnimation(.easeOut(duration: 0.12)) {
                if targeted {
                    dropTargetServerID = server.id
                } else if dropTargetServerID == server.id {
                    dropTargetServerID = nil
                }
            }
        }
        .contextMenu { rowMenu(server, isLocked: isLocked, annotation: annotation) }
    }

    @ViewBuilder
    private func rowMenu(_ server: ProxyConfig, isLocked: Bool,
                         annotation: NodeAnnotation) -> some View {
        Button(connection.isConnected ? loc("Switch here") : loc("Connect")) {
            store.select(server.id); connection.connect(to: server)
        }
        if server.hasProbeTarget {
            Button(loc("Test ping")) { pinger.test([server], tunActive: tunActive) }
            Button(loc("Check exit country"), systemImage: "globe") {
                diagnostic = .init(server: server, speed: false)
            }
            Button(loc("Speed test"), systemImage: "speedometer") {
                diagnostic = .init(server: server, speed: true)
            }
        }
        Divider()
        let isChainEntry = store.settings.chainEntryServerID == server.id
        Button(isChainEntry ? loc("Remove as chain entry") : loc("Use as chain entry"),
               systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
            store.setChainEntry(isChainEntry ? nil : server.id)
            pinger.dialContext = VeilCoreProfileBuilder.dialContext(settings: store.settings, allServers: store.allServers)
            pinger.clear()
            if connection.isConnected {
                connection.reconnectForRoutingChange()
            }
        }
        Button(loc("Route chain…"), systemImage: "arrow.triangle.swap") {
            showRouteSheet = true
        }
        Divider()
        Button(annotation.pinned ? loc("Unpin") : loc("Pin"),
               systemImage: annotation.pinned ? "pin.slash" : "pin") {
            store.togglePinned(serverID: server.id)
        }
        Button(annotation.hidden ? loc("Unhide") : loc("Hide"),
               systemImage: annotation.hidden ? "eye" : "eye.slash") {
            store.setHidden(!annotation.hidden, serverID: server.id)
        }
        Button(loc("Rename and tag…"), systemImage: "tag") { editing = server }
        if !section.servers.isEmpty {
            Button(loc("Reset manual order"), systemImage: "arrow.uturn.backward") {
                store.clearManualOrder(section: section.servers.map(\.id))
            }
        }
        Divider()
        Button(loc("Copy link")) { ServerListView.copyLink(for: server) }
        Button(loc("Show QR code")) { qrServer = server }
        if subscription?.isManual == true && !isLocked {
            Divider()
            Button(loc("Delete"), role: .destructive) {
                guard !connection.protectedServerIDs.contains(server.id) else { return }
                if undoManager?.isUndoRegistrationEnabled == true {
                    store.deleteManualServers(ids: [server.id], undoManager: undoManager, action: loc("Delete"))
                } else {
                    pendingDeletion = server
                }
            }
        }
    }

    private var hiddenFooter: some View {
        Button {
            store.settings.showHiddenNodes.toggle()
            store.save()
        } label: {
            Label(store.settings.showHiddenNodes
                  ? loc("Hide hidden servers")
                  : String(format: loc("%d hidden"), section.hiddenCount),
                  systemImage: store.settings.showHiddenNodes ? "eye.slash" : "eye")
                .font(.caption)
                .padding(.horizontal, 32).padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    // MARK: - Actions

    private var tunActive: Bool {
        connection.tunActive
    }

    /// Drops the dragged nodes in front of `target`, and records the order the
    /// section is left in. Dragging works inside a section only: under tag or
    /// country grouping a node's section is decided by what it is, so moving it
    /// elsewhere would mean nothing.
    private func move(_ dragged: [UUID], before target: UUID) -> Bool {
        var order = section.servers.map(\.id)
        let moving = dragged.filter { order.contains($0) }
        guard !moving.isEmpty, !moving.contains(target) else { return false }
        order.removeAll { moving.contains($0) }
        guard let index = order.firstIndex(of: target) else { return false }
        order.insert(contentsOf: moving, at: index)
        store.reorder(section: order)
        return true
    }

    private func toggleSelection(_ id: UUID) {
        if selectedForDeletion.wrappedValue.contains(id) {
            selectedForDeletion.wrappedValue.remove(id)
        } else {
            selectedForDeletion.wrappedValue.insert(id)
        }
    }

    /// Disconnected: tap = select only. Connected: tap = switch immediately.
    private func handleTap(_ server: ProxyConfig) {
        store.select(server.id)
        if connection.isConnected {
            connection.connect(to: server)
        }
    }
}

// MARK: - Renaming and tagging one node

/// The name and labels the user puts on a node, as opposed to what its source
/// calls it. Both are annotations, so both survive the next refresh.
struct NodeAnnotationSheet: View {
    @Environment(ServerStore.self) private var store
    @Environment(Loc.self) private var loc
    @Environment(\.dismiss) private var dismiss

    let server: ProxyConfig
    @State private var name = ""
    @State private var tags: [String] = []
    @State private var newTag = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(loc("Rename and tag")).font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                HintLabel(loc("Display name"),
                          loc("Shown instead of the name the source gives this server."))
                    .font(.subheadline)
                TextField(server.name, text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(loc("Tags")).font(.subheadline)
                FlowLayout(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        Button {
                            tags.removeAll { $0 == tag }
                        } label: {
                            Label(tag, systemImage: "xmark.circle.fill")
                                .font(.caption)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack {
                    TextField(loc("Add a tag…"), text: $newTag)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addTag)
                    Button(loc("Add"), action: addTag)
                        .disabled(newTag.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                // Only when the setting is on: with it off these tags are not
                // in the list, the filter or the groups, so showing them here
                // would promise something the rest of the app does not do.
                let derived = store.settings.autoTags
                    ? AutoTags.tags(for: server, name: name.isEmpty ? nil : name)
                    : []
                if !derived.isEmpty {
                    HintLabel(loc("Read from the name"),
                              loc("These come from the server's own name and its settings. They filter and group like any tag, and change when the name does."))
                        .font(.caption).foregroundStyle(.secondary)
                    FlowLayout(spacing: 6) {
                        ForEach(derived, id: \.self) { tag in
                            Text(tag).font(.caption).foregroundStyle(.secondary)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Capsule().fill(Color.secondary.opacity(0.12)))
                        }
                    }
                }
                if !store.allTags.isEmpty {
                    Text(loc("In use elsewhere")).font(.caption).foregroundStyle(.secondary)
                    FlowLayout(spacing: 6) {
                        ForEach(store.allTags.filter { !tags.contains($0) }, id: \.self) { tag in
                            Button { tags.append(tag) } label: {
                                Text(tag).font(.caption)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Capsule().fill(Color.secondary.opacity(0.15)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Button(loc("Reset")) {
                    name = ""
                    tags = []
                }
                .buttonBorderShape(.capsule)
                .glassButton()
                Spacer()
                Button(loc("Cancel")) { dismiss() }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .keyboardShortcut(.cancelAction)
                Button(loc("Save")) {
                    store.rename(serverID: server.id, to: name)
                    store.setTags(tags, serverID: server.id)
                    dismiss()
                }
                .buttonBorderShape(.capsule)
                .glassProminentButton()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 380)
        .onAppear {
            let annotation = store.annotation(for: server.id)
            name = annotation.nameOverride ?? ""
            tags = annotation.tags
        }
    }

    private func addTag() {
        let tag = newTag.trimmingCharacters(in: .whitespaces)
        guard !tag.isEmpty, !tags.contains(tag) else { return }
        tags.append(tag)
        newTag = ""
    }
}
