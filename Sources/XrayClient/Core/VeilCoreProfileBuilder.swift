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
    private static func singleProfileObject(for server: ProxyConfig,
                                            balancerStrategy: BalancerStrategy = .leastPing) -> [String: Any] {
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

    /// Compile the ordered client rules once. Each switchable profile needs
    /// the named outbounds, but the predicates live only in options.routingRules.
    private struct RoutingPlan {
        var rules: [[String: Any]] = []
        var outbounds: [[String: Any]] = []
        var balancers: [[String: Any]] = []
    }

    private static func routingPlan(_ settings: AppSettings, servers: [ProxyConfig]) -> RoutingPlan {
        let serverByID = Dictionary(servers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let groupByID = Dictionary(settings.serverGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var plan = RoutingPlan()
        var addedTags: Set<String> = []
        var addedBalancers: Set<String> = []

        func ensureServer(_ server: ProxyConfig) -> String {
            let tag = ProfileTags.server(server.id)
            if addedTags.insert(tag).inserted {
                plan.outbounds.append(outboundObject(for: server, tag: tag))
            }
            return tag
        }

        // A downloaded list can contain independent domain and IP entries.
        // Hand-written rules instead require every populated field to match.
        let lists = Set(CommunityListManager.rules(for: settings).map(\.id))
        for rule in settings.effectiveRoutingRules where rule.enabled {
            guard var entry = matchers(for: rule) else { continue }
            switch rule.target {
            case .server(let id):
                guard let server = serverByID[id] else { continue }
                entry["outboundTag"] = ensureServer(server)
            case .group(let id):
                guard let group = groupByID[id] else { continue }
                let members = group.memberIDs.compactMap { serverByID[$0] }
                guard let first = members.first else { continue }
                if group.kind == .selector {
                    let picked = members.first { $0.id == group.selectedID } ?? first
                    entry["outboundTag"] = ensureServer(picked)
                } else {
                    let tags = members.map(ensureServer)
                    if tags.count == 1 {
                        entry["outboundTag"] = tags[0]
                    } else {
                        if addedBalancers.insert(group.tag).inserted {
                            plan.balancers.append(["tag": group.tag, "selector": tags,
                                                   "strategy": ["type": settings.balancerStrategy.rawValue]])
                        }
                        entry["balancerTag"] = group.tag
                    }
                }
            default:
                entry["outboundTag"] = rule.target.tag
            }
            if lists.contains(rule.id), entry["ip"] != nil, entry["domain"] != nil {
                plan.rules.append(entry.filter { $0.key != "ip" })
                entry["domain"] = nil
            }
            plan.rules.append(entry)
        }
        return plan
    }

    /// Keep constraints together so a partial match cannot bypass the proxy.
    static func matchers(for rule: RoutingRule) -> [String: Any]? {
        guard !rule.invert, rule.ruleSets.isEmpty, rule.clashMode.isEmpty,
              rule.direction != .source || rule.ips.isEmpty else { return nil }
        var entry: [String: Any] = [:]
        if !rule.domains.isEmpty {
            entry["domain"] = rule.domains.map { $0.contains(":") ? $0 : "domain:" + $0 }
        }
        if !rule.ips.isEmpty { entry["ip"] = rule.ips }
        let processes = rule.processNames + rule.processPaths.map { URL(fileURLWithPath: $0).lastPathComponent }
        if !processes.isEmpty { entry["processName"] = processes }
        if !rule.network.isEmpty {
            guard ["tcp", "udp"].contains(rule.network.lowercased()) else { return nil }
            entry["network"] = rule.network.lowercased()
        }
        if !rule.protocols.isEmpty { entry["protocol"] = rule.protocols }
        if !rule.port.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let ports = portMatchers(rule.port)
            guard !ports.isEmpty else { return nil }
            entry[rule.direction == .source ? "sourcePort" : "port"] = ports.joined(separator: ",")
        }
        return entry.isEmpty ? nil : entry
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
                        "serverName": (server.sni.flatMap { $0.isEmpty ? nil : $0 } ?? server.address),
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
                        "serverName": (server.sni.flatMap { $0.isEmpty ? nil : $0 } ?? server.address),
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
                    "serverName": (server.sni.flatMap { $0.isEmpty ? nil : $0 } ?? server.address),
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
        let plan = routingPlan(settings, servers: candidates)
        for candidate in candidates {
            let tag = ProfileTags.server(candidate.id)
            if plan.outbounds.isEmpty {
                profiles[tag] = singleProfileObject(for: candidate, balancerStrategy: settings.balancerStrategy)
            } else if candidate.isBalancer {
                var base = singleProfileObject(for: candidate, balancerStrategy: settings.balancerStrategy)
                var outbounds = (base["outbounds"] as? [[String: Any]]) ?? []
                let existingTags = Set(outbounds.compactMap { $0["tag"] as? String })
                outbounds.append(contentsOf: plan.outbounds.filter {
                    guard let t = $0["tag"] as? String else { return true }
                    return !existingTags.contains(t)
                })
                base["outbounds"] = outbounds
                var routing = (base["routing"] as? [String: Any]) ?? [:]
                var balancers = (routing["balancers"] as? [[String: Any]]) ?? []
                balancers.append(contentsOf: plan.balancers)
                routing["balancers"] = balancers
                base["routing"] = routing
                profiles[tag] = base
            } else {
                let outbounds = [outboundObject(for: candidate, tag: "proxy")] + plan.outbounds
                    + [["tag": "direct", "protocol": "freedom"], ["tag": "block", "protocol": "blackhole"]]
                profiles[tag] = [
                    "outbounds": outbounds,
                    "routing": ["rules": [], "balancers": plan.balancers]
                ]
            }
        }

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

        let ipv4Only = settings.dns.enabled && settings.dns.strategy == "ipv4_only"
        let mtu = min(max(settings.tunnelMTU, 1280), 1500)

        let options: [String: Any] = [
            "routingMode": "custom",
            "routingRules": plan.rules,
            "dns": dnsServers,
            "fakeDns": fakeDns,
            "ipv4Only": ipv4Only,
            "debugLog": settings.logLevel == .debug
        ]

        var config: [String: Any] = [
            "log_level": settings.logLevel.rawValue,
            "socks_port": ports.socks,
            "http_port": ports.http,
            "tun": [
                "enabled": includeTun,
                "mtu": mtu,
                "ipv4_only": ipv4Only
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
#endif
