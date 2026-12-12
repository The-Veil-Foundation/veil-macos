// macOS-only: builds JSON configurations for the bundled Rust `veil-core`
// binary (based on ryNet core). The iOS build uses Xray-core directly.
#if os(macOS)
import Foundation

/// Builds `veil-core run -c` and `veil-core ping -c` JSON payloads.
///
/// `veil-core` handles VLESS (REALITY, Vision, XHTTP, gRPC, WS, HTTPUpgrade,
/// post-quantum encryption), Hysteria2, Trojan, VMess AEAD, Shadowsocks
/// (AEAD & 2022), SOCKS, and HTTP natively in a single ~5 MB Rust binary with
/// built-in macOS `utun` and Darwin `libproc` per-process routing.
enum VeilCoreProfileBuilder {

    /// Protocols natively supported by `veil-core`. Protocols outside this set
    /// (WireGuard, TUIC, AnyTLS) fall back to `sing-box` when available.
    static func supports(_ server: ProxyConfig) -> Bool {
        guard supportsSingle(server) else { return false }
        if let alts = server.alternates {
            return alts.allSatisfy(supportsSingle)
        }
        return true
    }

    private static func supportsSingle(_ server: ProxyConfig) -> Bool {
        switch server.proto {
        case .vless, .vmess, .trojan, .hysteria2, .shadowsocks, .socks, .http:
            return true
        case .wireguard, .tuic, .anytls:
            return false
        }
    }

    /// Whether `veil-core` should handle this connection given the active server
    /// and routing rules. Rules pointing at specific `.server`/`.group` targets
    /// still use the full sing-box graph.
    static func canHandle(server: ProxyConfig, rules: [RoutingRule]) -> Bool {
        guard CoreBinary.locate("veil-core") != nil else { return false }
        guard supports(server) else { return false }
        guard !RoutingRule.needsProfile(rules) else { return false }
        return true
    }

    /// Builds a single-node (or balancer) profile object that `rv-config` parses.
    static func singleProfileObject(for server: ProxyConfig,
                                    balancerStrategy: BalancerStrategy = .leastPing) -> [String: Any] {
        switch server.proto {
        case .vless, .vmess, .trojan, .shadowsocks:
            return XrayConfigBuilder.build(for: server,
                                           ports: InboundPorts(),
                                           rules: [],
                                           logLevel: "warning",
                                           balancerStrategy: balancerStrategy)
        case .hysteria2, .socks, .http:
            return SingBoxConfigBuilder.build(for: server,
                                              ports: InboundPorts(),
                                              rules: [],
                                              logLevel: "warning")
        case .wireguard, .tuic, .anytls:
            return SingBoxConfigBuilder.build(for: server,
                                              ports: InboundPorts(),
                                              rules: [],
                                              logLevel: "warning")
        }
    }

    /// Builds the full `veil-core run -c` JSON object.
    static func buildRunConfig(active: ProxyConfig,
                               allServers: [ProxyConfig],
                               settings: AppSettings,
                               ports: InboundPorts,
                               includeTun: Bool,
                               controlPort: Int,
                               controlSecret: String) -> [String: Any] {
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
                                                balancerStrategy: settings.balancerStrategy)
        }

        let userRules = mihomoRules(from: settings.effectiveRoutingRules)
        var dnsServers: [String] = []
        var fakeDns = false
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
                         controlSecret: String) throws -> Data {
        let obj = buildRunConfig(active: active,
                                 allServers: allServers,
                                 settings: settings,
                                 ports: ports,
                                 includeTun: includeTun,
                                 controlPort: controlPort,
                                 controlSecret: controlSecret)
        return try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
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
            let portSpec = rule.port.trimmingCharacters(in: .whitespacesAndNewlines)
            if !portSpec.isEmpty && rule.domains.isEmpty && rule.ips.isEmpty && rule.processNames.isEmpty {
                for part in portSpec.split(separator: ",") {
                    let p = part.trimmingCharacters(in: .whitespaces)
                    if !p.isEmpty {
                        lines.append("DST-PORT,\(p),\(target)")
                    }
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
