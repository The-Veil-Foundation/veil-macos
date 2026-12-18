import XCTest
@testable import XrayClient

/// Covers what the app keeps open and how much it holds on to: the listening
/// ports a connection opens, and the size of the log buffer.
final class ResourceUseTests: XCTestCase {

    private func node() -> ProxyConfig {
        var cfg = ProxyConfig(name: "DE", proto: .vless, address: "1.2.3.4", port: 443)
        cfg.uuid = "11111111-2222-3333-4444-555555555555"
        return cfg
    }

    // MARK: - Listening ports

    func testControlPortIsOptionalForValidation() {
        let active = node()
        let config = VeilCoreProfileBuilder.buildRunConfig(active: active, allServers: [active], settings: AppSettings(),
            ports: InboundPorts(socks: 0, http: 0), includeTun: false, controlPort: 0, controlSecret: "")
        XCTAssertNil(config["control"])
        XCTAssertEqual(config["socks_port"] as? Int, 0)
        XCTAssertEqual(config["http_port"] as? Int, 0)
    }

    func testOldDefaultOnClashAPIValueIsNotCarriedForward() throws {
        let json = Data(#"{"controlAPIEnabled": true}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: json)
        XCTAssertFalse(settings.clashAPIEnabled)
    }

    // MARK: - Log buffer

    func testTailOfShortTextIsTheText() {
        XCTAssertEqual(ConnectionManager.tail(of: "a\nb\n", bytes: 100), "a\nb\n")
    }

    func testTailStartsOnALineBoundary() {
        let text = (0..<100).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let tail = ConnectionManager.tail(of: text, bytes: 40)
        XCTAssertLessThanOrEqual(tail.utf8.count, 40)
        XCTAssertTrue(tail.hasPrefix("line "))
        XCTAssertTrue(tail.hasSuffix("line 99\n"))
    }

    func testTailNeverSplitsACharacter() {
        // No newline in reach, and the cut lands inside a two-byte letter.
        let text = String(repeating: "ж", count: 50)
        let tail = ConnectionManager.tail(of: text, bytes: 21)
        XCTAssertFalse(tail.contains("\u{FFFD}"))
        XCTAssertEqual(tail, String(repeating: "ж", count: 10))
    }
}
