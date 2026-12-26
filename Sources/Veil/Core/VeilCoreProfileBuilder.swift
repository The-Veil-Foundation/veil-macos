// Shared across macOS and iOS: builds JSON configurations for the bundled Rust
// `veil-core` engine (based on ryNet core).
import Foundation

struct InboundPorts {
    var socks: Int = 10808
    var http: Int = 10809
    let listen: String = "127.0.0.1"
    var serveHTTP = true
}

/// Builds `veil-core run -c` and `veil-core ping -c` JSON payloads.
///
/// `veil-core` handles all Veil protocols — VLESS (REALITY, Vision, XHTTP,
/// gRPC, WS, HTTPUpgrade, post-quantum encryption), Hysteria2, TUIC v5,
/// AnyTLS, WireGuard, Trojan, VMess AEAD, Shadowsocks (AEAD & 2022), SOCKS,
/// and HTTP — natively in a single Rust binary with built-in macOS `utun` and
/// Darwin `libproc` per-process routing.
enum VeilCoreProfileBuilder {

    static let chainEntryTag = "chain-entry"
    static let yggdrasilTag = "yggdrasil"

    /// Extra dial hops (relay chain entry and/or native Yggdrasil mesh) applied
    /// to outbound profiles for both `run` and `ping`.
    struct DialContext: Equatable, Sendable {
        var chainEntry: ProxyConfig? = nil
        var yggdrasil: YggdrasilSettings = YggdrasilSettings()

        var isEmpty: Bool {
            chainEntry == nil && !yggdrasil.isConfigured
        }
    }

    static func dialContext(settings: AppSettings, allServers: [ProxyConfig]) -> DialContext {
        let entry = settings.chainEntryServerID.flatMap { id in
            allServers.first { $0.id == id && supports($0) }
        }
        return DialContext(chainEntry: entry, yggdrasil: settings.yggdrasil)
    }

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

    private struct DialRequirements {
        var needsChainEntry = false
        var needsYggdrasil = false
        var yggdrasilViaChain = false
    }

    /// Builds a single-node or balancer profile for rv-config.
    static func singleProfileObject(for server: ProxyConfig,
                                    balancerStrategy: BalancerStrategy = .leastPing,
                                    dial: DialContext = DialContext()) -> [String: Any] {
        if let raw = server.rawConfigJSON,
           let data = raw.data(using: .utf8),
           let doc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           doc["outbounds"] is [[String: Any]] {
            return doc
        }
        var reqs = DialRequirements()

        func resolvedOutbound(for member: ProxyConfig, tag: String) -> [String: Any] {
            let base = outboundObject(for: member, tag: tag)
            return applyDialContext(
                to: member,
                outbound: base,
                parentID: server.id,
                dial: dial,
                requirements: &reqs
            )
        }

        func extraHelperOutbounds() -> [[String: Any]] {
            var helpers: [[String: Any]] = []
            if reqs.needsYggdrasil {
                helpers.append(yggdrasilOutbound(
                    settings: dial.yggdrasil,
                    tag: yggdrasilTag,
                    dialerProxy: reqs.yggdrasilViaChain ? chainEntryTag : nil
                ))
            }
            if reqs.needsChainEntry, let entry = dial.chainEntry {
                helpers.append(entryOutbound(for: entry, tag: chainEntryTag))
            }
            return helpers
        }

        if server.isBalancer, let alts = server.alternates, !alts.isEmpty {
            var own = server
            own.alternates = nil
            let members = ([own] + alts).filter(\.hasEndpoint)
            if members.count == 1 {
                var member = members[0]
                member.alternates = nil
                return singleProfileObject(for: member, balancerStrategy: balancerStrategy, dial: dial)
            }
            if members.count > 1 {
                let memberOutbounds = members.enumerated().map { idx, member in
                    resolvedOutbound(for: member, tag: "proxy-\(idx)")
                }
                return [
                    "outbounds": memberOutbounds
                        + extraHelperOutbounds()
                        + [["tag": "direct", "protocol": "freedom"], ["tag": "block", "protocol": "blackhole"]],
                    "routing": [
                        "balancers": [[
                            "tag": "balancer",
                            "selector": ["proxy-"],
                            "strategy": ["type": balancerStrategy.rawValue]
                        ]],
                        "rules": [[
                            "type": "field",
                            "network": "tcp,udp",
                            "balancerTag": "balancer"
                        ]]
                    ]
                ]
            }
        }
        let primary = resolvedOutbound(for: server, tag: "proxy")
        return [
            "outbounds": [primary]
                + extraHelperOutbounds()
                + [["tag": "direct", "protocol": "freedom"], ["tag": "block", "protocol": "blackhole"]],
            "routing": ["rules": []]
        ]
    }

