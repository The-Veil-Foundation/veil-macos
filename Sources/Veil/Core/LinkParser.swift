import Foundation

enum LinkParseError: Error, LocalizedError {
    case unsupportedScheme(String)
    case malformed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedScheme(let s): return "Unsupported link scheme: \(s)"
        case .malformed(let s): return "Malformed link: \(s)"
        }
    }
}

/// Parses proxy share links into `ProxyConfig`.
///
/// Supported:
///   vless://uuid@host:port?params#name
///   vmess://<base64 json>
///   trojan://password@host:port?params#name
///   ss://<base64 method:password>@host:port#name  (and SIP002 variants)
enum LinkParser {

    static func parse(_ raw: String) throws -> ProxyConfig {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeEnd = line.range(of: "://") else {
            throw LinkParseError.malformed(line)
        }
        let scheme = String(line[line.startIndex..<schemeEnd.lowerBound]).lowercased()

        var config = try parseScheme(scheme, line: line)
        splitServerDescription(&config)
        return config
    }

    /// Happ's convention, which Remnawave follows for a host with a Server
    /// Description: the fragment is `Name?serverDescription=<base64 text>`.
    /// Without this the whole thing, base64 included, became the name.
    static func splitServerDescription(_ config: inout ProxyConfig) {
        guard let marker = config.name.range(of: "?serverDescription=") else { return }
        let encoded = String(config.name[marker.upperBound...])
        let name = String(config.name[..<marker.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { config.name = name }
        let text = decodeBase64(encoded)
            .flatMap { String(data: $0, encoding: .utf8) }
            ?? encoded
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        config.serverDescription = trimmed.isEmpty ? nil : trimmed
    }

    /// Parses a single `http://` or `https://` URL as an HTTP(S) proxy node,
    /// without requiring proxy-specific hints (used when the user explicitly
    /// chooses "Proxy" over "Subscription" or edits an HTTP node's link).
    static func parseHTTPProxy(_ raw: String) throws -> ProxyConfig {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeEnd = line.range(of: "://") else {
            throw LinkParseError.malformed(line)
        }
        let scheme = String(line[line.startIndex..<schemeEnd.lowerBound]).lowercased()
        guard scheme == "http" || scheme == "https" else {
            throw LinkParseError.unsupportedScheme(scheme)
        }
        var config = try parseHTTPProxy(line, tls: scheme == "https", requireProxyShape: false)
        splitServerDescription(&config)
        return config
    }

    private static func parseScheme(_ scheme: String, line: String) throws -> ProxyConfig {
        switch scheme {
        case "vless":            return try parseVLESS(line)
        case "vmess":            return try parseVMess(line)
        case "trojan":           return try parseTrojan(line)
        case "ss":               return try parseShadowsocks(line)
        case "hysteria2", "hy2": return try parseHysteria2(line)
        case "tuic":             return try parseTUIC(line)
        case "anytls":           return try parseAnyTLS(line)
        case "wireguard", "wg":  return try parseWireGuard(line)
        case "socks", "socks5", "socks5h":
            return try parseSocks(line, defaultVersion: nil)
        case "socks4":
            return try parseSocks(line, defaultVersion: "4")
        case "socks4a":
            return try parseSocks(line, defaultVersion: "4a")
        case "tg":
            return try parseTelegramSocks(line)
        case "http":
            return try parseHTTPProxy(line, tls: false, requireProxyShape: true)
        case "https":
            return try parseHTTPProxy(line, tls: true, requireProxyShape: true)
        default:                 throw LinkParseError.unsupportedScheme(scheme)
        }
    }

    /// Parse many links separated by newlines, skipping any that fail.
    static func parseMany(_ text: String) -> [ProxyConfig] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            try? parse(String(line))
        }
    }

    // MARK: - VLESS

    private static func parseVLESS(_ line: String) throws -> ProxyConfig {
        guard let comps = URLComponents(string: line),
              let uuid = credential(comps.percentEncodedUser),
              let host = comps.host,
              let port = comps.port else {
            throw LinkParseError.malformed(line)
        }
        var cfg = ProxyConfig(name: fragmentName(comps) ?? host,
                              proto: .vless, address: host, port: port)
        cfg.uuid = uuid
        let q = queryDict(comps)
        cfg.encryption = q["encryption"] ?? "none"
        cfg.flow = q["flow"]
        applyTransport(&cfg, query: q)
        applySecurity(&cfg, query: q)
        return cfg
    }

    // MARK: - VMess (base64-encoded JSON payload)

