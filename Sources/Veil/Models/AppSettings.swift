import Foundation

/// How traffic is captured.
enum TunnelMode: String, Codable, CaseIterable, Identifiable {
    case systemProxy   // SOCKS/HTTP system proxy (no admin, browsers only)
    case tun           // full-traffic TUN via Veil Core (needs admin)

    var id: String { rawValue }
    var title: String {
        switch self {
        case .systemProxy: return "System Proxy"
        case .tun:         return "TUN (All Apps)"
        }
    }
    var subtitle: String {
        switch self {
        case .systemProxy: return "Browsers & proxy-aware apps. No password needed."
        case .tun:         return "All traffic incl. Telegram, terminal, games. Asks for password."
        }
    }
}

enum ExperienceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case simple
    case advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .simple:   return "Simple"
        case .advanced: return "Advanced"
        }
    }

    var subtitle: String {
        switch self {
        case .simple:
            return "Clean server list without auto-tags or the Sources tab."
        case .advanced:
            return "Shows auto-tags, country chips and the Sources tab."
        }
    }
}

enum AppAppearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark, amoled
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "System"
        case .light:  return "Light"
        case .dark:   return "Dark"
        case .amoled: return "AMOLED"
        }
    }
}

enum ServerDnsMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, system, cloudflare, google, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Auto"
        case .system: return "System"
        case .cloudflare: return "Cloudflare"
        case .google: return "Google"
        case .custom: return "Custom"
        }
    }
    func coreValue(custom: String) -> String {
        switch self {
        case .auto: return "auto"
        case .system: return "system"
        case .cloudflare: return "cloudflare"
        case .google: return "google"
        case .custom:
            let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "auto" : trimmed
        }
    }
}

enum TunTcpStack: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, user
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "System"
        case .user: return "User"
        }
    }
}

enum SpooferPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case happ, veil, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .happ: return "Happ"
        case .veil: return "Veil"
        case .custom: return "Custom"
        }
    }
}

enum AccentTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case `default`, ocean, forest, sunset, lavender, monochrome
    var id: String { rawValue }
    var title: String {
        switch self {
        case .default: return "Default"
        case .ocean: return "Ocean"
        case .forest: return "Forest"
        case .sunset: return "Sunset"
        case .lavender: return "Lavender"
        case .monochrome: return "Monochrome"
        }
    }
}

enum AppIconChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case classic, dark, light, monochrome
    var id: String { rawValue }
    var title: String {
        switch self {
        case .classic: return "Classic"
        case .dark: return "Dark"
        case .light: return "Light"
        case .monochrome: return "Monochrome"
        }
    }
    var alternateIconName: String? {
        switch self {
        case .classic: return nil
        case .dark: return "AppIconDark"
        case .light: return "AppIconLight"
        case .monochrome: return "AppIconMono"
        }
    }
}

enum OnDemandMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case always, wifiOnly, cellularOnly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .always: return "Always"
        case .wifiOnly: return "Wi-Fi Only"
        case .cellularOnly: return "Cellular Only"
        }
    }
}

/// Verbosity of the bundled core's log output.
enum LogLevel: String, Codable, CaseIterable, Identifiable {
    case debug, info, warning, error, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .debug:   return "Debug"
        case .info:    return "Info"
        case .warning: return "Warning"
        case .error:   return "Error"
        case .none:    return "None"
        }
    }
}


