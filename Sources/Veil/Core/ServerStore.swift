import Foundation
import Observation

/// Holds subscription profiles, the selected server, and app settings.
/// Persists everything to JSON in Application Support.
@MainActor
@Observable
final class ServerStore {
    private(set) var subscriptions: [Subscription] = [] {
        didSet { cachedFilters = nil }
    }
    var settings = AppSettings() {
        didSet {
            if settings.autoTags != oldValue.autoTags || settings.nodeAnnotations != oldValue.nodeAnnotations {
                cachedFilters = nil
            }
        }
    }
    @ObservationIgnored private var cachedFilters: FilterOptions?
    var selectedServerID: UUID?
    #if os(macOS)
    /// One-shot navigation from a command, including an already visible window.
    enum SettingsDestination { case general, tunnel, rules, groups }
    var requestedSettingsPane: SettingsDestination?
    #endif
    private(set) var fileBackedURLs: Set<UUID> = []
    @ObservationIgnored private var refreshTokens: [UUID: UUID] = [:]

    /// A response belongs to a particular incarnation of a source. Starting
    /// another refresh supersedes the earlier one even if the URL is identical.
    func beginRefresh(id: UUID, url: String) -> UUID? {
        guard subscriptions.contains(where: { $0.id == id && $0.url == url }) else { return nil }
        let token = UUID()
        refreshTokens[id] = token
        return token
    }

    func isCurrentRefresh(_ token: UUID, id: UUID, url: String) -> Bool {
        refreshTokens[id] == token && subscriptions.contains { $0.id == id && $0.url == url }
    }

    func finishRefresh(_ token: UUID, id: UUID) {
        if refreshTokens[id] == token { refreshTokens[id] = nil }
    }

    private let fileURL: URL
    private let writeData: @Sendable (Data, URL) -> Bool
    @ObservationIgnored private var lastGroupResolution: GroupResolution?
    #if os(macOS)
    private let saveQueue = DispatchQueue(label: "dev.local.veil.store", qos: .utility)
    @ObservationIgnored private var pendingSave: DispatchWorkItem?
    #endif

    init(fileURL: URL? = nil, writeData: @escaping @Sendable (Data, URL) -> Bool = SecureFile.write) {
        self.writeData = writeData
        #if os(iOS)
        // Live in the shared app group so the tunnel extension reads the same
        // servers and settings the app writes.
        let dir = AppGroup.supportDirectory
        #else
        let dir: URL
        if let override = ProcessInfo.processInfo.environment["VEIL_DATA_DIR"], !override.isEmpty {
            dir = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            let fm = FileManager.default
            let base = (try? fm.url(for: .applicationSupportDirectory,
                                    in: .userDomainMask,
                                    appropriateFor: nil,
                                    create: true)) ?? fm.temporaryDirectory
            // Keep the original data directory shared with previous Veil releases.
            dir = base.appendingPathComponent("XrayClient", isDirectory: true)
        }
        #endif
        // Whether an earlier build already ran here has to be answered before
        // anything is written, because the first save would otherwise make
        // every fresh install look like an upgrade. `DeviceID` uses it to
        // decide if there is an identifier worth carrying forward.
        let store = fileURL ?? dir.appendingPathComponent("store.json")
        if fileURL == nil {
            DeviceID.isUpgrade = FileManager.default.fileExists(atPath: store.path)
        }

        // Application Support is world-readable by default and this file holds
        // server addresses, UUIDs and passwords.
        SecureFile.ensureDirectory(store.deletingLastPathComponent())
        self.fileURL = store
        load()
        selectedServerID = settings.lastSelectedServerID
        // The list on disk is a snapshot; an automatic group is answered
        // against the list that exists now.
        refreshAutoGroups()
    }

    // MARK: - Derived

    /// Directory holding `store.json` and related app state.
    var dataDirectoryURL: URL { fileURL.deletingLastPathComponent() }

