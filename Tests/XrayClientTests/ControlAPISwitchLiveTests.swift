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
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }

        let client = ControlAPIClient(port: api, secret: "test-secret")
        let before = try await waitForSelection(client)
        XCTAssertEqual(before, ProfileTags.server(parsed[0].id))

        let target = ProfileTags.server(parsed[1].id)
        try await client.select(target, in: ProfileTags.defaultSelector)
        let after = try await client.selected(in: ProfileTags.defaultSelector)
        XCTAssertEqual(after, target, "the core did not move its selection")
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