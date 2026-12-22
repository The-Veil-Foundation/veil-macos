import XCTest
@testable import XrayClient

/// The add screen offers a single action and infers what was pasted, so the
/// inference is the thing that has to be right.
final class AddInputTests: XCTestCase {

    private let vless = "vless://11111111-2222-3333-4444-555555555555@1.2.3.4:443"
        + "?encryption=none&security=reality&sni=www.microsoft.com&fp=chrome"
        + "&pbk=xr0PXbLQvB0qCLLm7d5MO_9y2Bqk5DoMHKcVAKTZ1UA&sid=0123abcd"
        + "&type=tcp&flow=xtls-rprx-vision#NL"

    func testSingleShareLink() {
        guard case .servers(let servers, _) = AddInputClassifier.classify(vless) else {
            return XCTFail("expected servers")
        }
        XCTAssertEqual(servers.count, 1)
        XCTAssertEqual(servers[0].name, "NL")
    }

    func testMultipleLinksOnePerLine() {
        let text = """
        \(vless)
        trojan://pw@us.example.com:443?security=tls#US
        ss://YWVzLTI1Ni1nY206aHVudGVyMg@jp.example.com:8388#JP
        """
        guard case .servers(let servers, _) = AddInputClassifier.classify(text) else {
            return XCTFail("expected servers")
        }
        XCTAssertEqual(servers.count, 3)
    }

    func testLinksSurvivedLeadingAndTrailingWhitespace() {
        guard case .servers = AddInputClassifier.classify("\n  \(vless)  \n\n") else {
            return XCTFail("expected servers")
        }
    }

    /// Balancer members must already be folded together here, so the add sheet
    /// reports "1 server", not "3", and the store gets the grouped entry.
    func testNumberedNodesAreGrouped() {
        let text = """
        \(vless.replacingOccurrences(of: "#NL", with: "#NL-01"))
        \(vless.replacingOccurrences(of: "#NL", with: "#NL-02"))
        \(vless.replacingOccurrences(of: "#NL", with: "#NL-03"))
        """
        guard case .servers(let servers, _) = AddInputClassifier.classify(text) else {
            return XCTFail("expected servers")
        }
        XCTAssertEqual(servers.count, 1)
        XCTAssertEqual(servers[0].alternates?.count, 2)
    }

    func testHTTPSSubscriptionURL() {
        XCTAssertEqual(AddInputClassifier.classify("https://panel.example.com/sub/abc"),
                       .subscription("https://panel.example.com/sub/abc"))
        XCTAssertEqual(AddInputClassifier.classify("  http://panel.example.com/s  "),
                       .subscription("http://panel.example.com/s"))
    }

    func testVeilAddPreservesSignedSubscriptionURL() throws {
        let target = "https://panel.example.com:8443/sub/a%2Fb?sig=a+b%26c%3D&tag=1&tag=2#Home"
        let raw = "veil://add/" + target
        let opened = try XCTUnwrap(URL(string: raw))
        XCTAssertEqual(AddInputClassifier.subscriptionFromDeepLink(opened.absoluteString), target)
        XCTAssertEqual(AddInputClassifier.classify(raw), .subscription(target))
    }