    private static func entryOutbound(for entry: ProxyConfig, tag: String) -> [String: Any] {
        var resolved = entry
        if entry.isBalancer, let alts = entry.alternates, !alts.isEmpty {
            var own = entry
            own.alternates = nil
            if let first = ([own] + alts).first(where: \.hasEndpoint) {
                resolved = first
            }
        }
        resolved.alternates = nil
        return outboundObject(for: resolved, tag: tag)
    }

    private static func applyDialContext(to member: ProxyConfig,
                                         outbound: [String: Any],
                                         parentID: UUID,
                                         dial: DialContext,
                                         requirements: inout DialRequirements) -> [String: Any] {
        guard ProxyConfig.protocolSupportsChainExit(member.proto) else {
            return outbound
        }
        if ProxyConfig.isYggdrasilIP(member.address), dial.yggdrasil.isConfigured {
            requirements.needsYggdrasil = true
            if dial.yggdrasil.useChainEntry,
               let entry = dial.chainEntry,
               entry.id != parentID,
               entry.id != member.id,
               dial.yggdrasil.hasStreamPeer {
                requirements.needsChainEntry = true
                requirements.yggdrasilViaChain = true
            }
            return attachDialerProxy(outbound, tag: yggdrasilTag)
        }
        if let entry = dial.chainEntry, entry.id != parentID, entry.id != member.id {
            requirements.needsChainEntry = true
            return attachDialerProxy(outbound, tag: chainEntryTag)
        }
        return outbound
    }

    static func attachDialerProxy(_ outbound: [String: Any], tag: String, dialerProxyIP: Bool = true) -> [String: Any] {
        var out = outbound
        var stream = (out["streamSettings"] as? [String: Any]) ?? ["network": "tcp"]
        var sockopt = (stream["sockopt"] as? [String: Any]) ?? [:]
        sockopt["dialerProxy"] = tag
        if dialerProxyIP {
            sockopt["dialerProxyIp"] = true
        }
        stream["sockopt"] = sockopt
        out["streamSettings"] = stream
        return out
    }

