import SwiftUI
import ServiceManagement
import UserNotifications
import AppKit

/// App settings: tunnel mode, appearance, updates, routing, ports, privacy.
///
/// This is a window of its own rather than a sheet. A sheet is sized by its
/// content and happily grows past the edges of the window it is attached to,
/// which is exactly what a long settings form does; a window is resizable,
/// scrolls, and remembers where it was.
struct SettingsView: View {
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(UpdateChecker.self) private var updater
    @Environment(PingTester.self) private var pinger
    @Environment(ControlServer.self) private var control
    @Environment(Loc.self) private var loc
    @Environment(\.openWindow) private var openWindow

    // Asking the helper whether it is there is an XPC round trip, so the view
    // starts pessimistic and refreshes off the main thread.
    @State private var helperInstalled = false
    /// Files are in place but the daemon refuses this build: the client is
    /// pinned by code hash, and that hash changes on every app update.
    @State private var helperStale = false
    @State private var helperBusy = false
    @State private var helperError: String?
    @State private var loginStatus = LoginItem.status
    @State private var loginFailed = false
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var confirmResetSettings = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var hwidCopied = false
    /// The identifier on screen. `DeviceID` is a static store SwiftUI cannot
    /// observe, so the view keeps its own copy and updates it on every change.
    @State private var hwid = DeviceID.hwid
    /// What is typed into the manual field, empty unless it is being edited.
    @State private var hwidDraft = ""
    @State private var editingHwid = false
    @State private var confirmRegenerateHwid = false
    @State private var yggPeersDraft = ""

    /// Sections, one per toolbar tab. A single scrolling form of everything is
    /// what made this window taller than the screen in the first place.
    enum Pane: String, CaseIterable, Identifiable {
        case general, tunnel, subscriptions, advanced
        case rules, groups, dns

        var id: String { rawValue }

        /// The routing pane this stands for, when it is one. Routing used to
        /// be a window of its own reached from a button in here, which meant
        /// two windows, two tab strips and a settings tab whose only content
        /// was a link to the other window.
        var routing: RoutingSheet.Tab? {
            switch self {
            case .rules:    return .rules
            case .groups:   return .groups
            case .dns:      return .dns
            default:        return nil
            }
        }

        var title: String {
            switch self {
            case .general:       return "General"
            case .tunnel:        return "Tunnel"
            case .subscriptions: return "Subscriptions"
            case .advanced:      return "Advanced"
            case .rules:         return "Rules"
            case .groups:        return "Groups"
            case .dns:           return "DNS"
            }
        }

        var icon: String {
            switch self {
            case .general:       return "gearshape"
            case .tunnel:        return "shield.lefthalf.filled"
            case .subscriptions: return "arrow.down.circle"
            case .advanced:      return "wrench.and.screwdriver"
            case .rules:         return "arrow.triangle.branch"
            case .groups:        return "square.stack.3d.up"
            case .dns:           return "globe"
            }
        }

        static let app: [Pane] = [.general, .tunnel, .subscriptions, .advanced]
        static let routingPanes: [Pane] = [.rules, .groups, .dns]
    }

