import XCTest
@testable import XrayClient

/// Proves the switch against a real core: the app's fast path is only worth
/// anything if `PUT /proxies/proxy` actually moves veil-core's selection.
final class ControlAPISwitchLiveTests: XCTestCase {

    func testTheRunningCoreMovesItsSelector() async throws {
        guard let binary = CoreBinary.locate("veil-core") else {
            throw XCTSkip("veil-core is not fetched")
        }
        let parsed = SubscriptionPayloadParser.parse("""
            trojan://secret@first.example.invalid:443?sni=first.example.invalid&security=tls#First
            trojan://secret@second.example.invalid:443?sni=second.example.invalid&security=tls#Second
            """).servers
        guard parsed.count == 2 else { return XCTFail("Missing test profiles") }
        let ports = PortAllocator.free(count: 3, from: 28_100)
        guard ports.count == 3 else { return XCTFail("No free ports for veil-core") }
        let api = ports[2]
        let data = try VeilCoreProfileBuilder.jsonData(
            active: parsed[0], allServers: parsed, settings: AppSettings(),
            ports: InboundPorts(socks: ports[0], http: ports[1]),
            includeTun: false, controlPort: api, controlSecret: "test-secret")

        let config = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-switch-\(UUID().uuidString).json")
        try data.write(to: config)
        defer { try? FileManager.default.removeItem(at: config) }

        let process = Process()
        process.executableURL = binary
        process.arguments = ["run", "-c", config.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            Self.stop(process)
        }

        let client = ControlAPIClient(port: api, secret: "test-secret")
        let before = try await waitForSelection(client)
        XCTAssertEqual(before, ProfileTags.server(parsed[0].id))

        let target = ProfileTags.server(parsed[1].id)
        try await client.select(target, in: ProfileTags.defaultSelector)
        let after = try await client.selected(in: ProfileTags.defaultSelector)
        XCTAssertEqual(after, target, "the core did not move its selection")
    }

    /// Two connections to one destination should reach different local proxy
    /// servers. This also catches a valid-looking profile ignored in custom mode.
    func testSourcePortSelectsNamedProxyOnlyForMatchingTCPFlow() async throws {
        let binary = try XCTUnwrap(CoreBinary.locate("veil-core"))
        let active = try LoopbackSocket(listening: true)
        let named = try LoopbackSocket(listening: true)
        let matching = try LoopbackSocket()
        let other = try LoopbackSocket()
        let first = ProxyConfig(name: "Default", proto: .http, address: "127.0.0.1", port: active.port)
        let second = ProxyConfig(name: "Selected", proto: .http, address: "127.0.0.1", port: named.port)
        var tcp = RoutingRule(target: .server(second.id), port: String(matching.port))
        tcp.direction = .source
        tcp.network = "tcp"
        var udp = RoutingRule(target: .block, port: String(other.port))
        udp.direction = .source
        udp.network = "udp"
        var settings = AppSettings()
        settings.customRules = [udp, tcp]
        let ports = PortAllocator.free(count: 2, from: 28_200)
        guard ports.count == 2 else { return XCTFail("No free ports for Veil Core") }
        let data = try VeilCoreProfileBuilder.jsonData(
            active: first, allServers: [first, second], settings: settings,
            ports: InboundPorts(socks: 0, http: ports[0]), includeTun: false,
            controlPort: ports[1], controlSecret: "test-secret")
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("veil-route-\(UUID()).json")
        try data.write(to: config)
        defer { try? FileManager.default.removeItem(at: config) }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["run", "-c", config.path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            Self.stop(process)
        }
        _ = try await waitForSelection(ControlAPIClient(port: ports[1], secret: "test-secret"))
        for (client, expected) in [(matching, named), (other, active)] {
            try client.request(via: ports[0])
            var listeners = [active, named].map { pollfd(fd: $0.fd, events: Int16(POLLIN), revents: 0) }
            XCTAssertEqual(poll(&listeners, 2, 3000), 1)
            XCTAssertEqual(listeners.first { $0.revents & Int16(POLLIN) != 0 }?.fd, expected.fd)
            guard listeners.contains(where: { $0.fd == expected.fd && $0.revents & Int16(POLLIN) != 0 })
            else { return }
            let accepted = accept(expected.fd, nil, nil)
            XCTAssertGreaterThanOrEqual(accepted, 0)
            if accepted >= 0 { close(accepted) }
        }
    }

    /// Keep each kernel-assigned port reserved while building the rules.
    private final class LoopbackSocket {
        let fd: Int32
        let port: Int

        init(listening: Bool = false) throws {
            let socketFD = socket(AF_INET, SOCK_STREAM, 0)
            guard socketFD >= 0 else { throw POSIXError(.EMFILE) }
            _ = fcntl(socketFD, F_SETFD, FD_CLOEXEC)
            var address = Self.address(0)
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafeMutablePointer(to: &address) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(socketFD, $0, size) == 0 && getsockname(socketFD, $0, &size) == 0
                }
            }
            guard bound, !listening || listen(socketFD, 2) == 0 else {
                close(socketFD)
                throw POSIXError(.EADDRINUSE)
            }
            fd = socketFD
            port = Int(UInt16(bigEndian: address.sin_port))
        }

        deinit { close(fd) }

        private static func address(_ port: Int) -> sockaddr_in {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            address.sin_port = UInt16(port).bigEndian
            return address
        }

        func request(via port: Int) throws {
            var address = Self.address(port)
            let status = withUnsafePointer(to: &address) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard status == 0 else { throw POSIXError(.ECONNREFUSED) }
            let request = "GET http://192.0.2.1:8080/a HTTP/1.1\r\nHost: 192.0.2.1:8080\r\n\r\n"
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: Data(request.utf8))
        }
    }

    private static func stop(_ process: Process, timeout: TimeInterval = 2.0) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            let killDeadline = Date().addingTimeInterval(1.0)
            while process.isRunning && Date() < killDeadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    private func waitForSelection(_ client: ControlAPIClient) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while true {
            do {
                return try await client.selected(in: ProfileTags.defaultSelector)
            } catch ControlAPIClient.Failure.unreachable where ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}
