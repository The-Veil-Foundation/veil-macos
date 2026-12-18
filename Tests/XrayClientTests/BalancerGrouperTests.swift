import XCTest
@testable import XrayClient

final class BalancerGrouperTests: XCTestCase {

    func testGroupsNumberedNodesByBaseName() {
        let nodes = [
            ProxyConfig(name: "NL-01", proto: .vless, address: "nl-1.example.com", port: 443),
            ProxyConfig(name: "NL-02", proto: .vless, address: "nl-2.example.com", port: 443),
            ProxyConfig(name: "NL-03", proto: .vless, address: "nl-3.example.com", port: 443),
            ProxyConfig(name: "DE-01", proto: .vless, address: "de-1.example.com", port: 443),
            ProxyConfig(name: "DE-02", proto: .vless, address: "de-2.example.com", port: 443),
        ]
        // Give same UUID so they are treated as balancer members.
        var mutable = nodes
        for i in mutable.indices { mutable[i].uuid = "shared-uuid" }

        let grouped = BalancerGrouper.group(mutable)
        XCTAssertEqual(grouped.count, 2)

        let nl = grouped.first { $0.name == "NL" }
        XCTAssertNotNil(nl)
        XCTAssertEqual(nl?.isBalancer, true)
        XCTAssertEqual(nl?.alternates?.count, 2)
        XCTAssertEqual(nl?.address, "nl-1.example.com")

        let de = grouped.first { $0.name == "DE" }
        XCTAssertNotNil(de)
        XCTAssertEqual(de?.alternates?.count, 1)
    }

    func testDoesNotGroupDifferentProtocols() {
        var vless = ProxyConfig(name: "NL-01", proto: .vless, address: "a.com", port: 443)
        vless.uuid = "u1"
        var trojan = ProxyConfig(name: "NL-01", proto: .trojan, address: "a.com", port: 443)
        trojan.password = "p1"

        let grouped = BalancerGrouper.group([vless, trojan])
        XCTAssertEqual(grouped.count, 2)
        XCTAssertFalse(grouped.contains { $0.isBalancer })
    }

    func testDoesNotGroupDifferentAuthKeys() {
        var a = ProxyConfig(name: "NL-01", proto: .vless, address: "a.com", port: 443)
        a.uuid = "uuid-a"
        var b = ProxyConfig(name: "NL-02", proto: .vless, address: "b.com", port: 443)
        b.uuid = "uuid-b"

        let grouped = BalancerGrouper.group([a, b])
        XCTAssertEqual(grouped.count, 2)
        XCTAssertFalse(grouped.contains { $0.isBalancer })
    }

    func testKeepsSingleNodeUnchanged() {
        var node = ProxyConfig(name: "Rubbridge", proto: .vless, address: "r.com", port: 443)
        node.uuid = "u1"
        let grouped = BalancerGrouper.group([node])
        XCTAssertEqual(grouped.count, 1)
        XCTAssertEqual(grouped[0].name, "Rubbridge")
        XCTAssertFalse(grouped[0].isBalancer)
    }

    func testVeilBalancerConfigHasMultipleProxyOutbounds() {
        var main = ProxyConfig(name: "NL", proto: .vless, address: "nl-1.example.com", port: 443)
        main.uuid = "u"
        var alt = ProxyConfig(name: "NL-02", proto: .vless, address: "nl-2.example.com", port: 443)
        alt.uuid = "u"
        main.alternates = [alt]

        let dict = VeilCoreProfileBuilder.singleProfileObject(for: main)
        let outbounds = dict["outbounds"] as! [[String: Any]]
        let proxyTags = outbounds.compactMap { $0["tag"] as? String }
        XCTAssertTrue(proxyTags.contains("proxy-0"))
        XCTAssertTrue(proxyTags.contains("proxy-1"))
        XCTAssertFalse(proxyTags.contains("proxy-2"))

        let routing = dict["routing"] as! [String: Any]
        let rules = routing["rules"] as! [[String: Any]]
        let finalRule = rules.last!
        XCTAssertEqual(finalRule["balancerTag"] as? String, "balancer")
        let balancers = routing["balancers"] as! [[String: Any]]
        XCTAssertEqual(balancers[0]["tag"] as? String, "balancer")
        XCTAssertEqual(balancers[0]["selector"] as? [String], ["proxy-"])
    }
}

/// The name heuristic is a last resort. It exists because a share-link list has
/// no way to say "these three are one balancer"; a config document does, and
/// second-guessing what the panel declared there is how a deliberate grouping
/// gets replaced by a guess.
final class BalancerHeuristicScopeTests: XCTestCase {