    func testVeilAddUnwrapsExactlyOneEncodingLayer() throws {
        let target = "https://panel.example.org/sub/a%2Fb?q=%2B%23%25&lang=ru"
        let encoded = try XCTUnwrap(target.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        XCTAssertEqual(AddInputClassifier.classify("VEIL://ADD/" + encoded), .subscription(target))
        let twice = try XCTUnwrap(encoded.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        XCTAssertEqual(AddInputClassifier.classify("veil://add/" + twice), .unrecognized)
    }

    func testVeilAddTreatsHostWithPortAsSubscription() {
        let target = "http://127.0.0.1:8080"
        XCTAssertEqual(AddInputClassifier.classify("veil://add/" + target), .subscription(target))
        XCTAssertEqual(AddInputClassifier.classify(target, httpPreference: .subscription), .subscription(target))
    }

    func testVeilAddRejectsOtherCommandsAndInvalidDestinations() {
        for raw in [
            "other://add/https://example.com", "veil://remove/https://example.com",
            "veil://add.evil/https://example.com", "veil://add@evil/https://example.com",
            "veil://add/", "veil://add/https:///sub", "veil://add/file:///tmp/sub",
            "veil://add/veil://add/https://example.com", "veil://add/https://good.example@evil.example",
            "veil://add/https%3A%2F%2Fexample.com%0Ahttps%3A%2F%2Fother.example",
            "veil://add/https://example.com/sub\n" + vless, "veil://add/" + vless
        ] {
            XCTAssertNil(AddInputClassifier.subscriptionFromDeepLink(raw))
            XCTAssertEqual(AddInputClassifier.classify(raw), .unrecognized)
        }
    }

    /// Some panels hand out the subscription URL base64-wrapped.
    func testBase64WrappedSubscriptionURL() {
        let encoded = Data("https://panel.example.com/sub/abc".utf8).base64EncodedString()
        XCTAssertEqual(AddInputClassifier.classify(encoded),
                       .subscription("https://panel.example.com/sub/abc"))
    }

    /// …and a user may paste the subscription *body* rather than its URL.
    func testBase64SubscriptionBodyBecomesServers() {
        let body = Data("\(vless)\ntrojan://pw@us.example.com:443#US".utf8)
            .base64EncodedString()
        guard case .servers(let servers, _) = AddInputClassifier.classify(body) else {
            return XCTFail("expected servers")
        }
        XCTAssertEqual(servers.count, 2)
    }

    func testWireGuardConfProfile() {
        let conf = """
        [Interface]
        PrivateKey = cHJpdmF0ZQ==
        Address = 10.2.0.2/32
        MTU = 1420

        [Peer]
        PublicKey = cHVibGlj
        Endpoint = wg.example.com:51820
        """
        guard case .servers(let servers, _) = AddInputClassifier.classify(conf) else {
            return XCTFail("expected servers")
        }
        XCTAssertEqual(servers.count, 1)
        XCTAssertEqual(servers[0].proto, .wireguard)
        XCTAssertEqual(servers[0].port, 51820)
    }

    func testGarbageAndEmptyAreRejected() {
        XCTAssertEqual(AddInputClassifier.classify(""), .unrecognized)
        XCTAssertEqual(AddInputClassifier.classify("   \n "), .unrecognized)
        XCTAssertEqual(AddInputClassifier.classify("hello world"), .unrecognized)
        XCTAssertEqual(AddInputClassifier.classify("ftp://example.com/x"), .unrecognized)
        // A scheme we do not support must not be mistaken for a subscription.
        XCTAssertEqual(AddInputClassifier.classify("ssh://host"), .unrecognized)
    }

    /// A bare hostname is not a subscription — requiring a scheme keeps typos
    /// from silently becoming a download attempt.
    func testHostWithoutSchemeIsRejected() {
        XCTAssertEqual(AddInputClassifier.classify("panel.example.com/sub"), .unrecognized)
    }

    func testSocksAndTelegramSocksClassifyAsServers() {
        for link in [
            "socks://1.2.3.4:1080#S",
            "socks5://u:p@1.2.3.4:1080#S5",
            "socks4://1.2.3.4:1080#S4",
            "tg://socks?server=1.2.3.4&port=1080&user=u&pass=p#TG"
        ] {
            guard case .servers(let servers, _) = AddInputClassifier.classify(link) else {
                return XCTFail("expected servers for \(link)")
            }
            XCTAssertEqual(servers.first?.proto, .socks)
        }
    }

    func testHTTPProxyAutoDetectionAndPreferenceOverride() {
        for link in [
            "http://user:pass@1.2.3.4:8080",
            "http://1.2.3.4:8080",
            "https://1.2.3.4:8443"
        ] {
            guard case .servers(let servers, _) = AddInputClassifier.classify(link) else {
                return XCTFail("expected proxy server for \(link)")
            }
            XCTAssertEqual(servers.first?.proto, .http)
        }

        // Subscription-like and bare-host URLs auto-classify as subscriptions
        XCTAssertEqual(AddInputClassifier.classify("https://proxy.example.com"),
                       .subscription("https://proxy.example.com"))

        // Explicit proxy override treats bare URL as HTTPS proxy
        guard case .servers(let overridden, _) = AddInputClassifier.classify(
            "https://proxy.example.com", httpPreference: .proxy
        ) else {
            return XCTFail("expected overridden proxy")
        }
        XCTAssertEqual(overridden.first?.proto, .http)
        XCTAssertEqual(overridden.first?.port, 443)
        XCTAssertEqual(overridden.first?.security, .tls)

        // Explicit subscription override treats proxy-shaped URL as subscription
        XCTAssertEqual(
            AddInputClassifier.classify("http://1.2.3.4:8080", httpPreference: .subscription),
            .subscription("http://1.2.3.4:8080")
        )
    }

    func testMultiLineMixedPasteHasNoAmbiguousHTTPURL() {
        let mixed = """
        socks5://1.2.3.4:1080#S
        http://u:p@2.3.4.5:8080#H
        \(vless)
        """
        XCTAssertNil(AddInputClassifier.ambiguousHTTPURL(mixed))
        guard case .servers(let servers, _) = AddInputClassifier.classify(mixed) else {
            return XCTFail("expected servers")
        }
        XCTAssertEqual(servers.count, 3)
    }
}
