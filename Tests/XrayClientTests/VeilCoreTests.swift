import XCTest
@testable import XrayClient
@testable import VeilHelperKit

final class VeilCoreTests: XCTestCase {

    private func makeVless(name: String, network: TransportNetwork = .tcp) -> ProxyConfig {
        var cfg = ProxyConfig(name: name, proto: .vless, address: "127.0.0.1", port: 443)
        cfg.uuid = "11111111-2222-3333-4444-555555555555"
        cfg.network = network
        cfg.security = .reality
        cfg.sni = "example.com"
        cfg.publicKey = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        cfg.shortId = "1234"
        return cfg
    }

    func testSupportsAllProtocols() {
        XCTAssertTrue(VeilCoreProfileBuilder.supports(makeVless(name: "vless-tcp")))
        XCTAssertTrue(VeilCoreProfileBuilder.supports(makeVless(name: "vless-xhttp", network: .xhttp)))
        XCTAssertTrue(VeilCoreProfileBuilder.supports(ProxyConfig(name: "hy2", proto: .hysteria2, address: "1.2.3.4", port: 443)))
        XCTAssertTrue(VeilCoreProfileBuilder.supports(ProxyConfig(name: "trojan", proto: .trojan, address: "1.2.3.4", port: 443)))
        XCTAssertTrue(VeilCoreProfileBuilder.supports(ProxyConfig(name: "vmess", proto: .vmess, address: "1.2.3.4", port: 443)))
        XCTAssertTrue(VeilCoreProfileBuilder.supports(ProxyConfig(name: "ss", proto: .shadowsocks, address: "1.2.3.4", port: 443)))
        XCTAssertTrue(VeilCoreProfileBuilder.supports(ProxyConfig(name: "wg", proto: .wireguard, address: "1.2.3.4", port: 51820)))
        XCTAssertTrue(VeilCoreProfileBuilder.supports(ProxyConfig(name: "tuic", proto: .tuic, address: "1.2.3.4", port: 443)))
        XCTAssertTrue(VeilCoreProfileBuilder.supports(ProxyConfig(name: "anytls", proto: .anytls, address: "1.2.3.4", port: 443)))
        XCTAssertTrue(VeilCoreProfileBuilder.supports(ProxyConfig(name: "socks", proto: .socks, address: "1.2.3.4", port: 1080)))
        XCTAssertTrue(VeilCoreProfileBuilder.supports(ProxyConfig(name: "http", proto: .http, address: "1.2.3.4", port: 8080)))
    }

