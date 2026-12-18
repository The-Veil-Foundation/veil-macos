import Network
import XCTest
@testable import XrayClient

final class PingProbeTests: XCTestCase {

    func testLatencyBandsUseTheProbeMode() {
        for (mode, moderate, slow): (PingMode, Int, Int) in [
            (.tcp, 150, 350), (.icmp, 150, 350), (.proxyHead, 300, 800), (.proxyGet, 400, 1_200)
        ] {
            XCTAssertEqual(mode.latencyBand(for: moderate - 1), .fast)
            XCTAssertEqual(mode.latencyBand(for: moderate), .moderate)
            XCTAssertEqual(mode.latencyBand(for: slow - 1), .moderate)
            XCTAssertEqual(mode.latencyBand(for: slow), .slow)
        }
        XCTAssertEqual(PingMode.proxyHead.latencyBand(for: 500), .moderate)
        XCTAssertEqual(PingMode.proxyGet.latencyBand(for: 500), .moderate)
    }

    private func vless() -> ProxyConfig {
        var node = ProxyConfig(name: "NL", proto: .vless, address: "1.2.3.4", port: 443)
        node.uuid = "11111111-2222-3333-4444-555555555555"
        node.security = .reality
        node.publicKey = "jNXHt1yRo0vDuchQlIP6Z0ZvjT3KtzVI-T4E7RoLJS0"
        node.fingerprint = "chrome"
        return node
    }

    /// A null ping result alone cannot distinguish an invalid profile from a
    /// closed endpoint. Load each exact ping item into the engine as well.
    private func checkPingBatch(_ nodes: [ProxyConfig]) async throws {
        let request = try VeilCoreProfileBuilder.pingRequestData(
            items: nodes.map { (id: $0.id.uuidString, node: $0) },
            url: URL(string: "http://127.0.0.1:1/probe")!, timeout: 0.6, concurrency: 2)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
        let items = try XCTUnwrap(payload["items"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["id"] as? String }, nodes.map { $0.id.uuidString })
        for item in items {
            let profile = try XCTUnwrap(item["profile"] as? [String: Any])
            let outcome = await ConfigValidator.checkProfile(["active": "probe", "profiles": ["probe": profile]])
            XCTAssertEqual(outcome, .ok)
        }

        let binary = try XCTUnwrap(CoreBinary.locate("veil-core"))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("veil-ping-\(UUID()).json")
        try request.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["ping", "-c", file.path]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let ids = try data.split(separator: 10).map { line in
            let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
            XCTAssertTrue(result["ms"] is NSNull)
            return try XCTUnwrap(result["id"] as? String)
        }
        XCTAssertEqual(ids.sorted(), nodes.map { $0.id.uuidString }.sorted())
    }

    func testVeilCorePingsVLESSAndVMess() async throws {
        var node = vless()
        node.address = "127.0.0.1"
        node.port = 1
        var vmess = ProxyConfig(name: "DE", proto: .vmess, address: "127.0.0.1", port: 1)
        vmess.uuid = "11111111-2222-3333-4444-555555555555"
        try await checkPingBatch([node, vmess])
    }

    func testVeilCorePingsHysteriaAndWireGuard() async throws {
        var hy2 = ProxyConfig(name: "hy", proto: .hysteria2, address: "127.0.0.1", port: 1)
        hy2.password = "pw"
        var wg = ProxyConfig(name: "wg", proto: .wireguard, address: "127.0.0.1", port: 1)
        wg.privateKey = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        wg.peerPublicKey = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="
        wg.localAddresses = ["10.0.0.2/32"]
        try await checkPingBatch([hy2, wg])
    }

    func testPingRequestEncodesModeMethodInterfaceAndDNS() throws {
        let node = vless()
        let data = try VeilCoreProfileBuilder.pingRequestData(
            items: [(id: "0", node: node)],
            url: URL(string: "https://cp.cloudflare.com/generate_204")!,
            timeout: 4,
            concurrency: 8,
            mode: "tcp",
            method: "GET",
            interface: "en0",
            dns: ["1.1.1.1", "8.8.8.8"]
        )
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(payload["mode"] as? String, "tcp")
        XCTAssertEqual(payload["method"] as? String, "GET")
        XCTAssertEqual(payload["url"] as? String, "https://cp.cloudflare.com/generate_204")
        XCTAssertEqual(payload["interface"] as? String, "en0")
        XCTAssertEqual(payload["dns"] as? [String], ["1.1.1.1", "8.8.8.8"])
        XCTAssertEqual(payload["timeout_ms"] as? Int, 4000)
        XCTAssertEqual(payload["concurrency"] as? Int, 8)
    }

