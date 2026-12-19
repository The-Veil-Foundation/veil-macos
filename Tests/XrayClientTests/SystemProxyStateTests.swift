import XCTest
@testable import XrayClient

/// The system proxy state Veil saves before replacing it, and puts back on
/// disconnect.
final class SystemProxyStateTests: XCTestCase {

    func testAnEnabledProxyIsReadWithItsServerAndPort() {
        let state = SystemProxy.parseState("""
            Enabled: Yes
            Server: 127.0.0.1
            Port: 10809
            Authenticated Proxy Enabled: 0
            """)
        XCTAssertEqual(state, SystemProxy.ProxyState(enabled: true,
                                                     server: "127.0.0.1",
                                                     port: 10809))
    }

    func testADisabledProxyReadsAsOff() {
        let state = SystemProxy.parseState("""
            Enabled: No
            Server:
            Port: 0
            Authenticated Proxy Enabled: 0
            """)
        XCTAssertEqual(state, SystemProxy.ProxyState.off)
    }

    func testAnUnknownHostNameIsKeptAsIs() {
        // A corporate PAC or an SSH tunnel points at a name, not an address.
        let state = SystemProxy.parseState("""
            Enabled: Yes
            Server: proxy.corp.example
            Port: 3128
            Authenticated Proxy Enabled: 1
            """)
        XCTAssertEqual(state?.server, "proxy.corp.example")
        XCTAssertEqual(state?.port, 3128)
    }

    func testOutputWithoutAnEnabledLineIsNotASnapshot() {
        XCTAssertNil(SystemProxy.parseState(""))
        XCTAssertNil(SystemProxy.parseState("The parameters were not valid."))
    }

    func testTheSavedStateSurvivesEncoding() throws {
        let saved = SystemProxy.SavedState(services: [
            "Wi-Fi": SystemProxy.ServiceProxies(
                socks: .off,
                web: SystemProxy.ProxyState(enabled: true,
                                            server: "proxy.corp.example",
                                            port: 3128),
                secureWeb: .off),
        ])
        let data = try JSONEncoder().encode(saved)
        XCTAssertEqual(try JSONDecoder().decode(SystemProxy.SavedState.self, from: data), saved)
    }

