// macOS-only: builds JSON configurations for the bundled Rust `veil-core`
// binary (based on ryNet core). The iOS build uses Xray-core directly.
#if os(macOS)
import Foundation

/// Builds `veil-core run -c` and `veil-core ping -c` JSON payloads.
///
/// `veil-core` handles all Veil protocols — VLESS (REALITY, Vision, XHTTP,
/// gRPC, WS, HTTPUpgrade, post-quantum encryption), Hysteria2, TUIC v5,
/// AnyTLS, WireGuard, Trojan, VMess AEAD, Shadowsocks (AEAD & 2022), SOCKS,
/// and HTTP — natively in a single Rust binary with built-in macOS `utun` and
/// Darwin `libproc` per-process routing.
enum VeilCoreProfileBuilder {

    /// Protocols natively supported by `veil-core` (all Veil protocols).
    static func supports(_ server: ProxyConfig) -> Bool {
        guard supportsSingle(server) else { return false }
        if let alts = server.alternates {
            return alts.allSatisfy(supportsSingle)
        }
        return true
    }

    private static func supportsSingle(_ server: ProxyConfig) -> Bool {
        switch server.proto {
        case .vless, .vmess, .trojan, .hysteria2, .tuic, .anytls, .wireguard, .shadowsocks, .socks, .http:
            return true
        }
    }

    /// Whether `veil-core` should handle this connection. Since `veil-core` now
    /// supports every protocol and per-server/per-group routing rules, this is
    /// true whenever the bundled `veil-core` binary is present.
    static func canHandle(server: ProxyConfig, rules: [RoutingRule]) -> Bool {
        CoreBinary.locate("veil-core") != nil && supports(server)
    }

    /// Builds a single-node (or balancer) profile object that `rv-config` parses.
    static func singleProfileObject(for server: ProxyConfig,
                                    balancerStrategy: BalancerStrategy = .leastPing,
                                    extraServers: [ProxyConfig] = [],
                                    groups: [ServerGroup] = [],
                                    rules: [RoutingRule] = []) -> [String: Any] {
        // When routing rules target specific servers or groups, build a unified
        // multi-outbound Xray-format profile so `rv-core`'s Engine routes each
        // rule directly to the target outbound or balancer.
        let profileRules = rules.filter { rule in
            guard rule.enabled else { return false }
            switch rule.target {
            case .server, .group: return true
            default: return false
            }
        }
        if !profileRules.isEmpty {
            return multiOutboundProfile(active: server,
                                        allServers: extraServers,
                                        groups: groups,
                                        rules: profileRules,
                                        balancerStrategy: balancerStrategy)
        }

        switch server.proto {
        case .vless, .vmess, .trojan, .shadowsocks:
            return XrayConfigBuilder.build(for: server,
                                           ports: InboundPorts(),
                                           rules: [],
                                           logLevel: "warning",
                                           balancerStrategy: balancerStrategy)
        case .hysteria2, .tuic, .anytls, .wireguard, .socks, .http:
            return SingBoxConfigBuilder.build(for: server,
                                              ports: InboundPorts(),
                                              rules: [],
                                              logLevel: "warning")
        }
    }