    private static func parseVMess(_ line: String) throws -> ProxyConfig {
        let b64 = String(line.dropFirst("vmess://".count))
        guard let data = decodeBase64(b64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LinkParseError.malformed(line)
        }
        func str(_ k: String) -> String? {
            if let s = json[k] as? String { return s }
            if let n = json[k] as? NSNumber { return n.stringValue }
            return nil
        }
        guard let host = str("add"),
              let portStr = str("port"), let port = Int(portStr),
              let id = str("id") else {
            throw LinkParseError.malformed(line)
        }
        var cfg = ProxyConfig(name: str("ps") ?? host,
                              proto: .vmess, address: host, port: port)
        cfg.uuid = id
        cfg.alterId = Int(str("aid") ?? "0")
        cfg.network = TransportNetwork(rawValue: str("net") ?? "tcp") ?? .tcp
        cfg.path = str("path")
        cfg.host = str("host")
        cfg.serviceName = str("path") // grpc uses path field for serviceName in vmess links
        let tls = (str("tls") ?? "").lowercased()
        cfg.security = tls.contains("reality") ? .reality : (tls == "tls" ? .tls : .none)
        cfg.sni = str("sni") ?? str("host")
        if let alpn = str("alpn") { cfg.alpn = alpn.split(separator: ",").map(String.init) }
        return cfg
    }

    // MARK: - Trojan

    private static func parseTrojan(_ line: String) throws -> ProxyConfig {
        guard let comps = URLComponents(string: line),
              let pwd = credential(comps.percentEncodedUser),
              let host = comps.host,
              let port = comps.port else {
            throw LinkParseError.malformed(line)
        }
        var cfg = ProxyConfig(name: fragmentName(comps) ?? host,
                              proto: .trojan, address: host, port: port)
        cfg.password = pwd
        let q = queryDict(comps)
        applyTransport(&cfg, query: q)
        // Trojan defaults to TLS unless explicitly told otherwise.
        if q["security"] == nil { cfg.security = .tls }
        applySecurity(&cfg, query: q)
        return cfg
    }

    // MARK: - Shadowsocks (SIP002 + legacy base64)

    private static func parseShadowsocks(_ line: String) throws -> ProxyConfig {
        let name = URLComponents(string: line).flatMap(fragmentName)
        // Strip scheme and fragment.
        var body = String(line.dropFirst("ss://".count))
        if let hash = body.firstIndex(of: "#") { body = String(body[body.startIndex..<hash]) }

        var method: String?
        var password: String?
        var host: String?
        var port: Int?

        if let atIdx = body.firstIndex(of: "@") {
            // SIP002: ss://base64(method:pass)@host:port  OR  ss://method:pass@host:port
            let userInfo = String(body[body.startIndex..<atIdx])
            let hostPart = String(body[body.index(after: atIdx)...])
            let decodedUserInfo = decodeBase64(userInfo).flatMap { String(data: $0, encoding: .utf8) } ?? userInfo
            let mp = decodedUserInfo.split(separator: ":", maxSplits: 1).map(String.init)
            if mp.count == 2 { method = mp[0]; password = mp[1] }
            (host, port) = splitHostPort(hostPart)
        } else {
            // Legacy: ss://base64(method:pass@host:port)
            guard let data = decodeBase64(body),
                  let decoded = String(data: data, encoding: .utf8),
                  let atIdx = decoded.firstIndex(of: "@") else {
                throw LinkParseError.malformed(line)
            }
            let userInfo = String(decoded[decoded.startIndex..<atIdx])
            let hostPart = String(decoded[decoded.index(after: atIdx)...])
            let mp = userInfo.split(separator: ":", maxSplits: 1).map(String.init)
            if mp.count == 2 { method = mp[0]; password = mp[1] }
            (host, port) = splitHostPort(hostPart)
        }

        guard let h = host, let p = port, let m = method, let pw = password else {
            throw LinkParseError.malformed(line)
        }
        var cfg = ProxyConfig(name: name ?? h, proto: .shadowsocks, address: h, port: p)
        cfg.method = m
        cfg.password = pw
        return cfg
    }

    // MARK: - Hysteria2 (sing-box core)
    //
    // hysteria2://password@host:port?sni=...&obfs=salamander&obfs-password=...
    //   &insecure=1&alpn=h3#name   (hy2:// is an accepted alias)

