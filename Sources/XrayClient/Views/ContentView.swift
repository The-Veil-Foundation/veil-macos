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

    @State private var showAddSheet = false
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
    @State private var confirmDeletion = false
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

    /// Servers in on-screen order across all groups, honouring collapse state,
    /// search text, the alive filter, and ping sort. This is the order the
    /// up/down arrow keys walk through.
    private var navigableServers: [ProxyConfig] {
        store.listSections(filter: listFilter).flatMap { section in
            section.isCollapsed ? [] : section.groups + section.servers
        }
    }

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

    /// Moves the selection up or down the visible list. Selecting a server while
    /// connected switches to it immediately (matching tap behaviour); while
    /// disconnected it just highlights, and Enter connects.
    private func moveSelection(by delta: Int) {
        let list = navigableServers
        guard !list.isEmpty else { return }
        let currentIdx = list.firstIndex { $0.id == store.selectedServerID }
        let nextIdx: Int
        if let currentIdx {
            nextIdx = min(max(currentIdx + delta, 0), list.count - 1)
        } else {
            // No selection yet: down picks the first, up picks the last.
            nextIdx = delta > 0 ? 0 : list.count - 1
        }
        let target = list[nextIdx].id
        store.select(target)
        keyboardScrollTargetID = target
    }

    /// Connects to the currently-selected server (Enter / Return).
    private func connectSelected() {
        if let s = store.server(withID: store.selectedServerID) {
            connection.connect(to: s)
        }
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
        .sheet(isPresented: $showAddSheet) { AddServerSheet().amoledSurface() }
        // Measure once on the first appearance, so the list carries latencies
        // without the user having to know a Test Ping button exists.
        .task {
            pinger.mode = store.settings.pingMode
            pinger.probeURL = store.settings.effectivePingURL
            pingAllIfUntested()
        }
        .task { await refreshHelperStaleness() }
        .task(id: shouldMonitorTraffic) {
            guard shouldMonitorTraffic else { return }
            await traffic.run()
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

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(width: 1, height: 14)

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

    private var visibleCountries: [String] {
        store.settings.autoTags && store.settings.showCountryChips ? store.filterCountries : []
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
            }
            Section(loc("Ping")) {
                Picker(loc("Ping mode"), selection: $store.settings.pingMode) {
                    ForEach(PingMode.allCases) { mode in
                        Text(loc(mode.title)).tag(mode)
                    }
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
            if !on { selectedCountries = []; selectedTags = [] }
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

    /// Measures every server, unless a measurement is already there or running.
    /// Both list filters are meaningless without one, so they ask for it rather
    /// than showing an empty list and leaving the user to guess why.
    private func pingAllIfUntested() {
        guard !pinger.hasResults, !pinger.isBusy else { return }
        pinger.test(store.allServers, tunActive: tunActive)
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
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ServerListView(filter: listFilter,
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
        .onKeyPress(.upArrow) { moveSelection(by: -1); return .handled }
        .onKeyPress(.downArrow) { moveSelection(by: 1); return .handled }
        .onKeyPress(.return) { connectSelected(); return .handled }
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

            Button { showAddSheet = true } label: {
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
            Button { showAddSheet = true } label: {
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
                    Task {
                        let hadPing = pinger.isBusy || pinger.hasResults
                        isRefreshing = true
                        await SubscriptionService.refreshAll(store)
                        isRefreshing = false
                        // A refresh can replace every node, so the latencies on
                        // screen now belong to servers that may be gone.
                        pinger.clear()
                        if hadPing {
                            pinger.test(store.allServers, tunActive: tunActive)
                        }
                    }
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
                        pinger.test(store.allServers, tunActive: tunActive)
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

    private func deleteSelected(_ ids: Set<UUID>) {
        var ids = ids
        if let active = connection.activeServerID { ids.remove(active) }
        store.deleteManualServers(ids: ids, undoManager: undoManager, action: loc("Delete Selected"))
        selectedForDeletion.removeAll()
        selectionMode = false
    }

    /// Bar shown in multi-select mode: select-all / delete-selected / cancel.
    private var deletionBar: some View {
        // The active server can't be deleted while connected.
        let activeID = connection.isConnected ? connection.activeServerID : nil
        let manualIDs = Set(store.subscriptions.filter(\.isManual)
            .flatMap { $0.servers.map(\.id) })
            .subtracting(activeID.map { [$0] } ?? [])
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
                if undoManager?.isUndoRegistrationEnabled == true {
                    deleteSelected(deletable)
                } else {
                    confirmDeletion = true
                }
            } label: {
                Label(loc("Delete Selected"), systemImage: "trash")
            }
            .buttonBorderShape(.capsule)
            .glassProminentButton().tint(.red)
            .disabled(deletable.isEmpty)
            .confirmationDialog(loc("Delete Selected"), isPresented: $confirmDeletion) {
                Button(loc("Delete"), role: .destructive) { deleteSelected(deletable) }
                Button(loc("Cancel"), role: .cancel) {}
            } message: {
                Text(String(format: loc("%d servers"), deletable.count))
            }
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

// MARK: - Compact window

/// A label that drops its title in the narrow window, where a row of five
/// titled buttons no longer fits. The title stays for VoiceOver.
private struct VeilLabelStyle: LabelStyle {
    var iconOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            Label(configuration)
                .labelStyle(.iconOnly)
                .font(.system(size: 13, weight: .medium))
                .imageScale(.medium)
                .frame(width: CompactLayout.toolbarIconWidth,
                       height: CompactLayout.toolbarIconHeight)
        } else {
            Label(configuration).labelStyle(.titleAndIcon)
        }
    }
}

/// Where the window turns narrow.
enum CompactLayout {
    /// Narrower than this and the header stacks, the toolbar drops its titles
    /// and the filter chips move into the view menu.
    static let threshold: CGFloat = 560
    static let minimumWidth: CGFloat = 360
    static let toolbarIconWidth: CGFloat = 18
    static let toolbarIconHeight: CGFloat = 16
}

extension EnvironmentValues {
    /// True while the main window is narrower than `CompactLayout.threshold`.
    @Entry var compactLayout: Bool = false
}

// MARK: - Header (status + connect)

/// Elevated neutral status card directly below the seamless titlebar — no
/// divider lines and no coloured background tint.
private struct ConnectionHeader: View {
    @Environment(\.compactLayout) private var compact
    @Environment(\.isAMOLED) private var isAMOLED
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(Loc.self) private var loc

    @State private var connectingPulse = false

    private static let connectedEmerald = Color(red: 0.204, green: 0.780, blue: 0.482)

    private var statusTitleColor: Color {
        switch connection.state {
        case .connected:    return .primary
        case .connecting:   return .orange
        case .failed:       return .red
        case .disconnected: return .secondary
        }
    }

    var body: some View {
        let selected = store.server(withID: store.selectedServerID)
        // The narrow window has no room for status, mode and button on one
        // line, so the controls drop to a row of their own.
        return Group {
            if compact {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) { status(selected: selected); Spacer(minLength: 0) }
                    HStack(spacing: 10) {
                        modePicker
                        Spacer(minLength: 0)
                        connectButton(selected: selected)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    status(selected: selected)
                    Spacer(minLength: 8)
                    modePicker
                    connectButton(selected: selected)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isAMOLED ? Color.white.opacity(0.055) : Color.primary.opacity(0.045))
                WindowDragArea()
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isAMOLED ? Color.white.opacity(0.11) : Color.primary.opacity(0.08),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
        )
        .shadow(color: isAMOLED ? .clear : .black.opacity(0.06), radius: 6, y: 2)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .animation(.snappy(duration: 0.26), value: connection.state)
        .onChange(of: connection.state == .connecting, initial: true) { _, isConnecting in
            if isConnecting {
                connectingPulse = false
                withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                    connectingPulse = true
                }
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    connectingPulse = false
                }
            }
        }
    }

    private var shieldSymbolName: String {
        switch connection.state {
        case .connected:    return "shield.lefthalf.filled"
        case .connecting:   return "shield"
        case .disconnected, .failed: return "shield.slash"
        }
    }

    @ViewBuilder
    private func status(selected: ProxyConfig?) -> some View {
        ZStack {
            if connection.state == .connecting {
                Circle()
                    .stroke(Color.orange.opacity(connectingPulse ? 0.0 : 0.45), lineWidth: 1.5)
                    .frame(width: 42, height: 42)
                    .scaleEffect(connectingPulse ? 1.28 : 0.96)
            }
            Circle()
                .fill(statusColor.opacity(connection.isConnected ? 0.14 : 0.12))
                .frame(width: 42, height: 42)
                .overlay(
                    Circle()
                        .strokeBorder(statusColor.opacity(connection.isConnected ? 0.32 : 0.16), lineWidth: 0.75)
                )
            Image(systemName: shieldSymbolName)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(statusColor)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: connection.state == .connecting)
        }
        VStack(alignment: .leading, spacing: 2) {
            Text(statusLabel)
                .font(.headline)
                .foregroundStyle(statusTitleColor)
                .lineLimit(1)
            if connection.isConnected {
                HStack(spacing: 0) {
                    Text(verbatim: "\(connection.activeServerName) · ")
                    // Drawn by the system from the start date: no app
                    // timer, no redraw of anything else once a second.
                    if let since = connection.connectedSince {
                        Text(since, style: .timer).monospacedDigit()
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1)
            } else if let selected {
                Text(selected.name)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(loc("Select a server")).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var modePicker: some View {
        @Bindable var conn = connection
        return ModeGlassSwitch(
            mode: $conn.mode,
            isDisabled: connection.isConnected || connection.state == .connecting
        ) { newMode in
            store.settings.mode = newMode
            store.save()
        }
        .help(connection.mode.subtitle)
    }

    @ViewBuilder
    private func connectButton(selected: ProxyConfig?) -> some View {
        let isActive = connection.isConnected || connection.state == .connecting
        Button(role: isActive ? .destructive : nil) {
            withAnimation(.snappy(duration: 0.26)) {
                if isActive {
                    connection.disconnect()
                } else if let s = selected {
                    connection.connect(to: s)
                }
            }
        } label: {
            HStack(spacing: 6) {
                if connection.state == .connecting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: isActive ? "stop.fill" : "bolt.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(isActive ? loc("Disconnect") : loc("Connect"))
            }
            .frame(minWidth: 96)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .glassProminentButton()
        .tint(isActive ? .red : .accentColor)
        .disabled(!isActive && selected == nil)
        .animation(.snappy(duration: 0.24), value: connection.state)
    }

    /// The connection state, translated. `failed` carries the core's own
    /// message, which is not ours to translate, so only the label around it is.
    private var statusLabel: String {
        switch connection.state {
        case .disconnected:  return loc("Disconnected")
        case .connecting:    return loc("Connecting…")
        case .connected:     return loc("Connected")
        case .failed(let m): return "\(loc("Failed")): \(loc(m))"
        }
    }

    private var statusColor: Color {
        switch connection.state {
        case .connected:    return Self.connectedEmerald
        case .connecting:   return .orange
        case .failed:       return .red
        case .disconnected: return .secondary
        }
    }
}

/// The log pane, fed from the connection.
///
/// Also tells the connection when it is on screen: in TUN mode the core's log
/// lives with the root helper and is fetched over XPC, which is only worth
/// doing while someone is reading it.
private struct ConnectionLogPane: View {
    @Environment(ConnectionManager.self) private var connection
    @Environment(ServerStore.self) private var store
    var maxHeight: Double = 520

    var body: some View {
        LogPane(text: connection.logs,
                height: store.settings.logPaneHeight,
                maxHeight: maxHeight,
                onHeightCommit: { height in
                    store.settings.logPaneHeight = height
                    store.save()
                })
    }
}

// MARK: - Subscription group (collapsible)

// MARK: - Server row

struct ServerRow: View {
    @Environment(Loc.self) private var loc
    @Environment(\.compactLayout) private var compact
    let server: ProxyConfig
    let isSelected: Bool
    let isActive: Bool
    let latency: Int??     // outer nil = untested; inner nil = unreachable
    let isTesting: Bool
    var pingMode: PingMode = .proxyGet
    /// What the user attached to this node, if anything.
    var annotation = NodeAnnotation()
    /// Whether the row also shows the tags read out of the node's own name.
    var autoTags = false

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                if isActive {
                    Circle()
                        .fill(Color.green.opacity(0.28))
                        .frame(width: 12, height: 12)
                }
                Circle()
                    .fill(isActive ? Color.green : Color.secondary.opacity(0.32))
                    .frame(width: isActive ? 7 : 6, height: isActive ? 7 : 6)
            }
            .frame(width: 12)

            if annotation.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }

            Text(server.name)
                .font(.system(size: 13, weight: isActive || isSelected ? .medium : .regular))
                .foregroundStyle(annotation.hidden ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .truncationMode(.tail)
                .layoutPriority(1)

            // The user's own labels are drawn in the accent colour; the ones
            // read out of the name are plainer, because they are a reading
            // rather than a decision. Only the first few fit on a row, and in
            // compact mode they stay hidden so the server name stays readable.
            if !compact {
                ForEach(Array(AutoTags.all(for: server, annotation: annotation,
                                           derived: autoTags).prefix(3)),
                        id: \.self) { tag in
                    let isOwn = annotation.tags.contains(tag)
                    Text(tag)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isOwn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                        .background(Capsule().fill(isOwn
                                                   ? Color.accentColor.opacity(0.16)
                                                   : Color.primary.opacity(0.06)))
                }
            }
            if server.isBalancer {
                Text(verbatim: "\((server.alternates?.count ?? 0) + 1)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.07), in: Capsule())
            }
            Spacer(minLength: 8)
            let hasTarget = server.hasProbeTarget
            if hasTarget {
                latencyBadge
                    .frame(minWidth: 50, alignment: .trailing)
            }
            // The panel's own line about the server replaces the protocol
            // name, as it does in the clients Remnawave wrote it for.
            if !compact {
                if let description = server.serverDescription {
                    Text(description)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .help(Text(verbatim: hasTarget ? "\(description) · \(server.proto.rawValue.uppercased())" : description))
                } else if hasTarget {
                    Text(server.proto.rawValue.uppercased())
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .frame(minWidth: 56)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                }
            }
            if isActive {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.green)
            }
        }
        // Wrapping badges changes row heights and shifts the lazy list's
        // estimated scroll position while the window is being resized.
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(rowBackground)
        }
        .overlay {
            if isActive {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.24), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 6)
        .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isActive {
            return Color.green.opacity(isHovered ? 0.16 : 0.11)
        }
        if isSelected {
            return Color.accentColor.opacity(isHovered ? 0.19 : 0.14)
        }
        return isHovered ? Color.primary.opacity(0.055) : .clear
    }

    @ViewBuilder
    private var latencyBadge: some View {
        if isTesting {
            ProgressView().controlSize(.mini)
        } else if let outer = latency {
            if let ms = outer {
                Text(verbatim: "\(ms) ms")
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(latencyColor(ms))
            } else {
                Text(loc("timeout"))
                    .font(.caption2).foregroundStyle(.red)
            }
        }
    }

    private func latencyColor(_ ms: Int) -> Color {
        switch pingMode.latencyBand(for: ms) {
        case .fast:     return .green
        case .moderate: return .orange
        case .slow:     return .red
        }
    }
}

// MARK: - Compact log pane

struct LogPane: View {
    @Environment(Loc.self) private var loc
    let text: String
    let height: Double
    var maxHeight: Double = 520
    var onHeightCommit: ((Double) -> Void)? = nil
    @GestureState private var dragOffset: CGFloat = 0

    private func clamped(_ proposed: Double) -> Double {
        min(AppSettings.clampedLogHeight(proposed), max(96, maxHeight))
    }

    var body: some View {
        VStack(spacing: 0) {
            grabber
            LogPaneContent(text: text).equatable()
        }
        .logPaneBackground()
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .frame(height: clamped(height - Double(dragOffset)))
    }

    private var grabber: some View {
        Capsule()
            .fill(Color.secondary.opacity(dragOffset == 0 ? 0.28 : 0.6))
            .frame(width: 34, height: 3.5)
            .frame(maxWidth: .infinity)
            .padding(.top, 5)
            .padding(.bottom, 3)
            .contentShape(Rectangle())
            .gesture(
                // The grabber moves with the pane, so its own coordinates
                // cannot measure how far the pointer has moved.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($dragOffset) { value, offset, _ in
                        offset = value.translation.height
                    }
                    .onEnded { value in
                        onHeightCommit?(clamped(height - Double(value.translation.height)))
                    }
            )
            .background { ResizeCursor().allowsHitTesting(false) }
            .help(loc("Drag to resize"))
    }
}

/// AppKit removes the cursor rect with the view, even when the pointer
/// never exits the grabber before its window or log pane disappears.
private struct ResizeCursor: NSViewRepresentable {
    /// Installs the resize cursor only over the grabber.
    final class CursorView: NSView {
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeUpDown)
        }
    }

    func makeNSView(context: Context) -> CursorView { CursorView() }
    func updateNSView(_ nsView: CursorView, context: Context) {}
}

/// Keeps the text view stable when unrelated connection state changes.
private struct LogPaneContent: View, Equatable {
    @Environment(ConnectionManager.self) private var connection

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.text == rhs.text }

    @Environment(Loc.self) private var loc
    @Environment(\.compactLayout) private var compact
    let text: String

    /// What is typed in the search box, and the severity floor.
    @State private var query = ""
    @State private var minimum: LogLevel = .none
    @State private var copied = false
    private var shown: String {
        LogFilter.apply(text, query: query, minimum: minimum)
    }

    private var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty || minimum != .none
    }

    /// Lines in `text`, counted without splitting it into a copy of itself.
    private func count(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let newlines = text.utf8.reduce(0) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
        return text.utf8.last == UInt8(ascii: "\n") ? newlines : newlines + 1
    }

    var body: some View {
        let body = shown
        return VStack(spacing: 0) {
            // Header toolbar: one row in wide mode, two compact rows in narrow mode.
            Group {
                if compact {
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            logTitle(shownBody: body)
                            Spacer(minLength: 4)
                            logActions(shownBody: body)
                        }
                        HStack(spacing: 6) {
                            filterField
                                .frame(maxWidth: .infinity)
                            levelPicker
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        logTitle(shownBody: body)
                        Spacer(minLength: 6)
                        filterField
                            .frame(width: 146)
                        levelPicker
                        logActions(shownBody: body)
                    }
                }
            }
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, 6)
            .logHeaderBackground()

            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 0.5)

            // Scrollable monospaced body. An AppKit text view rather than a
            // SwiftUI `Text`: the log is thousands of lines, and `Text` laid
            // all of them out again — and animated a scroll — on every flush.
            LogTextView(text: body.isEmpty
                        ? (isFiltering ? loc("Nothing matches this filter.")
                                       : loc("No logs yet."))
                        : body,
                        isPlaceholder: body.isEmpty)
        }
    }

    @ViewBuilder
    private func logTitle(shownBody: String) -> some View {
        Image(systemName: "terminal")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
        Text(loc("Logs"))
            .font(.system(size: 12, weight: .semibold))
        // While a filter is on, both numbers: how much is on screen
        // and how much the core actually wrote.
        Text(verbatim: isFiltering ? "\(count(shownBody))/\(count(text))"
                                   : "\(count(text))")
            .font(.system(size: 10, weight: .medium)).monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
    }

    private var filterField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField(loc("Filter"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc("Clear"))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private var levelPicker: some View {
        Picker(selection: $minimum) {
            Text(loc("All levels")).tag(LogLevel.none)
            ForEach(LogLevel.allCases.filter { $0 != .none }) { level in
                Text(loc(level.title)).tag(level)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
        .pickerStyle(.menu).labelsHidden().controlSize(.small)
        .frame(width: 96)
    }

    @ViewBuilder
    private func logActions(shownBody: String) -> some View {
        LogHeaderIconButton(
            systemImage: copied ? "checkmark" : "doc.on.doc",
            title: loc("Copy all logs"),
            tint: copied ? .green : nil,
            isDisabled: text.isEmpty
        ) {
            NSPasteboard.general.clearContents()
            // What the eye sees: copying a thousand hidden lines is
            // not what the button under a filtered pane means.
            NSPasteboard.general.setString(shownBody, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        }

        LogHeaderIconButton(
            systemImage: "trash",
            title: loc("Clear logs"),
            isDisabled: text.isEmpty
        ) {
            connection.clearLogs()
        }
    }
}

private struct LogHeaderIconButton: View {
    let systemImage: String
    let title: String
    var tint: Color? = nil
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint ?? (isHovered ? Color.primary : Color.secondary))
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered && !isDisabled ? Color.primary.opacity(0.09) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.35 : 1)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Read-only, selectable, monospaced log text.
///
/// New output that extends what is already shown is appended rather than
/// replacing the whole text, which keeps a selection alive while the core is
/// still printing. It follows the end only when the reader was already there,
/// so scrolling back to read an error is not undone by the next line.
private struct LogTextView: NSViewRepresentable {
    let text: String
    var isPlaceholder = false

    final class Coordinator {
        var shown = ""
        var placeholder = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.drawsBackground = false
            textView.textContainerInset = NSSize(width: 6, height: 8)
            textView.isAutomaticLinkDetectionEnabled = false
            textView.layoutManager?.allowsNonContiguousLayout = true
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView,
              let storage = textView.textStorage else { return }
        let state = context.coordinator
        guard state.shown != text || state.placeholder != isPlaceholder else { return }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: isPlaceholder ? NSColor.secondaryLabelColor : NSColor.labelColor
        ]
        let visible = scroll.contentView.bounds
        let wasAtBottom = visible.maxY >= textView.frame.height - 24

        if !isPlaceholder, !state.placeholder, !state.shown.isEmpty,
           text.utf8.starts(with: state.shown.utf8) {
            let added = String(decoding: text.utf8.dropFirst(state.shown.utf8.count), as: UTF8.self)
            storage.append(NSAttributedString(string: added, attributes: attributes))
        } else {
            storage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
        }
        state.shown = text
        state.placeholder = isPlaceholder
        if wasAtBottom { textView.scrollToEndOfDocument(nil) }
    }
}

private struct LogPaneBackgroundModifier: ViewModifier {
    @Environment(\.isAMOLED) private var isAMOLED

    func body(content: Content) -> some View {
        if isAMOLED {
            content.background(Color(red: 0.03, green: 0.03, blue: 0.03))
        } else if #available(macOS 26.0, *) {
            content.background(.regularMaterial)
        } else {
            content.background(Color(nsColor: .textBackgroundColor))
        }
    }
}

