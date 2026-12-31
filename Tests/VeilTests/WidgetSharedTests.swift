import XCTest
@testable import Veil
import VeilWidgetShared

final class WidgetSharedTests: XCTestCase {
    func testSnapshotRoundTripsJSON() throws {
        let now = Date(timeIntervalSince1970: 1_797_430_000)
        let snap = WidgetSnapshot(
            isConnected: true,
            isConnecting: false,
            modeLabel: "TUN",
            activeServerID: "11111111-1111-1111-1111-111111111111",
            activeServerName: "Frankfurt Reality",
            activeServerFlag: "🇩🇪",
            activePingMs: 32,
            connectedSince: now.addingTimeInterval(-120),
            totalServers: 4,
            servers: [
                .init(id: "11111111-1111-1111-1111-111111111111",
                      name: "Frankfurt Reality",
                      flag: "🇩🇪",
                      protocolLabel: "VLESS",
                      pingMs: 32,
                      isSelected: true)
            ],
            updatedAt: now
        )

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(snap)

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(WidgetSnapshot.self, from: data)
        XCTAssertEqual(decoded, snap)
    }

    func testSnapshotDecodesLegacyJSONWithoutStrings() throws {
        let json = """
        {
          "isConnected": false,
          "isConnecting": false,
          "modeLabel": "Proxy",
          "activeServerName": "Frankfurt",
          "activeServerFlag": "",
          "totalServers": 1,
          "servers": [],
          "updatedAt": "2026-12-31T12:00:00Z"
        }
        """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(WidgetSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.strings, .english)
    }

    func testCommandRoundTripsJSON() throws {
        let now = Date(timeIntervalSince1970: 1_797_430_000)
        let cmd = WidgetCommand(action: .connect, serverID: "abc-123", issuedAt: now)

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(cmd)

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(WidgetCommand.self, from: data)
        XCTAssertEqual(decoded, cmd)
    }

    func testDeepLinkRoutesSubscriptionsAndWidgetActionsWithoutConflict() throws {
        let subTarget = "https://panel.example.com/sub/token?sig=a%2Bb"
        let addURL = try XCTUnwrap(URL(string: "veil://add/" + subTarget))
        XCTAssertEqual(VeilDeepLink.parse(addURL), .addSubscription(subTarget))

        let toggleURL = try XCTUnwrap(URL(string: "veil://toggle"))
        XCTAssertEqual(VeilDeepLink.parse(toggleURL), .widget(toggleURL))

        let disconnectURL = try XCTUnwrap(URL(string: "veil://disconnect"))
        XCTAssertEqual(VeilDeepLink.parse(disconnectURL), .widget(disconnectURL))

        let connectURL = try XCTUnwrap(URL(string: "veil://connect/11111111-1111-1111-1111-111111111111"))
        XCTAssertEqual(VeilDeepLink.parse(connectURL), .widget(connectURL))

        let unknownURL = try XCTUnwrap(URL(string: "veil://unknown/path"))
        XCTAssertNil(VeilDeepLink.parse(unknownURL))

        let otherScheme = try XCTUnwrap(URL(string: "https://example.com/toggle"))
        XCTAssertNil(VeilDeepLink.parse(otherScheme))
    }
}
