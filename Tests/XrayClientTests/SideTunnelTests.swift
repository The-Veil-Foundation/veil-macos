import XCTest
@testable import XrayClient

/// A WireGuard peer used as a *side* tunnel: the subscription's server carries
/// the internet, and a handful of private addresses go through the peer
/// instead. Three separate things had to be true for that to work, and none of
/// them were.
final class SideTunnelTests: XCTestCase {

    // MARK: - Fixtures

    private func mainServer() -> ProxyConfig {
        var cfg = ProxyConfig(name: "NL", proto: .vless, address: "1.2.3.4", port: 443)
        cfg.uuid = "11111111-2222-3333-4444-555555555555"
        cfg.security = .reality
        cfg.sni = "www.microsoft.com"
        cfg.publicKey = "xr0PXbLQvB0qCLLm7d5MO_9y2Bqk5DoMHKcVAKTZ1UA"
        cfg.shortId = "0123abcd"
        return cfg
    }

    private func officePeer() -> ProxyConfig {
        var cfg = ProxyConfig(name: "office", proto: .wireguard,
                              address: "9.9.9.9", port: 51820)
        cfg.privateKey = "aPrivateKeyThatIsBase64Like="
        cfg.peerPublicKey = "aPeerPublicKeyThatIsBase64="
        cfg.localAddresses = ["172.16.4.2/32"]
        cfg.allowedIPs = ["172.16.4.0/24"]
        return cfg
    }

    func testOfficeRulePrecedesLANBypass() throws {
        let server = mainServer()
        let peer = officePeer()
        var settings = AppSettings()
        settings.routingPreset = .bypassLAN
        settings.customRules = [
            RoutingRule(name: "Office host", target: .server(peer.id),
                        ips: ["172.16.4.10/32"])
        ]
        let config = VeilCoreProfileBuilder.buildRunConfig(active: server, allServers: [server, peer],
            settings: settings, ports: InboundPorts(), includeTun: true, controlPort: 0, controlSecret: "")
        let options = try XCTUnwrap(config["options"] as? [String: Any])
        let rules = try XCTUnwrap(options["routingRules"] as? [[String: Any]])
        XCTAssertEqual(rules.first?["ip"] as? [String], ["172.16.4.10/32"])
        XCTAssertEqual(rules.first?["outboundTag"] as? String, ProfileTags.server(peer.id))
        XCTAssertTrue(rules.dropFirst().contains { $0["outboundTag"] as? String == "direct" })
    }

    // MARK: - Ranges

    func testOverlapIsDecidedByTheRangeNotTheSpelling() {
        XCTAssertTrue(IPRange("172.16.0.0/12")!.overlaps(IPRange("172.16.4.10/32")!))
        XCTAssertTrue(IPRange("172.16.4.10")!.overlaps(IPRange("172.16.0.0/12")!))
        XCTAssertFalse(IPRange("192.168.0.0/16")!.overlaps(IPRange("172.16.4.10/32")!))
        XCTAssertTrue(IPRange("172.16.0.0/12")!.contains(IPRange("172.16.4.0/24")!))
        XCTAssertFalse(IPRange("172.16.4.0/24")!.contains(IPRange("172.16.0.0/12")!))
        XCTAssertNil(IPRange("fc00::/7"))
        XCTAssertNil(IPRange("geoip:private"))
    }
}
