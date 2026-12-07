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

    func testANodeAndAGroupAreAddressedByTheirOwnTags() {
        let node = UUID()
        let group = UUID()
        XCTAssertEqual(ConnectionManager.outboundTag(for: node, groupIDs: [group]),
                       ProfileTags.server(node))
        XCTAssertEqual(ConnectionManager.outboundTag(for: group, groupIDs: [group]),
                       ProfileTags.group(group))
    }

    func testEveryGroupMemberIsSelectableWithoutARestart() throws {
        let parsed = servers(4)
        let group = ServerGroup(name: "Auto", kind: .selector, memberIDs: parsed.map(\.id))
        var input = ProfileAssembler.Input()
        input.servers = parsed
        input.subscriptionGroups = [group]
        input.activeServerID = group.id
        input.includeTun = true
        input.cacheFilePath = "/tmp/veil-switch-test"

        let profile = ProfileAssembler.profile(input)
        let tags = Set(SingBoxProfileBuilder.selectableTags(in: profile))

        XCTAssertTrue(tags.contains(ProfileTags.group(group.id)))
        for server in parsed {
            XCTAssertTrue(tags.contains(ProfileTags.server(server.id)),
                          "\(server.name) must be switchable without a restart")
        }
    }

    func testANodeNoRuleOrGroupNamesIsNotCarried() throws {
        // A node nothing references is not in the configuration at all, so
        // switching to it has to restart the core.
        let parsed = servers(3)
        var input = ProfileAssembler.Input()
        input.servers = parsed
        input.activeServerID = parsed[0].id
        input.includeTun = true
        input.cacheFilePath = "/tmp/veil-switch-test"

        let profile = ProfileAssembler.profile(input)
        let tags = Set(SingBoxProfileBuilder.selectableTags(in: profile))

        XCTAssertTrue(tags.contains(ProfileTags.server(parsed[0].id)))
        XCTAssertFalse(tags.contains(ProfileTags.server(parsed[1].id)))
    }

    func testTheControlAPIIsOnLoopbackWithASecret() throws {
        // The app moves the selector through this API, so it must be a
        // loopback controller with a per-launch secret.
        var input = ProfileAssembler.Input()
        input.servers = servers(2)
        input.activeServerID = input.servers[0].id
        input.includeTun = true
        input.cacheFilePath = "/tmp/veil-switch-test"
        input.settings.clashAPIEnabled = true
        input.settings.controlAPIPort = 19_090
        input.clashSecret = "per-launch"

        let json = try JSONSerialization.jsonObject(
            with: try SingBoxProfileBuilder.jsonData(ProfileAssembler.profile(input)))
            as? [String: Any]
        let experimental = try XCTUnwrap(json?["experimental"] as? [String: Any])
        let api = try XCTUnwrap(experimental["clash_api"] as? [String: Any])
        XCTAssertEqual(api["external_controller"] as? String, "127.0.0.1:19090")
        XCTAssertEqual(api["secret"] as? String, "per-launch")
    }
}