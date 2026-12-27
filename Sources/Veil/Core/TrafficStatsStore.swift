import Foundation

/// Persists daily traffic totals (14-day retention) so both iOS and macOS can
/// render a 7-day interactive traffic chart matching Veil Android.
struct DailyTrafficPoint: Codable, Equatable, Identifiable, Sendable {
    /// ISO calendar day `YYYY-MM-DD` in local timezone.
    var day: String
    var downBytes: Int64
    var upBytes: Int64

    var id: String { day }
    var totalBytes: Int64 { downBytes + upBytes }
}

final class TrafficStatsStore: @unchecked Sendable {
    private let url: URL
    private let retentionDays: Int
    private let lock = NSLock()
    private var records: [String: DailyTrafficPoint] = [:]

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(fileURL: URL, retentionDays: Int = 14) {
        self.url = fileURL
        self.retentionDays = max(7, retentionDays)
        load()
    }

    func record(downDelta: Int64, upDelta: Int64, now: Date = Date()) {
        guard downDelta > 0 || upDelta > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        let key = Self.dayFormatter.string(from: now)
        var point = records[key] ?? DailyTrafficPoint(day: key, downBytes: 0, upBytes: 0)
        point.downBytes += max(0, downDelta)
        point.upBytes += max(0, upDelta)
        records[key] = point
        pruneLocked(now: now)
        saveLocked()
    }

    func lastDays(_ count: Int = 7, now: Date = Date()) -> [DailyTrafficPoint] {
        lock.lock()
        defer { lock.unlock() }
        let cal = Calendar(identifier: .gregorian)
        let days = max(1, count)
        return (0..<days).reversed().map { offset in
            let date = cal.date(byAdding: .day, value: -offset, to: now) ?? now
            let key = Self.dayFormatter.string(from: date)
            return records[key] ?? DailyTrafficPoint(day: key, downBytes: 0, upBytes: 0)
        }
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        records.removeAll()
        try? FileManager.default.removeItem(at: url)
    }

    private func pruneLocked(now: Date) {
        let cal = Calendar(identifier: .gregorian)
        guard let cutoffDate = cal.date(byAdding: .day, value: -retentionDays, to: now) else { return }
        let cutoff = Self.dayFormatter.string(from: cutoffDate)
        records = records.filter { $0.key >= cutoff }
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([DailyTrafficPoint].self, from: data) else {
            return
        }
        lock.lock()
        records = Dictionary(uniqueKeysWithValues: list.map { ($0.day, $0) })
        lock.unlock()
    }

    private func saveLocked() {
        let sorted = records.values.sorted { $0.day < $1.day }
        guard let data = try? JSONEncoder().encode(sorted) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
