import XCTest
@testable import XrayClient

/// Unit tests for the Xray-format profile renderer.
final class XrayProfileTests: XCTestCase {

    // MARK: - Fixtures

    private func vless(_ name: String, _ address: String = "1.2.3.4") -> ProxyConfig {
        var cfg = ProxyConfig(name: name, proto: .vless, address: address, port: 443)
        cfg.uuid = "11111111-2222-3333-4444-555555555555"
        cfg.flow = "xtls-rprx-vision"
        cfg.security = .reality
        cfg.sni = "www.microsoft.com"
        cfg.fingerprint = "chrome"
        cfg.publicKey = "xr0PXbLQvB0qCLLm7d5MO_9y2Bqk5DoMHKcVAKTZ1UA"
        cfg.shortId = "0123abcd"
        return cfg
    }

    private func wireguard(_ name: String) -> ProxyConfig {
        var wg = ProxyConfig(name: name, proto: .wireguard, address: "9.9.9.9", port: 51820)
        wg.privateKey = "cGl2YXRlLWtleS1ieXRlcy0wMTIzNDU2Nzg5YWJjZGU="
        wg.peerPublicKey = "cHVibGljLWtleS1ieXRlcy0wMTIzNDU2Nzg5YWJjZGU="
        wg.localAddresses = ["10.0.0.2/32"]
        wg.allowedIPs = ["172.16.4.0/24"]
        return wg
    }

    private func hysteria(_ name: String) -> ProxyConfig {
        var cfg = ProxyConfig(name: name, proto: .hysteria2, address: "5.5.5.5", port: 443)
        cfg.password = "secret"
        return cfg
    }

    private func outbounds(_ config: [String: Any]) -> [[String: Any]] {
        config["outbounds"] as? [[String: Any]] ?? []
    }

    private func outboundTags(_ config: [String: Any]) -> [String] {
        outbounds(config).compactMap { $0["tag"] as? String }
    }

    private func routing(_ config: [String: Any]) -> [String: Any] {
        config["routing"] as? [String: Any] ?? [:]
    }

    private func rules(_ config: [String: Any]) -> [[String: Any]] {
        routing(config)["rules"] as? [[String: Any]] ?? []
    }

    // MARK: - Selection

    func testASingleServerIsTheFinalRoute() throws {
        let node = vless("NL")
        var profile = XrayProfile()
        profile.servers = [node]
        profile.activeID = node.id
        let config = try XrayProfileBuilder.build(profile)

        XCTAssertEqual(outboundTags(config).first, ProfileTags.server(node.id))
        XCTAssertEqual(rules(config).last?["outboundTag"] as? String, ProfileTags.server(node.id))
    }

    func testNothingSelectedIsAnError() {
        var profile = XrayProfile()
        profile.servers = [vless("NL")]
        XCTAssertThrowsError(try XrayProfileBuilder.build(profile)) { error in
            XCTAssertEqual(error as? XrayProfileBuilder.BuildError, .nothingSelected)
        }
    }

    func testASingBoxOnlySelectionIsRefusedByName() {
        let node = hysteria("HY")
        var profile = XrayProfile()
        profile.servers = [node]
        profile.activeID = node.id
        XCTAssertThrowsError(try XrayProfileBuilder.build(profile)) { error in
            XCTAssertEqual(error as? XrayProfileBuilder.BuildError, .unsupported("HY"))
        }
    }

    /// Only what something names is built: a list of two hundred nodes must
    /// not become two hundred outbounds inside a 50 MB extension.
    func testUnreferencedServersAreNotBuilt() throws {
        let used = vless("NL")
        let idle = vless("DE", "2.2.2.2")
        var profile = XrayProfile()
        profile.servers = [used, idle]
        profile.activeID = used.id
        let tags = outboundTags(try XrayProfileBuilder.build(profile))
        XCTAssertFalse(tags.contains(ProfileTags.server(idle.id)))
    }

    // MARK: - Groups

