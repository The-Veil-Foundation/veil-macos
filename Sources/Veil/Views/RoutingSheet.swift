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

    private var showApplyBanner: Bool {
        connection.isConnected && connection.hasUnappliedRouting(store.settings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content(pane)
            if showApplyBanner {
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
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                InfoHint(loc("Rules — top to bottom, first match wins"))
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
                    Label(loc("From template"), systemImage: "text.badge.plus")
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                addRuleButton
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
            }
        }
        .routingCard()
    }

    @ViewBuilder
    private var addRuleButton: some View {
        let button = Button {
            let fresh = RoutingRule(name: "")
            editingRule = EditingRule(id: fresh.id, isNew: true, rule: fresh)
        } label: {
            Label(loc("Add rule"), systemImage: "plus")
        }
        .buttonBorderShape(.capsule)
        .controlSize(.small)

        if showApplyBanner {
            button.glassButton()
        } else {
            button.glassProminentButton()
        }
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
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                if !selected.isEmpty {
                    Button {
                        Task { await communityLists.refresh(ids: selected) }
                    } label: {
                        ZStack {
                            Label(loc("Update now"), systemImage: "arrow.clockwise")
                                .opacity(communityLists.isBusy ? 0 : 1)
                            if communityLists.isBusy {
                                ProgressView().controlSize(.mini)
                            }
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
                    GlassSegmentedControl(
                        selection: $store.settings.communityListTarget,
                        options: [
                            .init(value: RuleTarget.proxy, title: loc("Proxy")),
                            .init(value: RuleTarget.direct, title: loc("Direct")),
                            .init(value: RuleTarget.block, title: loc("Block"))
                        ],
                        compact: true
                    )
                    .onChange(of: store.settings.communityListTarget) { _, _ in store.save() }

                    Spacer()

                    Button(loc("Clear cache")) {
                        confirmClearLists = true
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                    .foregroundStyle(VeilColors.connected)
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
    }

    // MARK: - 4. Collapsed Xray Geo Database card

    private var databaseDisclosureCard: some View {
        @Bindable var store = store
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    showDatabase.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showDatabase ? 90 : 0))
                        .frame(width: 12)
                    Image(systemName: "externaldrive")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(loc("Rule database (geosite / geoip)"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDatabase {
                VStack(alignment: .leading, spacing: 10) {
                    Divider().opacity(0.35)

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
                            .background(Color.primary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .onChange(of: store.settings.customGeoipURL) { _, _ in store.save() }
                        TextField("geosite.dat URL", text: $store.settings.customGeositeURL)
                            .textFieldStyle(.plain)
                            .font(.system(.caption, design: .monospaced))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Color.primary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .onChange(of: store.settings.customGeositeURL) { _, _ in store.save() }
                    }

                    HStack(spacing: 8) {
                        if geo.isDownloading {
                            ProgressView().controlSize(.small)
                            Text(loc("Downloading…")).font(.caption).foregroundStyle(.secondary)
                        } else if geo.hasAssets, let updated = geo.lastUpdated {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(VeilColors.connected)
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

                    Text(loc("geosite:/geoip: rules need these files."))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
        }
        .routingCard()
    }

    private func downloadGeo() async {
        await geo.download(source: store.settings.geoSource,
                           customGeoip: store.settings.customGeoipURL,
                           customGeosite: store.settings.customGeositeURL)
    }
}

// MARK: - Card chrome

private struct RoutingCardModifier: ViewModifier {
    @Environment(\.isAMOLED) private var isAMOLED

    func body(content: Content) -> some View {
        content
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
}

private extension View {
    func routingCard() -> some View {
        modifier(RoutingCardModifier())
    }
}
