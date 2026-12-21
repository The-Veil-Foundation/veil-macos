import Foundation
import Network

/// Supported proxy protocols. VLESS/VMess/Trojan/SS run on the Xray core;
/// Hysteria2/TUIC/AnyTLS/WireGuard/SOCKS/HTTP run on the sing-box core on macOS.
enum ProxyProtocol: String, Codable, CaseIterable {
    case vless
    case vmess
    case trojan
    case shadowsocks = "ss"
    case hysteria2
    case tuic
    case wireguard
    case anytls
    case socks
    case http
}

/// Which bundled core engine drives a given protocol.
enum CoreEngine {
    case xray
    case singbox
}

/// Transport-layer network used by the outbound stream.
enum TransportNetwork: String, Codable {
    case tcp
    case ws
    case grpc
    case http
    case kcp
    case quic
    case xhttp
}

/// Security applied on top of the transport.
enum StreamSecurity: String, Codable {
    case none
    case tls
    case reality
}

/// A single proxy server entry. This is the canonical representation parsed from
/// share links / subscriptions and later compiled into an Xray-core config.
struct ProxyConfig: Codable, Identifiable, Equatable {
    var id: UUID = UUID()

    // Display
    var name: String
    /// A line the panel wrote about this server (Remnawave's per-host "Server
    /// Description"), shown where the protocol name would be. Comes from a
    /// share link's `#Name?serverDescription=<base64>` or an Xray config's
    /// `meta.serverDescription`.
    var serverDescription: String?

    // Core connection
    var proto: ProxyProtocol
    var address: String
    var port: Int

    // Auth / identity
    var uuid: String?          // vless / vmess user id
    var username: String?      // socks / http proxy username
    var password: String?      // trojan / shadowsocks / socks / http password
    var method: String?        // shadowsocks cipher (e.g. aes-256-gcm)
    var alterId: Int?          // vmess legacy alterId
    var flow: String?          // vless flow, e.g. xtls-rprx-vision
    var encryption: String?    // vless encryption (usually "none")
    var socksVersion: String?  // socks: "5" | "4" | "4a" (nil defaults to "5")

    /// Effective SOCKS version (`"4"`, `"4a"`, or `"5"`).
    var effectiveSocksVersion: String {
        switch socksVersion {
        case "4", "4a", "5": return socksVersion!
        default:             return "5"
        }
    }

    // Transport
    var network: TransportNetwork = .tcp
    var security: StreamSecurity = .none

    // TLS / Reality
    var sni: String?
    var alpn: [String]?
    var fingerprint: String?   // utls fingerprint, e.g. chrome
    var allowInsecure: Bool = false
    var publicKey: String?     // reality
    var shortId: String?       // reality
    var spiderX: String?       // reality

    // ws / http / grpc specifics
    var path: String?
    var host: String?          // ws/http Host header
    var serviceName: String?   // grpc

    // xhttp specifics
    var xhttpMode: String?     // "auto" | "packet-up" | "stream-up" | "stream-one"
    var xPaddingBytes: String? // e.g. "100-1000"
    var xhttpExtra: String?    // raw JSON object with transport extras (xmux, etc.)

    // Hysteria2 / TUIC (sing-box core)
    var obfs: String?              // hysteria2 obfs type, e.g. "salamander"
    var obfsPassword: String?      // hysteria2 obfs password
    var congestionControl: String? // tuic: "bbr" | "cubic" | "new_reno"
    var udpRelayMode: String?      // tuic: "native" | "quic"
    var upMbps: Int?               // hysteria2 optional bandwidth hint
    var downMbps: Int?

    // WireGuard (sing-box endpoint)
    var privateKey: String?        // wireguard local private key (base64)
    var peerPublicKey: String?     // wireguard peer public key (base64)
    var presharedKey: String?      // optional wireguard PSK
    var localAddresses: [String]?  // interface addresses, e.g. ["10.0.0.2/32"]
    /// Destinations this peer is allowed to carry, the `AllowedIPs` of a
    /// `wg-quick` file. Nil means the whole internet (`0.0.0.0/0`, `::/0`),
    /// which is what a full-tunnel peer is handed out as. A narrower list is
    /// what makes a WireGuard node usable as a *side* tunnel: the peer only
    /// accepts the prefixes it was given, so routing rules can send those few
    /// addresses through it while everything else keeps using the main proxy.
    var allowedIPs: [String]?
    var mtu: Int?
    var reserved: [Int]?           // wireguard reserved bytes (3 ints)

