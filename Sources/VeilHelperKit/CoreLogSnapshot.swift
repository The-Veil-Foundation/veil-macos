import Foundation

/// A bounded window into the append-only core log. The helper also changes
/// the generation on in-place truncation, which leaves the inode unchanged.
public struct CoreLogSnapshot: Codable, Sendable {
    /// Byte position within one generation of the helper log.
    public struct Cursor: Codable, Equatable, Sendable {
        public let file: String
        public let offset: UInt64
    }

    public let cursor: Cursor
    private let bytes: Data

    public init(file: String, start: UInt64, bytes: Data) {
        cursor = Cursor(file: file, offset: start + UInt64(bytes.count))
        self.bytes = bytes
    }

    public func lines(after previous: Cursor?, limit: Int = 20) -> [String] {
        let start = cursor.offset - UInt64(bytes.count)
        let offset = previous.flatMap { $0.file == cursor.file ? $0.offset : nil } ?? 0
        guard offset < cursor.offset else { return [] }
        var fresh = bytes.dropFirst(Int(max(start, offset) - start))
        if offset < start, let newline = fresh.firstIndex(of: 10) {
            fresh = fresh[fresh.index(after: newline)...]
        }
        return String(decoding: fresh, as: UTF8.self)
            .split(separator: "\n").suffix(limit).map(String.init)
    }
}