    /// Resets preferences to defaults while keeping subscriptions, servers,
    /// node annotations and the currently selected server intact.
    func resetSettings() {
        let keptSelection = settings.lastSelectedServerID
        let keptAnnotations = settings.nodeAnnotations
        var fresh = AppSettings()
        fresh.lastSelectedServerID = keptSelection
        fresh.nodeAnnotations = keptAnnotations
        settings = fresh
        save()
    }

    /// All servers across every subscription, flattened.
    var allServers: [ProxyConfig] {
        subscriptions.flatMap(\.servers)
    }

    /// The currently configured chain entry (first-hop) server, if it still exists.
    var chainEntryServer: ProxyConfig? {
        guard let id = settings.chainEntryServerID else { return nil }
        return allServers.first { $0.id == id }
    }

    /// Sets or clears the chain entry server and persists the change.
    func setChainEntry(_ id: UUID?) {
        guard settings.chainEntryServerID != id else { return }
        settings.chainEntryServerID = id
        save()
    }

    /// Every group the panels declared, across all subscriptions. The user's
    /// own groups live in `settings.serverGroups` and stay separate.
    var declaredGroups: [ServerGroup] {
        subscriptions.flatMap(\.declaredGroups)
    }

    /// Every server paired with the source that produced it — the one thing a
    /// `ProxyConfig` does not carry, and what an automatic group's query is
    /// answered against.
    var groupCandidates: [GroupResolver.Candidate] {
        orderedSubscriptions.flatMap { sub in
            sub.servers.map { GroupResolver.Candidate(server: $0, sourceID: sub.id) }
        }
    }

    /// Builds a group that follows a source: every node it has now and every
    /// node it gains later, with the quickest in use. This is the one-click
    /// version of writing the query out by hand, and the shape most people
    /// want from a subscription.
    @discardableResult
    func addAutoGroup(named name: String, query: GroupQuery,
                      kind: ServerGroup.Kind = .urltest) -> ServerGroup {
        var group = ServerGroup(name: name, kind: kind)
        group.query = query
        settings.serverGroups.append(group)
        save()
        return settings.serverGroups.last ?? group
    }

    /// Removes one of the user's own groups, and with it any selection that
    /// pointed at it. A panel's declared group is not the user's to delete:
    /// the next refresh would bring it straight back.
    func removeGroup(id: UUID) {
        settings.serverGroups.removeAll { $0.id == id }
        if selectedServerID == id { selectedServerID = nil }
        if settings.lastSelectedServerID == id { settings.lastSelectedServerID = nil }
        save()
    }

    func refreshAutoGroups() {
        guard settings.serverGroups.contains(where: { $0.query != nil }) else {
            lastGroupResolution = nil
            return
        }
        var inputs = GroupResolution(subscriptions: subscriptions, groups: settings.serverGroups,
                                     annotations: settings.nodeAnnotations, autoTags: settings.autoTags)
        guard inputs != lastGroupResolution else { return }
        let resolved = GroupResolver.resolved(settings.serverGroups,
                                              in: groupCandidates,
                                              annotations: settings.nodeAnnotations,
                                              autoTags: settings.autoTags)
        if resolved != settings.serverGroups { settings.serverGroups = resolved }
        inputs.groups = resolved
        lastGroupResolution = inputs
    }

    /// Every group that can be shown and connected to: the user's own first,
    /// because those are the ones they built, then the panels'.
    var allGroups: [ServerGroup] {
        settings.serverGroups + declaredGroups
    }

    func server(withID id: UUID?) -> ProxyConfig? {
        guard let id else { return nil }
        if let server = allServers.first(where: { $0.id == id }) { return server }
        // A group is a connectable thing too, and the id the user picked may
        // well be one — auto-connect on launch reads the stored selection back
        // through here.
        guard let group = allGroups.first(where: { $0.id == id }) else { return nil }
        return representative(for: group)
    }

    /// A declared group as a single entry the list can show.
    func representative(for group: ServerGroup) -> ProxyConfig? {
        group.representative(in: allServers)
    }

