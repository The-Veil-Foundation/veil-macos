import SwiftUI
import UniformTypeIdentifiers

/// The second mode of the main window: where servers come from, rather than
/// which one is in use.
///
/// The connection list answers "what am I connecting through". This answers
/// "what is in my list and why" — which source produced a node, what the source
/// actually returned, and, for a node Veil owns, what it is made of. A
/// WireGuard peer that today shows up as a name and nothing else is readable
/// and editable here.
struct SourcesView: View {
    @Environment(ServerStore.self) private var store
    @Environment(Loc.self) private var loc
    @Environment(\.compactLayout) private var compact
    @Environment(\.isAMOLED) private var isAMOLED

    var onAdd: (() -> Void)? = nil

    @State private var selectedSourceID: UUID?
    @State private var selectedServer: ProxyConfig?
    @State private var refreshingID: UUID?
    @State private var draggingSourceID: UUID?
    /// Custom User-Agents being typed, by subscription, until Return.
    @State private var agentDraft: [UUID: String] = [:]
    @State private var expandedSources: Set<UUID> = []

    private static let collapsedServerLimit = 12

    private var sources: [Subscription] { store.orderedSubscriptions }

    private var selectedSource: Subscription? {
        sources.first { $0.id == selectedSourceID } ?? sources.first
    }