    private static func parseHysteria2(_ line: String) throws -> ProxyConfig {
        guard let comps = URLComponents(string: line),
              let host = comps.host,
              let port = comps.port else {
            throw LinkParseError.malformed(line)
        }
        var cfg = ProxyConfig(name: fragmentName(comps) ?? host,
                              proto: .hysteria2, address: host, port: port)
        let q = queryDict(comps)
        // The userinfo carries the auth string. Some panels put it in the
        // query instead, and a few write `hysteria2://@host` with nothing in
        // front of the `@` at all — a node whose auth the panel never filled
        // in, which the server answers with its masquerade page rather than a
        // recognisable rejection.
        cfg.password = credential(comps.percentEncodedUser)
            ?? q["auth"] ?? q["auth_str"] ?? q["auth-str"] ?? q["password"]
        cfg.security = .tls
        cfg.sni = q["sni"] ?? q["peer"]
        cfg.allowInsecure = (q["insecure"] == "1" || q["insecure"] == "true")
        if let alpn = q["alpn"]?.removingPercentEncoding {
            cfg.alpn = alpn.split(separator: ",").map(String.init)
        }
        cfg.obfs = q["obfs"]
        cfg.obfsPassword = (q["obfs-password"] ?? q["obfs_password"])?.removingPercentEncoding
        if let up = q["upmbps"] ?? q["up"] { cfg.upMbps = Int(up) }
        if let down = q["downmbps"] ?? q["down"] { cfg.downMbps = Int(down) }
        cfg.fingerprint = q["fp"]
        return cfg
    }

    // MARK: - TUIC (sing-box core)
    //
    // tuic://uuid:password@host:port?sni=...&congestion_control=bbr
    //   &udp_relay_mode=native&alpn=h3&allow_insecure=0#name

    private static func parseTUIC(_ line: String) throws -> ProxyConfig {
        guard let comps = URLComponents(string: line),
              let host = comps.host,
              let port = comps.port else {
            throw LinkParseError.malformed(line)
        }
        var cfg = ProxyConfig(name: fragmentName(comps) ?? host,
                              proto: .tuic, address: host, port: port)
        // userinfo = uuid:password
        cfg.uuid = credential(comps.percentEncodedUser)
        cfg.password = credential(comps.percentEncodedPassword)
        let q = queryDict(comps)
        cfg.security = .tls
        cfg.sni = q["sni"] ?? q["peer"]
        cfg.allowInsecure = (q["allow_insecure"] == "1" || q["allow_insecure"] == "true"
                             || q["insecure"] == "1" || q["insecure"] == "true")
        if let alpn = q["alpn"]?.removingPercentEncoding {
            cfg.alpn = alpn.split(separator: ",").map(String.init)
        }
        cfg.congestionControl = q["congestion_control"] ?? q["congestion"]
        cfg.udpRelayMode = q["udp_relay_mode"]
        cfg.fingerprint = q["fp"]
        return cfg
    }

    // MARK: - AnyTLS (sing-box core)
    //
    // anytls://password@host:port?sni=...&insecure=0&alpn=h2,http/1.1#name

    private static func parseAnyTLS(_ line: String) throws -> ProxyConfig {
        guard let comps = URLComponents(string: line),
              let host = comps.host,
              let port = comps.port else {
            throw LinkParseError.malformed(line)
        }
        var cfg = ProxyConfig(name: fragmentName(comps) ?? host,
                              proto: .anytls, address: host, port: port)
        // Some share formats put the password in the password slot instead.
        cfg.password = credential(comps.percentEncodedUser)
            ?? credential(comps.percentEncodedPassword)
        let q = queryDict(comps)
        cfg.security = .tls
        cfg.sni = q["sni"] ?? q["peer"] ?? q["host"]
        cfg.allowInsecure = (q["insecure"] == "1" || q["insecure"] == "true"
                             || q["allowInsecure"] == "1" || q["allowInsecure"] == "true")
        if let alpn = q["alpn"]?.removingPercentEncoding {
            cfg.alpn = alpn.split(separator: ",").map(String.init)
        }
        cfg.fingerprint = q["fp"]
        return cfg
    }

    // MARK: - WireGuard (sing-box endpoint)
    //
    // Two accepted forms:
    //  1. URI: wireguard://<privkey>@host:port?publickey=...&address=10.0.0.2/32
    //          &reserved=0,0,0&mtu=1408&presharedkey=...#name
    //  2. A standard wg-quick .conf paste with [Interface]/[Peer] sections.