/// Native Yggdrasil overlay settings for reaching `200::/7` endpoints inside `veil-core`.
struct YggdrasilSettings: Codable, Equatable, Sendable {
    var enabled: Bool = false
    /// Peer URIs (`tls://`, `tcp://`, `ws://`, `wss://`, `quic://`).
    var peers: [String] = []
    /// Optional 64/128-hex or 32-byte base64 Ed25519 key (empty = ephemeral key).
    var privateKey: String = ""
    /// Optional default link password (max 64 bytes; per-URI `?password=` overrides).
    var password: String = ""
    /// When a server-chain entry node is also set, dial TCP/TLS/WS Yggdrasil peers through it.
    var useChainEntry: Bool = true
    /// Virtual IPv6 MTU inside the Yggdrasil stack (1280...65535).
    var mtu: Int = 1500

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
        peers = (try? c.decode([String].self, forKey: .peers)) ?? []
        privateKey = (try? c.decode(String.self, forKey: .privateKey)) ?? ""
        password = (try? c.decode(String.self, forKey: .password)) ?? ""
        useChainEntry = (try? c.decode(Bool.self, forKey: .useChainEntry)) ?? true
        mtu = (try? c.decode(Int.self, forKey: .mtu)) ?? 1500
    }

    static let supportedSchemes: Set<String> = ["tcp", "tls", "ws", "wss", "quic"]

    /// Validates a single Yggdrasil peer URI (`scheme://host:port[?...]`).
    static func isValidPeerURI(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let sep = trimmed.range(of: "://") else { return false }
        let scheme = trimmed[..<sep.lowerBound].lowercased()
        guard supportedSchemes.contains(scheme) else { return false }
        let rest = String(trimmed[sep.upperBound...])
        let withoutFrag = rest.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
        let withoutQuery = withoutFrag.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
        let authority = withoutQuery.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        let hostPort = authority.split(separator: "@", maxSplits: 1).last.map(String.init) ?? authority
        let host: String
        let portStr: String
        if hostPort.hasPrefix("[") {
            guard let close = hostPort.firstIndex(of: "]") else { return false }
            host = String(hostPort[hostPort.index(after: hostPort.startIndex)..<close])
            let tail = hostPort[hostPort.index(after: close)...]
            guard tail.hasPrefix(":") else { return false }
            portStr = String(tail.dropFirst())
        } else {
            guard let colon = hostPort.lastIndex(of: ":") else { return false }
            host = String(hostPort[..<colon])
            portStr = String(hostPort[hostPort.index(after: colon)...])
        }
        guard !host.isEmpty, let port = Int(portStr), (1...65535).contains(port) else { return false }
        return true
    }

    var effectivePeers: [String] {
        peers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(Self.isValidPeerURI)
    }

    var invalidPeers: [String] {
        peers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !Self.isValidPeerURI($0) }
    }

    var isConfigured: Bool {
        enabled && !effectivePeers.isEmpty
    }

    var hasStreamPeer: Bool {
        effectivePeers.contains { !$0.lowercased().hasPrefix("quic://") }
    }

    var clampedMTU: Int {
        min(max(mtu, 1280), 65535)
    }
}

/// User-facing settings, persisted alongside subscriptions.
struct AppSettings: Codable, Equatable {
    var mode: TunnelMode = .systemProxy
    var appearance: AppAppearance = .system
    var language: AppLanguage = .system
    var autoUpdateSubscriptions: Bool = true
    var autoUpdateIntervalHours: Int = 12

    /// Intervals offered for `autoUpdateIntervalHours`, in hours.
    ///
    /// A list beats the stepper this replaced: the old control moved one hour
    /// at a time between 1 and 168, so reaching a day meant twenty-four hits on
    /// an arrow a few pixels tall. `current` is folded in so a value an earlier
    /// build stored — or one set from the control API — is still selectable
    /// rather than being snapped to the nearest preset the first time Settings
    /// is opened.
    static func autoUpdateIntervalChoices(including current: Int) -> [Int] {
        let presets = [1, 6, 12, 24, 168]
        guard current > 0, !presets.contains(current) else { return presets }
        return (presets + [current]).sorted()
    }
    var closeToTray: Bool = true
    /// Keep Veil out of the Dock and the ⌘-Tab switcher, running from the menu
    /// bar alone. Flipping it swaps the activation policy live, so it takes
    /// effect without a relaunch.
    var hideDockIcon: Bool = false
    var showMenuBarIcon: Bool = true
    var socksPort: Int = 10808
    var httpPort: Int = 10809
    var lastSelectedServerID: UUID?
    var logLevel: LogLevel = .warning

    // Routing
    var routingPreset: RoutingPreset = .bypassLAN
    var customRules: [RoutingRule] = []
    var blockAds: Bool = false
    var geoSource: GeoAssetSource = .loyalsoldier
    var customGeoipURL: String = ""
    var customGeositeURL: String = ""

