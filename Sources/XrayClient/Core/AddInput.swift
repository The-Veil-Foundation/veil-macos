import Foundation

/// How an `http://` or `https://` URL should be treated when the user
/// overrides auto-detection in the add sheet.
enum HTTPInputRole: String, CaseIterable, Identifiable, Equatable {
    case subscription
    case proxy
    var id: String { rawValue }
}

/// What the user just pasted, scanned or picked.
enum AddInput: Equatable {
    /// One or more share links, a wg-quick profile or a whole config body —
    /// nothing to fetch. A config body brings the groups it declared with it.
    case servers([ProxyConfig], groups: [ServerGroup] = [])
    /// A subscription URL that still has to be downloaded.
    case subscription(String)
    case unrecognized
}

/// Works out what a blob of pasted text actually is, so the UI can offer a
/// single "add" action instead of making the user classify it first.
///
/// Order matters: share links and subscription URLs live in disjoint schemes
/// (`vless://` … vs `http(s)://`), so links are tried first and a URL is only
/// considered once nothing parsed as a server.
enum AddInputClassifier {

    /// Returns the trimmed URL when `raw` is a single-line `http(s)://` URL with
    /// a non-empty host — the one shape that could be either a subscription URL
    /// or an HTTP(S) proxy server.
    static func ambiguousHTTPURL(_ raw: String) -> String? {
        subscriptionURL(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func classify(_ raw: String, httpPreference: HTTPInputRole? = nil) -> AddInput {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unrecognized }

        if let httpPreference, let url = subscriptionURL(trimmed) {
            switch httpPreference {
            case .subscription:
                return .subscription(url)
            case .proxy:
                return (try? LinkParser.parseHTTPProxy(url)).map { .servers([$0]) } ?? .unrecognized
            }
        }

        // A wg-quick profile pasted whole.
        if trimmed.lowercased().contains("[interface]"),
           let wireguard = LinkParser.parseWireGuardConf(trimmed) {
            return .servers([wireguard])
        }

        // Share links, one per line — or a whole base64-wrapped subscription
        // body, which some users paste instead of the URL.
        let payload = BalancerGrouper.applied(to: SubscriptionPayloadParser.parse(trimmed))
        if !payload.servers.isEmpty {
            return .servers(payload.servers, groups: payload.groups)
        }

        // A subscription URL, plain…
        if let url = subscriptionURL(trimmed) { return .subscription(url) }

        // …or base64-wrapped, the way some panels hand them out.
        if let data = LinkParser.decodeBase64(trimmed),
           let decoded = String(data: data, encoding: .utf8),
           let url = subscriptionURL(decoded.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return .subscription(url)
        }

        return .unrecognized
    }

    private static func subscriptionURL(_ text: String) -> String? {
        guard !text.contains(where: \.isNewline),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return text
    }
}