    var body: some View {
        Group {
            if sources.isEmpty {
                emptyState
            } else if compact {
                VStack(spacing: 8) {
                    compactSourcePicker
                    detail
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    sourceSidebar
                        .frame(width: 224)
                    detail
                        .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $selectedServer) { server in
            NodeEditorSheet(server: server,
                            isEditable: selectedSource?.isManual == true) { manualID in
                if let manualID { selectedSourceID = manualID }
            }
            .amoledSurface()
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        ContentUnavailableView {
            Label(loc("No sources yet"), systemImage: "square.stack.3d.up")
        } description: {
            Text(loc("Sources show where your servers come from and let you inspect or edit them."))
        } actions: {
            if let onAdd {
                Button(loc("Add Server"), action: onAdd)
                    .buttonBorderShape(.capsule)
                    .glassButton()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Source sidebar & compact picker

    private var sourceSidebar: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(sources) { source in
                    let countText = String(format: loc("%d servers"), source.servers.count)
                    SourceSidebarRow(
                        source: source,
                        isSelected: selectedSource?.id == source.id,
                        countText: countText,
                        onSelect: { selectedSourceID = source.id }
                    )
                    .opacity(draggingSourceID == source.id ? 0.35 : 1)
                    .onDrag {
                        draggingSourceID = source.id
                        return NSItemProvider(object: source.id.uuidString as NSString)
                    } preview: {
                        SourceSidebarDragPreview(source: source, countText: countText)
                    }
                    .onDrop(
                        of: [.plainText],
                        delegate: SourceReorderDropDelegate(
                            targetID: source.id,
                            draggingID: $draggingSourceID,
                            store: store
                        )
                    )
                    .contextMenu { sourceContextMenu(for: source) }
                }
            }
            .padding(6)
            .animation(.snappy(duration: 0.2), value: sources.map(\.id))
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isAMOLED ? Color.white.opacity(0.05) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isAMOLED ? Color.white.opacity(0.11) : Color.primary.opacity(0.08), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .padding(.bottom, 10)
    }

    private var compactSourcePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(sources) { source in
                    let isSelected = selectedSource?.id == source.id
                    Button { selectedSourceID = source.id } label: {
                        HStack(spacing: 5) {
                            Image(systemName: source.isManual ? "tray" : "square.stack.3d.up")
                                .font(.system(size: 11))
                            Text(source.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? Color.primary : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(isSelected
                                ? Color.accentColor.opacity(0.22)
                                : Color.primary.opacity(0.055))
                        )
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .contextMenu { sourceContextMenu(for: source) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .background(HorizontalWheelScroll())
        }
    }

    @ViewBuilder
    private func sourceContextMenu(for source: Subscription) -> some View {
        Button(source.pinned == true ? loc("Unpin") : loc("Pin")) {
            store.togglePinned(subscriptionID: source.id)
        }
        Button(loc("Make a fastest-server group")) { makeAutoGroup(for: source) }
            .help(loc("One group over this source, re-measured as it changes."))
        if !source.isManual {
            Button(loc("Refresh now")) { refresh(source) }
            Button(loc("Copy subscription link")) { copyURL(of: source) }
            Divider()
            RemoveSubscriptionButton(id: source.id)
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if let source = selectedSource {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    sourceSummaryCard(source)
                    nodeListCard(source)
                }
                .padding(.horizontal, compact ? 12 : 0)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(source.id)
        } else {
            emptyState
        }
    }

    private func sourceSummaryCard(_ source: Subscription) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: source.isManual ? "tray" : "square.stack.3d.up")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(source.name)
                        .font(.headline)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Button { makeAutoGroup(for: source) } label: {
                        Image(systemName: "bolt.horizontal.circle")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .controlSize(.small)
                    .help(loc("Make a fastest-server group"))
                    .accessibilityLabel(loc("Make a fastest-server group"))

                    if !source.isManual {
                        Button { refresh(source) } label: {
                            ZStack {
                                Label(loc("Refresh now"), systemImage: "arrow.clockwise")
                                    .opacity(refreshingID == source.id ? 0 : 1)
                                if refreshingID == source.id {
                                    ProgressView().controlSize(.mini)
                                }
                            }
                        }
                        .buttonBorderShape(.capsule)
                        .glassButton()
                        .controlSize(.small)
                        .disabled(refreshingID == source.id)
                    }
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                if !source.isManual {
                    if store.fileBackedURLs.contains(source.id) {
                        row(loc("Address"), loc("Local file"))
                    } else {
                        row(loc("Address"), source.url == nil ? loc("Missing") : loc("Stored in the Keychain"))
                    }
                }
                if !source.declaredGroups.isEmpty {
                    row(loc("Groups the panel declared"), "\(source.declaredGroups.count)")
                }
                if let format = source.lastFormat {
                    row(loc("Format"), format.label)
                }
                if let updated = source.lastUpdated {
                    row(loc("Last updated"), updated.formatted(date: .abbreviated, time: .shortened))
                }
                if let expires = source.expiresAt {
                    row(loc("Expires"), expires.formatted(date: .abbreviated, time: .omitted))
                }
                if let used = source.usedBytes {
                    row(loc("Traffic"), source.totalBytes.map {
                        "\(ByteFormat.string(used)) / \(ByteFormat.string($0))"
                    } ?? ByteFormat.string(used))
                }
            }
            .font(.callout)

            if !source.isManual {
                Divider().opacity(0.35)
                if source.hwidStatus != .notSupported {
                    Picker(loc("Send device ID (HWID)"), selection: Binding(
                        get: { source.sendHWID },
                        set: { choice in store.mutateSubscription(id: source.id) { $0.sendHWID = choice } }
                    )) {
                        Text(loc("Default")).tag(nil as Bool?)
                        Text(loc("On")).tag(Optional(true))
                        Text(loc("Off")).tag(Optional(false))
                    }
                }
                requestAsControls(source)
            }

            if let skipped = source.lastSkipped, !skipped.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Label(loc("Not everything in this source could be used"),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.orange)
                        InfoHint(loc("These entries were dropped while reading the source. A server that is missing from the list is listed here with the reason."))
                    }
                    ForEach(skipped, id: \.label) { note in
                        HStack(spacing: 8) {
                            Text(verbatim: note.label)
                            Spacer(minLength: 8)
                            Text(verbatim: "\(note.count)")
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.orange.opacity(0.10))
                )
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isAMOLED ? Color.white.opacity(0.05) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isAMOLED ? Color.white.opacity(0.11) : Color.primary.opacity(0.08), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    /// Which client Veil presents itself as to this panel. Changing it
    /// refetches at once, so the user sees the format change in the row above.
    private func requestAsControls(_ source: Subscription) -> some View {
        let id = source.id
        let profile = Binding<SubscriptionRequestProfile>(
            get: { store.subscriptions.first { $0.id == id }?.requestAs ?? .automatic },
            set: { value in
                store.mutateSubscription(id: id) { $0.requestAs = value == .automatic ? nil : value }
                if value != .custom { refetch(id) }
            })
        // Written on submit only: saving the store on every keystroke rewrites
        // the file and the Keychain entry for nothing.
        let customAgent = Binding<String>(
            get: { agentDraft[id] ?? store.subscriptions.first { $0.id == id }?.userAgentOverride ?? "" },
            set: { agentDraft[id] = $0 })
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HintLabel(loc("Request as"),
                          loc("Choose the response format your subscription panel expects."))
                Picker("", selection: profile) {
                    ForEach(SubscriptionRequestProfile.allCases) { option in
                        Text(loc(option.label)).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            if profile.wrappedValue == .custom {
                TextField(loc("User-Agent"), text: customAgent)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: 320)
                    .frame(height: 28)
                    .background(Color.primary.opacity(0.055),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onSubmit {
                        if let draft = agentDraft.removeValue(forKey: id) {
                            let value = draft.trimmingCharacters(in: .whitespaces)
                            store.mutateSubscription(id: id) { $0.userAgentOverride = value.isEmpty ? nil : value }
                        }
                        refetch(id)
                    }
            }
        }
    }

    private func refresh(_ source: Subscription) {
        refreshingID = source.id
        Task {
            await SubscriptionService.refresh(source, into: store)
            if refreshingID == source.id { refreshingID = nil }
        }
    }

    private func refetch(_ id: UUID) {
        guard let current = store.subscriptions.first(where: { $0.id == id }) else { return }
        refresh(current)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
        }
    }

    private func nodeListCard(_ source: Subscription) -> some View {
        let isExpanded = expandedSources.contains(source.id)
        let visibleServers = isExpanded || source.servers.count <= Self.collapsedServerLimit
            ? source.servers
            : Array(source.servers.prefix(Self.collapsedServerLimit))

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(loc("Servers"))
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: "\(source.servers.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                if !source.isManual {
                    InfoHint(loc("A subscription's servers are the panel's. Rename them, tag them, pin them — that is yours and survives a refresh — but to change what one connects to, duplicate it into Manual."))
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            if source.servers.isEmpty {
                HStack {
                    Text(loc("This source has no servers in it."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !source.isManual {
                        Button(loc("Refresh now")) { refresh(source) }
                            .buttonBorderShape(.capsule)
                            .glassButton()
                            .controlSize(.small)
                            .disabled(refreshingID == source.id)
                    }
                }
                .padding(14)
            } else {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(visibleServers) { server in
                        SourceNodeRow(
                            name: store.annotation(for: server.id).nameOverride ?? server.name,
                            proto: server.hasProbeTarget ? server.proto.displayName : nil,
                            endpoint: "\(server.address):\(server.port)",
                            onOpen: { selectedServer = server }
                        )
                    }
                }
                .padding(6)

                if source.servers.count > Self.collapsedServerLimit {
                    Button(isExpanded
                           ? loc("Show less")
                           : String(format: loc("Show all (%d)"), source.servers.count)) {
                        if isExpanded {
                            expandedSources.remove(source.id)
                        } else {
                            expandedSources.insert(source.id)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isAMOLED ? Color.white.opacity(0.05) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isAMOLED ? Color.white.opacity(0.11) : Color.primary.opacity(0.08), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    /// A group that follows this source: every node it has and every node it
    /// gains, with the quickest in use.
    private func makeAutoGroup(for source: Subscription) {
        store.addAutoGroup(named: source.name,
                           query: GroupQuery(sourceIDs: [source.id]))
    }

    /// Puts the subscription's URL on the clipboard without ever drawing it:
    /// the path in it is the access token, so it belongs in the Keychain and in
    /// the user's paste buffer, not on screen or in a log.
    private func copyURL(of source: Subscription) {
        guard let url = store.subscriptionURL(for: source) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }
}

private struct SourceSidebarRow: View {
    let source: Subscription
    let isSelected: Bool
    let countText: String
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: source.isManual ? "tray" : "square.stack.3d.up")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(source.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(countText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if source.pinned == true {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            } else if isHovered {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(rowBackground)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(isHovered ? 0.19 : 0.14)
        }
        return isHovered ? Color.primary.opacity(0.055) : .clear
    }
}

private struct SourceSidebarDragPreview: View {
    let source: Subscription
    let countText: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: source.isManual ? "tray" : "square.stack.3d.up")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(source.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(countText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(width: 212)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.75)
        )
    }
}

@MainActor
private struct SourceReorderDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggingID: UUID?
    let store: ServerStore

    func dropEntered(info: DropInfo) {
        guard let dragged = draggingID, dragged != targetID else { return }
        guard let from = store.subscriptions.firstIndex(where: { $0.id == dragged }),
              let to = store.subscriptions.firstIndex(where: { $0.id == targetID }),
              from != to else { return }
        let destination = to > from ? to + 1 : to
        withAnimation(.snappy(duration: 0.2)) {
            store.moveSubscriptions(fromOffsets: IndexSet(integer: from), toOffset: destination)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }
}

private struct SourceNodeRow: View {
    let name: String
    let proto: String?
    let endpoint: String
    let onOpen: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            Text(name)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)

            Spacer(minLength: 8)

            Text(verbatim: endpoint)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if let proto {
                Text(verbatim: proto)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: 56, alignment: .trailing)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.055) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onTapGesture(perform: onOpen)
        .onHover { isHovered = $0 }
    }
}

// MARK: - One node, in the form the user wants it

/// Shows a node as its `wg-quick` file, its outbound JSON, or its share link —
/// and, when Veil owns it, lets that text be edited and checked by the core
/// that will run it.
struct NodeEditorSheet: View {
    @Environment(ServerStore.self) private var store
    @Environment(Loc.self) private var loc
    @Environment(\.dismiss) private var dismiss

    let server: ProxyConfig
    var isEditable: Bool
    var onDuplicated: ((UUID?) -> Void)? = nil

    @State private var kind: NodeRepresentation.Kind = .json
    @State private var text = ""
    @State private var message: String?
    @State private var isBad = false
    @State private var isChecking = false
    @State private var copied = false

    private var kinds: [NodeRepresentation.Kind] { NodeRepresentation.kinds(for: server) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(server.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                GlassSegmentedControl(
                    selection: $kind,
                    options: kinds.map { .init(value: $0, title: loc($0.title)) },
                    compact: true
                )
                .onChange(of: kind) { _, new in
                    text = NodeRepresentation.text(new, for: server)
                    message = nil
                }
            }

            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 260)
                .disabled(!isEditable)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                        .allowsHitTesting(false)
                )

            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(isBad ? .red : .secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    ZStack {
                        Text(loc("Copied")).opacity(copied ? 1 : 0)
                        Text(loc("Copy")).opacity(copied ? 0 : 1)
                    }
                }
                .buttonBorderShape(.capsule)
                .glassButton()

                if !isEditable {
                    Button(loc("Duplicate and edit")) { duplicate() }
                        .buttonBorderShape(.capsule)
                        .glassButton()
                        .help(loc("Copies this server into Manual, where it can be changed. The subscription's own copy is left alone."))
                }
                Spacer()
                if isChecking { ProgressView().controlSize(.small) }
                if isEditable {
                    Button(loc("Validate")) { Task { await check() } }
                        .buttonBorderShape(.capsule)
                        .glassButton()
                    Button(loc("Save")) { Task { await save() } }
                        .buttonBorderShape(.capsule)
                        .glassProminentButton()
                        .keyboardShortcut(.defaultAction)
                }
                Button(loc("Close")) { dismiss() }
                    .buttonBorderShape(.capsule)
                    .glassButton()
            }
        }
        .padding(18)
        .frame(width: 560)
        .onAppear {
            kind = kinds.first ?? .json
            text = NodeRepresentation.text(kind, for: server)
        }
    }

    // MARK: - Actions

    private func parsed() -> ProxyConfig? {
        do {
            let node = try NodeRepresentation.parse(kind, text: text, keeping: server)
            return node
        } catch {
            message = error.localizedDescription
            isBad = true
            return nil
        }
    }

    /// Asks the real core, so the message the user reads is the core's own.
    @discardableResult
    private func check() async -> ProxyConfig? {
        guard let node = parsed() else { return nil }
        isChecking = true
        let outcome = await ConfigValidator.check(node)
        isChecking = false
        switch outcome {
        case .ok:
            message = loc("Configuration is valid.")
            isBad = false
            return node
        case .failed(let reason):
            message = loc(reason)
            isBad = true
            return nil
        case .unavailable:
            // Nothing the user can do about a missing binary, and refusing to
            // save over it would lose their edit.
            message = loc("Validation is unavailable right now.")
            isBad = false
            return node
        }
    }

    private func save() async {
        guard let node = await check() else { return }
        store.replaceServer(node)
        dismiss()
    }

    private func duplicate() {
        var copy = server
        copy.id = UUID()
        copy.name = server.name + " " + loc("(copy)")
        store.addManualServer(copy)
        let manualID = store.subscriptions.first(where: \.isManual)?.id
        onDuplicated?(manualID)
        dismiss()
    }
}