    // Routing v2 — the outbound graph. Groups are named sets of servers that
    // behave like one outbound, so a rule can send an app through a specific
    // group instead of through "the proxy".
    var serverGroups: [ServerGroup] = []
    // What the user attached to individual nodes — tags, pinning, hiding,
    // manual order, a name of their own — and how the list is divided up.
    // Keyed by node id, which survives a subscription refresh now that
    // `NodeReconciler` matches incoming nodes onto stored ones.
    var nodeAnnotations: [UUID: NodeAnnotation] = [:]
    var listGrouping: ListGrouping = .subscription
    /// How the list measures latency, and what the proxy modes request.
    var pingMode: PingMode = .proxyGet
    var pingURL: String = PingMode.defaultURL
    /// Automatically detect the real exit country of reachable servers after
    /// pinging and show its flag on server rows. Off by default.
    var detectExitCountryOnPing: Bool = false
    /// Country, tag and protocol sections the user folded, as
    /// `grouping:section`. Subscriptions keep their own flag.
    var collapsedFacets: [String] = []
    /// Show nodes the user hid.
    var showHiddenNodes: Bool = false
    /// Read tags out of a node's own name and settings — the country, the
    /// protocol, a provider's own words like "Premium" — on top of the labels
    /// the user attached by hand.
    ///
    /// Off by default: these are guesses about someone else's naming, and a
    /// list where every node carries four tags nobody wrote is noisier than
    /// one with none.
    var autoTags: Bool = false
    /// Show parsed country chips in the filter bar when auto-tags are on.
    var showCountryChips: Bool = true
    /// Show the Sources tab at the top of the main window. Off by default in
    /// Simple mode so everyday users get a clean server list; enabled in
    /// Advanced mode.
    var showSourcesTab: Bool = false
    /// Interface preset: Simple keeps the UI focused for everyday users;
    /// Advanced enables auto-tags, country chips and the Sources tab.
    var experienceMode: ExperienceMode = .simple
    /// How tall the log pane is, in points, dragged by its top edge.
    var logPaneHeight: Double = 168

    /// Rule-sets the user added by hand. The ones implied by `geosite:` /
    /// `geoip:` entries are derived at build time and need no storage.
    var ruleSets: [RuleSetRef] = []

    /// Community rule lists the user turned on, by `CommunityList.id`. Only
    /// the ids live here; the lists themselves are cached on disk by
    /// `CommunityListManager`, because they are bulk data that can be fetched
    /// again at any time.
    var communityLists: [String] = []
    /// Where a match in one of those lists goes. Selecting a list normally
    /// means "send this through the tunnel", which is what `.proxy` does.
    var communityListTarget: RuleTarget = .proxy

    // Resolver
    var dns = DNSSettings()

    // Relay / Server chain (entry -> exit) and native Yggdrasil overlay
    /// Optional first-hop server ID. Other TCP-based servers dial through this node.
    var chainEntryServerID: UUID? = nil
    /// Native Yggdrasil mesh settings for reaching `200::/7` endpoints.
    var yggdrasil = YggdrasilSettings()

    /// How a balancer entry — a panel profile such as "Europe | Auto" — picks
    /// the node it uses when Xray runs it.
    var balancerStrategy: BalancerStrategy = .leastPing

    // Local control API (Clash-compatible, served by Veil Core). Off unless
    // asked for: it is one more listening port, and its secret is random per
    // launch, so nothing outside Veil could use it anyway. Stored under a new
    // key so the old default-on value is not carried forward.
    var clashAPIEnabled: Bool = false
    var controlAPIPort: Int = 9090

    // A new installation requires explicit opt-in. Preserve saved choices.
    var noAI: Bool = true

    // Startup
    var autoConnectOnLaunch: Bool = false
    var launchAtLogin: Bool = false

    // Notifications
    var notifyOnConnect: Bool = true

    // Subscription
    var sendHwid: Bool = true
    /// Overrides the User-Agent sent with subscription requests. Empty means
    /// the default one. Panels with custom Response Rules key off it.
    var userAgentOverride: String = ""

    // Tunnel shape & network tuning.
    var tunnelMTU: Int = 1500
    var ipv6Enabled: Bool = true
    var dnsServers: [String] = ["1.1.1.1", "8.8.8.8"]
    var tunTcpStack: TunTcpStack = .system
    var serverDnsMode: ServerDnsMode = .auto
    var customServerDns: String = ""
    var tlsFragmentEnabled: Bool = false
    var hysteriaKeepAlive: Bool = false
    var alwaysProxyHosts: [String] = []
    var balancerBackgroundProbes: Bool = false
    var autoFailoverEnabled: Bool = true
    var requireHoldToConnect: Bool = true
    var spooferPreset: SpooferPreset = .happ
    var accentTheme: AccentTheme = .default
    var appIconChoice: AppIconChoice = .classic
    var onDemandEnabled: Bool = false
    var onDemandMode: OnDemandMode = .always
    var includeAllNetworks: Bool = false

