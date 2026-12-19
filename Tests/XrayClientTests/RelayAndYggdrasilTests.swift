import XCTest
@testable import XrayClient

final class RelayAndYggdrasilTests: XCTestCase {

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

    func testYggdrasilIPv6Detection() {
        XCTAssertTrue(ProxyConfig.isYggdrasilIP("200:db8:1234::1"))
        XCTAssertTrue(ProxyConfig.isYggdrasilIP("[200:db8:1234::1]"))
        XCTAssertTrue(ProxyConfig.isYggdrasilIP("2ff:ffff::1"))
        XCTAssertTrue(ProxyConfig.isYggdrasilIP("300:1234::1"))
        XCTAssertTrue(ProxyConfig.isYggdrasilIP("3ff:ffff::1"))

        XCTAssertFalse(ProxyConfig.isYggdrasilIP("2001:db8::1"))
        XCTAssertFalse(ProxyConfig.isYggdrasilIP("fe80::1"))
        XCTAssertFalse(ProxyConfig.isYggdrasilIP("::1"))
        XCTAssertFalse(ProxyConfig.isYggdrasilIP("198.51.100.1"))
        XCTAssertFalse(ProxyConfig.isYggdrasilIP("example.org"))
        XCTAssertFalse(ProxyConfig.isYggdrasilIP(""))
    }