    @State private var pane: Pane = .general
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        // A sidebar rather than a strip of tabs: nine panes do not fit on a
        // titlebar, and the routing ones used to live in a second window
        // reached by a button, which is one window and one tab strip more than
        // the settings of one app need.
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $pane) {
                Section {
                    ForEach(Pane.app) { item in row(item) }
                }
                Section(loc("Routing")) {
                    ForEach(Pane.routingPanes) { item in row(item) }
                }
            }
            .amoledScrollBackground()
            .navigationSplitViewColumnWidth(200)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(loc(pane.title))
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                }
            }
        }
        .frame(minWidth: 740, idealWidth: 860,
               minHeight: 460, idealHeight: 660)
        .onChange(of: store.requestedSettingsPane, initial: true) { _, requested in
            guard let requested else { return }
            switch requested {
            case .general: pane = .general
            case .tunnel: pane = .tunnel
            case .rules: pane = .rules
            case .groups: pane = .groups
            }
            store.requestedSettingsPane = nil
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                refreshLoginStatus()
                Task { notificationStatus = await NotificationManager.authorizationStatus() }
            }
        }
        .task {
            await refreshHelperStatus()
            notificationStatus = await NotificationManager.authorizationStatus()
            yggPeersDraft = store.settings.yggdrasil.peers.joined(separator: "\n")
        }
        .onChange(of: store.settings.yggdrasil.peers) { _, peers in
            let joined = peers.joined(separator: "\n")
            if yggPeersDraft != joined {
                yggPeersDraft = joined
            }
        }
        .confirmationDialog(loc("Reset all settings to defaults?"),
                            isPresented: $confirmResetSettings) {
            Button(loc("Reset settings"), role: .destructive) { resetSettings() }
            Button(loc("Cancel"), role: .cancel) {}
        } message: {
            Text(loc("Your subscriptions and servers will be kept."))
        }
    }

    private func row(_ item: Pane) -> some View {
        Label(loc(item.title), systemImage: item.icon).tag(item)
    }

    private func refreshLoginStatus() {
        loginStatus = LoginItem.status
        let enabled = loginStatus == .enabled
        if store.settings.launchAtLogin != enabled {
            store.settings.launchAtLogin = enabled
            store.save()
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let routing = pane.routing {
            RoutingSheet(pane: routing)
        } else {
            Form {
                switch pane {
                case .general:       generalSections
                case .tunnel:        tunnelSections
                case .subscriptions: subscriptionSections
                default:             advancedSections
                }
            }
            .formStyle(.grouped)
            .amoledScrollBackground()
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: - General

    @ViewBuilder
    private var generalSections: some View {
        @Bindable var store = store
        @Bindable var updater = updater

        Section(loc("Appearance")) {
            LabeledContent(loc("Theme")) {
                GlassSegmentedControl(
                    selection: Binding(
                        get: { store.settings.appearance },
                        set: { newValue in
                            guard newValue != store.settings.appearance else { return }
                            WindowCrossfade.dissolve {
                                newValue.applyToApp()
                                store.settings.appearance = newValue
                            }
                            Task { @MainActor in store.save() }
                        }
                    ),
                    options: AppAppearance.allCases.map { .init(value: $0, title: loc($0.title)) }
                )
            }

            Picker(loc("Language"), selection: Binding(
                get: { store.settings.language },
                set: { newLang in
                    guard newLang != store.settings.language else { return }
                    WindowCrossfade.run(duration: 0.22) {
                        store.settings.language = newLang
                        loc.language = newLang
                    }
                    Task { @MainActor in store.save() }
                }
            )) {
                ForEach(AppLanguage.allCases) { l in
                    Text(l == .system ? loc("System") : l.displayName).tag(l)
                }
            }
        }

        Section(loc("Server list")) {
            LabeledContent(loc("Interface")) {
                GlassSegmentedControl(
                    selection: Binding(
                        get: { store.settings.experienceMode },
                        set: { mode in
                            store.settings.applyExperienceMode(mode)
                            store.save()
                        }
                    ),
                    options: ExperienceMode.allCases.map { .init(value: $0, title: loc($0.title)) }
                )
            }
            Text(loc(store.settings.experienceMode.subtitle))
                .font(.caption).foregroundStyle(.secondary)

            Toggle(isOn: $store.settings.autoTags) {
                HintLabel(loc("Tag servers from their names"), loc("Reads the country, the protocol and words a provider uses — Premium, Trial, Game — out of each node's name and shows them as tags beside the ones you attach yourself. They also filter and group. Off by default, because they are guesses about someone else's naming."))
            }
            .onChange(of: store.settings.autoTags) { _, _ in store.save() }

            if store.settings.autoTags || !store.exitCountries.isEmpty {
                Toggle(isOn: $store.settings.showCountryChips) {
                    HintLabel(loc("Show country filter chips"), loc("Shows parsed countries as filter chips above the server list."))
                }
                .onChange(of: store.settings.showCountryChips) { _, _ in store.save() }
            }

            if !store.allServers.isEmpty {
                LabeledContent {
                    Button(pinger.isDetectingCountries
                           ? loc("Stop checking exit countries")
                           : loc("Check exit countries")) {
                        if pinger.isDetectingCountries {
                            pinger.cancelCountryDetection()
                        } else {
                            pinger.detectCountries(store.allServers, tunActive: connection.tunActive) { detected in
                                store.recordExitCountries(detected)
                            }
                        }
                    }
                    .glassButton()
                    .controlSize(.small)
                } label: {
                    HintLabel(loc("Exit countries"), loc("Checks the real exit country of every server through Veil Core and caches it locally."))
                }
            }

            Toggle(isOn: $store.settings.showSourcesTab) {
                HintLabel(loc("Show the Sources tab"), loc("The page that says where the servers came from, what each source returned and what it could not use. Hide it once your subscriptions are set up; everything on it stays available here."))
            }
            .onChange(of: store.settings.showSourcesTab) { _, _ in store.save() }
        }

        Section(loc("Ping")) {
            Picker(selection: $store.settings.pingMode) {
                ForEach(PingMode.allCases) { mode in Text(loc(mode.title)).tag(mode) }
            } label: {
                HintLabel(loc("Ping mode"), loc("TCP and ICMP time the way to the server itself. Proxy HEAD and Proxy GET send a request through the server and time the answer, which also catches a node that accepts connections but carries nothing."))
            }
            .onChange(of: store.settings.pingMode) { _, mode in
                pinger.mode = mode
                pinger.clear()
                store.save()
            }
            Text(loc(store.settings.pingMode.detail))
                .font(.caption).foregroundStyle(.secondary)
            if store.settings.pingMode.usesProxy {
                TextField(loc("Test URL"), text: $store.settings.pingURL,
                          prompt: Text(verbatim: PingMode.defaultURL))
                    .multilineTextAlignment(.trailing)
                    .onSubmit {
                        pinger.probeURL = store.settings.effectivePingURL
                        store.save()
                    }
                    .onChange(of: store.settings.pingURL) { _, _ in
                        pinger.probeURL = store.settings.effectivePingURL
                        store.save()
                    }
            }
            Toggle(isOn: $store.settings.detectExitCountryOnPing) {
                HintLabel(loc("Detect exit countries on ping"), loc("Automatically checks the real exit country of reachable servers after pinging and shows its flag on each row."))
            }
            .onChange(of: store.settings.detectExitCountryOnPing) { _, _ in store.save() }
        }

        Section(loc("Window")) {
            Toggle(store.settings.showMenuBarIcon ? loc("Close button hides to menu bar")
                                                : loc("Keep running after closing the window"),
                   isOn: Binding(
                       get: { store.settings.closeToTray || store.settings.hideDockIcon },
                       set: { store.settings.closeToTray = $0; store.save() }
                   ))
                .disabled(store.settings.hideDockIcon)
            Toggle(isOn: $store.settings.showMenuBarIcon) {
                HintLabel(loc("Show the menu bar icon"), loc("Required when the Dock icon is hidden."))
            }
            .disabled(store.settings.hideDockIcon)
            .onChange(of: store.settings.showMenuBarIcon) { _, _ in store.save() }
            Toggle(isOn: $store.settings.hideDockIcon) {
                HintLabel(loc("Hide the Dock icon"), loc("Runs Veil from the menu bar alone: no Dock tile, no ⌘-Tab entry, no menus at the top of the screen. The window stays reachable through Open Window in the menu bar item, and the app keeps running when you close it."))
            }
            .disabled(!store.settings.showMenuBarIcon)
            .onChange(of: store.settings.hideDockIcon) { _, on in
                DockIcon.setHidden(on)
                store.save()
            }
            Toggle(loc("Launch at login"), isOn: Binding(
                get: { loginStatus == .enabled },
                set: { enabled in
                    loginFailed = !LoginItem.setEnabled(enabled)
                    refreshLoginStatus()
                }
            ))
            if loginStatus == .requiresApproval {
                Button(loc("Approve in Login Items…")) { LoginItem.openSettings() }
            } else if loginFailed {
                Text(loc("Could not change the login item.")).foregroundStyle(.red)
            }
            Toggle(loc("Auto-connect on launch"), isOn: $store.settings.autoConnectOnLaunch)
                .onChange(of: store.settings.autoConnectOnLaunch) { _, _ in store.save() }
            Toggle(loc("Notify on connect / disconnect"), isOn: $store.settings.notifyOnConnect)
                .onChange(of: store.settings.notifyOnConnect) { _, on in
                    connection.notifyOnConnect = on
                    if on {
                        NotificationManager.requestAuthorization {
                            Task { @MainActor in
                                notificationStatus = await NotificationManager.authorizationStatus()
                            }
                        }
                    }
                    store.save()
                }
            if store.settings.notifyOnConnect && notificationStatus == .denied {
                HStack {
                    Text(loc("Notifications are blocked in System Settings."))
                        .font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button(loc("Open Notification Settings…")) {
                        NotificationManager.openSettings()
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .controlSize(.small)
                }
            }
            Picker(selection: $store.settings.balancerStrategy) {
                ForEach(BalancerStrategy.allCases) { strategy in
                    Text(loc(strategy.label)).tag(strategy)
                }
            } label: {
                HintLabel(loc("Balancer"), loc("How a server with several nodes, such as a provider's \"Auto\" profile, picks one. Fastest is what providers set up. Applies on the next connect."))
            }
            .onChange(of: store.settings.balancerStrategy) { _, _ in store.save() }
        }

        Section {
            Toggle(loc("Check for updates automatically"),
                   isOn: $updater.automaticallyChecks)
            Toggle(loc("Download and install them without asking"),
                   isOn: $updater.automaticallyInstalls)
                .disabled(!updater.automaticallyChecks)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Veil \(AppVersion.current)")
                    switch updater.phase {
                    case .checking:
                        Text(loc("Checking for updates…"))
                            .font(.caption).foregroundStyle(.secondary)
                    case .downloading(let progress):
                        let pct = progress.fraction.map { " \(Int(($0 * 100).rounded()))%" } ?? ""
                        Text(verbatim: "\(loc("Downloading update…"))\(pct)")
                            .font(.caption).foregroundStyle(.secondary)
                            .monospacedDigit()
                    default:
                        if let last = updater.lastCheck {
                            Text(verbatim: "\(loc("Last checked")) \(last.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                switch updater.phase {
                case .checking:
                    ProgressView().controlSize(.small)
                case .downloading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Button(loc("Update")) {
                            openWindow(id: WindowID.update)
                        }
                        .buttonBorderShape(.capsule)
                        .glassButton()
                    }
                default:
                    Button(loc("Check Now")) {
                        Task {
                            await UpdateAlert.runUserCheck(updater, loc: loc) {
                                openWindow(id: WindowID.update)
                            }
                        }
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                }
            }
        } header: {
            Text(loc("Updates"))
        } footer: {
            Text(loc("Updates come from the project's GitHub releases."))
                .font(.caption2)
        }
    }

    // MARK: - Tunnel

    @ViewBuilder
    private var tunnelSections: some View {
        @Bindable var store = store

        Section(loc("Mode")) {
            LabeledContent {
                GlassSegmentedControl(
                    selection: $store.settings.mode,
                    options: TunnelMode.allCases.map { .init(value: $0, title: loc($0.title)) }
                )
                .disabled(connection.modeLocked)
            } label: {
                HintLabel(loc("Mode"), loc("System Proxy points macOS at Veil's local ports, so only apps that read the system proxy are routed — Telegram, the terminal and anything over UDP are not. TUN takes over a network interface instead, and everything on this Mac goes through it."))
            }
            .onChange(of: store.settings.mode) { _, m in
                connection.mode = m; store.save()
            }
            Text(loc(store.settings.mode.subtitle))
                .font(.caption).foregroundStyle(.secondary)
        }

        Section(loc("Node chain")) {
            Picker(selection: Binding(
                get: { store.settings.chainEntryServerID },
                set: { newID in
                    store.setChainEntry(newID)
                    pinger.dialContext = VeilCoreProfileBuilder.dialContext(settings: store.settings, allServers: store.allServers)
                    pinger.clear()
                }
            )) {
                Text(loc("None (Direct)")).tag(UUID?.none)
                ForEach(store.subscriptions) { sub in
                    let subServers = sub.servers.filter(\.hasEndpoint)
                    if !subServers.isEmpty {
                        Section(sub.name) {
                            ForEach(subServers) { server in
                                let label = store.annotation(for: server.id).nameOverride ?? server.name
                                Text(verbatim: label).tag(Optional(server.id))
                            }
                        }
                    }
                }
            } label: {
                HintLabel(loc("Entry server"), loc("Route traffic through an entry server (such as a local relay) before reaching the exit server."))
            }

            if connection.hasUnappliedRouting(store.settings) && connection.isConnected {
                HStack {
                    Text(loc("Changes apply on the next connect or reconnect."))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(loc("Reconnect")) {
                        connection.reconnectForRoutingChange()
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .controlSize(.small)
                }
            }
        }

        Section(loc("Yggdrasil (200::/7)")) {
            Toggle(isOn: $store.settings.yggdrasil.enabled) {
                HintLabel(loc("Enable Yggdrasil (200::/7)"),
                          loc("Built-in Yggdrasil mesh for servers on 200::/7 IPv6 addresses. Enter one peer URI per line (tls://, tcp://, quic://, ws://, wss://)."))
            }
            .onChange(of: store.settings.yggdrasil.enabled) { _, _ in
                store.save()
                pinger.dialContext = VeilCoreProfileBuilder.dialContext(settings: store.settings, allServers: store.allServers)
                pinger.clear()
            }

            if store.settings.yggdrasil.enabled {
                VStack(alignment: .leading, spacing: 6) {
                    Text(loc("Yggdrasil peers"))
                        .font(.callout)
                    TextEditor(text: $yggPeersDraft)
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(height: 84)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(store.settings.yggdrasil.invalidPeers.isEmpty ? Color.primary.opacity(0.10) : Color.red.opacity(0.45),
                                              lineWidth: 0.75)
                        )
                        .onChange(of: yggPeersDraft) { _, newValue in
                            let parsed = newValue
                                .split(whereSeparator: { $0.isNewline || $0 == "," })
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                            if store.settings.yggdrasil.peers != parsed {
                                store.settings.yggdrasil.peers = parsed
                                store.save()
                                pinger.dialContext = VeilCoreProfileBuilder.dialContext(settings: store.settings, allServers: store.allServers)
                            }
                        }
                    if let bad = store.settings.yggdrasil.invalidPeers.first {
                        Text(String(format: loc("Invalid peer URI: %@"), bad))
                            .font(.caption).foregroundStyle(.red)
                    } else if store.settings.yggdrasil.effectivePeers.isEmpty {
                        Text(loc("Add at least one peer URI, e.g. tls://peer.example:443"))
                            .font(.caption).foregroundStyle(.orange)
                    }
                }

                Toggle(isOn: $store.settings.yggdrasil.useChainEntry) {
                    HintLabel(loc("Dial Yggdrasil peers through entry server"),
                              loc("When an entry server is selected, connect to Yggdrasil TCP, TLS, or WebSocket peers through it first."))
                }
                .onChange(of: store.settings.yggdrasil.useChainEntry) { _, _ in
                    store.save()
                    pinger.dialContext = VeilCoreProfileBuilder.dialContext(settings: store.settings, allServers: store.allServers)
                }

                LabeledContent(loc("Private key")) {
                    SecureField(loc("Optional (auto-generated)"), text: $store.settings.yggdrasil.privateKey)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 240)
                        .onChange(of: store.settings.yggdrasil.privateKey) { _, _ in store.save() }
                }

                LabeledContent(loc("Link password")) {
                    SecureField(loc("Optional"), text: $store.settings.yggdrasil.password)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 240)
                        .onChange(of: store.settings.yggdrasil.password) { _, _ in store.save() }
                }

                LabeledContent(loc("Yggdrasil MTU")) {
                    TextField("", value: $store.settings.yggdrasil.mtu, format: .number.grouping(.never))
                        .frame(width: 80).multilineTextAlignment(.trailing)
                        .onSubmit {
                            store.settings.yggdrasil.mtu = store.settings.yggdrasil.clampedMTU
                            store.save()
                        }
                }
                .onChange(of: store.settings.yggdrasil.mtu) { _, mtu in
                    if (1280...65535).contains(mtu) { store.save() }
                }
            }
        }

        Section {
            HStack {
                Image(systemName: helperInstalled ? "checkmark.shield.fill"
                      : (helperStale ? "exclamationmark.shield.fill" : "shield.slash"))
                    .foregroundStyle(helperInstalled ? .green
                                     : (helperStale ? .orange : .secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(helperInstalled ? loc("Helper installed")
                         : (helperStale ? loc("Helper needs reinstalling")
                            : loc("Helper not installed")))
                    Text(helperInstalled
                         ? loc("TUN switches servers without asking for a password.")
                         : (helperStale
                            ? loc("The installed helper was pinned to an older build of Veil and refuses this one, so TUN cannot start.")
                            : loc("Install once to stop password prompts on every switch.")))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if helperBusy {
                    ProgressView().controlSize(.small)
                } else if helperInstalled {
                    Button(loc("Remove")) {
                        runHelperTask { TunManager.uninstallHelper() }
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton().tint(.red)
                } else {
                    Button(helperStale ? loc("Reinstall") : loc("Install")) {
                        runHelperTask { try TunManager.installHelper() }
                    }
                    .buttonBorderShape(.capsule)
                    .glassProminentButton()
                }
            }
            // An install can fail for reasons the user can act on — a
            // cancelled password prompt, an unsigned bundle — so say so
            // instead of leaving the button looking inert.
            if let helperError {
                Text(helperError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        } header: {
            Text(loc("TUN helper"))
        }

        Section(loc("Ports")) {
            LabeledContent {
                TextField("", value: $store.settings.socksPort, format: .number.grouping(.never))
                    .frame(width: 80).multilineTextAlignment(.trailing)
            } label: {
                HintLabel(loc("SOCKS port"), loc("The port the core listens on. Change it only if another program on this Mac already holds it."))
            }
            LabeledContent {
                TextField("", value: $store.settings.httpPort, format: .number.grouping(.never))
                    .frame(width: 80).multilineTextAlignment(.trailing)
            } label: {
                HintLabel(loc("HTTP port"), loc("The port proxy-aware apps are pointed at in System Proxy mode."))
            }
            if let portError {
                Text(portError)
                    .font(.caption).foregroundStyle(.red)
            } else if connection.isConnected {
                Text(loc("Port changes apply on the next connect."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent {
                TextField("", value: $store.settings.tunnelMTU, format: .number.grouping(.never))
                    .frame(width: 80).multilineTextAlignment(.trailing)
                    .onSubmit {
                        let clamped = min(max(store.settings.tunnelMTU, 1280), 1500)
                        if clamped != store.settings.tunnelMTU { store.settings.tunnelMTU = clamped }
                        store.save()
                    }
            } label: {
                HintLabel(loc("TUN MTU"), loc("Packet size for the virtual network interface (1280–1500). Lower it if some sites stall on mobile hotspots or restricted networks."))
            }
            Picker(selection: $store.settings.logLevel) {
                ForEach(LogLevel.allCases) { l in Text(loc(l.title)).tag(l) }
            } label: {
                HintLabel(loc("Log level"), loc("How much the core writes to the log. Debug is for chasing a problem and is very noisy; warning is enough day to day."))
            }
            .onChange(of: store.settings.logLevel) { _, l in
                connection.logLevel = l; store.save()
            }
        }
        .onChange(of: store.settings.socksPort) { _, p in
            if Self.isValidPort(p) && p != store.settings.httpPort {
                connection.ports.socks = p; store.save()
            }
        }
        .onChange(of: store.settings.httpPort) { _, p in
            if Self.isValidPort(p) && p != store.settings.socksPort {
                connection.ports.http = p; store.save()
            }
        }
        .onChange(of: store.settings.tunnelMTU) { _, mtu in
            if (1280...1500).contains(mtu) { store.save() }
        }
    }

    // MARK: - Routing

    // MARK: - Subscriptions

    @ViewBuilder
    private var subscriptionSections: some View {
        @Bindable var store = store

        Section(loc("Updates")) {
            Toggle(isOn: $store.settings.autoUpdateSubscriptions) {
                HintLabel(loc("Auto-update subscriptions"), loc("Re-downloads every source on a timer, so nodes your provider adds or drops appear without you pressing anything."))
            }
                .onChange(of: store.settings.autoUpdateSubscriptions) { _, _ in store.save() }
            // Hidden rather than disabled: with the toggle off the interval
            // governs nothing, and a greyed row still reads as a setting.
            if store.settings.autoUpdateSubscriptions {
                LabeledContent(loc("Check every")) {
                    GlassSegmentedControl(
                        selection: $store.settings.autoUpdateIntervalHours,
                        options: AppSettings.autoUpdateIntervalChoices(
                            including: store.settings.autoUpdateIntervalHours
                        ).map { .init(value: $0, title: intervalLabel($0)) }
                    )
                }
                .onChange(of: store.settings.autoUpdateIntervalHours) { _, _ in store.save() }
            }
        }

        Section {
            Toggle(isOn: $store.settings.sendHwid) {
                HintLabel(loc("Send HWID with subscription requests"),
                          loc("Identifies this device to providers that limit how many devices a subscription may use. A subscription's own setting takes precedence."))
            }
            .onChange(of: store.settings.sendHwid) { _, _ in store.save() }

            LabeledContent(loc("Device ID")) {
                HStack(spacing: 8) {
                    // Held in state rather than read from `DeviceID` on every
                    // draw: that is a static store SwiftUI cannot observe, so
                    // a rotated ID used to stay on screen until some unrelated
                    // change happened to redraw the row.
                    Text(verbatim: hwid)
                        .font(.body.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(hwid, forType: .string)
                        hwidCopied = true
                    } label: {
                        Image(systemName: hwidCopied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.borderless)
                    .help(hwidCopied ? loc("Copied") : loc("Copy"))
                    Menu {
                        Button(loc("Enter Manually…")) {
                            hwidDraft = ""
                            editingHwid = true
                        }
                        Divider()
                        Button(loc("Regenerate…"), role: .destructive) {
                            confirmRegenerateHwid = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .confirmationDialog(loc("Generate a new device ID?"),
                                isPresented: $confirmRegenerateHwid) {
                Button(loc("Regenerate"), role: .destructive) {
                    hwid = DeviceID.regenerate()
                    hwidDraft = ""
                    hwidCopied = false
                }
                Button(loc("Cancel"), role: .cancel) {}
            } message: {
                Text(loc("A new ID looks like a new device to your provider and may use up a device slot."))
            }
            .alert(loc("Enter Device ID"), isPresented: $editingHwid) {
                TextField(loc("Device ID"), text: $hwidDraft)
                Button(loc("Apply")) { applyManualHwid() }
                Button(loc("Cancel"), role: .cancel) { hwidDraft = "" }
            } message: {
                Text(loc("Use the ID your provider issued. Stored exactly as typed."))
            }

            if !store.fileBackedURLs.isEmpty || DeviceID.usesLocalStorage()
                || store.subscriptions.contains(where: { DeviceID.usesLocalStorage(for: $0.id) }) {
                Label(loc("Some links or device IDs are stored locally outside Keychain."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text(loc("Device"))
        }

        Section {
            // Plain field inside the grouped form: label on the left, value on
            // the right, the default User-Agent as the placeholder — the same
            // shape as a System Settings row, without a dark box or a second
            // "Sent as" line repeating what the placeholder already says.
            TextField(text: $store.settings.userAgentOverride,
                      prompt: Text(verbatim: DeviceInfo.userAgent(override: ""))) {
                HintLabel(loc("User-Agent"),
                          loc("Leave empty unless your provider's rules expect a particular client."))
            }
            .multilineTextAlignment(.trailing)
            .onChange(of: store.settings.userAgentOverride) { _, _ in store.save() }
        } header: {
            Text(loc("Identification"))
        }
    }

    // MARK: - Advanced

    @ViewBuilder
    private var advancedSections: some View {
        ControlAPISection()

        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc("Export diagnostics"))
                    Text(loc("Copies a report with subscription URLs, tokens and IDs removed."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                CopyDiagnosticsButton()
            }
        } header: {
            Text(loc("Privacy"))
        }

        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc("Data folder"))
                    Text(loc("Contains settings, subscriptions and local caches."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(loc("Open")) {
                    NSWorkspace.shared.open(store.dataDirectoryURL)
                }
                .buttonBorderShape(.capsule)
                .glassButton()
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc("Reset settings"))
                    Text(loc("Restores default preferences without deleting subscriptions or servers."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(loc("Reset…")) {
                    confirmResetSettings = true
                }
                .buttonBorderShape(.capsule)
                .glassButton()
                .tint(.red)
            }
        } header: {
            Text(loc("Maintenance"))
        }
    }

    // MARK: - Helper plumbing

    private static func isValidPort(_ port: Int) -> Bool {
        (1024...65535).contains(port)
    }

    private var portError: String? {
        let s = store.settings.socksPort
        let h = store.settings.httpPort
        if !Self.isValidPort(s) || !Self.isValidPort(h) {
            return loc("Ports must be between 1024 and 65535.")
        }
        if s == h {
            return loc("SOCKS and HTTP ports must be different.")
        }
        return nil
    }

    private func resetSettings() {
        store.resetSettings()
        store.settings.appearance.applyToApp()
        WindowCrossfade.run(duration: 0.22) {
            loc.language = store.settings.language
        }
        DockIcon.setHidden(store.settings.hideDockIcon)
        pinger.mode = store.settings.pingMode
        pinger.probeURL = store.settings.effectivePingURL
        connection.applyStore(store)
        control.sync(settings: store.settings, store: store, connection: connection)
    }

    private func intervalLabel(_ hours: Int) -> String {
        if hours >= 24 && hours % 24 == 0 {
            return "\(hours / 24) \(loc("d"))"
        }
        return "\(hours) \(loc("h"))"
    }

    /// Adopts whatever is in the manual field, then clears it. A blank field
    /// is not an identifier, so the button is disabled and this does nothing.
    private func applyManualHwid() {
        guard let applied = DeviceID.setManual(hwidDraft) else { return }
        hwid = applied
        hwidDraft = ""
        hwidCopied = false
    }

    /// Runs an install or removal off the main thread — both wait on the admin
    /// prompt and on an XPC round trip, and neither may freeze the window.
    private func runHelperTask(_ work: @escaping @Sendable () throws -> Void) {
        helperBusy = true
        helperError = nil
        Task.detached(priority: .userInitiated) {
            var failure: String?
            do { try work() } catch { failure = error.localizedDescription }
            let installed = TunManager.isHelperInstalled
            let stale = !installed && PrivilegedHelper.isInstalled
            await MainActor.run {
                helperError = failure
                helperInstalled = installed
                helperStale = stale
                helperBusy = false
            }
        }
    }

    private func refreshHelperStatus() async {
        let status = await Task.detached(priority: .utility) {
            let ready = TunManager.isHelperInstalled
            return (ready: ready, stale: !ready && PrivilegedHelper.isInstalled)
        }.value
        helperInstalled = status.ready
        helperStale = status.stale
    }
}