    func testAFastestGroupIsALeastPingBalancerWithAnObservatory() throws {
        let a = vless("NL-1", "1.1.1.2"), b = vless("NL-2", "1.1.1.3")
        var group = ServerGroup(name: "NL", kind: .urltest, memberIDs: [a.id, b.id])
        group.testURL = "https://cp.cloudflare.com"
        group.interval = "2m"
        var profile = XrayProfile()
        profile.servers = [a, b]
        profile.groups = [group]
        profile.activeID = group.id
        let config = try XrayProfileBuilder.build(profile)

        let balancers = routing(config)["balancers"] as? [[String: Any]] ?? []
        XCTAssertEqual(balancers.count, 1)
        XCTAssertEqual(balancers[0]["tag"] as? String, ProfileTags.group(group.id))
        XCTAssertEqual(balancers[0]["selector"] as? [String],
                       [ProfileTags.server(a.id), ProfileTags.server(b.id)])
        XCTAssertEqual((balancers[0]["strategy"] as? [String: Any])?["type"] as? String, "leastPing")
        XCTAssertEqual(balancers[0]["fallbackTag"] as? String, ProfileTags.server(a.id))
        XCTAssertEqual(rules(config).last?["balancerTag"] as? String, ProfileTags.group(group.id))

        let observatory = config["observatory"] as? [String: Any]
        XCTAssertEqual(observatory?["probeURL"] as? String, "https://cp.cloudflare.com")
        XCTAssertEqual(observatory?["probeInterval"] as? String, "2m")
        XCTAssertEqual(observatory?["subjectSelector"] as? [String],
                       [ProfileTags.server(a.id), ProfileTags.server(b.id)])
    }

    /// Xray has no runtime selector, so a manual group is the member it points
    /// at.
    func testAManualGroupRoutesToItsPickedMember() throws {
        let a = vless("A"), b = vless("B", "2.2.2.2")
        var group = ServerGroup(name: "Pick", kind: .selector, memberIDs: [a.id, b.id])
        group.selectedID = b.id
        var profile = XrayProfile()
        profile.servers = [a, b]
        profile.groups = [group]
        profile.activeID = group.id
        let config = try XrayProfileBuilder.build(profile)

        XCTAssertNil(routing(config)["balancers"])
        XCTAssertEqual(rules(config).last?["outboundTag"] as? String, ProfileTags.server(b.id))
        XCTAssertFalse(outboundTags(config).contains(ProfileTags.server(a.id)))
    }

    func testAGroupSkipsMembersXrayCannotRun() throws {
        let a = vless("A"), hy = hysteria("HY")
        let group = ServerGroup(name: "Mixed", kind: .urltest, memberIDs: [hy.id, a.id])
        var profile = XrayProfile()
        profile.servers = [a, hy]
        profile.groups = [group]
        profile.activeID = group.id
        let config = try XrayProfileBuilder.build(profile)

        // One runnable member left: a plain outbound, no balancer.
        XCTAssertNil(routing(config)["balancers"])
        XCTAssertEqual(rules(config).last?["outboundTag"] as? String, ProfileTags.server(a.id))
    }

    /// A subscription's balancer arrives as one entry with alternates; picking
    /// it means picking the group over all of them.
    func testAPanelBalancerEntryBecomesABalancer() throws {
        var main = vless("NL")
        main.alternates = [vless("NL-2", "1.1.1.9")]
        var profile = XrayProfile()
        profile.servers = [main]
        profile.activeID = main.id
        let config = try XrayProfileBuilder.build(profile)

        let balancers = routing(config)["balancers"] as? [[String: Any]] ?? []
        XCTAssertEqual(balancers.first?["tag"] as? String, ProfileTags.group(main.id))
        XCTAssertEqual((balancers.first?["selector"] as? [String])?.count, 2)
    }

    // MARK: - Rules