    func testTCPModeThroughVeilCoreTimesLoopbackListener() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = expectation(description: "TCP listener ready")
        let queue = DispatchQueue(label: "veil.test.tcp.ping")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: queue)
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port)

        var node = vless()
        node.address = "127.0.0.1"
        node.port = Int(port.rawValue)

        let results = PingProbeLiveTests.Results()
        let request = ProxyProbe.Request(
            mode: .tcp,
            url: URL(string: "http://127.0.0.1:1/unused")!,
            method: "HEAD",
            timeout: 2,
            interface: nil
        )
        await ProxyProbe.measure([(node.id, node)], request: request) { batch in
            await results.merge(batch)
        }
        let all = await results.all
        XCTAssertNotNil(all[node.id] ?? nil, "veil-core tcp ping should time a live TCP port")
    }

    func testTheTestURLFallsBackWhenUnusable() {
        var settings = AppSettings()
        settings.pingURL = "not a url"
        XCTAssertEqual(settings.effectivePingURL.absoluteString, PingMode.defaultURL)
        settings.pingURL = "https://cp.cloudflare.com/"
        XCTAssertEqual(settings.effectivePingURL.host, "cp.cloudflare.com")
    }

    @MainActor
    func testPlaceholdersNeverStartProbes() {
        let nodes = ["", "  ", "0.0.0.0", "0", "::", "[::]", "0:0:0:0:0:0:0:0",
                     "::ffff:0.0.0.0", "999.1.1.1", "null", "notice.invalid", "no address"].map {
            ProxyConfig(name: "Info", proto: .vless, address: $0, port: 443)
        } + [ProxyConfig(name: "Info", proto: .vless, address: "example.com", port: 0)]
        for node in nodes {
            XCTAssertFalse(node.hasProbeTarget, node.address)
            XCTAssertTrue(PingTester.probeCandidates(for: node).isEmpty, node.address)
        }
        let tester = PingTester()
        for mode in PingMode.allCases {
            tester.mode = mode
            tester.test(nodes)
            XCTAssertFalse(tester.isBusy)
            XCTAssertFalse(tester.hasResults)
            tester.clear()
        }
    }

    func testBalancerSkipsPlaceholdersBeforeSampling() {
        var head = ProxyConfig(name: "Info", proto: .vless, address: "0.0.0.0", port: 443)
        let nodes = ["edge.example.org", "2001:db8::1", "10.0.0.1"].map {
            ProxyConfig(name: "Node", proto: .vless, address: $0, port: 443)
        }
        head.alternates = [head] + nodes + [head]
        XCTAssertTrue(head.hasProbeTarget)
        XCTAssertEqual(PingTester.probeCandidates(for: head, limit: 3), nodes)
    }

    func testProbeCandidatesSpreadAcrossLargeBalancer() {
        var head = ProxyConfig(name: "Auto", proto: .vless, address: "node-0.example.com", port: 443)
        head.alternates = (1..<44).map { i in
            ProxyConfig(name: "Alt \(i)", proto: .vless, address: "node-\(i).example.com", port: 443)
        }

        let sampled = PingTester.probeCandidates(for: head, limit: 8)
        XCTAssertEqual(sampled.count, 8)
        XCTAssertEqual(sampled.first?.address, "node-0.example.com")
        XCTAssertEqual(sampled.last?.address, "node-43.example.com")
        XCTAssertTrue(sampled.allSatisfy { !$0.isBalancer })
    }

    func testBalancerAggregatorReportsBestLatencyAndOnlyTimesOutWhenAllFail() {
        let aliveID = UUID()
        let deadID = UUID()
        var agg = BalancerProbeAggregator(counts: [aliveID: 3, deadID: 2])

        // First member of alive balancer fails: must not emit timeout yet.
        XCTAssertEqual(agg.record(parentID: aliveID, latency: nil), nil)
        // Second member responds: emit immediately.
        XCTAssertEqual(agg.record(parentID: aliveID, latency: 320), .some(320))
        // Third member responds faster: lower the latency.
        XCTAssertEqual(agg.record(parentID: aliveID, latency: 180), .some(180))

        // Dead balancer: first failure waits, second failure emits timeout.
        XCTAssertEqual(agg.record(parentID: deadID, latency: nil), nil)
        XCTAssertEqual(agg.record(parentID: deadID, latency: nil), .some(nil))
    }
}