    /// Builds a multi-outbound `rv-config` profile with named server outbounds
    /// and group balancers for rules targeting `.server(UUID)` or `.group(UUID)`.
    private static func multiOutboundProfile(active: ProxyConfig,
                                             allServers: [ProxyConfig],
                                             groups: [ServerGroup],
                                             rules: [RoutingRule],
                                             balancerStrategy: BalancerStrategy) -> [String: Any] {
        let serverByID = Dictionary(uniqueKeysWithValues: allServers.map { ($0.id, $0) })
        let groupByID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })

        var outbounds: [[String: Any]] = [outboundObject(for: active, tag: "proxy")]
        var addedTags: Set<String> = ["proxy", "direct", "block"]
        var balancers: [[String: Any]] = []
        var addedBalancers: Set<String> = []
        var xrayRules: [[String: Any]] = []

        func ensureServer(_ srv: ProxyConfig) -> String {
            let tag = ProfileTags.server(srv.id)
            if addedTags.insert(tag).inserted {
                outbounds.append(outboundObject(for: srv, tag: tag))
            }
            return tag
        }

        for rule in rules {
            var entry: [String: Any] = ["type": "field"]
            if !rule.domains.isEmpty { entry["domain"] = rule.domains }
            if !rule.ips.isEmpty { entry["ip"] = rule.ips }
            let ports = portMatchers(rule.port)
            if !ports.isEmpty {
                entry[rule.direction == .source ? "sourcePort" : "port"] = ports.joined(separator: ",")
            }
            guard entry.count > 1 else { continue }

            switch rule.target {
            case .server(let id):
                guard let srv = serverByID[id] else { continue }
                entry["outboundTag"] = ensureServer(srv)
                xrayRules.append(entry)
            case .group(let id):
                guard let group = groupByID[id] else { continue }
                let members = group.memberIDs.compactMap { serverByID[$0] }
                guard !members.isEmpty else { continue }
                let memberTags = members.map(ensureServer)
                if memberTags.count == 1 {
                    entry["outboundTag"] = memberTags[0]
                } else {
                    let bTag = ProfileTags.group(group.id)
                    if addedBalancers.insert(bTag).inserted {
                        balancers.append([
                            "tag": bTag,
                            "selector": memberTags,
                            "strategy": ["type": balancerStrategy.rawValue]
                        ])
                    }
                    entry["balancerTag"] = bTag
                }
                xrayRules.append(entry)
            default:
                break
            }
        }

        outbounds.append(["tag": "direct", "protocol": "freedom"])
        outbounds.append(["tag": "block", "protocol": "blackhole"])

        var routing: [String: Any] = ["rules": xrayRules]
        if !balancers.isEmpty {
            routing["balancers"] = balancers
        }
        return [
            "outbounds": outbounds,
            "routing": routing
        ]
    }

    /// Converts a single `ProxyConfig` into an `rv-config` native outbound dict.
    private static func outboundObject(for server: ProxyConfig, tag: String) -> [String: Any] {
        switch server.proto {
        case .vless, .vmess, .trojan, .shadowsocks:
            let built = XrayConfigBuilder.build(for: server, ports: InboundPorts(), rules: [], logLevel: "warning")
            if var first = (built["outbounds"] as? [[String: Any]])?.first {
                first["tag"] = tag
                return first
            }
        case .tuic:
            return [
                "tag": tag,
                "protocol": "tuic",
                "settings": [
                    "address": server.address,
                    "port": server.port,
                    "uuid": server.uuid ?? "",
                    "password": server.password ?? "",
                    "congestion_control": server.congestionControl ?? "bbr",
                    "udp_relay_mode": server.udpRelayMode ?? "native"
                ],
                "streamSettings": [
                    "network": "tcp",
                    "security": "tls",
                    "tlsSettings": [
                        "serverName": (server.sni?.isEmpty == false ? server.sni! : server.address),
                        "alpn": server.alpn ?? ["h3"],
                        "allowInsecure": server.allowInsecure
                    ]
                ]
            ]
        case .anytls:
            return [
                "tag": tag,
                "protocol": "anytls",
                "settings": [
                    "address": server.address,
                    "port": server.port,
                    "password": server.password ?? ""
                ],
                "streamSettings": [
                    "network": "tcp",
                    "security": "tls",
                    "tlsSettings": [
                        "serverName": (server.sni?.isEmpty == false ? server.sni! : server.address),
                        "alpn": server.alpn ?? ["h2", "http/1.1"],
                        "allowInsecure": server.allowInsecure
                    ]
                ]
            ]
        case .wireguard:
            var peer: [String: Any] = [
                "address": server.address,
                "port": server.port,
                "public_key": server.peerPublicKey ?? ""
            ]
            if let psk = server.presharedKey, !psk.isEmpty { peer["pre_shared_key"] = psk }
            if let reserved = server.reserved, reserved.count == 3 { peer["reserved"] = reserved }
            var settings: [String: Any] = [
                "address": server.localAddresses ?? ["10.0.0.2/32"],
                "private_key": server.privateKey ?? "",
                "peers": [peer]
            ]
            if let mtu = server.mtu { settings["mtu"] = mtu }
            return ["tag": tag, "protocol": "wireguard", "settings": settings]
        case .hysteria2:
            var st: [String: Any] = [
                "network": "hysteria",
                "hysteriaSettings": ["version": 2, "auth": server.password ?? ""],
                "security": "tls",
                "tlsSettings": [
                    "serverName": (server.sni?.isEmpty == false ? server.sni! : server.address),
                    "alpn": server.alpn ?? ["h3"],
                    "allowInsecure": server.allowInsecure
                ]
            ]
            if let obfs = server.obfs, !obfs.isEmpty {
                st["finalmask"] = ["udp": [["type": obfs, "settings": ["password": server.obfsPassword ?? ""]]]]
            }
            return [
                "tag": tag,
                "protocol": "hysteria",
                "settings": ["address": server.address, "port": server.port, "version": 2],
                "streamSettings": st
            ]
        case .socks, .http:
            var srv: [String: Any] = ["address": server.address, "port": server.port]
            if let u = server.username, !u.isEmpty {
                srv["users"] = [["user": u, "pass": server.password ?? ""]]
            }
            return [
                "tag": tag,
                "protocol": server.proto == .socks ? "socks" : "http",
                "settings": ["servers": [srv], "version": server.effectiveSocksVersion]
            ]
        }
        return ["tag": tag, "protocol": "freedom"]
    }

    /// Builds the full `veil-core run -c` JSON object.
    static func buildRunConfig(active: ProxyConfig,
                               allServers: [ProxyConfig],
                               settings: AppSettings,
                               ports: InboundPorts,
                               includeTun: Bool,
                               controlPort: Int,
                               controlSecret: String,
                               geoDir: String? = nil) -> [String: Any] {
        let activeTag = ProfileTags.server(active.id)
        var profiles: [String: Any] = [:]

        // Include the active server and all other supported servers so the
        // Clash-compatible Control API can hot-switch without restarting.
        var candidates = allServers.filter(supports)
        if !candidates.contains(where: { $0.id == active.id }) {
            candidates.append(active)
        }
        for candidate in candidates {
            let tag = ProfileTags.server(candidate.id)
            profiles[tag] = singleProfileObject(for: candidate,
                                                balancerStrategy: settings.balancerStrategy,
                                                extraServers: allServers,
                                                groups: settings.serverGroups,
                                                rules: settings.effectiveRoutingRules)
        }

        let userRules = mihomoRules(from: settings.effectiveRoutingRules)
        var dnsServers: [String] = []
        var fakeDns = settings.dns.enabled && settings.dns.fakeIPEnabled
        if settings.dns.enabled {
            let sanitized = settings.dns.sanitized()
            for entry in sanitized.servers {
                if entry.kind == .fakeip {
                    fakeDns = true
                    continue
                }
                let host = entry.server.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !host.isEmpty else { continue }
                let hostPort = entry.port.map { "\(host):\($0)" } ?? host
                switch entry.kind {
                case .local, .fakeip:
                    break
                case .udp:
                    dnsServers.append(hostPort)
                case .tcp:
                    dnsServers.append("tcp://\(hostPort)")
                case .tls:
                    dnsServers.append("tls://\(hostPort)")
                case .https, .h3:
                    let path = entry.path.isEmpty ? "/dns-query" : entry.path
                    dnsServers.append("https://\(hostPort)\(path)")
                case .quic:
                    dnsServers.append("quic://\(hostPort)")
                }
            }
        }

        let options: [String: Any] = [
            "routingMode": "custom",
            "userRules": userRules,
            "dns": dnsServers,
            "fakeDns": fakeDns,
            "ipv4Only": false,
            "debugLog": settings.logLevel == .debug
        ]

        var config: [String: Any] = [
            "log_level": settings.logLevel.rawValue,
            "socks_port": ports.socks,
            "http_port": ports.http,
            "tun": [
                "enabled": includeTun,
                "mtu": 1500,
                "ipv4_only": false
            ],
            "active": activeTag,
            "profiles": profiles,
            "options": options
        ]

        if let geoDir, !geoDir.isEmpty {
            config["geo_dir"] = geoDir
        }

        if controlPort > 0 {
            config["control"] = [
                "listen": "127.0.0.1:\(controlPort)",
                "secret": controlSecret
            ]
        }

        return config
    }

    static func jsonData(active: ProxyConfig,
                         allServers: [ProxyConfig],
                         settings: AppSettings,
                         ports: InboundPorts,
                         includeTun: Bool,
                         controlPort: Int,
                         controlSecret: String,
                         geoDir: String? = nil) throws -> Data {
        let obj = buildRunConfig(active: active,
                                 allServers: allServers,
                                 settings: settings,
                                 ports: ports,
                                 includeTun: includeTun,
                                 controlPort: controlPort,
                                 controlSecret: controlSecret,
                                 geoDir: geoDir)
        return try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }

    /// Veil Core parses inclusive ranges with a dash and requires both bounds.
    private static func portMatchers(_ spec: String) -> [String] {
        let parsed = MatcherSyntax.ports(spec)
        return parsed.ports.map(String.init) + parsed.ranges.map { range in
            let parts = range.split(separator: ":", omittingEmptySubsequences: false)
            return "\(parts[0].isEmpty ? "1" : parts[0])-\(parts[1].isEmpty ? "65535" : parts[1])"
        }
    }

    /// Translates Veil's `RoutingRule` list into mihomo rule syntax for `rv-rules`.
    static func mihomoRules(from rules: [RoutingRule]) -> String {
        var lines: [String] = []
        for rule in rules where rule.enabled {
            let target: String
            switch rule.target {
            case .direct: target = "DIRECT"
            case .block:  target = "REJECT"
            default:      target = "PROXY"
            }

            for proc in rule.processNames {
                let name = proc.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    lines.append("PROCESS-NAME,\(name),\(target)")
                }
            }
            for path in rule.processPaths {
                let name = URL(fileURLWithPath: path).lastPathComponent
                if !name.isEmpty {
                    lines.append("PROCESS-NAME,\(name),\(target)")
                }
            }
            for rawDomain in rule.domains {
                let d = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !d.isEmpty else { continue }
                if let rest = d.stripPrefix("full:") {
                    lines.append("DOMAIN,\(rest),\(target)")
                } else if let rest = d.stripPrefix("domain:") {
                    lines.append("DOMAIN-SUFFIX,\(rest),\(target)")
                } else if let rest = d.stripPrefix("keyword:") {
                    lines.append("DOMAIN-KEYWORD,\(rest),\(target)")
                } else if let rest = d.stripPrefix("geosite:") {
                    lines.append("GEOSITE,\(rest),\(target)")
                } else if !d.hasPrefix("regexp:") {
                    lines.append("DOMAIN-SUFFIX,\(d),\(target)")
                }
            }
            for rawIP in rule.ips {
                let ip = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !ip.isEmpty else { continue }
                if let rest = ip.stripPrefix("geoip:") {
                    lines.append("GEOIP,\(rest),\(target)")
                } else if ip.contains("/") {
                    let kind = ip.contains(":") ? "IP-CIDR6" : "IP-CIDR"
                    lines.append("\(kind),\(ip),\(target),no-resolve")
                } else if ip.contains(":") {
                    lines.append("IP-CIDR6,\(ip)/128,\(target),no-resolve")
                } else {
                    lines.append("IP-CIDR,\(ip)/32,\(target),no-resolve")
                }
            }
            if rule.domains.isEmpty && rule.ips.isEmpty && rule.processNames.isEmpty && rule.processPaths.isEmpty {
                // Source-port matching is unavailable in the current core. Keep
                // the direction explicit so it cannot match destination ports.
                let kind = rule.direction == .source ? "SRC-PORT" : "DST-PORT"
                for port in portMatchers(rule.port) {
                    lines.append("\(kind),\(port),\(target)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Builds a `veil-core ping -c` JSON payload for parallel real-delay probing.
    static func pingRequestData(items: [(id: String, node: ProxyConfig)],
                                url: URL,
                                timeout: TimeInterval,
                                concurrency: Int) throws -> Data {
        let encodedItems: [[String: Any]] = items.map { item in
            [
                "id": item.id,
                "profile": singleProfileObject(for: item.node)
            ]
        }
        let payload: [String: Any] = [
            "url": url.absoluteString,
            "timeout_ms": Int((timeout * 1000).rounded()),
            "concurrency": max(1, concurrency),
            "items": encodedItems
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}

private extension String {
    func stripPrefix(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        return String(dropFirst(prefix.count))
    }
}
#endif