    private static func parseWireGuard(_ line: String) throws -> ProxyConfig {
        guard let comps = URLComponents(string: line),
              let host = comps.host,
              let port = comps.port else {
            throw LinkParseError.malformed(line)
        }
        var cfg = ProxyConfig(name: fragmentName(comps) ?? host,
                              proto: .wireguard, address: host, port: port)
        // userinfo carries the local private key.
        let q = queryDict(comps)
        cfg.privateKey = credential(comps.percentEncodedUser)
            ?? q["privatekey"] ?? q["secretkey"]
        cfg.peerPublicKey = q["publickey"] ?? q["public_key"] ?? q["peer_public_key"]
        cfg.presharedKey = q["presharedkey"] ?? q["pre_shared_key"]
        if let addr = (q["address"] ?? q["ip"])?.removingPercentEncoding {
            cfg.localAddresses = addr.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
        }
        if let allowed = (q["allowedips"] ?? q["allowed_ips"])?.removingPercentEncoding {
            cfg.allowedIPs = splitList(allowed)
        }
        if let mtu = q["mtu"] { cfg.mtu = Int(mtu) }
        if let reserved = q["reserved"]?.removingPercentEncoding {
            let parts = reserved.split(separator: ",").compactMap {
                Int($0.trimmingCharacters(in: .whitespaces))
            }
            if parts.count == 3 { cfg.reserved = parts }
        }
        return cfg
    }

    /// Parses a wg-quick `.conf` text into a `ProxyConfig`. Public so the add
    /// sheet can detect and feed raw config pastes that aren't URI links.
    static func parseWireGuardConf(_ text: String, name: String? = nil) -> ProxyConfig? {
        var privateKey: String?
        var addresses: [String] = []
        var mtu: Int?
        var peerPublicKey: String?
        var presharedKey: String?
        var allowedIPs: [String] = []
        var endpointHost: String?
        var endpointPort: Int?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let l = rawLine.trimmingCharacters(in: .whitespaces)
            guard let eq = l.firstIndex(of: "="), !l.hasPrefix("#"), !l.hasPrefix("[") else { continue }
            let key = l[l.startIndex..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = l[l.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "privatekey":   privateKey = value
            case "address":      addresses = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            case "mtu":          mtu = Int(value)
            case "publickey":    peerPublicKey = value
            case "presharedkey": presharedKey = value
            case "allowedips":   allowedIPs = splitList(value)
            case "endpoint":
                let (h, p) = splitHostPort(value)
                endpointHost = h; endpointPort = p
            default: break
            }
        }

        guard let host = endpointHost, let port = endpointPort,
              privateKey != nil, peerPublicKey != nil else {
            return nil
        }
        var cfg = ProxyConfig(name: name ?? host, proto: .wireguard, address: host, port: port)
        cfg.privateKey = privateKey
        cfg.peerPublicKey = peerPublicKey
        cfg.presharedKey = presharedKey
        cfg.localAddresses = addresses.isEmpty ? nil : addresses
        cfg.allowedIPs = allowedIPs.isEmpty ? nil : allowedIPs
        cfg.mtu = mtu
        return cfg
    }

    // MARK: - SOCKS (socks5 / socks5h / socks4 / socks4a / tg://socks)

    private static func parseSocks(_ line: String, defaultVersion: String?) throws -> ProxyConfig {
        let comps: URLComponents
        if let direct = URLComponents(string: line),
           let host = direct.host, !host.isEmpty,
           let port = direct.port, (1...65535).contains(port) {
            comps = direct
        } else if let schemeEnd = line.range(of: "://") {
            // Legacy full-base64 body: socks://base64(user:pass@host:port)#name
            let scheme = String(line[..<schemeEnd.lowerBound])
            var body = String(line[schemeEnd.upperBound...])
            var fragSuffix = ""
            if let hash = body.firstIndex(of: "#") {
                fragSuffix = String(body[hash...])
                body = String(body[..<hash])
            }
            guard let data = decodeBase64(body),
                  let decoded = String(data: data, encoding: .utf8),
                  !decoded.isEmpty else {
                throw LinkParseError.malformed(line)
            }
            let rebuilt = decoded.contains("#")
                ? "\(scheme)://\(decoded)"
                : "\(scheme)://\(decoded)\(fragSuffix)"
            guard let decodedComps = URLComponents(string: rebuilt),
                  let host = decodedComps.host, !host.isEmpty,
                  let port = decodedComps.port, (1...65535).contains(port) else {
                throw LinkParseError.malformed(line)
            }
            comps = decodedComps
        } else {
            throw LinkParseError.malformed(line)
        }

        let host = unbracketed(comps.host!)
        let port = comps.port!
        let q = queryDict(comps)
        let name = fragmentName(comps)
            ?? nonEmpty(q["remarks"])
            ?? nonEmpty(q["remark"])
            ?? host

        var cfg = ProxyConfig(name: name, proto: .socks, address: host, port: port)
        if let pass = credential(comps.percentEncodedPassword) {
            cfg.username = credential(comps.percentEncodedUser)
            cfg.password = pass
        } else if let rawUser = credential(comps.percentEncodedUser) {
            // v2rayN / Shadowrocket style: socks://base64(user:pass)@host:port
            if let (user, pass) = decodeBase64Userinfo(rawUser) {
                cfg.username = user
                cfg.password = pass
            } else {
                cfg.username = rawUser
            }
        }

        if let defaultVersion {
            cfg.socksVersion = defaultVersion
        } else if let ver = q["version"]?.lowercased(), ver == "4" || ver == "4a" {
            cfg.socksVersion = ver
        }
        return cfg
    }

