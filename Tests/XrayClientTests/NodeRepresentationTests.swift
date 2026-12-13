import XCTest
@testable import XrayClient

/// A node can be looked at, and edited, in whichever form suits it: the share
/// link it arrived as, the outbound its core will actually run, or — for
/// WireGuard — the `wg-quick` file every other client uses. Whatever is edited
/// has to come back as the same node.
final class NodeRepresentationTests: XCTestCase {

    // MARK: - Which forms a node has

    func testWireGuardIsTheOnlyNodeWithAConfFile() {
        XCTAssertEqual(NodeRepresentation.kinds(for: wireguard()), [.wireguard, .json, .link])
        XCTAssertEqual(NodeRepresentation.kinds(for: vless()), [.json, .link])
    }

    // MARK: - Round trips

    func testAShareLinkSurvivesAnEditThatChangesNothing() throws {
        let node = vless()
        let text = NodeRepresentation.text(.link, for: node)
        let parsed = try NodeRepresentation.parse(.link, text: text, keeping: node)

        XCTAssertEqual(parsed.address, node.address)
        XCTAssertEqual(parsed.port, node.port)
        XCTAssertEqual(parsed.uuid, node.uuid)
        XCTAssertEqual(parsed.id, node.id, "editing a node does not make it a different node")
    }

    func testTheOutboundJSONSurvivesAnEditThatChangesNothing() throws {
        let node = vless()
        let text = NodeRepresentation.text(.json, for: node)
        XCTAssertTrue(text.contains("\"type\" : \"vless\"") || text.contains("\"type\": \"vless\""),
                      "the JSON shown is the outbound sing-box will run")

        let parsed = try NodeRepresentation.parse(.json, text: text, keeping: node)
        XCTAssertEqual(parsed.address, node.address)
        XCTAssertEqual(parsed.uuid, node.uuid)
    }

    func testAWireGuardConfSurvivesAnEditThatChangesNothing() throws {
        let node = wireguard()
        let text = NodeRepresentation.text(.wireguard, for: node)
        XCTAssertTrue(text.contains("[Interface]"))
        XCTAssertTrue(text.contains("[Peer]"))

        let parsed = try NodeRepresentation.parse(.wireguard, text: text, keeping: node)
        XCTAssertEqual(parsed.address, node.address)
        XCTAssertEqual(parsed.port, node.port)
        XCTAssertEqual(parsed.privateKey, node.privateKey)
        XCTAssertEqual(parsed.peerPublicKey, node.peerPublicKey)
        XCTAssertEqual(parsed.localAddresses, node.localAddresses)
        XCTAssertEqual(parsed.allowedIPs, ["0.0.0.0/0", "::/0"])
    }

    /// The editor used to write `AllowedIPs = 0.0.0.0/0, ::/0` no matter what
    /// the node said, so narrowing a peer to one private network was undone
    /// the moment its config was opened.
    func testAWireGuardConfShowsAndKeepsItsOwnAllowedIPs() throws {
        var node = wireguard()
        node.allowedIPs = ["172.16.4.0/24"]

        let text = NodeRepresentation.text(.wireguard, for: node)
        XCTAssertTrue(text.contains("AllowedIPs = 172.16.4.0/24"), text)

        let parsed = try NodeRepresentation.parse(.wireguard, text: text, keeping: node)
        XCTAssertEqual(parsed.allowedIPs, ["172.16.4.0/24"])
    }

    func testTheOutboundJSONCarriesAllowedIPsBothWays() throws {
        var node = wireguard()
        node.allowedIPs = ["172.16.4.0/24"]

        let text = NodeRepresentation.text(.json, for: node)
        XCTAssertTrue(text.contains("172.16.4.0/24"), text)

        let parsed = try NodeRepresentation.parse(.json, text: text, keeping: node)
        XCTAssertEqual(parsed.allowedIPs, ["172.16.4.0/24"])
    }

    func testEditingAllowedIPsReachesTheOutbound() throws {
        let node = wireguard()
        let text = NodeRepresentation.text(.wireguard, for: node)
            .replacingOccurrences(of: "AllowedIPs = 0.0.0.0/0, ::/0",
                                  with: "AllowedIPs = 172.16.4.0/24")

        let parsed = try NodeRepresentation.parse(.wireguard, text: text, keeping: node)
        let endpoint = SingBoxOutbound.endpoint(parsed, tag: "wg")
        let peer = (endpoint["peers"] as! [[String: Any]])[0]
        XCTAssertEqual(peer["allowed_ips"] as? [String], ["172.16.4.0/24"])
    }

    func testAnEditIsWhatTakesEffect() throws {
        let node = vless()
        let text = NodeRepresentation.text(.link, for: node)
            .replacingOccurrences(of: "1.2.3.4", with: "5.6.7.8")

        let parsed = try NodeRepresentation.parse(.link, text: text, keeping: node)

        XCTAssertEqual(parsed.address, "5.6.7.8")
    }

    // MARK: - What a mistake looks like

    func testNonsenseIsRefusedWithSomethingToRead() {
        XCTAssertThrowsError(try NodeRepresentation.parse(.link, text: "not a link",
                                                          keeping: vless())) { error in
            XCTAssertFalse((error as? LocalizedError)?.errorDescription?.isEmpty ?? true)
        }
        XCTAssertThrowsError(try NodeRepresentation.parse(.json, text: "{",
                                                          keeping: vless()))
        XCTAssertThrowsError(try NodeRepresentation.parse(.wireguard, text: "[Interface]",
                                                          keeping: wireguard()))
    }

