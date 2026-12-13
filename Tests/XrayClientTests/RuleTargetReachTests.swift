import XCTest
@testable import XrayClient

/// Whether a rule that names a specific node actually sends traffic there.
///
/// "This domain through the WireGuard peer" is the thing routing is for, and it
/// is also the thing that fails silently: the rule is stored, the UI shows it,
/// and the traffic goes out of the default outbound because the node it names
/// was never built into the configuration.
final class RuleTargetReachTests: XCTestCase {

    func testARuleNamingAWireGuardPeerBuildsThatPeer() throws {
        let active = vless("NL-01")
        let peer = wireguard("Home")
        var profile = SingBoxProfile()
        profile.servers = [active, peer]
        profile.defaultTarget = .server(active.id)
        var rule = RoutingRule()
        rule.domains = ["office.example"]
        rule.target = .server(peer.id)
        profile.rules = [rule]

        let built = SingBoxProfileBuilder.build(profile)
        let endpointTags = ((built["endpoints"] as? [[String: Any]]) ?? [])
            .compactMap { $0["tag"] as? String }
        let rules = ((built["route"] as? [String: Any])?["rules"] as? [[String: Any]]) ?? []
        let targeted = rules.compactMap { $0["outbound"] as? String }

        XCTAssertTrue(endpointTags.contains(ProfileTags.server(peer.id)),
                      "the peer the rule names is not in the configuration")
        XCTAssertTrue(targeted.contains(ProfileTags.server(peer.id)),
                      "the rule does not send anything to the peer")
    }

    func testVeilCoreLoadsTheRuleAndItsWireGuardTarget() async throws {
        let active = vless("NL-01")
        let peer = wireguard("Home")
        var settings = AppSettings()
        settings.customRules = [RoutingRule(target: .server(peer.id), domains: ["office.example"])]
        let config = try await checkedVeilProfile(active, [active, peer], settings)
        let profiles = try XCTUnwrap(config["profiles"] as? [String: [String: Any]])
        let selected = try XCTUnwrap(profiles[ProfileTags.server(active.id)])
        let outbounds = try XCTUnwrap(selected["outbounds"] as? [[String: Any]])
        let routing = try XCTUnwrap(config["options"] as? [String: Any])
        let rules = try XCTUnwrap(routing["routingRules"] as? [[String: Any]])
        let tag = ProfileTags.server(peer.id)
        XCTAssertTrue(outbounds.contains { $0["tag"] as? String == tag && $0["protocol"] as? String == "wireguard" })
        XCTAssertEqual(rules.first?["outboundTag"] as? String, tag)
    }

    // MARK: - Helpers

    private func vless(_ name: String) -> ProxyConfig {
        var node = ProxyConfig(name: name, proto: .vless, address: "1.2.3.4", port: 443)
        node.uuid = UUID().uuidString
        node.security = .tls
        node.sni = "example.com"
        return node
    }

    private func wireguard(_ name: String) -> ProxyConfig {
        var node = ProxyConfig(name: name, proto: .wireguard, address: "5.6.7.8", port: 51820)
        node.privateKey = "SL1yR4sCSlTfAkFLAo0T0LOQkpCVQ0kSKXJ3Zm1IeVk="
        node.peerPublicKey = "1J0kRXNnaUdRb3BWWkR0QlhzUGxKc2JFaGZ0VnZBUT0="
        node.localAddresses = ["10.0.0.2/32"]
        return node
    }
}
