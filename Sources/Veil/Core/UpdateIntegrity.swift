// macOS-only: used by the update flow before an archive is unpacked.
#if os(macOS)
import CryptoKit
import Foundation

/// Verifies a downloaded update against the SHA-256 GitHub publishes for the
/// release asset.
///
/// This is not a substitute for signing: the digest travels over the same API
/// response as the download URL, so an attacker who can rewrite one can rewrite
/// the other. It does stop a corrupted download, a captive portal, or a swapped
/// CDN object from being unpacked and launched as Veil.
enum UpdateIntegrity {

    enum Failure: LocalizedError, Equatable {
        case checksumMismatch

        var errorDescription: String? {
            "The downloaded update did not match its published SHA-256 checksum."
        }
    }

    /// GitHub reports an asset digest as `sha256:<64 lowercase hex>`. Anything
    /// else — an absent field on an older release, or a future algorithm — is
    /// not a checksum this build can check.
    static func expectedDigest(from value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefix = "sha256:"
        guard trimmed.hasPrefix(prefix) else { return nil }
        let hex = String(trimmed.dropFirst(prefix.count))
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        return hex
    }

    /// Streaming SHA-256, so an 80 MB archive does not have to sit in memory
    /// next to the copy being unpacked.
    static func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verify(file: URL, expected: String) throws {
        guard try sha256(ofFileAt: file) == expected else {
            throw Failure.checksumMismatch
        }
    }
}
#endif