    /// Applies the chosen Simple / Advanced profile defaults.
    mutating func applyExperienceMode(_ mode: ExperienceMode) {
        experienceMode = mode
        switch mode {
        case .simple:
            autoTags = false
            showCountryChips = false
            showSourcesTab = false
        case .advanced:
            autoTags = true
            showCountryChips = true
            showSourcesTab = true
        }
    }

    /// The test URL, or the default one when the field holds nothing usable.
    var effectivePingURL: URL {
        let trimmed = pingURL.trimmingCharacters(in: .whitespaces)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https", url.host != nil {
            return url
        }
        return URL(string: PingMode.defaultURL)!
    }

    /// The heights the log pane may be dragged to. Below the minimum its own
    /// toolbar no longer fits; above the maximum there is no list left.
    static func clampedLogHeight(_ height: Double) -> Double {
        min(max(height, 96), 520)
    }

    init() {}

    /// Resilient decoding: any missing key falls back to its default so old
    /// `store.json` files (with fewer/older fields) still load cleanly.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decode(T.self, forKey: key)) ?? fallback
        }
        mode = get(.mode, .systemProxy)
        appearance = get(.appearance, .system)
        language = get(.language, .system)
        autoUpdateSubscriptions = get(.autoUpdateSubscriptions, true)
        autoUpdateIntervalHours = get(.autoUpdateIntervalHours, 12)
        closeToTray = get(.closeToTray, true)
        hideDockIcon = get(.hideDockIcon, false)
        // Keep the menu bar available whenever the Dock icon is hidden.
        showMenuBarIcon = hideDockIcon || get(.showMenuBarIcon, true)
        socksPort = get(.socksPort, 10808)
        httpPort = get(.httpPort, 10809)
        lastSelectedServerID = try? c.decode(UUID.self, forKey: .lastSelectedServerID)
        logLevel = get(.logLevel, .warning)
        routingPreset = get(.routingPreset, .bypassLAN)
        customRules = get(.customRules, [])
        blockAds = get(.blockAds, false)
        geoSource = get(.geoSource, .loyalsoldier)
        customGeoipURL = get(.customGeoipURL, "")
        customGeositeURL = get(.customGeositeURL, "")
        serverGroups = get(.serverGroups, [])
        nodeAnnotations = get(.nodeAnnotations, [:])
        listGrouping = get(.listGrouping, .subscription)
        pingMode = get(.pingMode, .proxyGet)
        pingURL = get(.pingURL, PingMode.defaultURL)
        detectExitCountryOnPing = get(.detectExitCountryOnPing, false)
        collapsedFacets = get(.collapsedFacets, [])
        showHiddenNodes = get(.showHiddenNodes, false)
        autoTags = get(.autoTags, false)
        showCountryChips = get(.showCountryChips, true)
        showSourcesTab = get(.showSourcesTab, false)
        experienceMode = get(.experienceMode, .simple)
        // A file written by hand, or by a build that clamped differently,
        // must not be able to hide the server list behind the log.
        logPaneHeight = AppSettings.clampedLogHeight(get(.logPaneHeight, 168))
        ruleSets = get(.ruleSets, [])
        communityLists = get(.communityLists, [])
        communityListTarget = get(.communityListTarget, .proxy)
        dns = get(.dns, DNSSettings())
        chainEntryServerID = try? c.decode(UUID.self, forKey: .chainEntryServerID)
        yggdrasil = get(.yggdrasil, YggdrasilSettings())
        balancerStrategy = get(.balancerStrategy, .leastPing)
        clashAPIEnabled = get(.clashAPIEnabled, false)
        controlAPIPort = get(.controlAPIPort, 9090)
        noAI = get(.noAI, true)
        autoConnectOnLaunch = get(.autoConnectOnLaunch, false)
        launchAtLogin = get(.launchAtLogin, false)
        notifyOnConnect = get(.notifyOnConnect, true)
        sendHwid = get(.sendHwid, true)
        userAgentOverride = get(.userAgentOverride, "")
        tunnelMTU = get(.tunnelMTU, 1500)
        ipv6Enabled = get(.ipv6Enabled, true)
        dnsServers = get(.dnsServers, ["1.1.1.1", "8.8.8.8"])
        tunTcpStack = get(.tunTcpStack, .system)
        serverDnsMode = get(.serverDnsMode, .auto)
        customServerDns = get(.customServerDns, "")
        tlsFragmentEnabled = get(.tlsFragmentEnabled, false)
        hysteriaKeepAlive = get(.hysteriaKeepAlive, false)
        alwaysProxyHosts = get(.alwaysProxyHosts, [])
        balancerBackgroundProbes = get(.balancerBackgroundProbes, false)
        autoFailoverEnabled = get(.autoFailoverEnabled, true)
        requireHoldToConnect = get(.requireHoldToConnect, true)
        spooferPreset = get(.spooferPreset, .happ)
        accentTheme = get(.accentTheme, .default)
        appIconChoice = get(.appIconChoice, .classic)
        onDemandEnabled = get(.onDemandEnabled, false)
        onDemandMode = get(.onDemandMode, .always)
        includeAllNetworks = get(.includeAllNetworks, false)
    }

    /// DNS servers to hand the tunnel, never empty — an empty resolver list
    /// would leave the device with no way to resolve anything at all.
    var effectiveDNSServers: [String] {
        let cleaned = dnsServers
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? ["1.1.1.1", "8.8.8.8"] : cleaned
    }

    /// The ordered routing rules to feed Xray, derived from the active preset
    /// (or the user's custom list).
    var effectiveRoutingRules: [RoutingRule] {
        // The user's own rules apply under every preset, not only "Custom" —
        // wanting one application on a particular server is no reason to give
        // up the preset's bypasses. They sit between the guards, which have to
        // win, and the preset's country rules, which must not.
        //
        // With one exception, and it is the whole point of writing a rule by
        // hand: a rule that spells out the addresses or domains it is about
        // goes ahead of the guards. The LAN bypass exists to stop an
        // application rule from dragging the printer through the tunnel — it
        // was never meant to overrule "send 172.16.4.10 through this peer",
        // which is a sentence about the LAN and nothing else.
        let addressed = customRules.filter(\.namesItsOwnDestinations)
        let rest = customRules.filter { !$0.namesItsOwnDestinations }
        return addressed
            + routingPreset.guardRules(blockAds: blockAds)
            + rest
            + CommunityListManager.rules(for: self)
            + routingPreset.presetRules()
    }

    /// The parts of the settings the running core was built from.
    ///
    /// Everything else — the appearance, the update interval, where the log
    /// pane sits — can change without the tunnel caring. Comparing this
    /// against what the live connection started with is what says whether a
    /// reconnect would actually change anything, rather than announcing one
    /// every time the routing panes are opened.
    var routingFingerprint: RoutingFingerprint {
        RoutingFingerprint(preset: routingPreset,
                           blockAds: blockAds,
                           customRules: customRules,
                           serverGroups: serverGroups,
                           ruleSets: ruleSets,
                           communityLists: communityLists,
                           communityListTarget: communityListTarget,
                           dns: dns,
                           chainEntryServerID: chainEntryServerID,
                           yggdrasil: yggdrasil)
    }
}

/// What a routing edit can change about the configuration the core is running.
struct RoutingFingerprint: Equatable {
    var preset: RoutingPreset
    var blockAds: Bool
    var customRules: [RoutingRule]
    var serverGroups: [ServerGroup]
    var ruleSets: [RuleSetRef]
    var communityLists: [String]
    var communityListTarget: RuleTarget
    var dns: DNSSettings
    var chainEntryServerID: UUID?
    var yggdrasil: YggdrasilSettings
}


/// Xray's balancer strategies. sing-box has one automatic kind, `urltest`,
/// which is always the fastest node, so this only changes what Xray does.
enum BalancerStrategy: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The node with the lowest measured latency. What panels ask for.
    case leastPing
    /// The steadiest node, from repeated latency samples.
    case leastLoad
    /// Each new connection to the next node in turn.
    case roundRobin
    case fallback
    /// Each new connection to a random node.
    case random

    var id: String { rawValue }

    /// English `Loc` key.
    var label: String {
        switch self {
        case .leastPing:  return "Fastest"
        case .leastLoad:  return "Most stable"
        case .roundRobin: return "Round robin"
        case .fallback:   return "First available"
        case .random:     return "Random"
        }
    }
}