    /// `allowedIPs` with the full-tunnel default filled in, so callers never
    /// have to decide what an absent list means.
    var effectiveAllowedIPs: [String] {
        let cleaned = (allowedIPs ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? ["0.0.0.0/0", "::/0"] : cleaned
    }

    /// True when this node can carry arbitrary traffic. A WireGuard peer whose
    /// `AllowedIPs` name a few prefixes cannot: it is a route to one network,
    /// and connecting to it as *the* proxy leaves everything else with nowhere
    /// to go.
    var carriesEverything: Bool {
        guard proto == .wireguard else { return true }
        return effectiveAllowedIPs.contains { $0 == "0.0.0.0/0" || $0 == "::/0" }
    }

    /// Optional alternate nodes for the same logical server (client-side
    /// balancer). When set, connecting uses any of these nodes according to the
    /// active balancer strategy instead of a single fixed address.
    var alternates: [ProxyConfig]?

    /// Complete Xray JSON document this server was imported from, when the
    /// subscription delivered a full config instead of share links. Preserved
    /// verbatim for `veil-core` so routing rules, balancers, strategies,
    /// `fallbackTag`, `burstObservatory`, `dns`, and `finalmask` survive.
    var rawConfigJSON: String?

    /// True when this entry represents a client-side balancer group.
    var isBalancer: Bool { !(alternates?.isEmpty ?? true) }

    /// Subscription panels sometimes encode a notice as a node with no destination.
    /// Check locally so hostnames still use the selected probe's DNS path.
    var hasEndpoint: Bool {
        guard (1...65535).contains(port) else { return false }
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return false }
        if host.contains(":") {
            let literal = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
            guard let ip = IPv6Address(literal) else { return false }
            return ip.rawValue.contains { $0 != 0 } && ip.asIPv4 != .any
        }
        if host.allSatisfy({ $0.isNumber || $0 == "." }) {
            guard let ip = IPv4Address(host) else { return false }
            return ip != .any
        }
        let domain = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard !["null", "none", "undefined", "invalid"].contains(domain.lowercased()),
              !domain.lowercased().hasSuffix(".invalid") else { return false }
        return domain.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        }
    }

    var hasProbeTarget: Bool {
        hasEndpoint || alternates?.contains(where: \.hasEndpoint) == true
    }

    /// All addresses that belong to this logical server (main + balancer nodes).
    var allAddresses: [String] {
        [address] + (alternates?.map(\.address) ?? [])
    }

    /// True when `host` is an Yggdrasil IPv6 address (`200::/7`: `200::/8` node
    /// addresses and `300::/8` routed subnets).
    static func isYggdrasilIP(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let literal = trimmed.hasPrefix("[") && trimmed.hasSuffix("]")
            ? String(trimmed.dropFirst().dropLast())
            : trimmed
        guard let ip = IPv6Address(literal), let first = ip.rawValue.first else { return false }
        return (first & 0xfe) == 0x02
    }

    /// True when this node (or any member of a balancer) connects to an
    /// Yggdrasil `200::/7` IPv6 endpoint.
    var isYggdrasilAddress: Bool {
        if Self.isYggdrasilIP(address) { return true }
        return alternates?.contains { Self.isYggdrasilIP($0.address) } == true
    }

    /// True when this protocol can be used as the exit (second hop) of a
    /// server chain or over Yggdrasil. UDP-only protocols (`hysteria2`,
    /// `tuic`, `wireguard`) can act as chain entry, but not as a TCP-chained exit.
    var supportsChainExit: Bool {
        if let alts = alternates, !alts.isEmpty {
            return Self.protocolSupportsChainExit(proto) || alts.contains { Self.protocolSupportsChainExit($0.proto) }
        }
        return Self.protocolSupportsChainExit(proto)
    }

    static func protocolSupportsChainExit(_ proto: ProxyProtocol) -> Bool {
        switch proto {
        case .vless, .vmess, .trojan, .shadowsocks, .anytls, .socks, .http:
            return true
        case .hysteria2, .tuic, .wireguard:
            return false
        }
    }

    /// The core engine that handles this protocol on macOS, where both cores
    /// are bundled. WireGuard is handled by sing-box there because its endpoint
    /// model is a better fit for the desktop routing setup.
    var engine: CoreEngine {
        switch proto {
        case .vless, .vmess, .trojan, .shadowsocks:
            return .xray
        case .hysteria2, .tuic, .wireguard, .anytls, .socks, .http:
            return .singbox
        }
    }

    /// Whether Xray-core alone can run this protocol. The iOS build ships no
    /// second core, so entries where this is false cannot be connected there.
    var xraySupported: Bool {
        switch proto {
        case .vless, .vmess, .trojan, .shadowsocks, .wireguard, .http:
            return true
        case .socks:
            return effectiveSocksVersion == "5"
        case .hysteria2, .tuic, .anytls:
            return false
        }
    }

    /// How the ping tester should probe this server for reachability + RTT.
    enum PingStrategy: Sendable, Equatable {
        case tcp   // standard TCP connect (has a TCP listener)
        case quic  // real QUIC + TLS handshake (Hysteria2 / TUIC)
        case icmp  // ICMP echo (WireGuard — no TCP listener, not QUIC either)
    }

    /// Picks the probe transport. Hysteria2/TUIC speak QUIC, so we run a genuine
    /// QUIC+TLS handshake and time it — a TCP connect would always "time out"
    /// since they expose no TCP port. WireGuard is a UDP/Noise protocol with no
    /// TCP port and no QUIC, so it falls back to ICMP echo. AnyTLS, despite
    /// running on the sing-box core, speaks ordinary TLS over TCP.
    var pingStrategy: PingStrategy {
        switch proto {
        case .hysteria2, .tuic:
            return .quic
        case .wireguard:
            return .icmp
        case .vless, .vmess, .trojan, .shadowsocks, .anytls, .socks, .http:
            return .tcp
        }
    }

    init(
        name: String,
        proto: ProxyProtocol,
        address: String,
        port: Int
    ) {
        self.name = name
        self.proto = proto
        self.address = address
        self.port = port
    }
}