    func testAnOlderSnapshotWithoutServicesIsRejected() {
        let data = Data(#"{"service":"Wi-Fi"}"#.utf8)
        XCTAssertNil(try? JSONDecoder().decode(SystemProxy.SavedState.self, from: data))
    }

    func testServiceNameSkipsDisabledAsteriskEntries() {
        XCTAssertNil(SystemProxy.serviceName(from: "(*) Wi-Fi"))
        XCTAssertNil(SystemProxy.serviceName(from: "An asterisk (*) denotes that a network service is disabled."))
        XCTAssertEqual(SystemProxy.serviceName(from: "(1) Wi-Fi"), "Wi-Fi")
        XCTAssertEqual(SystemProxy.serviceName(from: "(12) USB 10/100/1000 LAN"), "USB 10/100/1000 LAN")
        XCTAssertEqual(SystemProxy.serviceName(from: "(2) Ethernet (Dock)"), "Ethernet (Dock)")
    }

    func testServiceForDeviceSkipsDisabledEntriesAndMatchesExactDevice() {
        let order = """
            An asterisk (*) denotes that a network service is disabled.
            (*) Old Wi-Fi
            (Hardware Port: Wi-Fi, Device: en0)

            (1) Thunderbolt Dock
            (Hardware Port: Thunderbolt Ethernet, Device: en10)

            (2) Wi-Fi
            (Hardware Port: Wi-Fi, Device: en0)
            """
        XCTAssertEqual(SystemProxy.service(for: "en0", in: order), "Wi-Fi")
        XCTAssertEqual(SystemProxy.service(for: "en10", in: order), "Thunderbolt Dock")
        XCTAssertNil(SystemProxy.service(for: "en1", in: order))
    }

    func testFirstActiveServiceSkipsDisabledEntries() {
        let order = """
            An asterisk (*) denotes that a network service is disabled.
            (*) Disabled Ethernet
            (Hardware Port: Ethernet, Device: en5)

            (1) Wi-Fi
            (Hardware Port: Wi-Fi, Device: en0)
            """
        let picked = SystemProxy.firstActiveService(in: order) { device in
            device == "en5" || device == "en0"
        }
        XCTAssertEqual(picked, "Wi-Fi")
    }

    func testHasRoutableIPv4IgnoresLoopbackAndLinkLocal() {
        XCTAssertFalse(SystemProxy.hasRoutableIPv4(in: "\tinet 127.0.0.1 netmask 0xff000000\n"))
        XCTAssertFalse(SystemProxy.hasRoutableIPv4(in: "\tinet 169.254.12.34 netmask 0xffff0000\n"))
        XCTAssertTrue(SystemProxy.hasRoutableIPv4(in: "\tinet 169.254.12.34 netmask 0xffff0000\n\tinet 192.168.1.42 netmask 0xffffff00\n"))
    }

    func testFormatFailureIncludesStdoutAndExitStatus() {
        let result = SystemProxy.CommandResult(
            stdout: "** Error: Unable to commit systemconfig database.\n",
            stderr: "",
            status: 10,
            launchError: nil
        )
        let message = SystemProxy.formatFailure(
            args: ["-setsocksfirewallproxy", "Wi-Fi", "127.0.0.1", "10808"],
            result: result
        )
        XCTAssertEqual(
            message,
            "networksetup -setsocksfirewallproxy Wi-Fi 127.0.0.1 10808 exited 10: ** Error: Unable to commit systemconfig database."
        )
    }

    func testEnableAbortsWithoutMutatingWhenCaptureFails() {
        var applied = false
        var stored: SystemProxy.SavedState?
        let result = SystemProxy.enable(
            resolution: .init(service: "Wi-Fi", strategy: "default-route", routeInterface: "en0"),
            wanted: .init(
                socks: .init(enabled: true, server: "127.0.0.1", port: 10808),
                web: .init(enabled: true, server: "127.0.0.1", port: 10809),
                secureWeb: .init(enabled: true, server: "127.0.0.1", port: 10809)
            ),
            loadSaved: { stored },
            storeSaved: { stored = $0 },
            clearSaved: { stored = nil },
            capture: { _ in .failure(.init(stage: "proxy-capture", message: "read failed")) },
            apply: { _, _ in
                applied = true
                return nil
            }
        )
        XCTAssertFalse(applied)
        XCTAssertNil(stored)
        guard case .failure(let error) = result else {
            return XCTFail("Expected capture failure")
        }
        XCTAssertEqual(error.stage, "proxy-capture")
        XCTAssertEqual(error.strategy, "default-route")
        XCTAssertEqual(error.interface, "en0")
    }

    func testEnablePreservesSnapshotWhenRollbackFails() {
        let original = SystemProxy.ServiceProxies(
            socks: .off,
            web: .init(enabled: true, server: "proxy.corp.example", port: 3128),
            secureWeb: .off
        )
        var stored: SystemProxy.SavedState?
        var applyCalls = 0
        let result = SystemProxy.enable(
            resolution: .init(service: "Wi-Fi", strategy: "default-route", routeInterface: "en0"),
            wanted: .init(
                socks: .init(enabled: true, server: "127.0.0.1", port: 10808),
                web: .init(enabled: true, server: "127.0.0.1", port: 10809),
                secureWeb: .init(enabled: true, server: "127.0.0.1", port: 10809)
            ),
            loadSaved: { stored },
            storeSaved: { stored = $0 },
            clearSaved: { stored = nil },
            capture: { _ in .success(original) },
            apply: { _, _ in
                applyCalls += 1
                return applyCalls == 1
                    ? .init(message: "set failed")
                    : .init(message: "rollback failed")
            }
        )
        XCTAssertEqual(stored?.services["Wi-Fi"], original)
        guard case .failure(let error) = result else {
            return XCTFail("Expected failure")
        }
        XCTAssertEqual(error.rolledBack, false)
        XCTAssertEqual(error.message, "set failed")
        XCTAssertEqual(error.rollbackError, "rollback failed")
    }

    func testEnableRemovesFreshSnapshotWhenRollbackSucceeds() {
        let original = SystemProxy.ServiceProxies(socks: .off, web: .off, secureWeb: .off)
        var stored: SystemProxy.SavedState?
        var applyCalls = 0
        let result = SystemProxy.enable(
            resolution: .init(service: "Wi-Fi", strategy: "default-route", routeInterface: "en0"),
            wanted: .init(
                socks: .init(enabled: true, server: "127.0.0.1", port: 10808),
                web: .init(enabled: true, server: "127.0.0.1", port: 10809),
                secureWeb: .init(enabled: true, server: "127.0.0.1", port: 10809)
            ),
            loadSaved: { stored },
            storeSaved: { stored = $0 },
            clearSaved: { stored = nil },
            capture: { _ in .success(original) },
            apply: { _, _ in
                applyCalls += 1
                return applyCalls == 1 ? .init(message: "set failed") : nil
            }
        )
        XCTAssertNil(stored)
        guard case .failure(let error) = result else {
            return XCTFail("Expected failure")
        }
        XCTAssertEqual(error.rolledBack, true)
        XCTAssertNil(error.rollbackError)
    }
}