    func subscriptionContaining(serverID: UUID?) -> Subscription? {
        guard let id = serverID else { return nil }
        return subscriptions.first { $0.servers.contains(where: { $0.id == id }) }
    }

    // MARK: - Manual servers

    private func ensureManualGroup() -> Int {
        if let idx = subscriptions.firstIndex(where: { $0.isManual }) { return idx }
        subscriptions.insert(Subscription(name: "Manual"), at: 0)
        return 0
    }

    func addManualServers(_ servers: [ProxyConfig], groups: [ServerGroup] = []) {
        let idx = ensureManualGroup()
        subscriptions[idx].servers.append(contentsOf: servers)
        if !groups.isEmpty {
            subscriptions[idx].groups = subscriptions[idx].declaredGroups + groups
        }
        save()
    }

    #if os(macOS)
    /// Undo only this edit. A subscription may refresh or a new manual node
    /// may be added before Undo, so restoring the entire store would lose work.
    func deleteManualServers(ids: Set<UUID>, undoManager: UndoManager?, action: String) {
        guard let index = subscriptions.firstIndex(where: \.isManual) else { return }
        let manual = subscriptions[index]
        let removed = manual.servers.enumerated().filter { ids.contains($0.element.id) }
        guard !removed.isEmpty else { return }
        let deleted = Set(removed.map { $0.element.id })
        let selected = selectedServerID.flatMap { deleted.contains($0) ? $0 : nil }
        let last = settings.lastSelectedServerID.flatMap { deleted.contains($0) ? $0 : nil }
        removeServers(ids: deleted)
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] store in
            if let current = store.subscriptions.firstIndex(where: \.isManual) {
                var nodes = store.subscriptions[current].servers
                let knownIDs = Set(nodes.map(\.id))
                for (offset, server) in removed where !knownIDs.contains(server.id) {
                    nodes.insert(server, at: min(offset, nodes.count))
                }
                store.subscriptions[current].servers = nodes
                if store.subscriptions[current].id != manual.id {
                    let existing = store.subscriptions[current].declaredGroups
                    let known = Set(existing.map(\.id))
                    store.subscriptions[current].groups = existing + manual.declaredGroups.filter { !known.contains($0.id) }
                }
            } else {
                store.subscriptions.insert(manual, at: min(index, store.subscriptions.count))
            }
            if store.selectedServerID == nil { store.selectedServerID = selected }
            if store.settings.lastSelectedServerID == nil { store.settings.lastSelectedServerID = last }
            store.save()
            undoManager?.registerUndo(withTarget: store) { [weak undoManager] store in
                store.deleteManualServers(ids: deleted, undoManager: undoManager, action: action)
            }
            undoManager?.setActionName(action)
        }
        undoManager?.setActionName(action)
    }
    #endif

    /// Removes specific servers (by id) from any subscription group. Empties the
    /// Manual group if it becomes empty.
    func removeServers(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for i in subscriptions.indices {
            subscriptions[i].servers.removeAll { ids.contains($0.id) }
        }
        // Drop an emptied Manual group to keep the list tidy.
        subscriptions.removeAll { $0.isManual && $0.servers.isEmpty }
        if let sel = selectedServerID, ids.contains(sel) { selectedServerID = nil }
        if let last = settings.lastSelectedServerID, ids.contains(last) { settings.lastSelectedServerID = nil }
        if let entry = settings.chainEntryServerID, ids.contains(entry) { settings.chainEntryServerID = nil }
        save()
    }

    /// Removes a single server by id.
    func removeServer(id: UUID) {
        removeServers(ids: [id])
    }

    /// Adds one server the user owns.
    func addManualServer(_ server: ProxyConfig) {
        addManualServers([server])
    }

    /// Writes an edited server back over the one with the same id, wherever it
    /// lives. The id is kept by `NodeRepresentation.parse`, so the groups,
    /// rules and annotations naming it still resolve.
    func replaceServer(_ server: ProxyConfig) {
        var endpointChanged = false
        for i in subscriptions.indices {
            guard let j = subscriptions[i].servers.firstIndex(where: { $0.id == server.id })
            else { continue }
            let previous = subscriptions[i].servers[j]
            if previous.address != server.address || previous.port != server.port {
                endpointChanged = true
            }
            subscriptions[i].servers[j] = server
        }
        if endpointChanged, var annotation = settings.nodeAnnotations[server.id], annotation.exitCountry != nil {
            annotation.exitCountry = nil
            settings.nodeAnnotations[server.id] = annotation.isEmpty ? nil : annotation
        }
        save()
    }

    /// The subscription's URL, read back from the Keychain. The path in it is
    /// the access token, so this is for putting on the user's clipboard, never
    /// for drawing on screen or writing to a log.
    func subscriptionURL(for subscription: Subscription) -> String? {
        subscription.url ?? Keychain.get(account: KeychainAccount.subscriptionURL(subscription.id))
    }

    // MARK: - Subscriptions

    /// Adds or refreshes a subscription; everything the panel reported in its
    /// response headers lands on the profile.
    @discardableResult
    func addOrUpdateSubscription(name: String, url: String,
                                 servers: [ProxyConfig],
                                 groups: [ServerGroup] = [],
                                 metadata: SubscriptionMetadata,
                                 format: SubscriptionPayload.Format?,
                                 skipped: [SubscriptionPayload.SkipNote] = [],
                                 updating expectedID: UUID? = nil) -> UUID? {
        let idx = subscriptions.firstIndex { $0.url == url }
        if let expectedID {
            guard let idx, subscriptions[idx].id == expectedID else { return nil }
        }
        let id: UUID
        if let idx {
            id = subscriptions[idx].id
            refreshTokens[id] = nil
            // Preserve UI state and identity, refresh the contents. A fetch
            // reparses every entry and so mints a new id for each one; matching
            // them back onto what is stored is what keeps group membership,
            // routing rule targets, tags and the current selection pointing at
            // the nodes the user chose.
            let reconciled = NodeReconciler.reconcile(incoming: servers,
                                                      groups: groups,
                                                      existing: subscriptions[idx].servers,
                                                      existingGroups: subscriptions[idx].declaredGroups)
            subscriptions[idx].name = name
            subscriptions[idx].servers = reconciled.servers
            subscriptions[idx].groups = reconciled.groups
            subscriptions[idx].lastUpdated = Date()
            subscriptions[idx].lastFormat = format
            subscriptions[idx].lastSkipped = skipped.isEmpty ? nil : skipped
            subscriptions[idx].apply(metadata)
        } else {
            var sub = Subscription(name: name, url: url)
            sub.servers = servers
            sub.groups = groups
            sub.lastUpdated = Date()
            sub.lastFormat = format
            sub.lastSkipped = skipped.isEmpty ? nil : skipped
            sub.apply(metadata)
            subscriptions.append(sub)
            id = sub.id
        }
        save()
        return id
    }

    /// Applies an in-place edit to one subscription and persists it.
    func mutateSubscription(id: UUID, _ body: (inout Subscription) -> Void) {
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        body(&subscriptions[idx])
        save()
    }

    func canRemoveSubscription(id: UUID, protecting protectedIDs: Set<UUID>) -> Bool {
        guard let source = subscriptions.first(where: { $0.id == id }), !source.isManual else { return false }
        return !source.servers.contains { protectedIDs.contains($0.id) }
            && !source.declaredGroups.contains { protectedIDs.contains($0.id) }
    }

    /// Check the current source again after confirmation: it may have refreshed
    /// or become active while the dialog was open.
    func removeSubscription(id: UUID, protecting protectedIDs: Set<UUID> = []) {
        guard canRemoveSubscription(id: id, protecting: protectedIDs),
              let source = subscriptions.first(where: { $0.id == id }) else { return }
        let removed = Set(source.servers.map(\.id) + source.declaredGroups.map(\.id))
        for serverID in removed { settings.nodeAnnotations[serverID] = nil }
        if let selectedServerID, removed.contains(selectedServerID) { self.selectedServerID = nil }
        if let last = settings.lastSelectedServerID, removed.contains(last) { settings.lastSelectedServerID = nil }
        if let entry = settings.chainEntryServerID, removed.contains(entry) { settings.chainEntryServerID = nil }
        refreshTokens[id] = nil
        subscriptions.removeAll { $0.id == id }
        Keychain.remove(account: KeychainAccount.subscriptionURL(id))
        DeviceID.clearOverride(for: id)
        save()
    }

    func toggleCollapsed(id: UUID) {
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[idx].isCollapsed.toggle()
        save()
    }

    func setAutoUpdate(_ on: Bool, id: UUID) {
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[idx].autoUpdate = on
        save()
    }

    func select(_ serverID: UUID) {
        selectedServerID = serverID
        settings.lastSelectedServerID = serverID
        save()
    }

    // MARK: - Arranging the list

    /// Sources in the order the list shows them, which is simply the order they
    /// are stored in. Pinning moves a source to the top and marks it; it is not
    /// a second sort, so a drag always wins and the list never springs back.
    var orderedSubscriptions: [Subscription] { subscriptions }

    func togglePinned(subscriptionID: UUID) {
        guard let idx = subscriptions.firstIndex(where: { $0.id == subscriptionID }) else { return }
        if subscriptions[idx].pinned == true {
            subscriptions[idx].pinned = nil
        } else {
            var pinned = subscriptions.remove(at: idx)
            pinned.pinned = true
            subscriptions.insert(pinned, at: 0)
        }
        save()
    }

    /// Reorders the sources themselves.
    func moveSubscriptions(fromOffsets: IndexSet, toOffset: Int) {
        // Spelled out rather than SwiftUI's `move(fromOffsets:toOffset:)`: the
        // iOS tunnel extension compiles this file too, and links no SwiftUI.
        let moving = fromOffsets.map { subscriptions[$0] }
        let insertAt = toOffset - fromOffsets.filter { $0 < toOffset }.count
        for index in fromOffsets.sorted(by: >) { subscriptions.remove(at: index) }
        subscriptions.insert(contentsOf: moving, at: max(0, min(insertAt, subscriptions.count)))
        // Anything dragged out of the run of pinned sources at the top is no
        // longer pinned, so the badge never contradicts the order.
        for idx in subscriptions.indices where subscriptions[idx].pinned == true {
            let isStillAtTheTop = subscriptions[..<idx].allSatisfy { $0.pinned == true }
            if !isStillAtTheTop { subscriptions[idx].pinned = nil }
        }
        save()
    }

    /// The user's own notes on a node — tags, pinning, hiding, a name of their
    /// own. Never nil: a node with nothing attached has an empty annotation.
    func annotation(for serverID: UUID) -> NodeAnnotation {
        settings.nodeAnnotations[serverID] ?? NodeAnnotation()
    }

    /// Edits one node's annotation and persists it. An annotation left with
    /// nothing in it is dropped rather than stored as an empty record.
    func annotate(_ serverID: UUID, _ body: (inout NodeAnnotation) -> Void) {
        var annotation = annotation(for: serverID)
        body(&annotation)
        settings.nodeAnnotations[serverID] = annotation.isEmpty ? nil : annotation
        save()
    }

    func togglePinned(serverID: UUID) {
        annotate(serverID) { $0.pinned.toggle() }
    }

    func setHidden(_ hidden: Bool, serverID: UUID) {
        annotate(serverID) { $0.hidden = hidden }
    }

    /// Renames a node for display only; the source keeps its own name, and an
    /// empty string hands the row back to it.
    func rename(serverID: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        annotate(serverID) { $0.nameOverride = trimmed.isEmpty ? nil : trimmed }
    }

    func setTags(_ tags: [String], serverID: UUID) {
        var seen = Set<String>()
        let cleaned = tags
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        annotate(serverID) { $0.tags = cleaned }
    }

    /// Measured exit countries persisted on active servers' annotations.
    var exitCountries: [UUID: String] {
        var result: [UUID: String] = [:]
        for source in subscriptions {
            for server in source.servers {
                if let raw = settings.nodeAnnotations[server.id]?.exitCountry,
                   let code = NodeFacets.normalizedCountryCode(raw) {
                    result[server.id] = code
                }
            }
        }
        return result
    }

    func recordExitCountry(_ country: String, for server: ProxyConfig) {
        guard let code = NodeFacets.normalizedCountryCode(country),
              allServers.contains(where: { $0.id == server.id && $0.address == server.address && $0.port == server.port })
        else { return }
        annotate(server.id) { $0.exitCountry = code }
    }

    /// Persists a batch of measured exit countries for servers still in the store.
    func recordExitCountries(_ detected: [UUID: String]) {
        guard !detected.isEmpty else { return }
        let activeIDs = Set(allServers.map(\.id))
        var changed = false
        for (id, raw) in detected where activeIDs.contains(id) {
            guard let code = NodeFacets.normalizedCountryCode(raw) else { continue }
            var annotation = settings.nodeAnnotations[id] ?? NodeAnnotation()
            if annotation.exitCountry != code {
                annotation.exitCountry = code
                settings.nodeAnnotations[id] = annotation
                changed = true
            }
        }
        if changed {
            cachedFilters = nil
            save()
        }
    }

    private struct FilterOptions {
        let tags: [String]
        let countries: [String]
    }

    var allTags: [String] { filterOptions(subscriptions, settings).tags }
    var filterCountries: [String] { filterOptions(subscriptions, settings).countries }

    /// Pass both observable inputs so SwiftUI tracks their changes even on a cache hit.
    private func filterOptions(_ sources: [Subscription], _ settings: AppSettings) -> FilterOptions {
        if let cachedFilters { return cachedFilters }
        var tags = Set(settings.nodeAnnotations.values.flatMap(\.tags))
        var countries = Set<String>()
        for source in sources {
            for server in source.servers {
                let annotation = settings.nodeAnnotations[server.id] ?? NodeAnnotation()
                if settings.autoTags {
                    tags.formUnion(AutoTags.all(for: server, annotation: annotation, derived: true))
                }
                if let raw = annotation.exitCountry, let code = NodeFacets.normalizedCountryCode(raw) {
                    countries.insert(code)
                } else if settings.autoTags,
                          let code = NodeFacets.country(in: server.name, proto: server.proto) {
                    countries.insert(code)
                }
            }
        }
        let options = FilterOptions(
            tags: tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            countries: countries.map { ($0, NodeFacets.countryName(for: $0)) }
                .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
                .map(\.0)
        )
        cachedFilters = options
        return options
    }

    /// Records the order a drag left a section in.
    func reorder(section ids: [UUID]) {
        NodeOrdering.apply(order: ids, to: &settings.nodeAnnotations)
        save()
    }

    func clearManualOrder(section ids: [UUID]) {
        NodeOrdering.clear(ids, in: &settings.nodeAnnotations)
        save()
    }

    /// The sources as the list builder wants them, with each panel's declared
    /// groups already resolved to the single row that stands for them.
    var listSources: [ListSource] {
        let subscriptions = orderedSubscriptions.map { sub in
            ListSource(id: sub.id,
                       name: sub.name,
                       isCollapsed: sub.isCollapsed,
                       groupRows: sub.declaredGroups.compactMap { representative(for: $0) },
                       servers: sub.servers)
        }
        // The user's own groups draw from every source at once, so they cannot
        // sit under one of them. They lead the list: a group is usually the
        // thing you actually connect to.
        let own = settings.serverGroups.compactMap { representative(for: $0) }
        guard !own.isEmpty else { return subscriptions }
        return [ListSource(id: ServerStore.ownGroupsSourceID,
                           name: "Groups",
                           groupRows: own)] + subscriptions
    }

    /// A fixed id so the section keeps its collapse state and its place; it is
    /// not a subscription and is never fetched.
    static let ownGroupsSourceID = UUID(uuidString: "00000000-0000-0000-0000-00000000C0DE")!

    func listSections(filter: ListFilter) -> [ListSection] {
        var filter = filter
        filter.exitCountries = exitCountries
        var sections = ServerListBuilder.sections(sources: listSources,
                                                  annotations: settings.nodeAnnotations,
                                                  grouping: settings.listGrouping,
                                                  filter: filter,
                                                  autoTags: settings.autoTags)
        let folded = Set(settings.collapsedFacets)
        if !folded.isEmpty {
            for index in sections.indices where sections[index].subscriptionID == nil {
                sections[index].isCollapsed = folded.contains(facetKey(sections[index].id))
            }
        }
        return sections
    }

    /// Folds or unfolds a country, tag or protocol section.
    func toggleFacet(_ sectionID: String) {
        let key = facetKey(sectionID)
        if let index = settings.collapsedFacets.firstIndex(of: key) {
            settings.collapsedFacets.remove(at: index)
        } else {
            settings.collapsedFacets.append(key)
        }
        save()
    }

    private func facetKey(_ sectionID: String) -> String {
        "\(settings.listGrouping.rawValue):\(sectionID)"
    }

    // MARK: - Disk

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        guard let decoded = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        settings = decoded.settings ?? AppSettings()
        fileBackedURLs = Set(decoded.subscriptions.filter { $0.url != nil }.map(\.id))
        subscriptions = decoded.subscriptions.map { sub in
            guard sub.url == nil, sub.hasStoredURL == true else { return sub }
            var restored = sub
            restored.url = Keychain.get(account: KeychainAccount.subscriptionURL(sub.id))
            return restored
        }
    }

    func save() {
        refreshAutoGroups()
        // Subscription URLs are bearer credentials: the Keychain holds them,
        // `store.json` only records that it did. A build where the Keychain is
        // unavailable keeps the URL in the (0600) file rather than losing it.
        let persisted = subscriptions.map { sub -> Subscription in
            guard let url = sub.url, !url.isEmpty else { return sub }
            var copy = sub
            if Keychain.set(url, account: KeychainAccount.subscriptionURL(sub.id)) {
                copy.url = nil
                copy.hasStoredURL = true
            } else {
                copy.hasStoredURL = false
            }
            return copy
        }
        fileBackedURLs = Set(persisted.filter { $0.url != nil }.map(\.id))
        let payload = Persisted(subscriptions: persisted, settings: settings)
        let url = fileURL
        let writeData = writeData
        #if os(macOS)
        let persist: @Sendable () -> Void = { Self.write(payload, to: url, with: writeData) }
        let save = DispatchWorkItem(block: persist)
        pendingSave?.cancel()
        pendingSave = save
        saveQueue.async(execute: save)
        #else
        Self.write(payload, to: url, with: writeData)
        #endif
    }

    #if os(macOS)
    func flushPendingSave() {
        pendingSave?.wait()
        pendingSave = nil
    }
    #endif

    private nonisolated static func write(_ payload: Persisted, to url: URL,
                                          with writeData: (Data, URL) -> Bool) {
        if let data = try? JSONEncoder().encode(payload) {
            _ = writeData(data, url)
        }
    }

    private struct Persisted: Codable, Sendable {
        var subscriptions: [Subscription]
        var settings: AppSettings?
    }

    private struct GroupResolution: Equatable {
        let subscriptions: [Subscription]
        var groups: [ServerGroup]
        let annotations: [UUID: NodeAnnotation]
        let autoTags: Bool
    }
}