    private static func parseTelegramSocks(_ line: String) throws -> ProxyConfig {
        guard let comps = URLComponents(string: line),
              comps.host?.lowercased() == "socks" else {
            throw LinkParseError.unsupportedScheme("tg")
        }
        let q = queryDict(comps)
        guard let server = nonEmpty(q["server"]),
              let portStr = q["port"],
              let port = Int(portStr),
              (1...65535).contains(port) else {
            throw LinkParseError.malformed(line)
        }
        let name = fragmentName(comps)
            ?? nonEmpty(q["remarks"])
            ?? nonEmpty(q["remark"])
            ?? server
        var cfg = ProxyConfig(name: name, proto: .socks, address: server, port: port)
        cfg.username = nonEmpty(q["user"])
        cfg.password = nonEmpty(q["pass"])
        return cfg
    }

    // MARK: - HTTP / HTTPS proxy

    private static let allowedHTTPProxyQueryKeys: Set<String> = [
        "sni", "peer", "insecure", "allowinsecure", "alpn", "fp", "path", "remarks", "remark"
    ]

    private static func parseHTTPProxy(_ line: String, tls: Bool, requireProxyShape: Bool) throws -> ProxyConfig {
        guard let comps = URLComponents(string: line),
              let rawHost = comps.host, !rawHost.isEmpty else {
            throw LinkParseError.malformed(line)
        }

        let user = credential(comps.percentEncodedUser)
        let pass = credential(comps.percentEncodedPassword)
        let hasAuth = (user != nil || pass != nil)
        let rawPath = comps.path
        let hasMeaningfulPath = !rawPath.isEmpty && rawPath != "/"
        let q = queryDict(comps)

        if requireProxyShape {
            let authProxy = hasAuth && !hasMeaningfulPath
            let portProxy = comps.port != nil
                && !hasMeaningfulPath
                && q.keys.allSatisfy { allowedHTTPProxyQueryKeys.contains($0.lowercased()) }
            guard authProxy || portProxy else {
                throw LinkParseError.unsupportedScheme(tls ? "https" : "http")
            }
        }

        let port = comps.port ?? (tls ? 443 : 80)
        guard (1...65535).contains(port) else {
            throw LinkParseError.malformed(line)
        }

        let host = unbracketed(rawHost)
        let name = fragmentName(comps)
            ?? nonEmpty(q["remarks"])
            ?? nonEmpty(q["remark"])
            ?? host
        var cfg = ProxyConfig(name: name, proto: .http, address: host, port: port)
        cfg.username = user
        cfg.password = pass
        cfg.security = tls ? .tls : .none
        if let queryPath = nonEmpty(q["path"]), queryPath != "/" {
            cfg.path = queryPath
        } else if hasMeaningfulPath {
            cfg.path = rawPath
        }
        if tls {
            cfg.sni = nonEmpty(q["sni"]) ?? nonEmpty(q["peer"])
            cfg.allowInsecure = (q["insecure"] == "1" || q["insecure"] == "true"
                                 || q["allowInsecure"] == "1" || q["allowInsecure"] == "true")
            if let alpn = nonEmpty(q["alpn"]) {
                let parts = splitList(alpn)
                if !parts.isEmpty { cfg.alpn = parts }
            }
            cfg.fingerprint = nonEmpty(q["fp"])
        }
        return cfg
    }

