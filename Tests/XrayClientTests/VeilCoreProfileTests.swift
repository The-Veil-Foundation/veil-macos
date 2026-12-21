import VeilHelperKit
import XCTest
@testable import XrayClient

/// Validate the actual active profile. For TUN, pass the config through the
/// helper guard first. The validator leaves the machine's networking alone.
@discardableResult
func checkedVeilProfile(_ active: ProxyConfig, _ servers: [ProxyConfig],
                        _ settings: AppSettings = AppSettings(), tun: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) async throws -> [String: Any] {
    var data = try VeilCoreProfileBuilder.jsonData(
        active: active, allServers: servers, settings: settings,
        ports: InboundPorts(), includeTun: tun, controlPort: 0, controlSecret: "")
    if tun {
        data = try CoreConfigGuard.sanitize(data)
    }
    let config = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual((config["tun"] as? [String: Any])?["enabled"] as? Bool, tun, file: file, line: line)
    let outcome = await ConfigValidator.checkProfile(config)
    XCTAssertEqual(outcome, .ok, "Could not load \(active.name)", file: file, line: line)
    return config
}

final class VeilCoreProfileTests: XCTestCase {
    func testPlaceholderWithOneValidMemberUsesItsEndpoint() throws {
        var group = ProxyConfig(name: "group", proto: .http, address: "", port: 0)
        let member = ProxyConfig(name: "member", proto: .http, address: "node.test", port: 443)
        group.alternates = [member]
        let actual = VeilCoreProfileBuilder.singleProfileObject(for: group)
        let expected = VeilCoreProfileBuilder.singleProfileObject(for: member)
        XCTAssertEqual(actual as NSDictionary, expected as NSDictionary)
    }

    private func reality() -> ProxyConfig {
        var node = ProxyConfig(name: "DE", proto: .vless, address: "127.0.0.1", port: 443)
        node.uuid = "11111111-2222-3333-4444-555555555555"
        node.flow = "xtls-rprx-vision"
        node.security = .reality
        node.sni = "example.org"
        node.fingerprint = "chrome"
        node.publicKey = "xr0PXbLQvB0qCLLm7d5MO_9y2Bqk5DoMHKcVAKTZ1UA"
        node.shortId = "0123abcd"
        return node
    }

    private func options(_ config: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap(config["options"] as? [String: Any])
    }

    func testTunProfileWithProcessesGroupsAndXHTTP() async throws {
        let de = reality()
        var jp = ProxyConfig(name: "JP", proto: .hysteria2, address: "127.0.0.1", port: 8443)
        jp.password = "secret"
        var xhttp = reality()
        xhttp.id = UUID()
        xhttp.network = .xhttp
        let group = ServerGroup(name: "Auto", kind: .urltest, memberIDs: [de.id, jp.id])
        var settings = AppSettings()
        settings.serverGroups = [group]
        settings.customRules = [
            RoutingRule(target: .server(jp.id), processNames: ["Telegram"]),
            RoutingRule(target: .server(xhttp.id), domains: ["corp.example.com"],
                        processPaths: ["/Applications/Slack.app/Contents/MacOS/Slack"]),
            RoutingRule(target: .group(group.id), domains: ["group.example"]),
            RoutingRule(target: .direct, domains: ["geosite:cn"], ips: ["geoip:cn"]),
            RoutingRule(target: .block, domains: ["geosite:category-ads-all"])
        ]
        let config = try await checkedVeilProfile(de, [de, jp, xhttp], settings, tun: true)
        let rules = try XCTUnwrap(try options(config)["routingRules"] as? [[String: Any]])
        XCTAssertTrue(rules.contains { $0["processName"] as? [String] == ["Telegram"]
            && $0["outboundTag"] as? String == ProfileTags.server(jp.id) })
        XCTAssertTrue(rules.contains { $0["processName"] as? [String] == ["Slack"]
            && $0["domain"] as? [String] == ["domain:corp.example.com"]
            && $0["outboundTag"] as? String == ProfileTags.server(xhttp.id) })
        XCTAssertTrue(rules.contains { $0["domain"] as? [String] == ["geosite:category-ads-all"]
            && $0["outboundTag"] as? String == "block" })
        let balancers = try XCTUnwrap(config["shared_balancers"] as? [[String: Any]])
        XCTAssertEqual(balancers.first?["selector"] as? [String], [de.id, jp.id].map(ProfileTags.server))
    }

    func testProxyOnlyWithBypassLANAndAdBlocking() async throws {
        let node = reality()
        var settings = AppSettings()
        settings.routingPreset = .bypassLAN
        settings.blockAds = true
        let config = try await checkedVeilProfile(node, [node], settings)
        let rules = try XCTUnwrap(try options(config)["routingRules"] as? [[String: Any]])
        XCTAssertTrue(rules.contains { $0["outboundTag"] as? String == "direct" })
        XCTAssertTrue(rules.contains { $0["outboundTag"] as? String == "block" })
    }

