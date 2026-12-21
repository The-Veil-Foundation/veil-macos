import Foundation
import os

/// Fetches a subscription URL and decodes it into servers + panel metadata.
enum SubscriptionFetcher {

    private static let log = Logger(subsystem: "com.veil.client", category: "sub-fetch")

    /// A session that never caches. `URLSession.shared` keeps responses in the
    /// on-disk `URLCache` and serves them back whenever a panel or the CDN in
    /// front of it sends `Cache-Control: max-age` — so "refresh" kept returning
    /// the node list from hours ago, with the hosts the provider had already
    /// moved. The body is also a secret and has no business on disk.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config)
    }()

    /// Drops whatever earlier builds left in the shared cache: subscription
    /// bodies fetched through `URLSession.shared`.
    static func purgeLegacyCache() {
        URLCache.shared.removeAllCachedResponses()
    }

    struct Result {
        var payload: SubscriptionPayload
        var metadata: SubscriptionMetadata

        var servers: [ProxyConfig] { payload.servers }
        var userinfo: SubscriptionUserinfo.Info? { metadata.userinfo }
        var profileTitle: String? { metadata.profileTitle }
        var announce: String? { metadata.announce }
    }

    /// Errors a panel can report through the HWID headers. They are surfaced as
    /// errors rather than swallowed, because the user has to do something.
    enum FetchError: LocalizedError {
        case maxDevicesReached
        case httpStatus(Int)
        case undecodableBody
        case tooLarge(Int64)

        var errorDescription: String? {
            switch self {
            case .maxDevicesReached:
                return "The panel refused this device: the subscription is at its device limit."
            case .httpStatus(let code):
                return "The subscription server answered with HTTP \(code)."
            case .undecodableBody:
                return "The subscription response was not text."
            case .tooLarge(let bytes):
                return "The subscription response is \(bytes) bytes, larger than the "
                    + "\(SubscriptionFetcher.maxBodyBytes)-byte limit."
            }
        }
    }

    /// A subscription is a few hundred kilobytes of nodes. Anything past this
    /// is a broken panel, a captive portal or a hostile response, and it is
    /// refused instead of being read into memory.
    static let maxBodyBytes: Int64 = 16 * 1024 * 1024

    /// Only the schemes a panel actually serves, and only with a host.
    /// `file://localhost/…` is otherwise a valid URL that `URLSession` will
    /// happily read.
    static func subscriptionURL(_ urlString: String) -> URL? {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// - Parameters:
    ///   - hwid: identifier to present, or nil to send none.
    ///   - userAgent: override for panels with custom Response Rules. When nil,
    ///     automatic mode probes with the Happ preset first and uses it if the
    ///     panel returns a full config; otherwise it falls back to Veil's own
    ///     User-Agent.
    static func fetch(_ urlString: String,
                      hwid: String? = nil,
                      userAgent: String? = nil) async throws -> Result {
        let explicit = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicit, !explicit.isEmpty {
            return try await fetchOnce(urlString, hwid: hwid, userAgent: explicit)
        }
        return try await fetchAutomatic(
            preferred: {
                guard let preset = SubscriptionRequestProfile.xrayJSON.presetUserAgent else {
                    throw FetchError.undecodableBody
                }
                return try await fetchOnce(urlString, hwid: hwid, userAgent: preset)
            },
            fallback: {
                try await fetchOnce(urlString, hwid: hwid, userAgent: nil)
            }
        )
    }

    static func fetchAutomatic(
        preferred: () async throws -> Result,
        fallback: () async throws -> Result
    ) async throws -> Result {
        do {
            let result = try await preferred()
            if result.payload.format.isFullConfig && !result.payload.servers.isEmpty {
                return result
            }
            log.info("automatic probe did not return a full config (format=\(result.payload.format.rawValue, privacy: .public)); retrying with Veil User-Agent")
        } catch FetchError.maxDevicesReached {
            throw FetchError.maxDevicesReached
        } catch {
            log.info("automatic Happ probe failed (\(error.localizedDescription, privacy: .public)); retrying with Veil User-Agent")
        }
        return try await fallback()
    }

    private static func fetchOnce(_ urlString: String,
                                  hwid: String? = nil,
                                  userAgent: String? = nil) async throws -> Result {
        // Only the schemes a panel actually serves. Without this check
        // `file://localhost/…` also reaches URLSession, and the body is read
        // before anything has decided it is a subscription.
        guard let url = Self.subscriptionURL(urlString) else {
            throw LinkParseError.malformed(urlString)
        }

        var request = URLRequest(url: url,
                                 cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: 20)
        // Ask every cache on the path — the panel's own and a CDN's — for a
        // fresh copy too.
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        // The HWID goes in exactly one place. Putting it in the query string as
        // well would write it into the panel's access log, and putting it in
        // the User-Agent would show it to every proxy on the path.
        request.setValue(DeviceInfo.userAgent(override: userAgent),
                         forHTTPHeaderField: "User-Agent")
        request.setValue(DeviceInfo.osName, forHTTPHeaderField: "X-Device-OS")
        request.setValue(DeviceInfo.osVersion, forHTTPHeaderField: "X-Ver-OS")
        request.setValue(DeviceInfo.model, forHTTPHeaderField: "X-Device-Model")
        if let hwid, !hwid.isEmpty {
            request.setValue(hwid, forHTTPHeaderField: "X-Hwid")
        }

        // Never log the URL itself: its path is the subscription token.
        log.info("""
            subscription fetch host=\(Redaction.url(urlString), privacy: .public) \
            hwid=\(Redaction.fingerprint(hwid), privacy: .public) \
            device=\(DeviceInfo.model, privacy: .public) \
            os=\(DeviceInfo.osName, privacy: .public) \(DeviceInfo.osVersion, privacy: .public)
            """)

        let (fileURL, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        var metadata = SubscriptionMetadata()
        if let http = response as? HTTPURLResponse {
            metadata = RemnawaveHeaders.parse(http.allHeaderFields)
            if metadata.hwidStatus == .maxDevicesReached {
                throw FetchError.maxDevicesReached
            }
            guard (200..<300).contains(http.statusCode) else {
                throw FetchError.httpStatus(http.statusCode)
            }
            if let declared = http.value(forHTTPHeaderField: "Content-Length"),
               let length = Int64(declared), length > maxBodyBytes {
                throw FetchError.tooLarge(length)
            }
        }

        // The body went to a temporary file rather than into memory, so an
        // oversized response costs disk, not the app. Check the real size
        // before reading it in.
        if let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let number = attributes[.size] as? NSNumber,
           number.int64Value > SubscriptionFetcher.maxBodyBytes {
            throw FetchError.tooLarge(number.int64Value)
        }
        let data = try Data(contentsOf: fileURL)

        // Panels have been known to send Latin-1 in the node names.
        guard let body = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else {
            throw FetchError.undecodableBody
        }

        let payload = BalancerGrouper.applied(to: SubscriptionPayloadParser.parse(body))

        log.info("""
            subscription decoded format=\(payload.format.rawValue, privacy: .public) \
            servers=\(payload.servers.count, privacy: .public) \
            groups=\(payload.groups.count, privacy: .public) \
            hwid-status=\(metadata.hwidStatus.rawValue, privacy: .public)
            """)

        return Result(payload: payload, metadata: metadata)
    }

    /// Decode a subscription body that may be base64-wrapped or plain text.
    /// Kept for the "paste a subscription body" path in the add sheet.
    static func decode(_ body: String) -> [ProxyConfig] {
        SubscriptionPayloadParser.parse(body).servers
    }
}