    private static func decodeBase64Userinfo(_ raw: String) -> (String, String)? {
        guard !raw.contains(":") else { return nil }
        let base64Chars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=-_")
        guard raw.unicodeScalars.allSatisfy({ base64Chars.contains($0) }),
              let data = decodeBase64(raw),
              let decoded = String(data: data, encoding: .utf8),
              decoded.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
            return nil
        }
        let parts = decoded.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func unbracketed(_ host: String) -> String {
        host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    }

    // MARK: - Shared helpers

    /// Splits a comma-separated list, dropping blanks. `AllowedIPs` and
    /// `Address` are both written this way.
    private static func splitList(_ value: String) -> [String] {
        value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func applyTransport(_ cfg: inout ProxyConfig, query q: [String: String]) {
        if let net = q["type"] ?? q["net"] {
            cfg.network = TransportNetwork(rawValue: net) ?? .tcp
        }
        cfg.path = q["path"]?.removingPercentEncoding ?? q["path"]
        cfg.host = q["host"]?.removingPercentEncoding ?? q["host"]
        cfg.serviceName = q["serviceName"]?.removingPercentEncoding ?? q["serviceName"]
        // XHTTP transport (a.k.a. SplitHTTP). `mode` selects the upload strategy.
        cfg.xhttpMode = q["mode"]
        // XHTTP extra JSON (xmux, xPaddingBytes, etc.) — preserve it verbatim
        // so the config builder can pass it to the core.
        if let extraRaw = q["extra"]?.removingPercentEncoding, !extraRaw.isEmpty {
            cfg.xhttpExtra = extraRaw
        }
        // Padding can arrive either as a flat `x_padding_bytes` param or nested
        // inside the `extra` JSON object (xPaddingBytes). Prefer the explicit one.
        if let pad = q["x_padding_bytes"] ?? q["xPaddingBytes"] {
            cfg.xPaddingBytes = pad.removingPercentEncoding ?? pad
        } else if let extraRaw = cfg.xhttpExtra,
                  let data = extraRaw.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pad = json["xPaddingBytes"] as? String {
            cfg.xPaddingBytes = pad
        }
    }

    private static func applySecurity(_ cfg: inout ProxyConfig, query q: [String: String]) {
        if let sec = q["security"] {
            cfg.security = StreamSecurity(rawValue: sec) ?? .none
        }
        cfg.sni = q["sni"] ?? q["peer"] ?? cfg.host
        cfg.fingerprint = q["fp"]
        if let alpn = q["alpn"]?.removingPercentEncoding {
            cfg.alpn = alpn.split(separator: ",").map(String.init)
        }
        cfg.allowInsecure = (q["allowInsecure"] == "1" || q["allowInsecure"] == "true")
        // Reality
        cfg.publicKey = q["pbk"]
        cfg.shortId = q["sid"]
        cfg.spiderX = q["spx"]?.removingPercentEncoding
    }

    /// A credential out of the link's userinfo, percent-decoded exactly once.
    ///
    /// `URLComponents.user` and `.password` are already decoded, so the
    /// `comps.user.removingPercentEncoding` this replaces decoded twice: a
    /// password that really contains `%40` arrived as one containing `@`, and
    /// one ending in a bare `%` decoded to nil and was dropped. Empty userinfo
    /// — `hysteria2://@host:port`, which is what a panel writes for a node
    /// whose auth string it never filled in — reads as no credential rather
    /// than as an empty one, so the node can be reported as incomplete
    /// instead of failing authentication at the far end.
    private static func credential(_ percentEncoded: String?) -> String? {
        guard let percentEncoded, !percentEncoded.isEmpty else { return nil }
        let decoded = percentEncoded.removingPercentEncoding ?? percentEncoded
        return decoded.isEmpty ? nil : decoded
    }

    private static func queryDict(_ comps: URLComponents) -> [String: String] {
        var dict: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            dict[item.name] = item.value
        }
        return dict
    }

    private static func fragmentName(_ comps: URLComponents) -> String? {
        guard let frag = comps.fragment, !frag.isEmpty else { return nil }
        return frag.removingPercentEncoding ?? frag
    }

    private static func splitHostPort(_ s: String) -> (String?, Int?) {
        guard let colon = s.lastIndex(of: ":") else { return (s, nil) }
        let host = String(s[s.startIndex..<colon])
        let port = Int(s[s.index(after: colon)...])
        return (host, port)
    }

    /// Decode base64 tolerant of URL-safe alphabet and missing padding.
    static func decodeBase64(_ s: String) -> Data? {
        var str = s
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let remainder = str.count % 4
        if remainder > 0 {
            str.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: str)
    }
}