private struct LogHeaderBackgroundModifier: ViewModifier {
    @Environment(\.isAMOLED) private var isAMOLED

    func body(content: Content) -> some View {
        if isAMOLED {
            content.background(Color(red: 0.06, green: 0.06, blue: 0.06))
        } else if #available(macOS 26.0, *) {
            content.background(.thinMaterial)
        } else {
            content.background(Color.primary.opacity(0.05))
        }
    }
}

extension View {
    /// Glass material behind the log panel on macOS 26+, with a solid
    /// text-background fallback on earlier systems and near-black in AMOLED.
    func logPaneBackground() -> some View {
        modifier(LogPaneBackgroundModifier())
    }

    /// Slightly tinted header strip so the toolbar reads above the body.
    func logHeaderBackground() -> some View {
        modifier(LogHeaderBackgroundModifier())
    }
}

// MARK: - Liquid Glass styling (macOS 26+) with graceful fallback

extension View {
    /// Applies the Liquid Glass button style on macOS 26+, falling back to the
    /// bordered style on earlier releases so the app still builds and runs on
    /// the .macOS(.v14) deployment target.
    @ViewBuilder
    func glassButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    /// Prominent Liquid Glass variant for primary actions (e.g. Connect).
    @ViewBuilder
    func glassProminentButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    /// Liquid Glass toggle (a button-style toggle that picks up the glass
    /// material when selected on macOS 26+), with a bordered-button fallback.
    @ViewBuilder
    func glassToggle() -> some View {
        if #available(macOS 26.0, *) {
            self.toggleStyle(.button).buttonStyle(.glass)
        } else {
            self.toggleStyle(.button)
        }
    }

    /// Floating Liquid Glass capsule container for grouped dock controls.
    @ViewBuilder
    func dockCapsule() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
    }

    /// Accent-tinted Liquid Glass capsule for the primary dock button.
    @ViewBuilder
    func dockPrimaryCapsule() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.tint(.accentColor).interactive(), in: Capsule(style: .continuous))
        } else {
            self
                .background(Color.accentColor, in: Capsule(style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
    }
}

/// Center dock pill: shows live network throughput (↓ / ↑) while connected,
/// and total / alive server counts while disconnected. Isolated in its own
/// view so the 1-second traffic tick never redraws the server list.
private struct DockStatusPill: View {
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(PingTester.self) private var pinger
    @Environment(Loc.self) private var loc

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let traffic: TrafficMonitor

    private static let emerald = Color(red: 0.204, green: 0.780, blue: 0.482)

    private var totalServers: Int { store.allServers.count }

    private var aliveServers: Int {
        store.allServers.reduce(into: 0) { count, server in
            if let outer = pinger.latency(for: server.id), outer != nil {
                count += 1
            }
        }
    }

    var body: some View {
        Group {
            if connection.isConnected {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Self.emerald)
                        Text(Self.formatRate(traffic.rxPerSec))
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.primary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .frame(minWidth: 58, alignment: .leading)
                    }

                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 1, height: 12)

                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                        Text(Self.formatRate(traffic.txPerSec))
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .frame(minWidth: 58, alignment: .leading)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .dockCapsule()
                .transition(.opacity)
            } else if totalServers > 0 {
                HStack(spacing: 7) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(String(format: loc("%d servers"), totalServers))
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)

                    if pinger.hasResults {
                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 1, height: 12)
                        HStack(spacing: 4) {
                            Circle()
                                .fill(aliveServers > 0 ? Self.emerald : Color.red)
                                .frame(width: 6, height: 6)
                            Text(verbatim: "\(aliveServers)")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.primary)
                        }
                        .help(loc("Alive"))
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .dockCapsule()
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: connection.isConnected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: traffic.rxPerSec)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: traffic.txPerSec)
    }

    private static func formatRate(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 100 {
            return "0 KB/s"
        } else if bytesPerSec < 1024 * 1024 {
            return String(format: "%.0f KB/s", bytesPerSec / 1024)
        } else {
            return String(format: "%.1f MB/s", bytesPerSec / (1024 * 1024))
        }
    }
}

