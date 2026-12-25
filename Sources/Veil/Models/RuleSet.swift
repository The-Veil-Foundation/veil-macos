import Foundation

/// Outbound tag names shared by every builder and by the control API.
///
/// Tags have to be stable across rebuilds — a rule stored in `store.json`
/// names one — so they are derived from the entity's UUID rather than from its
/// display name, which the user can rename at any time.
enum ProfileTags {
    static let defaultSelector = "proxy"
    static let direct = "direct"
    static let block = "block"
    static let dnsOut = "dns-out"

    static func server(_ id: UUID) -> String {
        "srv-" + id.uuidString.lowercased()
    }

    static func group(_ id: UUID) -> String {
        "grp-" + id.uuidString.lowercased()
    }
}

/// Legacy rule-set reference kept for `store.json` decoding compatibility.
struct RuleSetRef: Codable, Equatable, Identifiable, Hashable {
    enum Kind: String, Codable, Hashable { case remote, local }
    enum Format: String, Codable, Hashable { case binary, source }

    var id = UUID()
    var tag: String
    var kind: Kind = .remote
    var format: Format = .binary
    /// Remote sets only.
    var url: String = ""
    /// Local sets only.
    var path: String = ""
    /// How often sing-box refreshes a remote set.
    var updateInterval: String = "1d"
    /// Outbound tag used to download a remote set. Empty means "let sing-box
    /// decide", which resolves to the default route — fine before the tunnel is
    /// up, and what every other client does.
    var downloadDetour: String = ProfileTags.direct

    init(id: UUID = UUID(), tag: String, kind: Kind = .remote,
         format: Format = .binary, url: String = "", path: String = "",
         updateInterval: String = "1d",
         downloadDetour: String = ProfileTags.direct) {
        self.id = id
        self.tag = tag
        self.kind = kind
        self.format = format
        self.url = url
        self.path = path
        self.updateInterval = updateInterval
        self.downloadDetour = downloadDetour
    }
}

/// Parses port and port-range expressions for routing rules.
enum MatcherSyntax {

    /// Ports as sing-box wants them: single values in `port`, ranges in
    /// `port_range`. Accepts "443", "443,8443", "1000-2000", "1000:2000",
    /// open ends like ":1024" and mixtures. Ranges come out as "a:b", the only
    /// form sing-box parses; anything it would reject is dropped here so one
    /// bad entry cannot stop the core from starting.
    static func ports(_ text: String) -> (ports: [Int], ranges: [String]) {
        var ports: [Int] = []
        var ranges: [String] = []
        for piece in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            if let value = port(piece) {
                ports.append(value)
            } else if let range = portRange(piece) {
                ranges.append(range)
            }
        }
        return (ports, ranges)
    }

    private static func port(_ token: Substring) -> Int? {
        guard !token.isEmpty, token.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(token), (1...65535).contains(value) else { return nil }
        return value
    }

    private static func portRange(_ token: Substring) -> String? {
        let parts = token.split(separator: token.contains(":") ? ":" : "-",
                                omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let (lower, upper) = (parts[0], parts[1])
        if lower.isEmpty && upper.isEmpty { return nil }
        // "a-" and "-b" read as a negative number or a typo; only the colon
        // form may leave an end open, as in sing-box itself.
        if (lower.isEmpty || upper.isEmpty) && !token.contains(":") { return nil }
        let low = lower.isEmpty ? nil : port(lower)
        let high = upper.isEmpty ? nil : port(upper)
        if !lower.isEmpty && low == nil { return nil }
        if !upper.isEmpty && high == nil { return nil }
        if let low, let high, low > high { return nil }
        return "\(low.map(String.init) ?? ""):\(high.map(String.init) ?? "")"
    }
}
