import SwiftUI
import AppKit

struct ContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.isAMOLED) private var isAMOLED
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(PingTester.self) private var pinger
    @Environment(UpdateChecker.self) private var updater
    @Environment(Loc.self) private var loc
    @Environment(DeepLinkCoordinator.self) private var deepLink

    private struct AddDraft: Identifiable {
        let id = UUID()
        var subscriptionURL: String?
    }

    @State private var addDraft: AddDraft?
    @State private var pendingSubscription: String?
    @State private var showRouteSheet = false
    @State private var showLog = false
    @State private var isRefreshing = false
    @State private var searchText = ""
    @State private var aliveOnly = false
    @State private var sortByPing = false
    /// Tag and country chips the user turned on. Chips of one kind are OR-ed,
    /// chips of different kinds narrow each other.
    @State private var selectedTags: Set<String> = []
    @State private var selectedCountries: Set<String> = []
    /// Which half of the window is on screen: the list you connect from, or the
    /// sources that fill it.
    @State private var mode: MainMode = .connection
    /// IDs selected for multi-delete in the Manual group.
    @State private var selectedForDeletion: Set<UUID> = []
    @State private var selectionMode = false
    @State private var pendingDeletion: Set<UUID>?
    @State private var removingSubscriptionID: UUID?
    @State private var editingServer: ProxyConfig?
    @State private var qrServer: ProxyConfig?
    /// True when a helper is installed but pinned to a different build of Veil.
    @State private var helperStale = false
    @State private var helperBusy = false
    /// Set only on keyboard navigation so mouse clicks never jump the list.
    @State private var keyboardScrollTargetID: UUID?
    /// Owned here rather than in `DockStatusPill` so toggling the log pane or
    /// switching tabs does not tear down the sampler and flash `0 KB/s`.
    @State private var traffic = TrafficMonitor()
    /// False while the main window is minimized, hidden (Cmd+H), on another
    /// Space, or completely occluded, so background traffic polling pauses.
    @State private var isWindowVisible = false

    /// True when the active tunnel is TUN — ping probes need host-routes then.
    private var tunActive: Bool {
        connection.tunActive
    }

    /// Drives keyboard focus so arrow keys / Enter target the server list.
    @FocusState private var listFocused: Bool
    @FocusState private var searchFocused: Bool

    /// Everything the list header asks of the list, in one value. The rows on
    /// screen and the order the arrow keys walk are built from this same
    /// filter, so they cannot drift apart.
    private var listFilter: ListFilter {
        var filter = ListFilter()
        filter.search = searchText
        filter.aliveOnly = aliveOnly
        filter.sortByPing = sortByPing
        filter.tags = Array(selectedTags)
        filter.countries = Array(selectedCountries)
        filter.showHidden = store.settings.showHiddenNodes
        filter.latency = { [pinger] id in (pinger.latency(for: id) ?? nil) }
        return filter
    }

    /// Arrows move the highlight. Only Return starts or switches a connection.
    private func moveSelection(by delta: Int, in sections: [ListSection]) {
        guard !selectionMode else { return }
        let rows = sections.flatMap { $0.isCollapsed ? [] : $0.groups + $0.servers }
        guard !rows.isEmpty else { return }
        let index: Int
        if let current = rows.firstIndex(where: { $0.id == store.selectedServerID }) {
            index = min(max(current + delta, 0), rows.count - 1)
        } else {
            index = delta > 0 ? 0 : rows.count - 1
        }
        let target = rows[index].id
        store.select(target)
        keyboardScrollTargetID = target
    }

    private var presentingDialog: Bool {
        addDraft != nil || showRouteSheet || editingServer != nil || qrServer != nil
            || removingSubscriptionID != nil || pendingDeletion != nil
    }

    private var mainActions: MainWindowActions? {
        guard !presentingDialog, !selectionMode else { return nil }
        var actions = MainWindowActions(add: { addDraft = AddDraft() })
        guard !needsFirstServer else { return actions }
        if mode == .connection || !store.settings.showSourcesTab {
            actions.search = { searchFocused = true }
            actions.route = { showRouteSheet = true }
        }
        if !isRefreshing && store.subscriptions.contains(where: { !$0.isManual }) {
            actions.refresh = refreshSubscriptions
        }
        if !pinger.isBusy && !isRefreshing && store.subscriptions.contains(where: { !$0.servers.isEmpty }) {
            actions.ping = testPing
        }
        if connection.modeLocked { actions.disconnect = connection.disconnect }
        actions.log = { withAnimation(.snappy(duration: 0.2)) { showLog.toggle() } }
        return actions
    }

    private func listActions(in sections: [ListSection]) -> ServerListActions {
        var actions = ServerListActions(listFocused: listFocused, connected: connection.isConnected)
        guard !presentingDialog else { return actions }
        if selectionMode {
            let ids = selectedForDeletion.intersection(deletableManualIDs)
            if !ids.isEmpty && !searchFocused { actions.delete = { requestDeletion(ids) } }
            return actions
        }
        guard let server = ServerListView.selectedRow(in: sections, id: store.selectedServerID) else {
            return actions
        }
        if connection.state != .connecting && (!connection.isConnected || connection.activeServerID != server.id) {
            actions.connect = {
                // A refresh or keystroke can change the list while the menu is open.
                guard !selectionMode, !presentingDialog, connection.state != .connecting,
                      store.selectedServerID == server.id,
                      let current = ServerListView.selectedRow(in: store.listSections(filter: listFilter),
                                                               id: server.id) else { return }
                connection.connect(to: current)
            }
        }
        // Group rows can connect, but never expose a member's link or edit it.
        guard let source = store.subscriptionContaining(serverID: server.id) else { return actions }
        actions.rename = { editingServer = server }
        actions.showQR = { qrServer = server }
        actions.copyLink = { ServerListView.copyLink(for: server) }
        if source.isManual && !searchFocused && !connection.protectedServerIDs.contains(server.id) {
            actions.delete = { requestDeletion([server.id]) }
        }
        return actions
    }

    private var showStaleHelperBanner: Bool {
        helperStale && store.settings.mode == .tun
    }

    private var showUpdateBanner: Bool {
        updater.pendingRelease != nil || updater.isDownloading
    }

    private var shouldMonitorTraffic: Bool {
        connection.isConnected && isWindowVisible && !isCompact && !selectionMode
    }

    // A saved source can be temporarily empty and still needs refresh controls.
    private var needsFirstServer: Bool {
        store.subscriptions.isEmpty && !connection.isConnected && connection.state != .connecting
    }

    private func openSubscription(_ url: URL) {
        guard case .addSubscription(let subscription) = VeilDeepLink.parse(url) else { return }
        receiveSubscription(subscription)
    }

    private func receiveSubscription(_ subscription: String) {
        openWindow(id: WindowID.main)
        NSApp.activate()
        // Never overwrite an edit or interrupt an import. Keep at most one waiting link.
        guard addDraft?.subscriptionURL != subscription else { return }
        pendingSubscription = subscription
        presentPendingSubscription()
    }

    private func consumeDeepLinkSubscription() {
        guard let subscription = deepLink.takePendingSubscription() else { return }
        receiveSubscription(subscription)
    }

    private func presentPendingSubscription() {
        guard addDraft == nil, !showRouteSheet, editingServer == nil, qrServer == nil,
              let pendingSubscription else { return }
        self.pendingSubscription = nil
        addDraft = AddDraft(subscriptionURL: pendingSubscription)
    }

    var body: some View {
        VStack(spacing: 0) {
            if needsFirstServer {
                firstServerView
            } else {
                mainContent
            }
        }
        .onChange(of: needsFirstServer) { _, needsSetup in
            guard needsSetup else { return }
            mode = .connection
            searchText = ""
            selectedTags.removeAll()
            selectedCountries.removeAll()
            aliveOnly = false
            selectionMode = false
            selectedForDeletion.removeAll()
            showLog = false
        }
        .animation(.snappy(duration: 0.26), value: showStaleHelperBanner)
        .animation(.snappy(duration: 0.26), value: showUpdateBanner)
        .background(alignment: .top) {
            WindowDragArea()
                .frame(height: 36)
                .ignoresSafeArea(.container, edges: .top)
        }
        .background {
            if showLog && isWindowVisible {
                Color.clear
                    .onAppear { connection.setLogVisible(true) }
                    .onDisappear { connection.setLogVisible(false) }
                    .allowsHitTesting(false)
            }
            WindowVisibilityObserver { visible in
                isWindowVisible = visible
            }
            .allowsHitTesting(false)
        }
        // A resize only needs to invalidate the list when the layout changes.
        .onGeometryChange(for: Bool.self) { $0.size.width < CompactLayout.threshold } action: { compact in
            withAnimation(.snappy(duration: 0.2)) {
                isCompact = compact
            }
        }
        .environment(\.compactLayout, isCompact)
        .focusedSceneValue(\.mainWindowActions, mainActions)
        .environment(\.subscriptionRemoval, $removingSubscriptionID)
        .confirmationDialog(loc("Remove this subscription?"), isPresented: Binding(
            get: { removingSubscriptionID != nil },
            set: { if !$0 { removingSubscriptionID = nil } }
        ), titleVisibility: .visible, presenting: removingSubscriptionID) { id in
            Button(loc("Remove"), role: .destructive) {
                store.removeSubscription(id: id, protecting: connection.protectedServerIDs)
            }
            .disabled(!store.canRemoveSubscription(id: id, protecting: connection.protectedServerIDs))
            Button(loc("Cancel"), role: .cancel) {}
        } message: { id in
            if let source = store.subscriptions.first(where: { $0.id == id }) {
                Text(verbatim: "\(source.name) · \(String(format: loc("%d servers"), source.servers.count))")
            }
        }
        .onOpenURL(perform: openSubscription)
        .onAppear { consumeDeepLinkSubscription() }
        .onChange(of: deepLink.pendingSubscription) { _, _ in
            consumeDeepLinkSubscription()
        }
        .sheet(item: $editingServer, onDismiss: presentPendingSubscription) { NodeAnnotationSheet(server: $0).amoledSurface() }
        .sheet(item: $qrServer, onDismiss: presentPendingSubscription) { QRDisplaySheet(server: $0).amoledSurface() }
        .confirmationDialog(loc("Delete Selected"), isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { ids in
            Button(loc("Delete"), role: .destructive) { deleteSelected(ids) }
            Button(loc("Cancel"), role: .cancel) {}
        } message: { ids in
            Text(String(format: loc("%d servers"), ids.count))
        }
        .sheet(item: $addDraft, onDismiss: presentPendingSubscription) { draft in
            AddServerSheet(subscriptionURL: draft.subscriptionURL).amoledSurface()
        }
        .sheet(isPresented: $showRouteSheet, onDismiss: presentPendingSubscription) {
            RouteChainSheet().amoledSurface()
        }
        // Measure once on the first appearance, so the list carries latencies
        // without the user having to know a Test Ping button exists.
        .task {
            pinger.mode = store.settings.pingMode
            pinger.probeURL = store.settings.effectivePingURL
            pinger.dialContext = VeilCoreProfileBuilder.dialContext(settings: store.settings, allServers: store.allServers)
            pingAllIfUntested()
        }
        .onChange(of: store.settings.chainEntryServerID) { _, _ in
            pinger.dialContext = VeilCoreProfileBuilder.dialContext(settings: store.settings, allServers: store.allServers)
        }
        .onChange(of: store.settings.yggdrasil) { _, _ in
            pinger.dialContext = VeilCoreProfileBuilder.dialContext(settings: store.settings, allServers: store.allServers)
        }
        .task { await refreshHelperStaleness() }
        .task(id: "\(shouldMonitorTraffic)-\(connection.controlClient?.port ?? 0)") {
            guard shouldMonitorTraffic else { return }
            await traffic.run(control: connection.controlClient)
        }
        .onChange(of: connection.isConnected) { _, connected in
            if !connected {
                traffic.reset()
            }
            if connected && helperStale {
                helperStale = false
            }
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            // Its own view, so a change of connection state redraws the header
            // and not the server list beneath it.
            ConnectionHeader()
            RouteChainCard { showRouteSheet = true }
            staleHelperBanner
            updateBanner
            if mode == .sources && store.settings.showSourcesTab {
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        SourcesView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                if !showLog { footer }
                            }
                        if showLog {
                            ConnectionLogPane(maxHeight: max(96, Double(geo.size.height - 156)))
                            footer
                        }
                    }
                }
            } else {
                searchBar
                listControls
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        serverList
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                if !showLog { footer }
                            }
                        if showLog {
                            // Reads the log itself: read here, every line the core printed
                            // would re-run this whole body — filters, chips and list.
                            ConnectionLogPane(maxHeight: max(96, Double(geo.size.height - 156)))
                            footer
                        }
                    }
                }
            }
        }
    }

    // MARK: - Stale helper

    /// Says so when the helper refuses this build, and offers the one fix.
    ///
    /// The helper pins its client by ad-hoc code hash, which changes with every
    /// build — including the one an in-app update installs. TUN then cannot
    /// start at all, and the only clue is a connection that never comes up, so
    /// this cannot wait for the user to open Settings and read the helper row.
    @ViewBuilder
    private var staleHelperBanner: some View {
        if showStaleHelperBanner {
            statusBanner(
                symbol: "exclamationmark.shield.fill",
                title: loc("Helper needs reinstalling"),
                detail: loc("The installed helper was pinned to an older build of Veil and refuses this one, so TUN cannot start."),
                tint: .orange
            ) {
                if helperBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Button(loc("Reinstall")) { reinstallHelper() }
                        .buttonBorderShape(.capsule)
                        .glassProminentButton()
                        .controlSize(.small)
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
        }
    }

    @ViewBuilder
    private var updateBanner: some View {
        if case .downloading(let progress) = updater.phase {
            let received = progress.received.formatted(.byteCount(style: .file))
            let detail: String = {
                if progress.total > 0 {
                    let total = progress.total.formatted(.byteCount(style: .file))
                    let bytes = String(format: loc("%@ of %@"), received, total)
                    if let fraction = progress.fraction {
                        return "\(Int((fraction * 100).rounded()))% · \(bytes)"
                    }
                    return bytes
                }
                return received
            }()
            statusBanner(
                symbol: "arrow.down.circle.fill",
                title: loc("Downloading update…"),
                detail: detail,
                tint: .accentColor
            ) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Button(loc("Update")) { openWindow(id: WindowID.update) }
                        .buttonBorderShape(.capsule)
                        .glassButton()
                        .controlSize(.small)
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
        } else if let release = updater.pendingRelease {
            statusBanner(
                symbol: "arrow.down.circle.fill",
                title: loc("A new version of Veil is available!"),
                detail: "Veil \(release.version)",
                tint: .accentColor
            ) {
                Button(loc("Update")) { openWindow(id: WindowID.update) }
                    .buttonBorderShape(.capsule)
                    .glassProminentButton()
                    .controlSize(.small)
            }
            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
        }
    }

    @ViewBuilder
    private func statusBanner<Actions: View>(
        symbol: String, title: String, detail: String, tint: Color,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            actions()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(0.24), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
    }

    private func refreshHelperStaleness() async {
        // Both calls block on an XPC round trip, so they stay off the main
        // thread — this runs while the window is drawing itself.
        helperStale = await Task.detached(priority: .utility) {
            !TunManager.isHelperInstalled && PrivilegedHelper.isInstalled
        }.value
    }

    private func reinstallHelper() {
        helperBusy = true
        Task.detached(priority: .userInitiated) {
            try? TunManager.installHelper()
            let stale = !TunManager.isHelperInstalled && PrivilegedHelper.isInstalled
            await MainActor.run {
                helperStale = stale
                helperBusy = false
            }
        }
    }

    // MARK: - Search & filter

    private var searchBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(loc("Search servers…"), text: $searchText)
                .textFieldStyle(.plain)
                .font(.callout)
                .focused($searchFocused)
                .onKeyPress(.downArrow) {
                    guard !selectionMode else { return .ignored }
                    listFocused = true
                    moveSelection(by: 1, in: store.listSections(filter: listFilter))
                    return .handled
                }

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc("Clear"))
            }

            if pinger.isDetectingCountries {
                Button {
                    pinger.cancelCountryDetection()
                } label: {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 22, height: 24)
                }
                .buttonStyle(.plain)
                .help(loc("Checking exit countries…"))
                .accessibilityLabel(loc("Stop checking exit countries"))
            }

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(width: 1, height: 14)

            routeButton
            viewMenu
        }
        .padding(.leading, 11)
        .padding(.trailing, 4)
        .frame(height: 32)
        .background(Color.primary.opacity(isAMOLED ? 0.07 : 0.055), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(searchFocused ? Color.accentColor : Color.primary.opacity(isAMOLED ? 0.13 : 0.08))
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 4)
    }

    @State private var isCompact = false

    private var routeButton: some View {
        let active = store.chainEntryServer != nil || store.settings.yggdrasil.isConfigured
        return Button {
            showRouteSheet = true
        } label: {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .frame(width: 26, height: 24)
                .background(active ? Color.accentColor.opacity(0.18) : .clear,
                            in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(loc("Route & Relay Chain"))
        .help(loc("Route & Relay Chain"))
    }

    private var visibleCountries: [String] {
        store.settings.showCountryChips && (store.settings.autoTags || !store.exitCountries.isEmpty)
            ? store.filterCountries : []
    }

    /// Sorting, grouping, filters and the ping mode, in one menu.
    ///
    /// They used to be two toggles in the search field and a picker under it,
    /// which is most of a narrow window's width spent on controls that are set
    /// once. The button highlights while anything narrows the list, so a
    /// filter tucked in here never hides servers silently.
    private var viewMenu: some View {
        @Bindable var store = store
        let countries = visibleCountries
        let tags = store.allTags
        let narrowing = aliveOnly || !selectedTags.isEmpty || !selectedCountries.isEmpty

        return Menu {
            Section(loc("Sort")) {
                Picker(loc("Sort"), selection: $sortByPing) {
                    Label(loc("Source order"), systemImage: "list.number").tag(false)
                    Label(loc("By ping"), systemImage: "speedometer").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section(loc("Group by")) {
                Picker(loc("Group by"), selection: $store.settings.listGrouping) {
                    ForEach(ListGrouping.allCases) { grouping in
                        Label(loc(grouping.title), systemImage: grouping.icon).tag(grouping)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section(loc("Filter")) {
                Toggle(loc("Alive only"), isOn: $aliveOnly)
                if countries.count > 1 {
                    Menu(loc("Countries")) {
                        ForEach(countries, id: \.self) { code in
                            Toggle(NodeFacets.flag(for: code) + " " + NodeFacets.countryName(for: code),
                                   isOn: membership(code, in: $selectedCountries))
                        }
                    }
                }
                if !tags.isEmpty {
                    Menu(loc("Tags")) {
                        ForEach(tags, id: \.self) { tag in
                            Toggle(tag, isOn: membership(tag, in: $selectedTags))
                        }
                    }
                }
                if narrowing {
                    Button(loc("Clear filters")) {
                        aliveOnly = false
                        selectedTags = []
                        selectedCountries = []
                    }
                }
                if !store.allServers.isEmpty {
                    Button {
                        if pinger.isDetectingCountries {
                            pinger.cancelCountryDetection()
                        } else {
                            pinger.detectCountries(store.allServers, tunActive: tunActive) { detected in
                                store.recordExitCountries(detected)
                            }
                        }
                    } label: {
                        Label(pinger.isDetectingCountries
                              ? loc("Stop checking exit countries")
                              : loc("Check exit countries"),
                              systemImage: "globe")
                    }
                }
            }
            Section(loc("Ping")) {
                Picker(loc("Ping mode"), selection: $store.settings.pingMode) {
                    ForEach(PingMode.allCases) { mode in
                        Text(loc(mode.title)).tag(mode)
                    }
                }
            }
            Section {
                Button {
                    showRouteSheet = true
                } label: {
                    Label(loc("Route & Relay Chain…"),
                          systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(narrowing ? Color.accentColor : Color.secondary)
                .frame(width: 26, height: 24)
                .background(narrowing ? Color.accentColor.opacity(0.18) : .clear,
                            in: Capsule())
                .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(loc("Sort, group and filter the list"))
        .help(loc("Sort, group and filter the list"))
        // Both the filter and the sort are meaningless before a measurement:
        // on a fresh launch nothing has answered yet, so nothing is "alive".
        .onChange(of: aliveOnly) { _, on in if on { pingAllIfUntested() } }
        .onChange(of: sortByPing) { _, on in if on { pingAllIfUntested() } }
        .onChange(of: store.settings.listGrouping) { _, _ in store.save() }
        .onChange(of: store.settings.pingMode) { _, mode in
            pinger.mode = mode
            store.save()
            // Numbers from another mode are not comparable with the new ones.
            pinger.clear()
            pinger.test(store.allServers, tunActive: tunActive)
        }
    }

    private func membership(_ value: String, in set: Binding<Set<String>>) -> Binding<Bool> {
        Binding(
            get: { set.wrappedValue.contains(value) },
            set: { on in
                if on { set.wrappedValue.insert(value) } else { set.wrappedValue.remove(value) }
            })
    }

    /// How the list is divided up, and the chips that narrow it. Both sit
    /// under the search field because they answer the same question — what am
    /// I looking at — and neither belongs in a settings window.
    @ViewBuilder
    private var listControls: some View {
        // Both rows are read out of the node names, so they answer to the same
        // switch: turning name-reading off and still being shown a row of
        // countries the app guessed is the setting not doing what it says.
        let countries = visibleCountries
        let tags = store.allTags

        let showChips = !isCompact && (countries.count > 1 || !tags.isEmpty)

        Group {
            // In the narrow window the chips live in the view menu instead.
            if showChips {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if countries.count > 1 {
                            ForEach(countries, id: \.self) { code in
                                chip(title: NodeFacets.flag(for: code) + " " + NodeFacets.countryName(for: code),
                                     isOn: selectedCountries.contains(code)) {
                                    toggle(code, in: &selectedCountries)
                                }
                            }
                        }
                        if countries.count > 1 && !tags.isEmpty {
                            Capsule()
                                .fill(Color.primary.opacity(0.14))
                                .frame(width: 1, height: 14)
                                .padding(.horizontal, 2)
                        }
                        ForEach(tags, id: \.self) { tag in
                            chip(title: tag, isOn: selectedTags.contains(tag)) {
                                toggle(tag, in: &selectedTags)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 1)
                    .background(HorizontalWheelScroll())
                }
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 12)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 24)
                    }
                }
                .padding(.bottom, 4)
            }
        }
        // A filter whose chips are gone would narrow the list invisibly.
        .onChange(of: store.settings.autoTags) { _, on in
            if !on {
                selectedTags = []
                if store.exitCountries.isEmpty { selectedCountries = [] }
            }
        }
        .onChange(of: store.settings.showCountryChips) { _, on in
            if !on { selectedCountries = [] }
        }
    }

    private func chip(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .foregroundStyle(isOn ? Color.primary : .secondary)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(
                    Capsule().fill(isOn
                        ? Color.accentColor.opacity(0.22)
                        : Color.primary.opacity(0.055))
                )
                .overlay(
                    Capsule().strokeBorder(
                        isOn ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08),
                        lineWidth: 0.5
                    )
                )
                .fixedSize()
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isOn)
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ value: String, in set: inout Set<String>) {
        if set.contains(value) { set.remove(value) } else { set.insert(value) }
    }

    private func refreshSubscriptions() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            let hadPing = pinger.isBusy || pinger.hasResults
            await SubscriptionService.refreshAll(store)
            isRefreshing = false
            // A refresh can replace every node. Discard stale measurements.
            pinger.clear()
            if hadPing { testPing() }
        }
    }

    private func testPing() {
        guard !pinger.isBusy else { return }
        pinger.test(store.allServers, tunActive: tunActive)
    }

    /// Measures every server, unless a measurement is already there or running.
    /// Both list filters are meaningless without one, so they ask for it rather
    /// than showing an empty list and leaving the user to guess why.
    private func pingAllIfUntested() {
        if !pinger.hasResults { testPing() }
    }

    // MARK: - Server list (collapsible groups)

    /// Only explicit filter changes trigger the transition. Live latency updates
    /// and typing into search must not restart it.
    private struct FilterSelection: Equatable {
        let countries: Set<String>
        let tags: Set<String>
        let aliveOnly: Bool
        let sortByPing: Bool
        let grouping: ListGrouping
    }

    private var serverList: some View {
        let selection = FilterSelection(countries: selectedCountries, tags: selectedTags,
                                        aliveOnly: aliveOnly, sortByPing: sortByPing,
                                        grouping: store.settings.listGrouping)
        let sections = store.listSections(filter: listFilter)
        let actions = listActions(in: sections)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ServerListView(sections: sections,
                                   selectionMode: selectionMode,
                                   selectedForDeletion: $selectedForDeletion)
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 12)
                // Animate layout changes inside the stack. ForEach keeps surviving
                // rows identified by server ID as their positions change.
                .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: selection)
            }
            .frame(minHeight: 80, maxHeight: .infinity)
            // Keep the keyboard-selected row visible as it moves without
            // jumping the scroll position on ordinary mouse clicks.
            .onChange(of: keyboardScrollTargetID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(id)
                }
                keyboardScrollTargetID = nil
            }
        }
        // Make the list the keyboard focus target and wire arrow keys + Enter.
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        .focusedSceneValue(\.serverListActions, actions)
        .onKeyPress(.upArrow) { moveSelection(by: -1, in: sections); return .handled }
        .onKeyPress(.downArrow) { moveSelection(by: 1, in: sections); return .handled }
        .onKeyPress(.return) {
            guard listFocused, let connect = actions.connect else { return .ignored }
            connect()
            return .handled
        }
        .onAppear { listFocused = true }
    }

    private var firstServerView: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)

            Text(loc("Welcome to Veil"))
                .font(.largeTitle.bold())
                .padding(.top, 16)

            Text(loc("Paste a server or subscription link, or scan a QR code."))
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 340)
                .padding(.top, 8)

            HStack(spacing: 10) {
                ForEach(ExperienceMode.allCases) { mode in
                    let selected = store.settings.experienceMode == mode
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            store.settings.applyExperienceMode(mode)
                            store.save()
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: mode == .simple ? "sparkles" : "slider.horizontal.3")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                                Text(loc(mode.title))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 4)
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 14))
                                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.45))
                            }
                            Text(loc(mode.subtitle))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.045),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.10),
                                              lineWidth: selected ? 1.2 : 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 380)
            .padding(.top, 20)

            Button { addDraft = AddDraft() } label: {
                Label(loc("Add Server"), systemImage: "plus")
                    .font(.headline)
                    .frame(minWidth: 180, minHeight: 32)
            }
            .controlSize(.extraLarge)
            .buttonBorderShape(.capsule)
            .glassProminentButton()
            .keyboardShortcut(.defaultAction)
            .padding(.top, 26)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer (toolbar)

    private var hasManualServers: Bool {
        store.subscriptions.contains { $0.isManual && !$0.servers.isEmpty }
    }

    private var footer: some View {
        Group {
            if selectionMode {
                deletionBar
            } else {
                dockBar
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background {
            if !showLog {
                LinearGradient(
                    colors: [
                        .clear,
                        isAMOLED ? Color.black.opacity(0.92)
                                 : Color(nsColor: .windowBackgroundColor).opacity(0.8)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            }
        }
        .animation(.snappy(duration: 0.2), value: selectionMode)
    }

    private var dockListActions: some View {
        HStack(spacing: 8) {
            Button { addDraft = AddDraft() } label: {
                ViewThatFits(in: .horizontal) {
                    if !isCompact {
                        Label(loc("Add"), systemImage: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 13)
                            .frame(height: 32)
                            .fixedSize()
                    }
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .foregroundStyle(.white)
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .dockPrimaryCapsule()
            .accessibilityLabel(loc("Add"))
            .help(loc("Add"))

            // Grouped secondary list actions inside one continuous 32pt glass pill.
            HStack(spacing: 2) {
                DockIconButton(
                    systemImage: "arrow.clockwise",
                    title: loc("Refresh"),
                    isBusy: isRefreshing,
                    isDisabled: isRefreshing
                ) {
                    refreshSubscriptions()
                }

                DockIconButton(
                    systemImage: "speedometer",
                    title: loc("Test Ping"),
                    isActive: pinger.isBusy || pinger.hasResults,
                    isDisabled: store.allServers.isEmpty
                ) {
                    if pinger.isBusy || pinger.hasResults {
                        pinger.clear()
                    } else {
                        testPing()
                    }
                }

                if hasManualServers {
                    DockIconButton(
                        systemImage: selectionMode ? "checkmark.circle.fill" : "checkmark.circle",
                        title: loc("Select"),
                        isActive: selectionMode
                    ) {
                        selectionMode.toggle()
                        selectedForDeletion.removeAll()
                    }
                }
            }
            .padding(3)
            .frame(height: 32)
            .dockCapsule()
        }
    }

    @ViewBuilder
    private var dockBar: some View {
        let content = HStack(spacing: 8) {
            // Equal side widths keep the status centered as actions appear or disappear.
            dockListActions
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if !isCompact {
                DockStatusPill(traffic: traffic)
                    .fixedSize()
            }

            // Quiet utility capsule on the right: Sources + Log + Settings (32pt height).
            HStack(spacing: 2) {
                if store.settings.showSourcesTab {
                    DockIconButton(
                        systemImage: "square.stack.3d.up",
                        title: loc("Sources"),
                        isActive: mode == .sources
                    ) {
                        withAnimation(.snappy(duration: 0.2)) {
                            mode = mode == .sources ? .connection : .sources
                        }
                    }
                }

                DockIconButton(
                    systemImage: "text.alignleft",
                    title: loc("Log"),
                    isActive: showLog
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        showLog.toggle()
                    }
                }

                Rectangle()
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 2)

                DockIconButton(
                    systemImage: "gearshape",
                    title: loc("Settings")
                ) {
                    openWindow(id: WindowID.settings)
                }
            }
            .padding(3)
            .frame(height: 32)
            .dockCapsule()
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        }

        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 10) { content }
        } else {
            content
        }
    }

    private var deletableManualIDs: Set<UUID> {
        Set(store.subscriptions.filter(\.isManual).flatMap { $0.servers.map(\.id) })
            .subtracting(connection.protectedServerIDs)
    }

    private func requestDeletion(_ ids: Set<UUID>) {
        if undoManager?.isUndoRegistrationEnabled == true {
            deleteSelected(ids)
        } else {
            pendingDeletion = ids
        }
    }

    private func deleteSelected(_ ids: Set<UUID>) {
        let safeIDs = ids.intersection(deletableManualIDs)
        guard !safeIDs.isEmpty else { return }
        store.deleteManualServers(ids: safeIDs, undoManager: undoManager, action: loc("Delete Selected"))
        selectedForDeletion.removeAll()
        selectionMode = false
    }

    /// Bar shown in multi-select mode: select-all / delete-selected / cancel.
    private var deletionBar: some View {
        let manualIDs = deletableManualIDs
        let deletable = selectedForDeletion.intersection(manualIDs)
        let allSelected = !manualIDs.isEmpty && selectedForDeletion == manualIDs
        return HStack(spacing: 8) {
            Button(allSelected ? loc("Deselect All") : loc("Select All")) {
                selectedForDeletion = allSelected ? [] : manualIDs
            }
            .buttonBorderShape(.capsule)
            .glassButton()
            Text(verbatim: "\(selectedForDeletion.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.primary.opacity(0.08), in: Capsule())
            Spacer()
            Button(role: .destructive) {
                requestDeletion(deletable)
            } label: {
                Label(loc("Delete Selected"), systemImage: "trash")
            }
            .buttonBorderShape(.capsule)
            .glassProminentButton().tint(.red)
            .disabled(deletable.isEmpty)
            Button(loc("Cancel")) {
                selectionMode = false
                selectedForDeletion.removeAll()
            }
            .buttonBorderShape(.capsule)
            .glassButton()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .dockCapsule()
    }
}