    func testDestinationAndSourcePortRanges() async throws {
        let node = reality()
        var source = RoutingRule(target: .direct, port: "50000-60000")
        source.direction = .source
        var settings = AppSettings()
        settings.customRules = [RoutingRule(target: .direct, port: "443, 1000-2000, 3000:4000, :1024"), source]
        let config = try await checkedVeilProfile(node, [node], settings)
        let rules = try XCTUnwrap(try options(config)["routingRules"] as? [[String: Any]])
        XCTAssertEqual(rules.compactMap { $0["port"] as? String }, ["443,1000-2000,3000-4000,1-1024"])
        XCTAssertEqual(rules.compactMap { $0["sourcePort"] as? String }, ["50000-60000"])
        XCTAssertNil(try options(config)["userRules"])

        source.target = .server(node.id)
        settings.customRules = [source, RoutingRule(target: .server(node.id), port: "3000:4000, 50000:")]
        let named = try await checkedVeilProfile(node, [node], settings)
        let entries = try XCTUnwrap(try options(named)["routingRules"] as? [[String: Any]])
            .filter { $0["outboundTag"] as? String == ProfileTags.server(node.id) }
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first?["sourcePort"] as? String, "50000-60000")
        XCTAssertNil(entries.first?["port"])
        XCTAssertEqual(entries.last?["port"] as? String, "3000-4000,50000-65535")
    }

    func testSOCKSAndHTTPProfiles() async throws {
        var socks = ProxyConfig(name: "SOCKS5", proto: .socks, address: "127.0.0.1", port: 1080)
        socks.username = "user"
        socks.password = "secret"
        var s4 = ProxyConfig(name: "SOCKS4", proto: .socks, address: "127.0.0.1", port: 1081)
        s4.socksVersion = "4"
        let http = ProxyConfig(name: "HTTP", proto: .http, address: "127.0.0.1", port: 8080)
        var https = ProxyConfig(name: "HTTPS", proto: .http, address: "127.0.0.1", port: 443)
        https.security = .tls
        https.sni = "proxy.example.com"
        https.username = "user"
        https.password = "secret"
        let servers = [socks, s4, http, https]
        for node in servers {
            try await checkedVeilProfile(node, servers)
        }
    }

    func testFakeIPToggleReachesTunOptions() async throws {
        let node = reality()
        for enabled in [false, true] {
            var settings = AppSettings()
            settings.dns.fakeIPEnabled = enabled
            let config = try await checkedVeilProfile(node, [node], settings, tun: true)
            XCTAssertEqual(try options(config)["fakeDns"] as? Bool, enabled)
        }
    }

    func testMixedProfileWithWireGuardAndNamedRoutes() async throws {
        let a = reality()
        var b = reality()
        b.id = UUID()
        var peer = ProxyConfig(name: "Home", proto: .wireguard, address: "127.0.0.1", port: 51820)
        peer.privateKey = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        peer.peerPublicKey = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="
        peer.localAddresses = ["10.0.0.2/32"]
        let socks = ProxyConfig(name: "SOCKS", proto: .socks, address: "127.0.0.1", port: 1080)
        var https = ProxyConfig(name: "HTTPS", proto: .http, address: "127.0.0.1", port: 443)
        https.security = .tls
        https.sni = "proxy.example.com"
        let fastest = ServerGroup(name: "Fast", kind: .urltest, memberIDs: [a.id, b.id])
        var settings = AppSettings()
        settings.serverGroups = [fastest]
        settings.dns.fakeIPEnabled = true
        settings.customRules = [
            RoutingRule(target: .direct, ips: RoutingPreset.privateCIDRs),
            RoutingRule(target: .server(peer.id), ips: ["172.16.4.0/24"]),
            RoutingRule(target: .server(socks.id), domains: ["socks.example"]),
            RoutingRule(target: .server(https.id), domains: ["https.example"]),
            RoutingRule(target: .block, domains: ["doubleclick.net"]),
            RoutingRule(target: .server(b.id), domains: ["example.org"]),
            RoutingRule(target: .group(fastest.id), domains: ["fast.example"])
        ]
        let config = try await checkedVeilProfile(a, [a, b, peer, socks, https], settings)
        let rules = try XCTUnwrap(try options(config)["routingRules"] as? [[String: Any]])
        XCTAssertEqual(rules.compactMap { $0["outboundTag"] as? String }.filter { $0.hasPrefix("srv-") },
                       [peer, socks, https, b].map { ProfileTags.server($0.id) })
        XCTAssertEqual(rules.compactMap { $0["balancerTag"] as? String }, [fastest.tag])
    }

    func testManualSelectorGroupRoutesToSelectedMember() async throws {
        let a = reality()
        var b = reality()
        b.id = UUID()
        b.name = "US"
        let manual = ServerGroup(name: "Manual", kind: .selector, memberIDs: [a.id, b.id], selectedID: b.id)
        var settings = AppSettings()
        settings.serverGroups = [manual]
        settings.customRules = [
            RoutingRule(target: .group(manual.id), domains: ["manual.example"])
        ]
        let config = try await checkedVeilProfile(a, [a, b], settings)
        let rules = try XCTUnwrap(try options(config)["routingRules"] as? [[String: Any]])
        XCTAssertTrue(rules.contains { $0["outboundTag"] as? String == ProfileTags.server(b.id) })
        XCTAssertTrue(rules.compactMap { $0["balancerTag"] as? String }.isEmpty)
    }

    func testIPv4OnlyAndClampedMTUReachTunConfig() async throws {
        let node = reality()
        var settings = AppSettings()
        settings.dns.strategy = "ipv4_only"
        settings.tunnelMTU = 1380
        let config = try await checkedVeilProfile(node, [node], settings, tun: true)
        XCTAssertEqual(try options(config)["ipv4Only"] as? Bool, true)
        let tun = try XCTUnwrap(config["tun"] as? [String: Any])
        XCTAssertEqual(tun["ipv4_only"] as? Bool, true)
        XCTAssertEqual(tun["mtu"] as? Int, 1380)

        settings.tunnelMTU = 500
        let clamped = VeilCoreProfileBuilder.buildRunConfig(
            active: node, allServers: [node], settings: settings,
            ports: InboundPorts(), includeTun: true, controlPort: 0, controlSecret: "")
        XCTAssertEqual((clamped["tun"] as? [String: Any])?["mtu"] as? Int, 1280)
    }

    func testActiveBalancerPreservedAlongsideNamedRoutingRules() {
        let n1 = reality()
        var n2 = reality()
        n2.id = UUID()
        var target = reality()
        target.id = UUID()
        var balancer = n1
        balancer.id = UUID()
        balancer.name = "Auto"
        balancer.alternates = [n2]

        var settings = AppSettings()
        settings.balancerStrategy = .roundRobin
        settings.customRules = [
            RoutingRule(target: .server(target.id), domains: ["special.example"])
        ]
        let config = VeilCoreProfileBuilder.buildRunConfig(
            active: balancer, allServers: [balancer, target], settings: settings,
            ports: InboundPorts(), includeTun: false, controlPort: 0, controlSecret: "")
        let profiles = config["profiles"] as? [String: [String: Any]]
        let activeProfile = profiles?[ProfileTags.server(balancer.id)]
        let routing = activeProfile?["routing"] as? [String: Any]
        let balancers = routing?["balancers"] as? [[String: Any]]
        XCTAssertFalse(balancers?.isEmpty ?? true)
        let sharedOutbounds = config["shared_outbounds"] as? [[String: Any]]
        XCTAssertTrue(sharedOutbounds?.contains { $0["tag"] as? String == ProfileTags.server(target.id) } ?? false)
        let activeOutbounds = activeProfile?["outbounds"] as? [[String: Any]]
        XCTAssertFalse(activeOutbounds?.contains { $0["tag"] as? String == ProfileTags.server(target.id) } ?? false)
    }

    func testRoutingOutboundsAreSharedAcrossLargeSubscriptions() throws {
        var nodes: [ProxyConfig] = []
        nodes.reserveCapacity(3000)
        for i in 0..<3000 {
            var n = reality()
            n.id = UUID()
            n.name = "Node \(i)"
            n.address = "198.51.\((i / 250) + 1).\((i % 250) + 1)"
            nodes.append(n)
        }
        var settings = AppSettings()
        settings.customRules = (0..<3).map { idx in
            RoutingRule(target: .server(nodes[idx].id), domains: ["r\(idx).example"])
        }
        let data = try VeilCoreProfileBuilder.jsonData(
            active: nodes[0], allServers: nodes, settings: settings,
            ports: InboundPorts(), includeTun: true, controlPort: 9090, controlSecret: "s")
        XCTAssertLessThan(data.count, 3 * 1024 * 1024,
                          "shared_outbounds should keep 3000 nodes + 3 rules well under 3 MB (got \(data.count))")
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let shared = try XCTUnwrap(obj["shared_outbounds"] as? [[String: Any]])
        XCTAssertEqual(shared.count, 3)
        let profiles = try XCTUnwrap(obj["profiles"] as? [String: [String: Any]])
        let sampleOutbounds = try XCTUnwrap(profiles[ProfileTags.server(nodes[100].id)]?["outbounds"] as? [[String: Any]])
        XCTAssertEqual(sampleOutbounds.count, 3, "only proxy + direct + block per profile")
    }
}
