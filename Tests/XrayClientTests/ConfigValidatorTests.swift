import XCTest
@testable import XrayClient

/// Exercise the editor against the bundled Veil Core.
final class ConfigValidatorTests: XCTestCase {

    func testACoreAcceptsAProfileTheAppBuilds() async throws {
        var node = ProxyConfig(name: "NL", proto: .vless, address: "1.2.3.4", port: 443)
        node.uuid = "11111111-2222-3333-4444-555555555555"
        node.security = .reality
        node.publicKey = "jNXHt1yRo0vDuchQlIP6Z0ZvjT3KtzVI-T4E7RoLJS0"
        node.fingerprint = "chrome"

        let outcome = await ConfigValidator.check(node)

        XCTAssertEqual(outcome, .ok)
    }

    func testTheCoresOwnComplaintIsWhatComesBack() async throws {
        let outcome = await ConfigValidator.checkProfile(["active": "missing", "profiles": [:]])

        guard case .failed(let message) = outcome else {
            return XCTFail("expected the core to refuse this, got \(outcome)")
        }
        XCTAssertTrue(message.contains("veil-core error:"), message)
        XCTAssertTrue(message.contains("missing"), message)
    }

    func testInvalidEndpointFailsBeforeDial() async {
        var node = ProxyConfig(name: "broken", proto: .hysteria2, address: "", port: 0)
        node.password = "pw"
        let outcome = await ConfigValidator.check(node)
        guard case .failed = outcome else { return XCTFail("Accepted an invalid endpoint") }
    }

    /// A Hysteria2 node with no auth string is refused before the core sees it.
    func testANodeWithNoCredentialIsNamedAsSuch() async {
        var node = ProxyConfig(name: "no auth", proto: .hysteria2,
                               address: "37.0.0.1", port: 30555)
        node.password = nil

        let outcome = await ConfigValidator.check(node)

        XCTAssertEqual(outcome, .failed("This node has no password."))
    }

    func testEveryProtocolNamesTheCredentialItNeeds() {
        var vless = ProxyConfig(name: "v", proto: .vless, address: "h", port: 443)
        XCTAssertEqual(ConfigValidator.missingCredential(vless), "This node has no UUID.")
        vless.uuid = "11111111-2222-3333-4444-555555555555"
        XCTAssertNil(ConfigValidator.missingCredential(vless))

        var tuic = ProxyConfig(name: "t", proto: .tuic, address: "h", port: 443)
        tuic.uuid = "u"
        XCTAssertEqual(ConfigValidator.missingCredential(tuic), "This node has no password.")

        var wg = ProxyConfig(name: "w", proto: .wireguard, address: "h", port: 51820)
        wg.privateKey = "k"
        XCTAssertEqual(ConfigValidator.missingCredential(wg), "This node has no peer public key.")

        let socks = ProxyConfig(name: "s", proto: .socks, address: "1.2.3.4", port: 1080)
        XCTAssertNil(ConfigValidator.missingCredential(socks))

        let http = ProxyConfig(name: "h", proto: .http, address: "1.2.3.4", port: 8080)
        XCTAssertNil(ConfigValidator.missingCredential(http))
    }

    func testUnauthenticatedSocksAndHTTPPassRealCoreValidation() async throws {
        let socks = ProxyConfig(name: "s", proto: .socks, address: "1.2.3.4", port: 1080)
        let http = ProxyConfig(name: "h", proto: .http, address: "1.2.3.4", port: 8080)
        let sOutcome = await ConfigValidator.check(socks)
        let hOutcome = await ConfigValidator.check(http)
        XCTAssertEqual(sOutcome, .ok)
        XCTAssertEqual(hOutcome, .ok)
    }
}
