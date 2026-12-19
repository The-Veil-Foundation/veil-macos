import XCTest
@testable import XrayClient

final class AppLogTests: XCTestCase {

    func testFormatProducesRFC3339UTCWithMilliseconds() {
        let date = Date(timeIntervalSince1970: 1_700_000_000.123)
        let line = AppLog.format(.info, component: .connection, "ready",
                                 fields: [("duration_ms", "42")], date: date)
        XCTAssertTrue(line.hasPrefix("2023-11-14T22:13:20.123Z INFO [connection] ready duration_ms=42\n"),
                      "got: \(line)")
    }

    func testLogfmtEscapesSpacesQuotesAndNewlines() {
        let line = AppLog.format(
            .error,
            component: .proxy,
            "failed\nto apply",
            fields: [
                ("cmd", "networksetup -setwebproxy \"Wi-Fi\""),
                ("note", "line1\r\nline2"),
                ("empty", ""),
            ],
            date: Date(timeIntervalSince1970: 0)
        )
        XCTAssertFalse(line.dropLast().contains("\n"))
        XCTAssertFalse(line.contains("\r"))
        XCTAssertTrue(line.contains(#"cmd="networksetup -setwebproxy \"Wi-Fi\"""#))
        XCTAssertTrue(line.contains(#"note="line1 line2""#))
        XCTAssertTrue(line.contains(#"empty="""#))
    }

    func testShortIDReturnsSixLowercaseCharacters() throws {
        let id = try XCTUnwrap(UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301"))
        XCTAssertEqual(AppLog.shortID(id), "3f2504")
    }

    func testLogFilterRespectsLeadingRFC3339LevelOverQuotedBracketToken() {
        let infoWithQuotedWarn = AppLog.format(
            .info,
            component: .connection,
            "status update",
            fields: [("error", "[warn] simulated")]
        ).trimmingCharacters(in: .newlines)
        let realError = AppLog.format(
            .error,
            component: .proxy,
            "networksetup failed"
        ).trimmingCharacters(in: .newlines)
        let log = "\(infoWithQuotedWarn)\n\(realError)"

        XCTAssertEqual(LogFilter.apply(log, query: "", minimum: .warning), realError)
        XCTAssertEqual(LogFilter.apply(log, query: "", minimum: .error), realError)
    }
}