    func testJSONThatDescribesNoNodeIsRefused() {
        XCTAssertThrowsError(try NodeRepresentation.parse(.json,
                                                          text: #"{"type":"direct"}"#,
                                                          keeping: vless()))
    }

    // MARK: - Helpers

    private func vless() -> ProxyConfig {
        var node = ProxyConfig(name: "NL-01", proto: .vless, address: "1.2.3.4", port: 443)
        node.uuid = "11111111-2222-3333-4444-555555555555"
        node.security = .reality
        node.sni = "example.com"
        node.publicKey = "PBK"
        node.shortId = "ab"
        node.fingerprint = "chrome"
        return node
    }

    private func wireguard() -> ProxyConfig {
        var node = ProxyConfig(name: "office", proto: .wireguard,
                               address: "10.20.30.40", port: 51820)
        node.privateKey = "aPrivateKeyThatIsBase64Like="
        node.peerPublicKey = "aPeerPublicKeyThatIsBase64="
        node.localAddresses = ["10.0.0.2/32"]
        node.mtu = 1420
        return node
    }

    func testSocksAndHTTPRepresentationsRoundTrip() throws {
        var socks = ProxyConfig(name: "S4", proto: .socks, address: "1.2.3.4", port: 1080)
        socks.socksVersion = "4"
        socks.username = "u"
        let sJSON = NodeRepresentation.text(.json, for: socks)
        let sFromJSON = try NodeRepresentation.parse(.json, text: sJSON, keeping: socks)
        XCTAssertEqual(sFromJSON.proto, .socks)
        XCTAssertEqual(sFromJSON.socksVersion, "4")
        XCTAssertEqual(sFromJSON.username, "u")

        let sLink = NodeRepresentation.text(.link, for: socks)
        let sFromLink = try NodeRepresentation.parse(.link, text: sLink, keeping: socks)
        XCTAssertEqual(sFromLink.socksVersion, "4")
        XCTAssertEqual(sFromLink.username, "u")

        var https = ProxyConfig(name: "HS", proto: .http, address: "proxy.example.com", port: 443)
        https.security = .tls
        https.sni = "proxy.example.com"
        https.username = "u"
        https.password = "p"
        let hJSON = NodeRepresentation.text(.json, for: https)
        let hFromJSON = try NodeRepresentation.parse(.json, text: hJSON, keeping: https)
        XCTAssertEqual(hFromJSON.proto, .http)
        XCTAssertEqual(hFromJSON.security, .tls)
        XCTAssertEqual(hFromJSON.username, "u")
        XCTAssertEqual(hFromJSON.password, "p")

        // Bare https:// link edited in the inspector is parsed via parseHTTPProxy fallback
        let hFromBare = try NodeRepresentation.parse(.link, text: "https://proxy.example.com", keeping: https)
        XCTAssertEqual(hFromBare.proto, .http)
        XCTAssertEqual(hFromBare.security, .tls)
        XCTAssertEqual(hFromBare.port, 443)
    }

    func testSubscriptionPayloadParsesXrayAndSingBoxSocksAndHTTP() {
        let xrayBody = """
        {"outbounds":[
          {"protocol":"socks","tag":"xs","settings":{"servers":[{"address":"1.2.3.4","port":1080,"users":[{"user":"u1","pass":"p1"}]}]}},
          {"protocol":"http","tag":"xh","settings":{"address":"2.3.4.5","port":8080,"user":"u2","pass":"p2"},"streamSettings":{"security":"tls","tlsSettings":{"serverName":"2.3.4.5"}}}
        ]}
        """
        let xParsed = SubscriptionPayloadParser.parse(xrayBody)
        XCTAssertEqual(xParsed.servers.count, 2)
        XCTAssertEqual(xParsed.servers[0].proto, .socks)
        XCTAssertEqual(xParsed.servers[0].username, "u1")
        XCTAssertEqual(xParsed.servers[0].password, "p1")
        XCTAssertEqual(xParsed.servers[1].proto, .http)
        XCTAssertEqual(xParsed.servers[1].username, "u2")
        XCTAssertEqual(xParsed.servers[1].password, "p2")
        XCTAssertEqual(xParsed.servers[1].security, .tls)

        let sbBody = """
        {"outbounds":[
          {"type":"socks","tag":"ss4","server":"3.4.5.6","server_port":1080,"version":"4a","username":"u3"},
          {"type":"http","tag":"sh","server":"4.5.6.7","server_port":443,"path":"/p","tls":{"enabled":true,"server_name":"4.5.6.7"}}
        ]}
        """
        let sbParsed = SubscriptionPayloadParser.parse(sbBody)
        XCTAssertEqual(sbParsed.servers.count, 2)
        XCTAssertEqual(sbParsed.servers[0].socksVersion, "4a")
        XCTAssertEqual(sbParsed.servers[0].username, "u3")
        XCTAssertEqual(sbParsed.servers[1].path, "/p")
        XCTAssertEqual(sbParsed.servers[1].security, .tls)
    }
}