    func testARuleNamingAServerBuildsAndReachesIt() throws {
        let active = vless("NL"), peer = wireguard("Home")
        var rule = RoutingRule(name: "Office", target: .server(peer.id), ips: ["172.16.4.10"])
        rule.enabled = true
        var profile = XrayProfile()
        profile.servers = [active, peer]
        profile.activeID = active.id
        profile.rules = [rule]
        let config = try XrayProfileBuilder.build(profile)

        XCTAssertTrue(outboundTags(config).contains(ProfileTags.server(peer.id)))
        let rendered = rules(config).first { ($0["ip"] as? [String]) == ["172.16.4.10"] }
        XCTAssertEqual(rendered?["outboundTag"] as? String, ProfileTags.server(peer.id))
    }

    func testARuleNamingAMissingServerFallsBackToTheDefault() throws {
        let active = vless("NL")
        let rule = RoutingRule(name: "Gone", target: .server(UUID()), domains: ["example.com"])
        var profile = XrayProfile()
        profile.servers = [active]
        profile.activeID = active.id
        profile.rules = [rule]
        let config = try XrayProfileBuilder.build(profile)

        let rendered = rules(config).first { ($0["domain"] as? [String]) != nil }
        XCTAssertEqual(rendered?["outboundTag"] as? String, ProfileTags.server(active.id))
    }

    func testBareDomainsMeanTheDomainAndItsSubdomains() {
        XCTAssertEqual(XrayProfileBuilder.xrayDomains(["example.com", ".ru", "full:a.b",
                                                       "keyword:google", "geosite:cn"],
                                                      hasGeoAssets: true),
                       ["domain:example.com", "domain:ru", "full:a.b",
                        "keyword:google", "geosite:cn"])
    }

    /// Without the database a `geosite:` rule cannot load, and the rule must
    /// go rather than turn into a rule about nothing — or about everything.
    func testGeoMatchersAreDroppedWithoutTheDatabase() throws {
        let active = vless("NL")
        let geo = RoutingRule(name: "CN", target: .direct, domains: ["geosite:cn"])
        var mixed = RoutingRule(name: "Mixed", target: .direct, ips: ["geoip:cn"])
        mixed.port = "443"
        var profile = XrayProfile()
        profile.servers = [active]
        profile.activeID = active.id
        profile.rules = [geo, mixed]
        profile.hasGeoAssets = false
        let config = try XrayProfileBuilder.build(profile)

        XCTAssertNil(rules(config).first { $0["ruleTag"] as? String == "CN" })
        XCTAssertNil(rules(config).first { $0["ruleTag"] as? String == "Mixed" },
                     "a rule that lost its address matcher must not survive as a port rule")
    }

    func testRulesXrayCannotExpressAreLeftOut() throws {
        let active = vless("NL")
        var app = RoutingRule(name: "App", target: .direct)
        app.processNames = ["Telegram"]
        var inverted = RoutingRule(name: "Inv", target: .direct, domains: ["a.com"])
        inverted.invert = true
        var dnsOnly = RoutingRule(name: "Sniff", target: .block)
        dnsOnly.protocols = ["dns"]
        var profile = XrayProfile()
        profile.servers = [active]
        profile.activeID = active.id
        profile.rules = [app, inverted, dnsOnly]
        let config = try XrayProfileBuilder.build(profile)
        let names = rules(config).compactMap { $0["ruleTag"] as? String }
        XCTAssertTrue(names.isEmpty, "unexpected rules: \(names)")
    }

    // MARK: - DNS

    func testDNSDefaultsResolveThroughTheTunnel() throws {
        let active = vless("NL")
        var profile = XrayProfile()
        profile.servers = [active]
        profile.activeID = active.id
        let config = try XrayProfileBuilder.build(profile)

        let dns = config["dns"] as? [String: Any]
        let servers = dns?["servers"] as? [[String: Any]] ?? []
        let remote = servers.first { ($0["address"] as? String)?.hasPrefix("https://") == true }
        XCTAssertEqual(remote?["address"] as? String, "https://1.1.1.1/dns-query")
        // The remote resolver's queries ride the default route.
        let tag = remote?["tag"] as? String
        let detour = rules(config).first { ($0["inboundTag"] as? [String]) == [tag ?? ""] }
        XCTAssertEqual(detour?["outboundTag"] as? String, ProfileTags.server(active.id))
        // Port 53 is answered by the core.
        XCTAssertTrue(rules(config).contains { $0["outboundTag"] as? String == ProfileTags.dnsOut })
        XCTAssertTrue(outboundTags(config).contains(ProfileTags.dnsOut))
        // The bootstrap resolver has no place in Xray's block.
        XCTAssertFalse(servers.contains { ($0["tag"] as? String) == "dns-dns-bootstrap" })
    }

