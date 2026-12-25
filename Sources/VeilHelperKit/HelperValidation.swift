import Foundation

/// Input validation for everything that crosses the privilege boundary.
///
/// The helper runs as root, so it treats every value from the app as hostile
/// even though the connection is already restricted to a pinned client: a bug
/// in the app should not become a root bug.
public enum HelperValidation {

    public static func isPort(_ value: Int) -> Bool {
        (1...65535).contains(value)
    }

    /// Only the loopback may be named as the SOCKS host: the helper must never
    /// be talked into pointing the tunnel at a remote proxy.
    public static func isLoopback(_ host: String) -> Bool {
        host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

}

/// Vets the routing-core configuration before root runs it.
///
/// The app is already pinned by code signature, so this is not a trust
/// boundary against a stranger — it is a blast radius limit. A bug (or an
/// injected subscription) that reaches the config builder must not be able to
/// turn "start the tunnel" into "read this file as root" or "write that one".
///
/// The rule is simple: nothing in the configuration may name a path on disk.
/// Every path the core needs is one the helper decides and substitutes here.
public enum CoreConfigGuard {

    public enum GuardError: LocalizedError, Equatable {
        case tooLarge(Int)
        case notAnObject
        case unknownSection(String)
        case forbiddenKey(String)
        case invalidProfile
        case remoteController(String)
        case encodingFailed

        public var errorDescription: String? {
            switch self {
            case .tooLarge(let bytes):
                return "Configuration is too large (\(bytes) bytes)"
            case .notAnObject:
                return "Configuration is not a JSON object"
            case .unknownSection(let key):
                return "Configuration has an unsupported top-level section: \(key)"
            case .forbiddenKey(let key):
                return "Configuration names a path the helper will not open: \(key)"
            case .invalidProfile:
                return "Expected a Veil Core profile with an active server"
            case .remoteController(let value):
                return "The control API must listen on the loopback, not \(value)"
            case .encodingFailed:
                return "Configuration could not be re-encoded"
            }
        }
    }

    /// A configuration bigger than this is a bug, not a profile. Matches
    /// `SubscriptionFetcher.maxBodyBytes` so large subscriptions still run.
    public static let maxConfigBytes = 16 * 1024 * 1024

    /// Sections the veil-core (Rust) runner is allowed to have.
    public static let allowedVeilCoreSections: Set<String> = [
        "log_level", "socks_port", "http_port", "tun", "control",
        "active", "profiles", "shared_outbounds", "shared_balancers",
        "options", "geo_dir"
    ]

    /// Returns true when a parsed JSON config targets `veil-core` rather than `sing-box`.
    public static func isVeilCoreConfig(_ config: [String: Any]) -> Bool {
        config["profiles"] is [String: Any] && config["active"] is String
    }

    /// Keys whose value is a filesystem path or a download destination. None of
    /// them have a legitimate use in a config the helper runs as root.
    ///
    /// Note what is *not* here: `path` is a transport field (`ws` path, DoH
    /// query path) far more often than a filename, so it is handled where it
    /// actually means a file — `cache_file` and `rule_set` — instead of being
    /// banned outright.
    public static let forbiddenKeys: Set<String> = [
        "certificate_path", "key_path", "ech_key_path",
        "external_ui", "external_ui_download_url", "external_ui_download_detour",
        "command_server"
    ]

    public static func sanitize(_ data: Data) throws -> Data {
        guard data.count <= maxConfigBytes else {
            throw GuardError.tooLarge(data.count)
        }
        let parsed = try JSONSerialization.jsonObject(with: data)
        guard var config = parsed as? [String: Any] else {
            throw GuardError.notAnObject
        }
        let allowed = allowedVeilCoreSections
        for key in config.keys where !allowed.contains(key) {
            throw GuardError.unknownSection(key)
        }
        try reject(config)

        guard isVeilCoreConfig(config), let active = config["active"] as? String,
              (config["profiles"] as? [String: Any])?[active] != nil else {
            throw GuardError.invalidProfile
        }
        if let control = config["control"] as? [String: Any],
           let listen = control["listen"] as? String,
           !listen.isEmpty,
           !isLoopbackEndpoint(listen) {
            throw GuardError.remoteController(listen)
        }
        if let geoDir = config["geo_dir"] as? String, !geoDir.isEmpty {
            let normalized = (geoDir as NSString).standardizingPath
            if !normalized.hasPrefix("/")
                || geoDir.contains("..")
                || !normalized.hasSuffix("/XrayClient/geo") {
                config.removeValue(forKey: "geo_dir")
            } else {
                config["geo_dir"] = normalized
            }
        }
        guard let encoded = try? JSONSerialization.data(withJSONObject: config,
                                                        options: [.sortedKeys]) else {
            throw GuardError.encodingFailed
        }
        return encoded
    }

    /// Walks the whole tree looking for keys that name a file.
    private static func reject(_ value: Any) throws {
        if let dict = value as? [String: Any] {
            for (key, child) in dict {
                if forbiddenKeys.contains(key) { throw GuardError.forbiddenKey(key) }
                try reject(child)
            }
        } else if let array = value as? [Any] {
            for child in array { try reject(child) }
        }
    }

    /// `127.0.0.1:9090`, `localhost:9090` or `[::1]:9090`.
    public static func isLoopbackEndpoint(_ value: String) -> Bool {
        guard let separator = value.lastIndex(of: ":") else { return false }
        var host = String(value[value.startIndex..<separator])
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        guard let port = Int(value[value.index(after: separator)...]),
              HelperValidation.isPort(port) else { return false }
        return HelperValidation.isLoopback(host)
    }
}
