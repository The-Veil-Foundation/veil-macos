import SwiftUI

/// Routing configuration: Rules (mode, custom rules, community lists, and the
/// legacy Xray geo database), Groups, and DNS.
struct RoutingSheet: View {
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(Loc.self) private var loc
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isAMOLED) private var isAMOLED

    private var geo = GeoAssetManager.shared
    private var communityLists = CommunityListManager.shared

    enum Tab: String, CaseIterable, Identifiable {
        case rules, groups, dns
        var id: String { rawValue }
        var title: String {
            switch self {
            case .rules:  return "Rules"
            case .groups: return "Groups"
            case .dns:    return "DNS"
            }
        }
        var icon: String {
            switch self {
            case .rules:  return "arrow.triangle.branch"
            case .groups: return "square.stack.3d.up"
            case .dns:    return "globe"
            }
        }
    }

    var pane: Tab

    @State private var editingRule: EditingRule?
    @State private var dropTargetRuleID: UUID?
    @State private var showDatabase = false
    @State private var confirmClearLists = false

    private struct EditingRule: Identifiable {
        let id: UUID
        let isNew: Bool
        var rule: RoutingRule
    }

    init(pane: Tab) {
        self.pane = pane
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content(pane)
            if connection.isConnected && connection.hasUnappliedRouting(store.settings) {
                applyBanner
            }
        }
        .sheet(item: $editingRule) { editing in
            RuleEditorSheet(
                rule: editing.rule,
                isNew: editing.isNew,
                servers: store.allServers,
                groups: store.allGroups,
                onSave: { updated in
                    if editing.isNew {
                        store.settings.customRules.append(updated)
                    } else if let idx = store.settings.customRules.firstIndex(where: { $0.id == updated.id }) {
                        store.settings.customRules[idx] = updated
                    }
                    store.save()
                },
                onDelete: editing.isNew ? nil : { id in
                    store.settings.customRules.removeAll { $0.id == id }
                    store.save()
                }
            )
        }
        .confirmationDialog(loc("Delete the downloaded lists?"),
                            isPresented: $confirmClearLists) {
            Button(loc("Clear cache"), role: .destructive) {
                communityLists.clearCache()
                store.save()
            }
            Button(loc("Cancel"), role: .cancel) {}
        } message: {
            Text(loc("The lists you picked stay selected and are fetched again on the next update."))
        }
    }

    private var applyBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
            Text(loc("Changes apply on the next connect or reconnect."))
                .font(.callout)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Button(loc("Apply now")) { applyNow() }
                .buttonBorderShape(.capsule)
                .glassProminentButton()
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func applyNow() {
        store.save()
        connection.reconnectForRoutingChange()
    }

    @ViewBuilder
    private func content(_ tab: Tab) -> some View {
        @Bindable var store = store
        switch tab {
        case .rules:
            rulesPage
        case .groups:
            ServerGroupsEditor(groups: $store.settings.serverGroups,
                               servers: store.allServers,
                               candidates: store.groupCandidates,
                               sources: store.listSources,
                               annotations: store.settings.nodeAnnotations,
                               onChange: { store.save() })
        case .dns:
            DNSEditor(dns: $store.settings.dns,
                      servers: store.allServers,
                      groups: store.allGroups,
                      onChange: { store.save() })
        }
    }

    // MARK: - Unified Rules page

    private var rulesPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                modeCard
                customRulesCard
                communityListsCard
                databaseDisclosureCard
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await communityLists.refreshDue(store.settings) }
    }

    // MARK: - 1. Mode card

    private var modeCard: some View {
        @Bindable var store = store
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc("Preset"))
                        .font(.callout.weight(.medium))
                    Text(loc(store.settings.routingPreset.subtitle))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Picker("", selection: $store.settings.routingPreset) {
                    ForEach(RoutingPreset.allCases) { p in
                        Text(loc(p.title)).tag(p)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .onChange(of: store.settings.routingPreset) { _, _ in store.save() }
            }

            Divider().opacity(0.35)

            Toggle(isOn: $store.settings.blockAds) {
                HintLabel(loc("Block ads & trackers"),
                          loc("Drops connections to known advertising and tracking domains before your own rules are consulted."))
            }
            .onChange(of: store.settings.blockAds) { _, _ in store.save() }
        }
        .padding(14)
        .routingCard()
    }

    // MARK: - 2. Custom rules card

    private var quickRulePresetsBar: some View {
        FlowLayout(spacing: 6) {
            ForEach(QuickRulePreset.all) { preset in
                let active = store.settings.customRules.contains { $0.name == preset.ruleName }
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        if active {
                            store.settings.customRules.removeAll { $0.name == preset.ruleName }
                        } else {
                            store.settings.customRules.append(preset.makeRule())
                        }
                        store.save()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: active ? "checkmark" : "plus")
                            .font(.system(size: 9, weight: .bold))
                        Text(preset.localized ? loc(preset.label) : preset.label)
                            .font(.caption)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        active ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.055),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(active ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.10),
                                          lineWidth: 0.5)
                    )
                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var customRulesCard: some View {
        @Bindable var store = store
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(loc("Rules"))
                    .font(.subheadline.weight(.semibold))
                if !store.settings.customRules.isEmpty {
                    Text(verbatim: "\(store.settings.customRules.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Spacer()
                Menu {
                    ForEach(RuleTemplate.all) { template in
                        Button(loc(template.title)) {
                            let created = template.rule()
                            store.settings.customRules.append(created)
                            store.save()
                        }
                    }
                } label: {
                    Label(loc("From template"), systemImage: "wand.and.stars")
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    let fresh = RoutingRule(name: "")
                    editingRule = EditingRule(id: fresh.id, isNew: true, rule: fresh)
                } label: {
                    Label(loc("Add rule"), systemImage: "plus")
                }
                .buttonBorderShape(.capsule)
                .glassProminentButton()
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            quickRulePresetsBar

            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            if store.settings.customRules.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(loc("No rules yet."))
                        .font(.callout)
                    Text(loc("Add one to send an application, a domain or a network through a particular server."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
            } else {
                LazyVStack(spacing: 2) {
                    ForEach($store.settings.customRules) { $rule in
                        CompactRuleRow(
                            rule: $rule,
                            servers: store.allServers,
                            groups: store.allGroups,
                            targetUnreachable: false,
                            isDropTargeted: dropTargetRuleID == rule.id,
                            onToggle: { store.save() },
                            onEdit: {
                                editingRule = EditingRule(id: rule.id, isNew: false, rule: rule)
                            },
                            onDelete: {
                                withAnimation(.snappy(duration: 0.2)) {
                                    store.settings.customRules.removeAll { $0.id == rule.id }
                                    store.save()
                                }
                            }
                        )
                        .draggable(rule.id.uuidString) {
                            HStack(spacing: 8) {
                                Text(ruleDisplayTitle(rule))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                RuleTargetBadge(
                                    target: rule.target,
                                    servers: store.allServers,
                                    groups: store.allGroups
                                )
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
                            reorderRule(items.compactMap(UUID.init(uuidString:)), before: rule.id)
                        } isTargeted: { targeted in
                            withAnimation(.easeOut(duration: 0.12)) {
                                if targeted {
                                    dropTargetRuleID = rule.id
                                } else if dropTargetRuleID == rule.id {
                                    dropTargetRuleID = nil
                                }
                            }
                        }
                    }
                }
                .padding(6)

                HStack {
                    Text(loc("Rules — top to bottom, first match wins"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
        }
        .routingCard()
    }

    private func reorderRule(_ ids: [UUID], before targetID: UUID) -> Bool {
        guard let draggedID = ids.first, draggedID != targetID,
              let from = store.settings.customRules.firstIndex(where: { $0.id == draggedID }),
              let to = store.settings.customRules.firstIndex(where: { $0.id == targetID }) else {
            return false
        }
        withAnimation(.snappy(duration: 0.2)) {
            let item = store.settings.customRules.remove(at: from)
            let insertAt = to > from ? to - 1 : to
            store.settings.customRules.insert(item, at: max(0, min(insertAt, store.settings.customRules.count)))
            store.save()
        }
        return true
    }

    private func ruleDisplayTitle(_ rule: RoutingRule) -> String {
        let trimmed = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let items = rule.processNames + rule.domains + rule.ips
        if let first = items.first {
            return items.count > 1 ? "\(first) +\(items.count - 1)" : first
        }
        return loc("Rule name")
    }

    // MARK: - 3. Community Lists card

    private var communityListsCard: some View {
        @Bindable var store = store
        let selected = store.settings.communityLists
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(loc("Lists"))
                    .font(.subheadline.weight(.semibold))
                if !selected.isEmpty {
                    Text(verbatim: "\(selected.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Spacer()
                if !selected.isEmpty {
                    Button {
                        Task { await communityLists.refresh(ids: selected) }
                    } label: {
                        if communityLists.isBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label(loc("Update now"), systemImage: "arrow.clockwise")
                        }
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .controlSize(.small)
                    .disabled(communityLists.isBusy)
                }
                addCommunityListMenu
            }

            if selected.isEmpty {
                Text(loc("Pick one to route a whole service — Telegram, YouTube, Discord — without writing its domains out by hand."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(selected, id: \.self) { id in
                        communityListChip(id)
                    }
                }

                Divider().opacity(0.35)

                HStack(spacing: 10) {
                    Text(loc("Matches go to"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $store.settings.communityListTarget) {
                        Text(loc("Proxy")).tag(RuleTarget.proxy)
                        Text(loc("Direct")).tag(RuleTarget.direct)
                        Text(loc("Block")).tag(RuleTarget.block)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .onChange(of: store.settings.communityListTarget) { _, _ in store.save() }

                    Spacer()

                    Button(loc("Clear cache"), role: .destructive) {
                        confirmClearLists = true
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }

                if let error = communityLists.lastError {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(14)
        .routingCard()
    }

    private var addCommunityListMenu: some View {
        let selected = store.settings.communityLists
        return Menu {
            ForEach(CommunityList.Category.allCases) { category in
                let available = CommunityListCatalog.lists(in: category)
                    .filter { !selected.contains($0.id) }
                if !available.isEmpty {
                    Section(loc(category.title)) {
                        ForEach(available) { list in
                            Button(loc(list.title)) { addCommunityList(list.id) }
                        }
                    }
                }
            }
            if selected.count < CommunityListCatalog.all.count {
                Divider()
                Button(loc("Add all services")) {
                    for list in CommunityListCatalog.lists(in: .service) {
                        addCommunityList(list.id)
                    }
                }
            }
        } label: {
            Label(loc("Add list"), systemImage: "plus")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(selected.count == CommunityListCatalog.all.count)
    }

    private func addCommunityList(_ id: String) {
        guard !store.settings.communityLists.contains(id) else { return }
        store.settings.communityLists.append(id)
        store.save()
        Task { await communityLists.refresh(ids: [id]) }
    }

    private func communityListChip(_ id: String) -> some View {
        let list = CommunityListCatalog.list(id: id)
        let cached = communityLists.cached(id)
        return HStack(spacing: 5) {
            if communityLists.isDownloading(id) {
                ProgressView().controlSize(.mini)
            } else if let cached, !cached.isEmpty {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            } else {
                Image(systemName: "arrow.down.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(loc(list?.title ?? id))
                .font(.caption)
            if let cached, !cached.isEmpty {
                Text(verbatim: "\(cached.entryCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button {
                store.settings.communityLists.removeAll { $0 == id }
                store.save()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.055), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    // MARK: - 4. Collapsed Xray Geo Database card

    private var databaseDisclosureCard: some View {
        @Bindable var store = store
        return DisclosureGroup(isExpanded: $showDatabase) {
            VStack(alignment: .leading, spacing: 10) {
                Divider().opacity(0.35).padding(.top, 4)

                HStack {
                    Text(loc("Rule database"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $store.settings.geoSource) {
                        ForEach(GeoAssetSource.allCases) { s in Text(s.title).tag(s) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .onChange(of: store.settings.geoSource) { _, _ in store.save() }
                }

                if store.settings.geoSource == .custom {
                    TextField("geoip.dat URL", text: $store.settings.customGeoipURL)
                        .textFieldStyle(.plain)
                        .font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Color.primary.opacity(0.045),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                                .allowsHitTesting(false)
                        )
                        .onChange(of: store.settings.customGeoipURL) { _, _ in store.save() }
                    TextField("geosite.dat URL", text: $store.settings.customGeositeURL)
                        .textFieldStyle(.plain)
                        .font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Color.primary.opacity(0.045),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                                .allowsHitTesting(false)
                        )
                        .onChange(of: store.settings.customGeositeURL) { _, _ in store.save() }
                }

                HStack(spacing: 8) {
                    if geo.isDownloading {
                        ProgressView().controlSize(.small)
                        Text(loc("Downloading…")).font(.caption).foregroundStyle(.secondary)
                    } else if geo.hasAssets, let updated = geo.lastUpdated {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("\(loc("Updated")) \(updated.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(loc("Not downloaded")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(geo.hasAssets ? loc("Update") : loc("Download")) {
                        Task { await downloadGeo() }
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .controlSize(.small)
                    .disabled(geo.isDownloading)
                }

                if let err = geo.lastError {
                    Text(err).font(.caption2).foregroundStyle(.red)
                }

                Text(loc("Used by the Xray core. The sing-box core downloads the matching rule-sets on its own."))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "externaldrive")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(loc("Rule database (geosite / geoip)"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .routingCard()
    }

    private func downloadGeo() async {
        await geo.download(source: store.settings.geoSource,
                           customGeoip: store.settings.customGeoipURL,
                           customGeosite: store.settings.customGeositeURL)
    }
}

// MARK: - Card chrome

private extension View {
    func routingCard() -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
    }
}

// MARK: - Compact 1-line rule row

private struct CompactRuleRow: View {
    @Binding var rule: RoutingRule
    @Environment(Loc.self) private var loc

    let servers: [ProxyConfig]
    let groups: [ServerGroup]
    let targetUnreachable: Bool
    let isDropTargeted: Bool
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var titleText: String {
        let trimmed = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let first = matcherSummary.first { return first }
        return loc("Rule name")
    }

    private var matcherSummary: [String] {
        var out: [String] = []
        out.append(contentsOf: rule.processNames)
        out.append(contentsOf: rule.domains)
        out.append(contentsOf: rule.ips)
        if !rule.port.isEmpty { out.append(":\(rule.port)") }
        if !rule.network.isEmpty { out.append(rule.network.uppercased()) }
        out.append(contentsOf: rule.protocols)
        return out
    }

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: $rule.enabled)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .onChange(of: rule.enabled) { _, _ in onToggle() }

            Text(titleText)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(rule.enabled ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)

            // Up to two compact matcher chips so the user can scan what each
            // rule catches without opening it.
            let chips = matcherSummary
            let visibleChips = rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Array(chips.dropFirst().prefix(2))
                : Array(chips.prefix(2))
            let hiddenCount = max(0, chips.count - visibleChips.count - (rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 1 : 0))

            ForEach(visibleChips, id: \.self) { chip in
                Text(verbatim: chip)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                    .lineLimit(1)
            }
            if hiddenCount > 0 {
                Text(verbatim: "+\(hiddenCount)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.055), in: Capsule())
            }

            Spacer(minLength: 6)

            if targetUnreachable {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(loc("This target is not built in the current setup, so the rule sends its traffic through the default proxy."))
            }

            RuleTargetBadge(target: rule.target, servers: servers, groups: groups)

            HStack(spacing: 2) {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(loc("Edit"))

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(loc("Remove"))
            }
            .opacity(isHovered ? 1 : 0.35)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .opacity(rule.enabled ? 1 : 0.55)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.055) : .clear)
        )
        .overlay(alignment: .top) {
            if isDropTargeted {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .padding(.horizontal, 8)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onTapGesture(perform: onEdit)
        .onHover { isHovered = $0 }
    }
}

private struct RuleTargetBadge: View {
    @Environment(Loc.self) private var loc
    let target: RuleTarget
    let servers: [ProxyConfig]
    let groups: [ServerGroup]

    private var color: Color {
        switch target {
        case .direct: return .green
        case .block:  return .red
        case .proxy, .server, .group: return .accentColor
        }
    }

    private var icon: String {
        switch target {
        case .direct: return "arrow.up.right"
        case .block:  return "hand.raised.fill"
        case .proxy:  return "bolt.fill"
        case .server: return "server.rack"
        case .group:  return "square.stack.3d.up"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
            Text(loc(target.title(servers: servers, groups: groups)))
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.28), lineWidth: 0.5))
    }
}

// MARK: - Rule editor modal sheet

private struct RuleEditorSheet: View {
    @Environment(Loc.self) private var loc
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isAMOLED) private var isAMOLED

    @State var rule: RoutingRule
    let isNew: Bool
    let servers: [ProxyConfig]
    let groups: [ServerGroup]
    let onSave: (RoutingRule) -> Void
    let onDelete: ((UUID) -> Void)?

    @State private var pickingApps = false
    @State private var showAdvanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(isNew ? loc("Add rule") : loc("Edit"))
                    .font(.headline)
                Spacer()
                Toggle("", isOn: $rule.enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            HStack(spacing: 8) {
                TextField(loc("Rule name"), text: $rule.name)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Color.primary.opacity(0.045),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )

                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                RuleTargetPicker(target: $rule.target,
                                 servers: servers,
                                 groups: groups,
                                 onChange: {})
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(loc("Apps")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        TokenChips(values: $rule.processNames,
                                   placeholder: loc("Executable name"),
                                   onChange: {}) {
                            Button {
                                pickingApps = true
                            } label: {
                                Label(loc("Choose…"), systemImage: "magnifyingglass")
                            }
                            .buttonBorderShape(.capsule)
                            .glassButton()
                            .controlSize(.small)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(loc("Domains")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        TokenChips(values: $rule.domains,
                                   placeholder: "example.com, geosite:netflix",
                                   monospaced: true,
                                   onChange: {})
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(loc("IPs / CIDR")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        TokenChips(values: $rule.ips,
                                   placeholder: "1.2.3.0/24, geoip:cn",
                                   monospaced: true,
                                   onChange: {})
                    }

                    DisclosureGroup(isExpanded: $showAdvanced) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(loc("Port")).font(.caption).foregroundStyle(.secondary)
                                TextField("443, 1000-2000", text: $rule.port)
                                    .textFieldStyle(.plain)
                                    .font(.system(.caption, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .background(Color.primary.opacity(0.045),
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                                            .allowsHitTesting(false)
                                    )
                                GlassSegmentedControl(
                                    selection: $rule.network,
                                    options: [
                                        .init(value: "", title: loc("Any")),
                                        .init(value: "tcp", title: "TCP"),
                                        .init(value: "udp", title: "UDP")
                                    ],
                                    compact: true
                                )
                            }
                            HStack(spacing: 8) {
                                Text(loc("Port direction")).font(.caption).foregroundStyle(.secondary)
                                GlassSegmentedControl(
                                    selection: $rule.direction,
                                    options: RuleDirection.allCases.map { .init(value: $0, title: loc($0.title)) },
                                    compact: true
                                )
                                Spacer()
                            }
                            if rule.direction == .source && !rule.ips.isEmpty {
                                Text(loc("Source direction only applies to ports, not IP addresses."))
                                    .font(.caption2).foregroundStyle(.orange)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(loc("Protocols (sniffed)")).font(.caption).foregroundStyle(.secondary)
                                TokenChips(values: $rule.protocols,
                                           placeholder: "tls, quic, bittorrent, dns",
                                           monospaced: true,
                                           onChange: {})
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        Text(loc("More")).font(.caption.weight(.medium))
                    }

                    Text(loc("A rule matches when every filled-in field matches. Domains: example.com, domain:example.com, keyword:google, geosite:netflix. IPs: 1.2.3.0/24, geoip:cn."))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 360)

            HStack(spacing: 8) {
                if let onDelete {
                    Button(loc("Remove"), role: .destructive) {
                        onDelete(rule.id)
                        dismiss()
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .tint(.red)
                }
                Spacer()
                Button(loc("Cancel")) { dismiss() }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                Button(loc("Save")) {
                    onSave(rule)
                    dismiss()
                }
                .buttonBorderShape(.capsule)
                .glassProminentButton()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 500)
        .sheet(isPresented: $pickingApps) {
            ProcessPickerSheet(selection: $rule.processNames)
        }
        .onAppear {
            showAdvanced = !rule.port.isEmpty
                || !rule.network.isEmpty
                || rule.direction != .destination
                || rule.invert
                || !rule.protocols.isEmpty
                || !rule.processPaths.isEmpty
        }
    }
}

// MARK: - Starting points

/// Rules people write over and over, pre-filled.
struct RuleTemplate: Identifiable, Sendable {
    var id: String { title }
    var title: String
    var rule: @Sendable () -> RoutingRule

    static let all: [RuleTemplate] = [
        RuleTemplate(title: "An app through a server") {
            RoutingRule(name: "App")
        },
        RuleTemplate(title: "Torrents direct") {
            RoutingRule(name: "Torrents", target: .direct,
                        processNames: ["Transmission", "qbittorrent", "deluge"])
        },
        RuleTemplate(title: "Streaming through the proxy") {
            RoutingRule(name: "Streaming", target: .proxy,
                        domains: ["geosite:netflix", "geosite:youtube",
                                  "geosite:disney", "geosite:spotify"])
        },
        RuleTemplate(title: "Block QUIC (force TLS)") {
            var rule = RoutingRule(name: "Block QUIC", target: .block, port: "443")
            rule.network = "udp"
            return rule
        },
        RuleTemplate(title: "LAN direct") {
            RoutingRule(name: "LAN direct", target: .direct,
                        ips: RoutingPreset.privateCIDRs)
        }
    ]
}

/// One-click service presets shown directly above the custom rules list so
/// everyday users can split popular services without hand-typing domains.
struct QuickRulePreset: Identifiable, Sendable {
    var id: String { ruleName }
    let label: String
    let ruleName: String
    let localized: Bool
    let makeRule: @Sendable () -> RoutingRule

    static let all: [QuickRulePreset] = [
        QuickRulePreset(label: "OpenAI + Claude + Gemini", ruleName: "AI (OpenAI, Claude, Gemini)", localized: false) {
            RoutingRule(
                name: "AI (OpenAI, Claude, Gemini)",
                target: .proxy,
                domains: [
                    "openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com",
                    "anthropic.com", "claude.ai", "claudeusercontent.com",
                    "gemini.google.com", "aistudio.google.com", "generativelanguage.googleapis.com"
                ]
            )
        },
        QuickRulePreset(label: "YouTube", ruleName: "YouTube", localized: false) {
            RoutingRule(
                name: "YouTube",
                target: .proxy,
                domains: ["youtube.com", "youtu.be", "googlevideo.com", "ytimg.com", "ggpht.com"]
            )
        },
        QuickRulePreset(label: "Discord", ruleName: "Discord", localized: false) {
            RoutingRule(
                name: "Discord",
                target: .proxy,
                domains: ["discord.com", "discord.gg", "discordapp.com", "discordapp.net", "discord.media"]
            )
        },
        QuickRulePreset(label: "Instagram", ruleName: "Instagram", localized: false) {
            RoutingRule(
                name: "Instagram",
                target: .proxy,
                domains: ["instagram.com", "cdninstagram.com"]
            )
        },
        QuickRulePreset(label: "Twitch", ruleName: "Twitch", localized: false) {
            RoutingRule(
                name: "Twitch",
                target: .proxy,
                domains: ["twitch.tv", "ttvnw.net", "jtvnw.net"]
            )
        },
        QuickRulePreset(label: "Telegram", ruleName: "Telegram", localized: false) {
            RoutingRule(
                name: "Telegram",
                target: .proxy,
                domains: ["telegram.org", "t.me", "tdesktop.com"],
                ips: [
                    "91.108.4.0/22", "91.108.8.0/22", "91.108.12.0/22",
                    "91.108.16.0/22", "91.108.20.0/22", "91.108.56.0/22",
                    "149.154.160.0/20"
                ]
            )
        },
        QuickRulePreset(label: "X / Twitter", ruleName: "X / Twitter", localized: false) {
            RoutingRule(
                name: "X / Twitter",
                target: .proxy,
                domains: ["x.com", "twitter.com", "twimg.com", "t.co"]
            )
        },
        QuickRulePreset(label: "Russian sites (Direct)", ruleName: "Russian sites (Direct)", localized: true) {
            RoutingRule(
                name: "Russian sites (Direct)",
                target: .direct,
                domains: ["geosite:category-ru", "ru", "xn--p1ai"],
                ips: ["geoip:ru"]
            )
        },
        QuickRulePreset(label: "Torrents (Direct)", ruleName: "Torrents (Direct)", localized: true) {
            var rule = RoutingRule(
                name: "Torrents (Direct)",
                target: .direct,
                processNames: ["Transmission", "qbittorrent", "deluge"]
            )
            rule.protocols = ["bittorrent"]
            return rule
        }
    ]
}
