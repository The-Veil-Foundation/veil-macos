import XCTest
@testable import Veil

final class RelayChainTests: XCTestCase {

    private func makeVless(name: String, address: String, port: Int = 443, network: TransportNetwork = .tcp) -> ProxyConfig {
        var node = ProxyConfig(name: name, proto: .vless, address: address, port: port)
        node.uuid = "11111111-2222-3333-4444-555555555555"
        node.flow = network == .tcp ? "xtls-rprx-vision" : nil
        node.network = network
        node.security = .reality
        node.sni = "example.org"
        node.fingerprint = "chrome"
        node.publicKey = "xr0PXbLQvB0qCLLm7d5MO_9y2Bqk5DoMHKcVAKTZ1UA"
        node.shortId = "0123abcd"
        return node
    }

    func testRelayChainBuildsAndPassesRealVeilCoreValidation() async throws {
        let ruEntry = makeVless(name: "RU Relay", address: "198.51.100.1", port: 443)
        let deExit = makeVless(name: "DE Exit", address: "203.0.113.10", port: 443, network: .xhttp)
        var hy2 = ProxyConfig(name: "HY2 Node", proto: .hysteria2, address: "203.0.113.20", port: 8443)
        hy2.password = "secret"

        var settings = AppSettings()
        settings.chainEntryServerID = ruEntry.id

        let config = try await checkedVeilProfile(deExit, [ruEntry, deExit, hy2], settings, tun: true)
        let profiles = try XCTUnwrap(config["profiles"] as? [String: [String: Any]])

        // Exit profile dials through chain-entry.
        let exitProfile = try XCTUnwrap(profiles[ProfileTags.server(deExit.id)])
        let exitOutbounds = try XCTUnwrap(exitProfile["outbounds"] as? [[String: Any]])
        let exitProxy = try XCTUnwrap(exitOutbounds.first { $0["tag"] as? String == "proxy" })
        let sockopt = (exitProxy["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any]
        XCTAssertEqual(sockopt?["dialerProxy"] as? String, VeilCoreProfileBuilder.chainEntryTag)
        XCTAssertTrue(exitOutbounds.contains { $0["tag"] as? String == VeilCoreProfileBuilder.chainEntryTag })

        // Entry server itself is never chained through itself.
        let entryProfile = try XCTUnwrap(profiles[ProfileTags.server(ruEntry.id)])
        let entryOutbounds = try XCTUnwrap(entryProfile["outbounds"] as? [[String: Any]])
        let entryProxy = try XCTUnwrap(entryOutbounds.first { $0["tag"] as? String == "proxy" })
        let entrySockopt = (entryProxy["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any]
        XCTAssertNil(entrySockopt?["dialerProxy"])
        XCTAssertFalse(entryOutbounds.contains { $0["tag"] as? String == VeilCoreProfileBuilder.chainEntryTag })

        // UDP-only Hysteria2 node stays direct so the multi-profile bundle stays valid.
        let hy2Profile = try XCTUnwrap(profiles[ProfileTags.server(hy2.id)])
        let hy2Outbounds = try XCTUnwrap(hy2Profile["outbounds"] as? [[String: Any]])
        XCTAssertFalse(hy2Outbounds.contains { $0["tag"] as? String == VeilCoreProfileBuilder.chainEntryTag })
    }

    func testHysteria2CanBeChainEntryForVlessExit() async throws {
        var hy2Entry = ProxyConfig(name: "HY2 Entry", proto: .hysteria2, address: "198.51.100.2", port: 8443)
        hy2Entry.password = "secret"
        let deExit = makeVless(name: "DE Exit", address: "203.0.113.11", port: 443)

        var settings = AppSettings()
        settings.chainEntryServerID = hy2Entry.id

        let config = try await checkedVeilProfile(deExit, [hy2Entry, deExit], settings, tun: false)
        let profiles = try XCTUnwrap(config["profiles"] as? [String: [String: Any]])
        let exitOutbounds = try XCTUnwrap(profiles[ProfileTags.server(deExit.id)]?["outbounds"] as? [[String: Any]])
        let entryOb = try XCTUnwrap(exitOutbounds.first { $0["tag"] as? String == VeilCoreProfileBuilder.chainEntryTag })
        XCTAssertEqual(entryOb["protocol"] as? String, "hysteria")
    }

    func testAppSettingsPersistenceAndBackwardCompatibility() throws {
        // Old store JSON without chainEntryServerID (or with legacy yggdrasil key) decodes cleanly.
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"yggdrasil":{"enabled":true}}"#.utf8))
        XCTAssertNil(legacy.chainEntryServerID)

        var custom = AppSettings()
        custom.chainEntryServerID = UUID()

        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)
        XCTAssertEqual(decoded.chainEntryServerID, custom.chainEntryServerID)
    }
}