    func testDNSOffLeavesTheSystemQueriesAlone() throws {
        let active = vless("NL")
        var profile = XrayProfile()
        profile.servers = [active]
        profile.activeID = active.id
        profile.dns.enabled = false
        let config = try XrayProfileBuilder.build(profile)
        XCTAssertNil(config["dns"])
        XCTAssertFalse(outboundTags(config).contains(ProfileTags.dnsOut))
    }

    func testFakeIPAddsThePoolAndSniffing() throws {
        let active = vless("NL")
        var profile = XrayProfile()
        profile.servers = [active]
        profile.activeID = active.id
        profile.dns.fakeIPEnabled = true
        let config = try XrayProfileBuilder.build(profile)

        XCTAssertNotNil(config["fakedns"])
        let servers = (config["dns"] as? [String: Any])?["servers"] as? [[String: Any]] ?? []
        let firstUnscoped = servers.first { $0["domains"] == nil }
        XCTAssertEqual(firstUnscoped?["address"] as? String, "fakedns")
        let inbound = (config["inbounds"] as? [[String: Any]])?.first
        let sniff = (inbound?["sniffing"] as? [String: Any])?["destOverride"] as? [String]
        XCTAssertTrue(sniff?.contains("fakedns") == true)
    }

}

/// A balancer entry follows the strategy the user picked, and the measuring
/// ones get something to measure with.
final class BalancerStrategyTests: XCTestCase {

    private func entry() -> ProxyConfig {
        var main = ProxyConfig(name: "Europe | Auto", proto: .vless, address: "1.1.1.1", port: 443)
        main.uuid = "3F2504E0-4F89-11D3-9A0C-0305E82C3301"
        var second = main
        second.address = "2.2.2.2"
        main.alternates = [second]
        return main
    }

    private func balancer(_ config: [String: Any]) -> [String: Any]? {
        ((config["routing"] as? [String: Any])?["balancers"] as? [[String: Any]])?.first
    }

    func testFastestIsTheDefaultAndIsObserved() {
        let config = XrayConfigBuilder.build(for: entry())
        let strategy = balancer(config)?["strategy"] as? [String: Any]
        XCTAssertEqual(strategy?["type"] as? String, "leastPing")
        XCTAssertEqual(balancer(config)?["fallbackTag"] as? String, "proxy-0")
        let observatory = config["observatory"] as? [String: Any]
        XCTAssertEqual(observatory?["subjectSelector"] as? [String], ["proxy-0", "proxy-1"])
    }

    func testMostStableUsesTheBurstObservatory() {
        let config = XrayConfigBuilder.build(for: entry(), balancerStrategy: .leastLoad)
        XCTAssertNotNil(config["burstObservatory"])
        XCTAssertNil(config["observatory"])
    }

    func testRandomNeedsNoObservatory() {
        let config = XrayConfigBuilder.build(for: entry(), balancerStrategy: .random)
        XCTAssertEqual((balancer(config)?["strategy"] as? [String: Any])?["type"] as? String, "random")
        XCTAssertNil(config["observatory"])
        XCTAssertNil(balancer(config)?["fallbackTag"])
    }

    func testASingleServerHasNoBalancer() {
        var single = entry()
        single.alternates = nil
        let config = XrayConfigBuilder.build(for: single)
        XCTAssertNil(balancer(config))
        XCTAssertNil(config["observatory"])
    }
}
