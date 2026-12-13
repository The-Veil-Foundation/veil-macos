import XCTest
@testable import XrayClient

/// Proves the switch against a real core: the app's fast path is only worth
/// anything if `PUT /proxies/proxy` actually moves sing-box's selection.
final class ControlAPISwitchLiveTests: XCTestCase {

    func testTheRunningCoreMovesItsSelector() async throws {
        guard let binary = CoreBinary.locate(for: .singbox) else {
            throw XCTSkip("sing-box is not fetched")
        }
        let parsed = SubscriptionPayloadParser.parse("""
            trojan://secret@first.example.invalid:443?sni=first.example.invalid&security=tls#First
            trojan://secret@second.example.invalid:443?sni=second.example.invalid&security=tls#Second
            """).servers
        XCTAssertEqual(parsed.count, 2)
        let group = ServerGroup(name: "Auto", kind: .selector, memberIDs: parsed.map(\.id))
        let socks = try XCTUnwrap(PortAllocator.free(count: 2, from: 28_100).first)
        let api = try XCTUnwrap(PortAllocator.free(count: 1, from: 28_200).first)

        var input = ProfileAssembler.Input()
        input.servers = parsed
        input.subscriptionGroups = [group]
        input.activeServerID = group.id
        input.includeTun = false
        input.cacheFilePath = ""
        input.ports.socks = socks
        input.ports.http = socks + 1
        input.settings.clashAPIEnabled = true
        input.settings.controlAPIPort = api
        input.clashSecret = "test-secret"

        let profile = ProfileAssembler.profile(input)
        let data = try SingBoxProfileBuilder.jsonData(profile)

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
            process.terminate()
            process.waitUntilExit()
        }

        let client = ControlAPIClient(port: api, secret: "test-secret")
        let started = await waitForAPI(client)
        XCTAssertTrue(started, "the core never answered on its control API")

        let before = try await client.selected(in: ProfileTags.defaultSelector)
        XCTAssertEqual(before, ProfileTags.group(group.id))

        let target = ProfileTags.server(parsed[1].id)
        try await client.select(target, in: ProfileTags.defaultSelector)
        let after = try await client.selected(in: ProfileTags.defaultSelector)
        XCTAssertEqual(after, target, "the core did not move its selection")
    }

    private func waitForAPI(_ client: ControlAPIClient, timeout: TimeInterval = 10) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (try? await client.selected(in: ProfileTags.defaultSelector)) != nil { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}