    func testYggdrasilPeerURIValidation() {
        XCTAssertTrue(YggdrasilSettings.isValidPeerURI("tls://ygg.example.org:443"))
        XCTAssertTrue(YggdrasilSettings.isValidPeerURI("tcp://198.51.100.10:1234?key=abcd&password=pw"))
        XCTAssertTrue(YggdrasilSettings.isValidPeerURI("wss://[2001:db8::1]:8443/ygg"))
        XCTAssertTrue(YggdrasilSettings.isValidPeerURI("ws://198.51.100.10:8080/ws"))
        XCTAssertTrue(YggdrasilSettings.isValidPeerURI("quic://ygg.example.org:443?sni=cdn.example.org"))

        XCTAssertFalse(YggdrasilSettings.isValidPeerURI("http://ygg.example.org:80"))
        XCTAssertFalse(YggdrasilSettings.isValidPeerURI("tls://ygg.example.org"))
        XCTAssertFalse(YggdrasilSettings.isValidPeerURI("tls://:443"))
        XCTAssertFalse(YggdrasilSettings.isValidPeerURI("not-a-uri"))
        XCTAssertFalse(YggdrasilSettings.isValidPeerURI("tcp://host:99999"))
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

    func testNativeYggdrasilDirectAndChainedPassRealVeilCoreValidation() async throws {
        let ruEntry = makeVless(name: "RU Relay", address: "198.51.100.1", port: 443)
        let yggNode = makeVless(name: "Yggdrasil · TCP", address: "200:db8:cafe:1::42", port: 8444)
        XCTAssertTrue(yggNode.isYggdrasilAddress)

        // 1) Direct Yggdrasil (no entry server).
        var directSettings = AppSettings()
        directSettings.yggdrasil.enabled = true
        directSettings.yggdrasil.peers = ["tls://ygg.example.org:443", "tcp://198.51.100.9:1234"]
        let directCfg = try await checkedVeilProfile(yggNode, [ruEntry, yggNode], directSettings, tun: true)
        let directProfiles = try XCTUnwrap(directCfg["profiles"] as? [String: [String: Any]])
        let directObs = try XCTUnwrap(directProfiles[ProfileTags.server(yggNode.id)]?["outbounds"] as? [[String: Any]])
        let directProxy = try XCTUnwrap(directObs.first { $0["tag"] as? String == "proxy" })
        XCTAssertEqual(((directProxy["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any])?["dialerProxy"] as? String,
                       VeilCoreProfileBuilder.yggdrasilTag)
        let yggOb = try XCTUnwrap(directObs.first { $0["tag"] as? String == VeilCoreProfileBuilder.yggdrasilTag })
        XCTAssertEqual(yggOb["protocol"] as? String, "yggdrasil")
        XCTAssertNil(((yggOb["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any])?["dialerProxy"])

        // 2) Entry server -> Yggdrasil -> 200::/7 Exit.
        var chainedSettings = directSettings
        chainedSettings.chainEntryServerID = ruEntry.id
        chainedSettings.yggdrasil.useChainEntry = true
        let chainedCfg = try await checkedVeilProfile(yggNode, [ruEntry, yggNode], chainedSettings, tun: true)
        let chainedProfiles = try XCTUnwrap(chainedCfg["profiles"] as? [String: [String: Any]])
        let chainedObs = try XCTUnwrap(chainedProfiles[ProfileTags.server(yggNode.id)]?["outbounds"] as? [[String: Any]])
        let chainedYgg = try XCTUnwrap(chainedObs.first { $0["tag"] as? String == VeilCoreProfileBuilder.yggdrasilTag })
        XCTAssertEqual(((chainedYgg["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any])?["dialerProxy"] as? String,
                       VeilCoreProfileBuilder.chainEntryTag)
        XCTAssertTrue(chainedObs.contains { $0["tag"] as? String == VeilCoreProfileBuilder.chainEntryTag })
    }

    func testPingPayloadIncludesYggdrasilAndChainOutbounds() throws {
        let ruEntry = makeVless(name: "RU Relay", address: "198.51.100.1", port: 443)
        let yggNode = makeVless(name: "Yggdrasil · XHTTP", address: "200:db8:cafe:1::42", port: 8444, network: .xhttp)
        var ygg = YggdrasilSettings()
        ygg.enabled = true
        ygg.peers = ["tls://ygg.example.org:443"]
        ygg.useChainEntry = true
        let dial = VeilCoreProfileBuilder.DialContext(chainEntry: ruEntry, yggdrasil: ygg)

        let data = try VeilCoreProfileBuilder.pingRequestData(
            items: [("0", yggNode)],
            url: URL(string: PingMode.defaultURL)!,
            timeout: 10,
            concurrency: 1,
            dial: dial
        )
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try XCTUnwrap(obj["items"] as? [[String: Any]])
        let profile = try XCTUnwrap(items.first?["profile"] as? [String: Any])
        let outbounds = try XCTUnwrap(profile["outbounds"] as? [[String: Any]])
        XCTAssertTrue(outbounds.contains { $0["tag"] as? String == VeilCoreProfileBuilder.yggdrasilTag })
        XCTAssertTrue(outbounds.contains { $0["tag"] as? String == VeilCoreProfileBuilder.chainEntryTag })
    }

    func testAppSettingsPersistenceAndBackwardCompatibility() throws {
        // Old store JSON without chainEntryServerID or yggdrasil decodes cleanly.
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertNil(legacy.chainEntryServerID)
        XCTAssertFalse(legacy.yggdrasil.enabled)
        XCTAssertTrue(legacy.yggdrasil.peers.isEmpty)

        var custom = AppSettings()
        custom.chainEntryServerID = UUID()
        custom.yggdrasil.enabled = true
        custom.yggdrasil.peers = ["tls://ygg.example.org:443"]
        custom.yggdrasil.privateKey = String(repeating: "a", count: 64)
        custom.yggdrasil.password = "mesh-secret"
        custom.yggdrasil.useChainEntry = false
        custom.yggdrasil.mtu = 4096

        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)
        XCTAssertEqual(decoded.chainEntryServerID, custom.chainEntryServerID)
        XCTAssertEqual(decoded.yggdrasil, custom.yggdrasil)
    }

    @MainActor
    func testDiagnosticsRedactsYggdrasilSecrets() {
        let previousVault = Keychain.swapVaultForTesting(Keychain.inMemoryVaultForTesting())
        defer { _ = Keychain.swapVaultForTesting(previousVault) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ServerStore(fileURL: dir.appendingPathComponent("store.json"))
        store.settings.yggdrasil.privateKey = "deadbeef-ygg-private-key"
        store.settings.yggdrasil.password = "super-ygg-link-pass"

        let secrets = Diagnostics.knownSecrets(store)
        XCTAssertTrue(secrets.contains("deadbeef-ygg-private-key"))
        XCTAssertTrue(secrets.contains("super-ygg-link-pass"))
    }
}