/// A loopback-only HTTP proxy answers CONNECT and the tunneled probe itself.
/// No public test endpoint, DNS query or additional core binary is needed.
final class PingProbeLiveTests: XCTestCase {
    func testCancellingProbeClosesStalledTunnel() async throws {
        _ = try XCTUnwrap(CoreBinary.locate("veil-core"))
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = expectation(description: "Loopback proxy listening")
        let received = expectation(description: "Proxy received CONNECT")
        let closed = expectation(description: "Core released its connection")
        let queue = DispatchQueue(label: "veil.test.cancel")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                guard let data, !data.isEmpty else { connection.cancel(); return }
                received.fulfill()
                // Leave CONNECT unanswered until the child exits.
                connection.receive(minimumIncompleteLength: 8192, maximumLength: 8192) { _, _, done, error in
                    if done || error != nil { closed.fulfill() }
                    connection.cancel()
                }
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port)
        let node = ProxyConfig(name: "local", proto: .http, address: "127.0.0.1", port: Int(port.rawValue))
        let request = ProxyProbe.Request(url: URL(string: "http://127.0.0.1:8888/probe")!,
                                         method: "GET", timeout: 8, interface: nil)
        let task = Task {
            await ProxyProbe.measure([(node.id, node)], request: request) { _ in
                XCTFail("Cancelled probes must not update latency")
            }
        }
        await fulfillment(of: [received], timeout: 3)
        task.cancel()
        await fulfillment(of: [closed], timeout: 2)
        await task.value
    }

    func testARequestThroughALocalNodeIsTimed() async throws {
        _ = try XCTUnwrap(CoreBinary.locate("veil-core"))
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = expectation(description: "Loopback proxy listening")
        let queue = DispatchQueue(label: "veil.test.ping")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.receive(connection, tunnel: false)
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port)
        var node = ProxyConfig(name: "local", proto: .http, address: "127.0.0.1", port: Int(port.rawValue))
        node.username = "user"
        node.password = "pass"
        var dead = node
        dead.id = UUID()
        dead.password = "wrong"

        let results = Results()
        let request = ProxyProbe.Request(url: URL(string: "http://127.0.0.1:8888/probe")!,
                                         method: "GET", timeout: 3, interface: nil)
        await ProxyProbe.measure([(node.id, node), (dead.id, dead)], request: request) { batch in
            await results.merge(batch)
        }
        let all = await results.all
        XCTAssertEqual(Set(all.keys), [node.id, dead.id])
        XCTAssertNotNil(all[node.id] ?? nil, "a working node gets a number")
        XCTAssertNil(all[dead.id] ?? nil, "a rejected credential must not report a latency")
    }

    private static func receive(_ connection: NWConnection, tunnel: Bool, buffer: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, done, error in
            guard let data, error == nil else { connection.cancel(); return }
            let bytes = buffer + data
            let head = String(decoding: bytes, as: UTF8.self)
            guard head.contains("\r\n\r\n") else {
                if done || bytes.count > 8192 { connection.cancel(); return }
                receive(connection, tunnel: tunnel, buffer: bytes)
                return
            }
            let authorized = head.hasPrefix("CONNECT 127.0.0.1:8888 ")
                && head.contains("Proxy-Authorization: Basic dXNlcjpwYXNz\r\n")
            let reply: String
            if tunnel {
                XCTAssertTrue(head.hasPrefix("GET /probe "), head)
                reply = "HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n"
            } else {
                reply = authorized ? "HTTP/1.1 200 Connection Established\r\n\r\n"
                                   : "HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n"
            }
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { error in
                if !tunnel && authorized && error == nil { receive(connection, tunnel: true) }
                else { connection.cancel() }
            })
        }
    }

    actor Results {
        var all: [UUID: Int?] = [:]
        func merge(_ batch: [UUID: Int?]) { all.merge(batch) { $1 } }
    }
}
