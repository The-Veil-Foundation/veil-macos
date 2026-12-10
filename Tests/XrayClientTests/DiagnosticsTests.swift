import XCTest
@testable import XrayClient

@MainActor
final class DiagnosticsTests: XCTestCase {

    func testReportIncludesCoreVersionsSettingsHelperAndNativeCoreLogRedacted() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-diag-\(UUID())", isDirectory: true)
        let store = ServerStore(fileURL: directory.appendingPathComponent("store.json"))
        defer {
            store.flushPendingSave()
            try? FileManager.default.removeItem(at: directory)
        }
        var server = ProxyConfig(name: "NL", proto: .vless, address: "1.2.3.4", port: 443)
        server.uuid = "11111111-2222-3333-4444-555555555555"
        server.password = "super-secret-pass"
        store.addOrUpdateSubscription(
            name: "Main",
            url: "https://panel.example.com/sub/SecretToken1234567890",
            servers: [server],
            metadata: SubscriptionMetadata(),
            format: .links,
            skipped: [SubscriptionPayload.SkipNote(label: "ssh", count: 2)]
        )
        store.settings.mode = .tun
        store.settings.useNativeTun = true
        store.settings.tunStack = ""
        store.settings.dns.fakeIPEnabled = true

        let connection = ConnectionManager()
        connection.mode = .tun

        let host = Diagnostics.HostSnapshot(
            singBoxVersion: "1.14.8",
            xrayVersion: "26.11.9",
            helperSingBoxVersion: "1.14.8",
            helperInstalled: true,
            helperProtocol: 3,
            tunnelUp: true,
            nativeCoreRunning: true,
            nativeCoreLog: "\u{1B}[31mERROR\u{1B}[0m dial failed password=super-secret-pass https://panel.example.com/sub/SecretToken1234567890",
            physicalInterface: "en0"
        )

        let report = Diagnostics.report(
            store: store,
            connection: connection,
            logText: "[info] starting tunnel",
            host: host
        )

        // Core versions, connection, macOS settings, helper, skipped nodes
        XCTAssertTrue(report.contains("sing-box: 1.14.8"))
        XCTAssertTrue(report.contains("xray: 26.11.9"))
        XCTAssertTrue(report.contains("helper sing-box: 1.14.8"))
        XCTAssertTrue(report.contains("## Connection"))
        XCTAssertTrue(report.contains("physical interface: en0"))
        XCTAssertTrue(report.contains("tun stack: auto (gvisor)"))
        XCTAssertTrue(report.contains("fake-ip: true"))
        XCTAssertTrue(report.contains("native core running: true"))
        XCTAssertTrue(report.contains("skipped: ssh×2"))

        // Native core log included with ANSI stripped and secrets redacted
        XCTAssertTrue(report.contains("## Native core log (redacted)"))
        XCTAssertTrue(report.contains("ERROR dial failed"))
        XCTAssertFalse(report.contains("\u{1B}[31m"))
        XCTAssertFalse(report.contains("super-secret-pass"))
        XCTAssertFalse(report.contains("SecretToken1234567890"))
    }

    func testTailLinesOmitsEarlierLinesWhenOverLimit() {
        let input = (1...10).map { "line \($0)" }.joined(separator: "\n")
        let result = Diagnostics.tailLines(input, maxLines: 3)
        XCTAssertTrue(result.hasPrefix("[... 7 earlier lines omitted ...]\n"))
        XCTAssertTrue(result.contains("line 8\nline 9\nline 10"))
        XCTAssertFalse(result.contains("line 7"))
    }
}
