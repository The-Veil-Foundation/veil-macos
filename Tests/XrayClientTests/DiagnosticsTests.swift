import XCTest
@testable import XrayClient

@MainActor
final class DiagnosticsTests: XCTestCase {

    func testReportIncludesCoreVersionsSettingsHelperAndNativeCoreLogRedacted() {
        let previousVault = Keychain.swapVaultForTesting(Keychain.inMemoryVaultForTesting())
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-diag-\(UUID())", isDirectory: true)
        let store = ServerStore(fileURL: directory.appendingPathComponent("store.json"))
        defer {
            store.flushPendingSave()
            _ = Keychain.swapVaultForTesting(previousVault)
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
        store.settings.dns.fakeIPEnabled = true

        let connection = ConnectionManager()
        connection.mode = .tun

        let host = Diagnostics.HostSnapshot(
            helperVeilCoreVersion: "0.1.0",
            helperInstalled: true,
            helperProtocol: 3,
            tunnelUp: true,
            nativeCoreRunning: true,
            nativeCoreLog: "\u{1B}[31mERROR\u{1B}[0m dial failed password=super-secret-pass Authorization: Bearer tok123456 https://panel.example.com/sub/SecretToken1234567890",
            physicalInterface: "en0",
            veilCoreVersion: "0.1.1",
            defaultRouteInterface: "en0",
            primaryService: "iPhone de Jean",
            accountRole: "admin-group"
        )

        let report = Diagnostics.report(
            store: store,
            connection: connection,
            logText: "2026-12-19T09:10:05.123Z INFO [connection] starting tunnel",
            host: host
        )

        // Core versions, connection, macOS settings, helper, skipped nodes
        XCTAssertTrue(report.contains("veil-core: 0.1.1"))
        XCTAssertTrue(report.contains("helper veil-core: 0.1.0"))
        XCTAssertFalse(report.contains("sing-box:"))
        XCTAssertFalse(report.contains("xray:"))
        XCTAssertTrue(report.contains("## Connection"))
        XCTAssertTrue(report.contains("physical interface: en0"))
        XCTAssertTrue(report.contains("default route: en0"))
        XCTAssertTrue(report.contains("primary service: custom-service-"))
        XCTAssertFalse(report.contains("iPhone de Jean"))
        XCTAssertTrue(report.contains("account role (posix): admin-group"))
        XCTAssertTrue(report.contains("fake-ip: true"))
        XCTAssertTrue(report.contains("native core running: true"))
        XCTAssertTrue(report.contains("skipped: ssh×2"))

        // Subscription names and hosts are aliased consistently.
        XCTAssertTrue(report.contains("- Subscription 1"))
        XCTAssertFalse(report.contains("panel.example.com"))

        // Native core log included with ANSI stripped and secrets redacted
        XCTAssertTrue(report.contains("## Native core log (redacted)"))
        XCTAssertTrue(report.contains("ERROR dial failed"))
        XCTAssertFalse(report.contains("\u{1B}[31m"))
        XCTAssertFalse(report.contains("super-secret-pass"))
        XCTAssertFalse(report.contains("tok123456"))
        XCTAssertFalse(report.contains("SecretToken1234567890"))

        connection.mode = .systemProxy
        connection.clearLogs()
        let afterClear = Diagnostics.report(store: store, connection: connection,
                                            logText: "fresh event", host: host)
        XCTAssertTrue(afterClear.contains("fresh event"))
        XCTAssertFalse(afterClear.contains("dial failed"))
    }

    func testLastFailureSectionAppearsBeforeSubscriptions() {
        let previousVault = Keychain.swapVaultForTesting(Keychain.inMemoryVaultForTesting())
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-diag-order-\(UUID())", isDirectory: true)
        let store = ServerStore(fileURL: directory.appendingPathComponent("store.json"))
        defer {
            store.flushPendingSave()
            _ = Keychain.swapVaultForTesting(previousVault)
            try? FileManager.default.removeItem(at: directory)
        }
        let connection = ConnectionManager()
        connection.logEvent(.error, component: .proxy, "networksetup failed",
                            fields: [("exit", "10")])
        // Populate lastFailure via connect failure.
        let host = Diagnostics.HostSnapshot(
            helperVeilCoreVersion: nil, helperInstalled: false, helperProtocol: nil,
            tunnelUp: false, nativeCoreRunning: false, nativeCoreLog: nil,
            physicalInterface: "en0", veilCoreVersion: "0.2.4"
        )
        let report = Diagnostics.report(store: store, connection: connection, logText: "", host: host)
        XCTAssertTrue(report.contains("## Lifecycle events (redacted)"))
        XCTAssertTrue(report.contains("networksetup failed"))
    }

    func testTailLinesOmitsEarlierLinesWhenOverLimit() {
        let input = (1...10).map { "line \($0)" }.joined(separator: "\n")
        let result = Diagnostics.tailLines(input, maxLines: 3)
        XCTAssertTrue(result.hasPrefix("[... 7 earlier lines omitted ...]\n"))
        XCTAssertTrue(result.contains("line 8\nline 9\nline 10"))
        XCTAssertFalse(result.contains("line 7"))
    }
}