    static func yggdrasilOutbound(settings: YggdrasilSettings,
                                  tag: String = yggdrasilTag,
                                  dialerProxy: String? = nil) -> [String: Any] {
        var yggSettings: [String: Any] = [
            "peers": settings.effectivePeers,
            "mtu": settings.clampedMTU
        ]
        let key = settings.privateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            yggSettings["private_key"] = key
        }
        if !settings.password.isEmpty {
            yggSettings["password"] = settings.password
        }
        var out: [String: Any] = [
            "tag": tag,
            "protocol": "yggdrasil",
            "settings": yggSettings
        ]
        if let dialerProxy, !dialerProxy.isEmpty {
            out["streamSettings"] = [
                "sockopt": [
                    "dialerProxy": dialerProxy
                ]
            ]
        }
        return out
    }

    /// Compile the ordered client rules once. Each switchable profile needs
    /// the named outbounds, but the predicates live only in options.routingRules.
    private struct RoutingPlan {
        var rules: [[String: Any]] = []
        var outbounds: [[String: Any]] = []
        var balancers: [[String: Any]] = []
        var requirements = DialRequirements()
    }

    private static func routingPlan(_ settings: AppSettings,
                                    servers: [ProxyConfig],
                                    dial: DialContext) -> RoutingPlan {
        let serverByID = Dictionary(servers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let groupByID = Dictionary(settings.serverGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var plan = RoutingPlan()
        var addedTags: Set<String> = []
        var addedBalancers: Set<String> = []

        func ensureServer(_ server: ProxyConfig) -> String {
            let tag = ProfileTags.server(server.id)
            if addedTags.insert(tag).inserted {
                let base = outboundObject(for: server, tag: tag)
                let resolved = applyDialContext(
                    to: server,
                    outbound: base,
                    parentID: server.id,
                    dial: dial,
                    requirements: &plan.requirements
                )
                plan.outbounds.append(resolved)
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
    static func outboundObject(for server: ProxyConfig, tag: String) -> [String: Any] {
        switch server.proto {
        case .vless, .vmess, .trojan, .shadowsocks:
            var outbound: [String: Any]
            switch server.proto {
            case .vless: outbound = vlessOutbound(server)
            case .vmess: outbound = vmessOutbound(server)
            case .trojan: outbound = trojanOutbound(server)
            default: outbound = shadowsocksOutbound(server)
            }
            outbound["tag"] = tag
            return outbound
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
            var out: [String: Any] = [
                "tag": tag,
                "protocol": server.proto == .socks ? "socks" : "http",
                "settings": ["servers": [srv], "version": server.effectiveSocksVersion]
            ]
            if server.proto == .http && server.security == .tls {
                var tls: [String: Any] = [
                    "serverName": (server.sni.flatMap { $0.isEmpty ? nil : $0 } ?? server.address),
                    "allowInsecure": server.allowInsecure
                ]
                if let alpn = server.alpn, !alpn.isEmpty { tls["alpn"] = alpn }
                out["streamSettings"] = ["network": "tcp", "security": "tls", "tlsSettings": tls]
            }
            return out
        }
    }

    private static func vlessOutbound(_ cfg: ProxyConfig) -> [String: Any] {
        var user: [String: Any] = [
            "id": cfg.uuid ?? "",
            "encryption": cfg.encryption ?? "none"
        ]
        if let flow = cfg.flow, !flow.isEmpty { user["flow"] = flow }
        return [
            "protocol": "vless",
            "settings": [
                "vnext": [[
                    "address": cfg.address,
                    "port": cfg.port,
                    "users": [user]
                ]]
            ],
            "streamSettings": streamSettings(cfg)
        ]
    }

    private static func vmessOutbound(_ cfg: ProxyConfig) -> [String: Any] {
        let user: [String: Any] = [
            "id": cfg.uuid ?? "",
            "alterId": cfg.alterId ?? 0,
            "security": "auto"
        ]
        return [
            "protocol": "vmess",
            "settings": [
                "vnext": [[
                    "address": cfg.address,
                    "port": cfg.port,
                    "users": [user]
                ]]
            ],
            "streamSettings": streamSettings(cfg)
        ]
    }

    private static func trojanOutbound(_ cfg: ProxyConfig) -> [String: Any] {
        [
            "protocol": "trojan",
            "settings": [
                "servers": [[
                    "address": cfg.address,
                    "port": cfg.port,
                    "password": cfg.password ?? ""
                ]]
            ],
            "streamSettings": streamSettings(cfg)
        ]
    }

    private static func shadowsocksOutbound(_ cfg: ProxyConfig) -> [String: Any] {
        [
            "protocol": "shadowsocks",
            "settings": [
                "servers": [[
                    "address": cfg.address,
                    "port": cfg.port,
                    "method": cfg.method ?? "aes-256-gcm",
                    "password": cfg.password ?? ""
                ]]
            ],
            "streamSettings": streamSettings(cfg)
        ]
    }

    // MARK: - Stream settings (transport + security)

    private static func streamSettings(_ cfg: ProxyConfig) -> [String: Any] {
        var settings: [String: Any] = [
            "network": cfg.network.rawValue,
            "sockopt": [
                // Disable Nagle's algorithm — lower latency for interactive traffic.
                "tcpNoDelay": true,
                // Enable TCP keepalive on the link to the server so idle
                // connections don't get silently dropped from NAT/firewall
                // translation tables (the usual cause of long-idle disconnects).
                "tcpKeepAliveIdle": 30,
                "tcpKeepAliveInterval": 15
            ]
        ]

        // Security layer
        switch cfg.security {
        case .tls:
            settings["security"] = "tls"
            settings["tlsSettings"] = tlsSettings(cfg)
        case .reality:
            settings["security"] = "reality"
            settings["realitySettings"] = realitySettings(cfg)
        case .none:
            settings["security"] = "none"
        }

        // Transport layer
        switch cfg.network {
        case .ws:
            var ws: [String: Any] = ["path": cfg.path ?? "/"]
            if let host = cfg.host, !host.isEmpty {
                ws["headers"] = ["Host": host]
            }
            settings["wsSettings"] = ws
        case .grpc:
            settings["grpcSettings"] = [
                "serviceName": cfg.serviceName ?? cfg.path ?? ""
            ]
        case .http:
            var h: [String: Any] = ["path": cfg.path ?? "/"]
            if let host = cfg.host, !host.isEmpty {
                h["host"] = [host]
            }
            settings["httpSettings"] = h
        case .xhttp:
            var x: [String: Any] = ["path": cfg.path ?? "/"]
            if let host = cfg.host, !host.isEmpty { x["host"] = host }
            if let mode = cfg.xhttpMode, !mode.isEmpty { x["mode"] = mode }
            var extra: [String: Any] = [:]
            if let pad = cfg.xPaddingBytes, !pad.isEmpty {
                extra["xPaddingBytes"] = pad
            }
            if let extraRaw = cfg.xhttpExtra,
               let data = extraRaw.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (k, v) in parsed { extra[k] = v }
            }
            if !extra.isEmpty { x["extra"] = extra }
            settings["xhttpSettings"] = x
        case .tcp, .kcp, .quic:
            break
        }

        return settings
    }

    private static func tlsSettings(_ cfg: ProxyConfig) -> [String: Any] {
        var tls: [String: Any] = [
            "allowInsecure": cfg.allowInsecure
        ]
        if let sni = cfg.sni, !sni.isEmpty { tls["serverName"] = sni }
        if let alpn = cfg.alpn, !alpn.isEmpty { tls["alpn"] = alpn }
        if let fp = cfg.fingerprint, !fp.isEmpty { tls["fingerprint"] = fp }
        return tls
    }

    private static func realitySettings(_ cfg: ProxyConfig) -> [String: Any] {
        var reality: [String: Any] = [:]
        if let sni = cfg.sni { reality["serverName"] = sni }
        if let fp = cfg.fingerprint { reality["fingerprint"] = fp }
        if let pbk = cfg.publicKey { reality["publicKey"] = pbk }
        if let sid = cfg.shortId { reality["shortId"] = sid }
        if let spx = cfg.spiderX { reality["spiderX"] = spx }
        return reality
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
        let dial = dialContext(settings: settings, allServers: candidates)
        let plan = routingPlan(settings, servers: candidates, dial: dial)
        var sharedOutbounds = plan.outbounds
        var sharedTags = Set(sharedOutbounds.compactMap { $0["tag"] as? String })
        if plan.requirements.needsYggdrasil, sharedTags.insert(yggdrasilTag).inserted {
            sharedOutbounds.append(yggdrasilOutbound(
                settings: dial.yggdrasil,
                tag: yggdrasilTag,
                dialerProxy: plan.requirements.yggdrasilViaChain ? chainEntryTag : nil
            ))
        }
        if plan.requirements.needsChainEntry, let entry = dial.chainEntry, sharedTags.insert(chainEntryTag).inserted {
            sharedOutbounds.append(entryOutbound(for: entry, tag: chainEntryTag))
        }
        for candidate in candidates {
            let tag = ProfileTags.server(candidate.id)
            profiles[tag] = singleProfileObject(for: candidate, balancerStrategy: settings.balancerStrategy, dial: dial)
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

        if !sharedOutbounds.isEmpty {
            config["shared_outbounds"] = sharedOutbounds
        }
        if !plan.balancers.isEmpty {
            config["shared_balancers"] = plan.balancers
        }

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

    /// Builds a `veil-core ping -c` JSON payload for parallel latency probing
    /// (supporting `tcp`, `icmp`, `proxy`, and `proxy_warm` modes).
    static func pingRequestData(items: [(id: String, node: ProxyConfig)],
                                url: URL,
                                timeout: TimeInterval,
                                concurrency: Int,
                                mode: String = "proxy",
                                method: String = "HEAD",
                                interface: String? = nil,
                                dns: [String]? = nil,
                                dial: DialContext = DialContext()) throws -> Data {
        let encodedItems: [[String: Any]] = items.map { item in
            [
                "id": item.id,
                "profile": singleProfileObject(for: item.node, dial: dial)
            ]
        }
        let urlString = url.absoluteString
        var payload: [String: Any] = [
            "mode": mode,
            "method": method.uppercased(),
            "url": urlString,
            "timeout_ms": Int((timeout * 1000).rounded()),
            "concurrency": max(1, concurrency),
            "items": encodedItems
        ]
        if let interface, !interface.isEmpty {
            payload["interface"] = interface
        }
        if let dns, !dns.isEmpty {
            payload["dns"] = dns
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    /// Builds a single Xray-format profile JSON consumed by `rv-ios` (`rv_start`,
    /// `rv_reconfigure`, `rv_validate`, `rv_routing`) with all routing rules,
    /// balancers, chain/Yggdrasil hops, and optional TLS fragmentation embedded.
    static func buildMobileProfile(active: ProxyConfig,
                                   allServers: [ProxyConfig],
                                   settings: AppSettings) -> [String: Any] {
        var candidates = allServers.filter(supports)
        if !candidates.contains(where: { $0.id == active.id }) {
            candidates.append(active)
        }
        let dial = dialContext(settings: settings, allServers: candidates)
        let plan = routingPlan(settings, servers: candidates, dial: dial)
        var doc = singleProfileObject(for: active, balancerStrategy: settings.balancerStrategy, dial: dial)
        doc["remarks"] = active.id.uuidString

        var outbounds = (doc["outbounds"] as? [[String: Any]]) ?? []
        var existingTags = Set(outbounds.compactMap { $0["tag"] as? String })
        for extra in plan.outbounds {
            if let tag = extra["tag"] as? String, existingTags.insert(tag).inserted {
                outbounds.append(extra)
            }
        }
        if plan.requirements.needsYggdrasil, existingTags.insert(yggdrasilTag).inserted {
            outbounds.append(yggdrasilOutbound(
                settings: dial.yggdrasil,
                tag: yggdrasilTag,
                dialerProxy: plan.requirements.yggdrasilViaChain ? chainEntryTag : nil
            ))
        }
        if plan.requirements.needsChainEntry, let entry = dial.chainEntry, existingTags.insert(chainEntryTag).inserted {
            outbounds.append(entryOutbound(for: entry, tag: chainEntryTag))
        }
        if existingTags.insert("direct").inserted {
            outbounds.append(["tag": "direct", "protocol": "freedom"])
        }
        if existingTags.insert("block").inserted {
            outbounds.append(["tag": "block", "protocol": "blackhole"])
        }
        if existingTags.insert("dns-out").inserted {
            outbounds.append(["tag": "dns-out", "protocol": "dns"])
        }

        if settings.tlsFragmentEnabled {
            outbounds = outbounds.map { applyTLSFragment(to: $0) }
        }
        doc["outbounds"] = outbounds

        var routing = (doc["routing"] as? [String: Any]) ?? [:]
        var rules = (routing["rules"] as? [[String: Any]]) ?? []
        // Prepend user/preset/community rules ahead of balancer catch-all rules.
        rules = plan.rules + rules
        routing["rules"] = rules
        if !plan.balancers.isEmpty {
            var balancers = (routing["balancers"] as? [[String: Any]]) ?? []
            balancers.append(contentsOf: plan.balancers)
            routing["balancers"] = balancers
        }
        doc["routing"] = routing
        return doc
    }

    static func mobileProfileJSON(active: ProxyConfig,
                                  allServers: [ProxyConfig],
                                  settings: AppSettings) throws -> String {
        let obj = buildMobileProfile(active: active, allServers: allServers, settings: settings)
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    /// Builds the `options` JSON dictionary passed to `rv_start` / `rv_reconfigure` on iOS.
    static func mobileOptions(settings: AppSettings,
                              statsPath: String,
                              logDir: String,
                              fakeDnsPath: String,
                              systemDNS: [String] = []) -> [String: Any] {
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
        let ipv4Only = !settings.ipv6Enabled || (settings.dns.enabled && settings.dns.strategy == "ipv4_only")
        var opts: [String: Any] = [
            "routingMode": "custom",
            "dns": dnsServers,
            "systemDns": systemDNS,
            "fakeDns": fakeDns,
            "fakeDnsPath": fakeDnsPath,
            "ipv4Only": ipv4Only,
            "statsPath": statsPath,
            "debugLog": settings.logLevel != .none,
            "logLevel": settings.logLevel.rawValue,
            "logDir": logDir,
            "serverDns": settings.serverDnsMode.coreValue(custom: settings.customServerDns),
            "tcpStack": settings.tunTcpStack.rawValue,
            "keepalive": settings.hysteriaKeepAlive,
            "background": settings.balancerBackgroundProbes,
            "proxyHosts": settings.alwaysProxyHosts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        ]
        if settings.tlsFragmentEnabled {
            opts["fragment"] = true
        }
        return opts
    }

    /// Builds the `tune` JSON passed to `rv_ping`, `rv_speedtest`, `rv_countries`, `rv_services`.
    static func mobileTuneJSON(settings: AppSettings) -> String {
        var tune: [String: Any] = [
            "serverDns": settings.serverDnsMode.coreValue(custom: settings.customServerDns),
            "keepalive": settings.hysteriaKeepAlive
        ]
        if settings.tlsFragmentEnabled {
            tune["fragment"] = true
        }
        guard let data = try? JSONSerialization.data(withJSONObject: tune, options: [.sortedKeys]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func applyTLSFragment(to outbound: [String: Any]) -> [String: Any] {
        var out = outbound
        guard var stream = out["streamSettings"] as? [String: Any] else { return out }
        let sec = (stream["security"] as? String)?.lowercased() ?? "none"
        guard sec == "tls" || sec == "reality" else { return out }
        var finalmask = (stream["finalmask"] as? [String: Any]) ?? [:]
        if finalmask["tcp"] == nil {
            finalmask["tcp"] = [[
                "type": "fragment",
                "settings": [
                    "packets": "tlshello",
                    "length": "100-200",
                    "delay": "10-20"
                ]
            ]]
            stream["finalmask"] = finalmask
            out["streamSettings"] = stream
        }
        return out
    }
}
