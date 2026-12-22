import Foundation

/// Tracks which UTC calendar periods (day, ISO week, month) this installation
/// has already been counted in by the update proxy, without any device ID.
///
/// The proxy receives only period flags (`X-Veil-Ping: d,w,m`) and increments
/// anonymous aggregate counters (`dau`, `wau`, `mau`). Two requests from the
/// same Mac carry no shared identifier and cannot be correlated server-side.
struct UpdatePingTracker {
    struct Periods: Equatable, Sendable {
        var day: String   // "2026-12-19" (UTC)
        var week: String  // "2026-W51" (ISO 8601 week, UTC)
        var month: String // "2026-12" (UTC)
    }

    static let headerName = "X-Veil-Ping"

    private enum Keys {
        static let day = "update.ping.day"
        static let week = "update.ping.week"
        static let month = "update.ping.month"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Computes UTC day, ISO 8601 week, and month labels for a timestamp.
    static func periods(for date: Date) -> Periods {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = calendar.dateComponents(
            [.year, .month, .day, .yearForWeekOfYear, .weekOfYear],
            from: date
        )
        let year = c.year ?? 1970
        let month = c.month ?? 1
        let day = c.day ?? 1
        let isoYear = c.yearForWeekOfYear ?? year
        let isoWeek = c.weekOfYear ?? 1
        return Periods(
            day: String(format: "%04d-%02d-%02d", year, month, day),
            week: String(format: "%04d-W%02d", isoYear, isoWeek),
            month: String(format: "%04d-%02d", year, month)
        )
    }

    /// Returns the `X-Veil-Ping` header value (e.g. `"d,w,m"`, `"d,w"`, `"d"`)
    /// for periods not yet counted, or `nil` when all three are already counted.
    func pendingHeader(for periods: Periods) -> String? {
        var flags: [String] = []
        if defaults.string(forKey: Keys.day) != periods.day {
            flags.append("d")
        }
        if defaults.string(forKey: Keys.week) != periods.week {
            flags.append("w")
        }
        if defaults.string(forKey: Keys.month) != periods.month {
            flags.append("m")
        }
        return flags.isEmpty ? nil : flags.joined(separator: ",")
    }

    /// Marks the given UTC day, ISO week, and month as counted.
    /// Call only after the update proxy answers successfully, passing the exact
    /// `Periods` snapshot used to build `pendingHeader(for:)`.
    func markCounted(_ periods: Periods) {
        defaults.set(periods.day, forKey: Keys.day)
        defaults.set(periods.week, forKey: Keys.week)
        defaults.set(periods.month, forKey: Keys.month)
    }
}
