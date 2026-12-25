import Foundation
import os

/// Formats Veil's own structured log lines and mirrors them to Unified Logging.
///
/// Format: `YYYY-MM-DDTHH:MM:SS.mmmZ LEVEL [component] message key=value`
/// - Timestamps use RFC 3339 UTC with milliseconds so app lines align directly
///   with `veil-core`.
/// - Bare uppercase levels (`DEBUG`, `INFO`, `WARN`, `ERROR`) stay compatible
///   with `LogFilter`.
/// - Values are `logfmt`-encoded with control characters stripped/escaped to
///   prevent log injection.
/// - Lines mirrored to `os.Logger` are redacted before logging with
///   `privacy: .public`, so `log show` shows real diagnostics instead of
///   `<private>` without leaking secrets.
///
/// Note: Privileged helper logs live under subsystem `org.veil.app.helper`.
/// Query both with:
/// `log show --predicate 'subsystem IN {"com.veil.client", "org.veil.app.helper"}' --last 5m`
enum AppLog {

    static let subsystem = "com.veil.client"

    enum Level: String, Sendable {
        case debug = "DEBUG"
        case info = "INFO"
        case warn = "WARN"
        case error = "ERROR"

        var osType: OSLogType {
            switch self {
            case .debug: return .debug
            case .info:  return .info
            case .warn:  return .default
            case .error: return .error
            }
        }
    }

    enum Component: String, Sendable {
        case app
        case connection
        case proxy
        case core
        case network
        case helper
    }

    private static let timestampLock = NSLock()
    nonisolated(unsafe) private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let loggerLock = NSLock()
    nonisolated(unsafe) private static var loggers: [String: Logger] = [:]

    /// Formats a single RFC 3339 + `logfmt` log line ending with `\n`.
    static func format(
        _ level: Level,
        component: Component,
        _ message: String,
        fields: [(String, String)] = [],
        date: Date = Date()
    ) -> String {
        let ts = timestamp(date)
        let cleanMessage = singleLine(message)
        guard !fields.isEmpty else {
            return "\(ts) \(level.rawValue) [\(component.rawValue)] \(cleanMessage)\n"
        }
        let encoded = fields.map { key, value in
            "\(sanitizeKey(key))=\(encodeValue(value))"
        }.joined(separator: " ")
        return "\(ts) \(level.rawValue) [\(component.rawValue)] \(cleanMessage) \(encoded)\n"
    }

    /// Writes a pre-formatted line to Apple Unified Logging after redaction.
    static func mirrorToSystemLog(
        _ level: Level,
        component: Component,
        message: String,
        fields: [(String, String)] = [],
        knownSecrets: [String] = []
    ) {
        let payload: String
        if fields.isEmpty {
            payload = singleLine(message)
        } else {
            let encoded = fields.map { "\(sanitizeKey($0.0))=\(encodeValue($0.1))" }.joined(separator: " ")
            payload = "\(singleLine(message)) \(encoded)"
        }
        let redacted = Redaction.text(payload, knownSecrets: knownSecrets)
        let logger = logger(for: component.rawValue)
        logger.log(level: level.osType, "\(redacted, privacy: .public)")
    }

    /// Short 6-hex identifier for correlating events from one connect attempt.
    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(6)).lowercased()
    }

    static func timestamp(_ date: Date = Date()) -> String {
        timestampLock.lock()
        defer { timestampLock.unlock() }
        return timestampFormatter.string(from: date)
    }

    static func singleLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    static func encodeValue(_ value: String) -> String {
        let flattened = value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let needsQuotes = flattened.isEmpty || flattened.contains(where: {
            $0.isWhitespace || $0 == "\"" || $0 == "=" || $0 == "\\"
        })
        guard needsQuotes else { return flattened }
        let escaped = flattened
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func sanitizeKey(_ key: String) -> String {
        let filtered = key.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" }
        return filtered.isEmpty ? "field" : filtered
    }

    private static func logger(for category: String) -> Logger {
        loggerLock.lock()
        defer { loggerLock.unlock() }
        if let existing = loggers[category] { return existing }
        let created = Logger(subsystem: subsystem, category: category)
        loggers[category] = created
        return created
    }
}
