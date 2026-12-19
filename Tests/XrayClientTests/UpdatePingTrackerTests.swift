import XCTest
@testable import XrayClient

final class UpdatePingTrackerTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "veil.tests.ping.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    private func utcDate(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: iso)!
    }

    func testFirstPingEmitsAllPeriodsAndDeduplicatesSameDay() {
        let tracker = UpdatePingTracker(defaults: defaults)
        let morning = UpdatePingTracker.periods(for: utcDate("2026-12-19T08:00:00Z"))
        let evening = UpdatePingTracker.periods(for: utcDate("2026-12-19T23:55:00Z"))

        XCTAssertEqual(morning, UpdatePingTracker.Periods(day: "2026-12-19", week: "2026-W51", month: "2026-12"))
        XCTAssertEqual(tracker.pendingHeader(for: morning), "d,w,m")

        // If the request fails, nothing is marked counted and retry still emits d,w,m.
        XCTAssertEqual(tracker.pendingHeader(for: morning), "d,w,m")

        tracker.markCounted(morning)
        XCTAssertNil(tracker.pendingHeader(for: morning))
        XCTAssertNil(tracker.pendingHeader(for: evening))
    }

    func testNextDayInSameWeekEmitsOnlyDay() {
        let tracker = UpdatePingTracker(defaults: defaults)
        // Saturday 2026-12-19 and Sunday 2026-12-20 are both ISO week 2026-W51.
        let saturday = UpdatePingTracker.periods(for: utcDate("2026-12-19T12:00:00Z"))
        let sunday = UpdatePingTracker.periods(for: utcDate("2026-12-20T12:00:00Z"))

        tracker.markCounted(saturday)
        XCTAssertEqual(tracker.pendingHeader(for: sunday), "d")
    }

    func testNextIsoWeekInSameMonthEmitsDayAndWeek() {
        let tracker = UpdatePingTracker(defaults: defaults)
        // Sunday 2026-12-20 is W51; Monday 2026-12-21 starts W52 in December.
        let sunday = UpdatePingTracker.periods(for: utcDate("2026-12-20T22:00:00Z"))
        let monday = UpdatePingTracker.periods(for: utcDate("2026-12-21T01:00:00Z"))

        tracker.markCounted(sunday)
        XCTAssertEqual(monday.week, "2026-W52")
        XCTAssertEqual(tracker.pendingHeader(for: monday), "d,w")
    }

    func testNewMonthWithinSameIsoWeekEmitsDayAndMonth() {
        let tracker = UpdatePingTracker(defaults: defaults)
        // Thursday 2026-12-31 and Friday 2027-01-01 share ISO week 2026-W53.
        let dec31 = UpdatePingTracker.periods(for: utcDate("2026-12-31T20:00:00Z"))
        let jan01 = UpdatePingTracker.periods(for: utcDate("2027-01-01T02:00:00Z"))

        XCTAssertEqual(dec31.week, "2026-W53")
        XCTAssertEqual(jan01.week, "2026-W53")

        tracker.markCounted(dec31)
        XCTAssertEqual(tracker.pendingHeader(for: jan01), "d,m")
    }

    func testNewMonthAndNewWeekEmitsAllPeriods() {
        let tracker = UpdatePingTracker(defaults: defaults)
        let dec19 = UpdatePingTracker.periods(for: utcDate("2026-12-19T12:00:00Z"))
        let jan04 = UpdatePingTracker.periods(for: utcDate("2027-01-04T12:00:00Z"))

        tracker.markCounted(dec19)
        XCTAssertEqual(jan04.week, "2027-W01")
        XCTAssertEqual(tracker.pendingHeader(for: jan04), "d,w,m")
    }
}
