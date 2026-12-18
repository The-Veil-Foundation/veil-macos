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

    func testEveryServerIsAddressableAfterStartup() async throws {
        let parsed = servers(4)
        XCTAssertEqual(parsed.count, 4)
        for tun in [true, false] {
            let config = try await checkedVeilProfile(parsed[0], parsed, tun: tun)
            let profiles = try XCTUnwrap(config["profiles"] as? [String: Any])
            XCTAssertEqual(Set(profiles.keys), Set(parsed.map { ProfileTags.server($0.id) }))
        }
    }
}
