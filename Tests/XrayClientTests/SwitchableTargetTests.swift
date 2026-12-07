import XCTest
@testable import XrayClient

/// What a server switch is allowed to be: a selector move over the running
/// configuration, or a restart.
final class SwitchableTargetTests: XCTestCase {

    private func servers(_ count: Int) -> [ProxyConfig] {
        let links = (0..<count).map { index in
            "trojan://secret@node-\(index).example.invalid:443?sni=node-\(index).example.invalid&security=tls#DE%20Node%20\(index)"
        }.joined(separator: "\n")
        return SubscriptionPayloadParser.parse(links).servers
    }

    private func profile(_ input: ProfileAssembler.Input) -> SingBoxProfile {
        var input = input
        input.includeTun = true
        input.cacheFilePath = "/tmp/veil-switch-test"
        return ProfileAssembler.profile(input)
    }

    func testANodeAndAGroupAreAddressedByTheirOwnTags() {
        let node = UUID()
        let group = UUID()
        var input = ProfileAssembler.Input()
        input.servers = servers(2)
        input.subscriptionGroups = [ServerGroup(name: "Auto", kind: .selector,
                                                memberIDs: input.servers.map(\.id))]
        input.activeServerID = group
        let targets = SingBoxProfileBuilder.selectableTargets(in: profile(input))
        XCTAssertEqual(targets[input.servers[0].id], ProfileTags.server(input.servers[0].id))
        XCTAssertEqual(targets[input.subscriptionGroups[0].id],
                       ProfileTags.group(input.subscriptionGroups[0].id))
        XCTAssertNil(targets[node])
        XCTAssertNil(targets[group])
    }

    func testEveryGroupMemberIsSelectableWithoutARestart() throws {
        let parsed = servers(4)
        let group = ServerGroup(name: "Auto", kind: .selector, memberIDs: parsed.map(\.id))
        var input = ProfileAssembler.Input()
        input.servers = parsed
        input.subscriptionGroups = [group]
        input.activeServerID = group.id

        let targets = SingBoxProfileBuilder.selectableTargets(in: profile(input))

        XCTAssertEqual(targets[group.id], ProfileTags.group(group.id))
        for server in parsed {
            XCTAssertEqual(targets[server.id], ProfileTags.server(server.id),
                           "\(server.name) must be switchable without a restart")
        }
    }

    func testABalancerRowMeansItsGroupNotItsFirstNode() throws {
        // A balancer arrives as one server carrying its alternates; the profile
        // expands it into nodes plus a group that reuses the server's id.
        // Picking that row must mean the group — picking the node would pin the
        // first alternate and quietly change what connecting does.
        var balancer = servers(1)[0]
        var alternate = balancer
        alternate.id = UUID()
        alternate.name = "NL-02"
        balancer.name = "NL"
        balancer.alternates = [alternate]

        var input = ProfileAssembler.Input()
        input.servers = [balancer]
        input.activeServerID = balancer.id

        let expanded = profile(input)
        let targets = SingBoxProfileBuilder.selectableTargets(in: expanded)

        XCTAssertEqual(targets[balancer.id], ProfileTags.group(balancer.id))
        XCTAssertEqual(targets[alternate.id], ProfileTags.server(alternate.id))
    }

    func testANodeNoRuleOrGroupNamesIsNotCarried() throws {
        // A node nothing references is not in the configuration at all, so
        // switching to it has to restart the core.
        let parsed = servers(3)
        var input = ProfileAssembler.Input()
        input.servers = parsed
        input.activeServerID = parsed[0].id

        let targets = SingBoxProfileBuilder.selectableTargets(in: profile(input))

        XCTAssertEqual(targets[parsed[0].id], ProfileTags.server(parsed[0].id))
        XCTAssertNil(targets[parsed[1].id])
    }

    func testTheControlAPIIsOnLoopbackWithASecret() throws {
        // The app moves the selector through this API, so it must be a
        // loopback controller with a per-launch secret.
        var input = ProfileAssembler.Input()
        input.servers = servers(2)
        input.activeServerID = input.servers[0].id
        input.settings.clashAPIEnabled = true
        input.settings.controlAPIPort = 19_090
        input.clashSecret = "per-launch"

        let json = try JSONSerialization.jsonObject(
            with: try SingBoxProfileBuilder.jsonData(profile(input))) as? [String: Any]
        let experimental = try XCTUnwrap(json?["experimental"] as? [String: Any])
        let api = try XCTUnwrap(experimental["clash_api"] as? [String: Any])
        XCTAssertEqual(api["external_controller"] as? String, "127.0.0.1:19090")
        XCTAssertEqual(api["secret"] as? String, "per-launch")
    }
}