/// Tactile icon button that lives inside a grouped floating glass capsule.
private struct DockIconButton: View {
    let systemImage: String
    let title: String
    var isActive: Bool = false
    var isBusy: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Group {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 13.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                }
            }
            .frame(width: 30, height: 26)
            .background {
                if isActive {
                    Capsule(style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                } else if isHovered && !isDisabled {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.1))
                }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Reports whether the hosting `NSWindow` is currently visible on screen
/// (not closed, minimized, hidden via Cmd+H, on another Space, or occluded).
private struct WindowVisibilityObserver: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onChange = onChange
    }

    /// Follows the hosting window as SwiftUI moves or detaches this view.
    final class ObserverView: NSView {
        var onChange: ((Bool) -> Void)?
        nonisolated(unsafe) private var token: NSObjectProtocol?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil, let token {
                NotificationCenter.default.removeObserver(token)
                self.token = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let token {
                NotificationCenter.default.removeObserver(token)
                self.token = nil
            }
            guard let window else {
                onChange?(false)
                return
            }
            onChange?(window.occlusionState.contains(.visible))
            token = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    self?.onChange?(window?.occlusionState.contains(.visible) ?? false)
                }
            }
        }

        deinit {
            if let token {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }
}

// MARK: - Draggable Liquid Glass mode switch (Proxy / TUN)

