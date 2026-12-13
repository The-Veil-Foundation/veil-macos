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
}