    func testShareLinksStillGetTheHeuristic() {
        let body = [
            "vless://11111111-2222-3333-4444-555555555555@1.1.1.1:443?type=tcp#NL%20-%201",
            "vless://11111111-2222-3333-4444-555555555555@2.2.2.2:443?type=tcp#NL%20-%202"
        ].joined(separator: "\n")
        let payload = BalancerGrouper.applied(to: SubscriptionPayloadParser.parse(body))
        XCTAssertEqual(payload.servers.count, 1)
        XCTAssertEqual(payload.servers.first?.alternates?.count, 1)
    }

    func testDeclaredConfigIsLeftAlone() {
        // Two nodes the heuristic would happily merge, and a panel that grouped
        // them itself. The declaration wins and the nodes stay separate.
        let body = """
        {"outbounds": [
          {"type": "vless", "tag": "NL - 1", "server": "1.1.1.1", "server_port": 443,
           "uuid": "11111111-2222-3333-4444-555555555555"},
          {"type": "vless", "tag": "NL - 2", "server": "2.2.2.2", "server_port": 443,
           "uuid": "11111111-2222-3333-4444-555555555555"},
          {"type": "urltest", "tag": "NL", "outbounds": ["NL - 1", "NL - 2"]}
        ], "route": {}}
        """
        let payload = BalancerGrouper.applied(to: SubscriptionPayloadParser.parse(body))
        XCTAssertEqual(payload.servers.count, 2)
        XCTAssertNil(payload.servers.first?.alternates)
        XCTAssertEqual(payload.groups.count, 1)
    }

    func testDeclaredGroupReachesTheAssembledProfile() {
        let body = """
        {"outbounds": [
          {"type": "vless", "tag": "NL - 1", "server": "1.1.1.1", "server_port": 443,
           "uuid": "11111111-2222-3333-4444-555555555555"},
          {"type": "vless", "tag": "NL - 2", "server": "2.2.2.2", "server_port": 443,
           "uuid": "11111111-2222-3333-4444-555555555555"},
          {"type": "urltest", "tag": "NL", "outbounds": ["NL - 1", "NL - 2"]}
        ], "route": {}}
        """
        let payload = BalancerGrouper.applied(to: SubscriptionPayloadParser.parse(body))
        let group = payload.groups[0]

        var settings = AppSettings()
        settings.serverGroups = payload.groups
        settings.customRules = [RoutingRule(target: .group(group.id), domains: ["example.org"])]
        let active = payload.servers[0]
        let config = VeilCoreProfileBuilder.buildRunConfig(active: active, allServers: payload.servers,
            settings: settings, ports: InboundPorts(), includeTun: true, controlPort: 0, controlSecret: "")
        let profiles = config["profiles"] as! [String: [String: Any]]
        let routing = profiles[ProfileTags.server(active.id)]?["routing"] as! [String: Any]
        let balancers = routing["balancers"] as! [[String: Any]]
        XCTAssertEqual(balancers.first?["selector"] as? [String], payload.servers.map { ProfileTags.server($0.id) })
    }

    func testConfigWithoutGroupsIsAlsoLeftAlone() {
        // A config that declares no balancer is not an oversight to correct.
        let body = """
        {"outbounds": [
          {"type": "vless", "tag": "NL - 1", "server": "1.1.1.1", "server_port": 443,
           "uuid": "11111111-2222-3333-4444-555555555555"},
          {"type": "vless", "tag": "NL - 2", "server": "2.2.2.2", "server_port": 443,
           "uuid": "11111111-2222-3333-4444-555555555555"}
        ], "route": {}}
        """
        let payload = BalancerGrouper.applied(to: SubscriptionPayloadParser.parse(body))
        XCTAssertEqual(payload.servers.count, 2)
        XCTAssertTrue(payload.groups.isEmpty)
    }
}

/// A group the panel declared has to be clickable, or supporting it properly
/// amounts to hiding it.
final class DeclaredGroupRowTests: XCTestCase {

    private func node(_ name: String, _ address: String) -> ProxyConfig {
        var config = ProxyConfig(name: name, proto: .trojan, address: address, port: 443)
        config.password = "p"
        return config
    }

    func testRepresentativeCarriesTheGroupIdentityAndTheMembers() throws {
        let a = node("nl-1", "1.1.1.1")
        let b = node("nl-2", "2.2.2.2")
        let group = ServerGroup(name: "NL", kind: .urltest, memberIDs: [a.id, b.id])

        let row = try XCTUnwrap(group.representative(in: [a, b]))
        XCTAssertEqual(row.id, group.id, "clicking the row must connect to the group")
        XCTAssertEqual(row.name, "NL")
        XCTAssertEqual(row.address, a.address, "it still has to be dialable")
        XCTAssertEqual(row.alternates?.map(\.id), [b.id])
        XCTAssertTrue(row.isBalancer, "so the list shows it with its member count")
    }

    func testAGroupWhoseMembersAreGoneHasNoRow() {
        let group = ServerGroup(name: "NL", kind: .urltest, memberIDs: [UUID()])
        XCTAssertNil(group.representative(in: []))
    }
}