/// A two-position switch styled with Liquid Glass. The glass thumb can be
/// tapped on either side or grabbed and dragged across to flip between System
/// Proxy and TUN. Falls back to a plain segmented look on pre-macOS 26.
private struct ModeGlassSwitch: View {
    @Environment(\.isAMOLED) private var isAMOLED
    @Binding var mode: TunnelMode
    var isDisabled: Bool
    var onChange: (TunnelMode) -> Void

    /// Live horizontal offset of the thumb while dragging (nil = snapped).
    @State private var dragX: CGFloat? = nil

    private let labels: [(TunnelMode, String)] = [
        (.systemProxy, "Proxy"), (.tun, "TUN"),
    ]
    private let height: CGFloat = 32
    private let segWidth: CGFloat = 66
    private let thumbInset: CGFloat = 3

    private var trackWidth: CGFloat { segWidth * 2 }
    private var thumbWidth: CGFloat { segWidth - 2 * thumbInset }
    private var selectedIndex: Int { mode == .systemProxy ? 0 : 1 }

    var body: some View {
        ZStack(alignment: .leading) {
            // Track.
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.08))

            // Sliding glass thumb.
            thumb
                .frame(width: thumbWidth, height: height - 2 * thumbInset)
                .offset(x: thumbOffset)

            // Labels on top.
            HStack(spacing: 0) {
                ForEach(Array(labels.enumerated()), id: \.offset) { idx, item in
                    Text(item.1)
                        .font(.system(size: 12, weight: idx == selectedIndex ? .semibold : .regular))
                        .foregroundStyle(idx == selectedIndex ? Color.primary : .secondary)
                        .frame(width: segWidth, height: height)
                        .contentShape(Rectangle())
                        .onTapGesture { select(labels[idx].0) }
                }
            }
        }
        .frame(width: trackWidth, height: height)
        .clipShape(Capsule(style: .continuous))
        .animation(dragX == nil ? .spring(response: 0.28, dampingFraction: 0.78) : nil,
                   value: thumbOffset)
        .opacity(isDisabled ? 0.5 : 1)
        .allowsHitTesting(!isDisabled)
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { v in
                    // Centre the thumb under the finger, clamped to the track.
                    let leadingEdge = v.location.x - thumbWidth / 2
                    dragX = min(max(leadingEdge, thumbInset), trackWidth - thumbWidth - thumbInset)
                }
                .onEnded { v in
                    let target: TunnelMode = v.location.x > trackWidth / 2 ? .tun : .systemProxy
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                        dragX = nil
                        select(target)
                    }
                }
        )
    }

    /// Where the thumb sits: follows the finger mid-drag, else snaps to segment.
    private var thumbOffset: CGFloat {
        if let dragX { return dragX }
        return CGFloat(selectedIndex) * segWidth + thumbInset
    }

    @ViewBuilder
    private var thumb: some View {
        if #available(macOS 26.0, *) {
            Capsule(style: .continuous)
                .fill(.clear)
                .glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
        } else {
            Capsule(style: .continuous)
                .fill(isAMOLED ? Color.white.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
        }
    }

    private func select(_ newMode: TunnelMode) {
        guard newMode != mode else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
            mode = newMode
        }
        onChange(newMode)
    }
}

// MARK: - Window drag area

/// Lets the user drag the window from any non-interactive region of the header,
/// and double-click to zoom/minimize according to system preference.
private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
                if action == "Minimize" {
                    window?.miniaturize(nil)
                } else if action == "Maximize" {
                    window?.zoom(nil)
                }
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}