    func testMihomoRuleTranslationCoversProcessesDomainsAndIPs() {
        var r1 = RoutingRule(name: "Direct app", target: .direct)
        r1.processNames = ["Telegram"]
        r1.domains = ["domain:local.test", "full:exact.test", "keyword:corp", "geosite:private"]
        r1.ips = ["192.168.0.0/16", "geoip:private"]

        var r2 = RoutingRule(name: "Block ads", target: .block)
        r2.domains = ["ads.example"]

        let text = VeilCoreProfileBuilder.mihomoRules(from: [r1, r2])
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains("PROCESS-NAME,Telegram,DIRECT"))
        XCTAssertTrue(lines.contains("DOMAIN-SUFFIX,local.test,DIRECT"))
        XCTAssertTrue(lines.contains("DOMAIN,exact.test,DIRECT"))
        XCTAssertTrue(lines.contains("DOMAIN-KEYWORD,corp,DIRECT"))
        XCTAssertTrue(lines.contains("GEOSITE,private,DIRECT"))
        XCTAssertTrue(lines.contains("IP-CIDR,192.168.0.0/16,DIRECT,no-resolve"))
        XCTAssertTrue(lines.contains("GEOIP,private,DIRECT"))
        XCTAssertTrue(lines.contains("DOMAIN-SUFFIX,ads.example,REJECT"))
    }

    func testCoreConfigGuardAcceptsVeilCoreConfigAndBlocksRemoteControl() throws {
        let s1 = makeVless(name: "node-1")
        let settings = AppSettings()
        let data = try VeilCoreProfileBuilder.jsonData(
            active: s1,
            allServers: [s1],
            settings: settings,
            ports: InboundPorts(socks: 10808, http: 10809),
            includeTun: true,
            controlPort: 9091,
            controlSecret: "test-secret")

        let sanitized = try CoreConfigGuard.sanitize(
            data,
            cachePath: "/tmp/unused",
            workingDirectory: "/tmp/unused")
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: sanitized) as? [String: Any])
        XCTAssertTrue(CoreConfigGuard.isVeilCoreConfig(obj))

        var bad = obj
        bad["control"] = ["listen": "0.0.0.0:9091", "secret": ""]
        let badData = try JSONSerialization.data(withJSONObject: bad)
        XCTAssertThrowsError(try CoreConfigGuard.sanitize(badData, cachePath: "/tmp/u", workingDirectory: "/tmp/u")) { err in
            XCTAssertEqual(err as? CoreConfigGuard.GuardError, .remoteController("0.0.0.0:9091"))
        }
    }

    func testBundledVeilCoreRunsControlAPIHotSwapsAndListensOnProxyPort() async throws {
        guard let binary = CoreBinary.locate("veil-core") else {
            throw XCTSkip("veil-core binary not built; run Scripts/build-veil-core.sh")
        }
        XCTAssertEqual(CoreBinary.version(at: binary), "0.1.0")

        let s1 = makeVless(name: "node-tcp", network: .tcp)
        let s2 = makeVless(name: "node-xhttp", network: .xhttp)
        var s3 = ProxyConfig(name: "node-tuic", proto: .tuic, address: "127.0.0.1", port: 8443)
        s3.uuid = "11111111-2222-3333-4444-555555555555"
        s3.password = "secret"
        var s4 = ProxyConfig(name: "node-anytls", proto: .anytls, address: "127.0.0.1", port: 443)
        s4.password = "secret"
        var s5 = ProxyConfig(name: "node-wg", proto: .wireguard, address: "127.0.0.1", port: 51820)
        s5.privateKey = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        s5.peerPublicKey = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="
        s5.localAddresses = ["10.0.0.2/32"]

        let free = PortAllocator.free(count: 3, from: 29100)
        XCTAssertEqual(free.count, 3)
        let socksPort = free[0]
        let httpPort = free[1]
        let controlPort = free[2]
        let secret = "unit-test-secret"

        let data = try VeilCoreProfileBuilder.jsonData(
            active: s1,
            allServers: [s1, s2, s3, s4, s5],
            settings: AppSettings(),
            ports: InboundPorts(socks: socksPort, http: httpPort),
            includeTun: false,
            controlPort: controlPort,
            controlSecret: secret)

        let cfgURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-core-test-\(UUID().uuidString).json")
        try data.write(to: cfgURL)
        defer { try? FileManager.default.removeItem(at: cfgURL) }

        let proc = Process()
        proc.executableURL = binary
        proc.arguments = ["run", "-c", cfgURL.path]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        defer {
            if proc.isRunning {
                proc.terminate()
                proc.waitUntilExit()
            }
        }

        // Wait until Control API responds.
        let versionURL = URL(string: "http://127.0.0.1:\(controlPort)/version")!
        var ready = false
        for _ in 0..<30 {
            var req = URLRequest(url: versionURL)
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
            if let (body, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let v = json["version"] as? String, v.contains("veil-core") {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(ready, "veil-core control API did not become ready")

        // Verify unauthorized request is rejected.
        let (_, unauthResp) = try await URLSession.shared.data(from: versionURL)
        XCTAssertEqual((unauthResp as? HTTPURLResponse)?.statusCode, 401)

        // Verify hot-swap across VLESS XHTTP, TUIC, AnyTLS, and WireGuard via PUT /proxies/proxy.
        for target in [s2, s3, s4, s5] {
            var switchReq = URLRequest(url: URL(string: "http://127.0.0.1:\(controlPort)/proxies/proxy")!)
            switchReq.httpMethod = "PUT"
            switchReq.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
            switchReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            switchReq.httpBody = try JSONSerialization.data(withJSONObject: ["name": ProfileTags.server(target.id)])
            let (_, switchResp) = try await URLSession.shared.data(for: switchReq)
            XCTAssertEqual((switchResp as? HTTPURLResponse)?.statusCode, 204, "hot-swap failed for \(target.name)")
        }

        // Confirm GET /proxies reflects the last swapped active node (WireGuard).
        var proxiesReq = URLRequest(url: URL(string: "http://127.0.0.1:\(controlPort)/proxies")!)
        proxiesReq.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        let (proxiesBody, proxiesResp) = try await URLSession.shared.data(for: proxiesReq)
        XCTAssertEqual((proxiesResp as? HTTPURLResponse)?.statusCode, 200)
        let proxiesJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: proxiesBody) as? [String: Any])
        let proxiesMap = try XCTUnwrap(proxiesJSON["proxies"] as? [String: Any])
        let selector = try XCTUnwrap(proxiesMap["proxy"] as? [String: Any])
        XCTAssertEqual(selector["now"] as? String, ProfileTags.server(s5.id))
    }
}
