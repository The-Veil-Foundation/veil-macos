import XCTest
import VeilHelperKit
@testable import XrayClient

/// The routing core runs as root when it owns the TUN interface, so the
/// configuration it is handed is the one thing that decides what root will
/// open, write and download. These cover the guard that vets it.
final class CoreConfigGuardTests: XCTestCase {

    private func sanitize(_ object: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: object)
        let out = try CoreConfigGuard.sanitize(data)
        return try JSONSerialization.jsonObject(with: out) as! [String: Any]
    }

    func testAcceptsAProfileTheAppActuallyBuilds() throws {
        var cfg = ProxyConfig(name: "DE", proto: .vless, address: "1.2.3.4", port: 443)
        cfg.uuid = "11111111-2222-3333-4444-555555555555"
        cfg.security = .reality
        cfg.publicKey = "k"
        cfg.fingerprint = "chrome"

        let profile = VeilCoreProfileBuilder.buildRunConfig(active: cfg, allServers: [cfg],
            settings: AppSettings(), ports: InboundPorts(), includeTun: true, controlPort: 9090,
            controlSecret: "test", geoDir: "/tmp/other")
        let object = try sanitize(profile)
        XCTAssertNil(object["geo_dir"])
        XCTAssertEqual(object["active"] as? String, ProfileTags.server(cfg.id))
    }

    func testRejectsLegacyConfigAndUnknownSections() {
        XCTAssertThrowsError(try sanitize(["outbounds": []]))
        XCTAssertThrowsError(try sanitize(["script": ["run": "x"]])) {
            XCTAssertEqual($0 as? CoreConfigGuard.GuardError, .unknownSection("script"))
        }
        XCTAssertThrowsError(try sanitize(["active": "absent", "profiles": [:]]))
    }

    func testForbiddenKeysInsideAProfile() {
        for key in CoreConfigGuard.forbiddenKeys {
            XCTAssertThrowsError(try sanitize(["active": "p", "profiles": ["p": [[key: "/tmp/file"]]]])) {
                XCTAssertEqual($0 as? CoreConfigGuard.GuardError, .forbiddenKey(key))
            }
        }
    }

    func testKeepsTransportPathsAlone() throws {
        let object = try sanitize(["active": "p", "profiles": ["p": ["path": "/ws"]]])
        let profiles = try XCTUnwrap(object["profiles"] as? [String: [String: String]])
        XCTAssertEqual(profiles["p"]?["path"], "/ws")
    }

    func testRejectsSomethingThatIsNotAnObject() {
        let data = "[1,2,3]".data(using: .utf8)!
        XCTAssertThrowsError(try CoreConfigGuard.sanitize(data)) {
            XCTAssertEqual($0 as? CoreConfigGuard.GuardError, .notAnObject)
        }
    }

    func testRejectsAnAbsurdlyLargeConfig() {
        let filler = String(repeating: "a", count: CoreConfigGuard.maxConfigBytes + 1)
        let data = Data(("{\"log\":\"" + filler + "\"}").utf8)
        XCTAssertThrowsError(try CoreConfigGuard.sanitize(data))
    }

    func testLoopbackEndpointRecognisesTheUsualSpellings() {
        XCTAssertTrue(CoreConfigGuard.isLoopbackEndpoint("127.0.0.1:9090"))
        XCTAssertTrue(CoreConfigGuard.isLoopbackEndpoint("localhost:9090"))
        XCTAssertTrue(CoreConfigGuard.isLoopbackEndpoint("[::1]:9090"))
        XCTAssertFalse(CoreConfigGuard.isLoopbackEndpoint("192.168.1.5:9090"))
        XCTAssertFalse(CoreConfigGuard.isLoopbackEndpoint("127.0.0.1"))
        XCTAssertFalse(CoreConfigGuard.isLoopbackEndpoint("127.0.0.1:0"))
    }
}
