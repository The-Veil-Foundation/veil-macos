// macOS-only: talks to the core the Mac app runs.
#if os(macOS)
import Foundation

/// The core's Clash-compatible API, over loopback.
///
/// Veil Core switches profiles in place, streams traffic counters, reports
/// engine health, and handles network changes without restarting the tunnel.
struct ControlAPIClient: Sendable, Equatable {

    let port: Int
    let secret: String

    enum Failure: LocalizedError, Equatable {
        case unreachable
        case status(Int)
        case malformedReply

        var errorDescription: String? {
            switch self {
            case .unreachable: return "the core's control API did not answer"
            case .status(let code): return "the core's control API answered with HTTP \(code)"
            case .malformedReply: return "the core's control API sent an unexpected reply"
            }
        }
    }

    struct TrafficTick: Equatable, Sendable {
        var up: UInt64
        var down: UInt64
        var upTotal: UInt64 = 0
        var downTotal: UInt64 = 0
        var vpnUp: UInt64 = 0
        var vpnDown: UInt64 = 0
        var directUp: UInt64 = 0
        var directDown: UInt64 = 0
        var tcpActive: UInt64 = 0
        var udpActive: UInt64 = 0
    }

    struct TrafficTotals: Equatable, Sendable {
        var uploadTotal: UInt64
        var downloadTotal: UInt64
        var vpnUp: UInt64 = 0
        var vpnDown: UInt64 = 0
        var directUp: UInt64 = 0
        var directDown: UInt64 = 0
        var tcpActive: UInt64 = 0
        var udpActive: UInt64 = 0
        var dnsQueries: UInt64 = 0
    }

    struct CoreHealth: Equatable, Sendable {
        var ok: Bool
        var active: String
        var failing: Bool
        var tcpActive: UInt64
        var udpActive: UInt64
        var proxyOk: UInt64
        var proxyFail: UInt64
    }

    /// Never through the system proxy: while Veil is connected that proxy is
    /// the core itself, and these requests are for the core's own loopback.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 4
        return URLSession(configuration: config)
    }()

    /// Dedicated long-lived session for streaming `GET /traffic`.
    private static let streamSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = .infinity
        return URLSession(configuration: config)
    }()

    /// Points `selector` at `tag`.
    func select(_ tag: String, in selector: String) async throws {
        var request = authorizedRequest("/proxies/\(escaped(selector))", method: "PUT")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": tag])
        _ = try await send(request)
    }

    /// Veil Core exposes selection on GET /proxies. The per-selector
    /// endpoint only accepts PUT.
    func selected(in selector: String) async throws -> String {
        let data = try await send(authorizedRequest("/proxies"))
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let proxies = object["proxies"] as? [String: Any],
              let entry = proxies[selector] as? [String: Any],
              let now = entry["now"] as? String else { throw Failure.malformedReply }
        return now
    }

    /// Tells `veil-core` that macOS network connectivity, DNS, or sleep state
    /// changed so it refreshes routes, resets pools/DNS epochs, and cuts dead pipes.
    /// Returns `false` if an older core returns HTTP 404 or is unreachable.
    func notifyNetworkChanged() async -> Bool {
        do {
            _ = try await send(authorizedRequest("/network-changed", method: "POST"))
            return true
        } catch {
            return false
        }
    }

    /// Queries `GET /health` for engine failure-window status and active socket counts.
    /// Returns `nil` when talking to an older core without `/health` or when unreachable.
    func health() async -> CoreHealth? {
        guard let data = try? await send(authorizedRequest("/health")),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ok = obj["ok"] as? Bool,
              let active = obj["active"] as? String else { return nil }
        return CoreHealth(
            ok: ok,
            active: active,
            failing: (obj["failing"] as? Bool) ?? !ok,
            tcpActive: Self.uint64(obj["tcpActive"]),
            udpActive: Self.uint64(obj["udpActive"]),
            proxyOk: Self.uint64(obj["proxyOk"]),
            proxyFail: Self.uint64(obj["proxyFail"])
        )
    }

    /// Reads cumulative counters from `GET /connections`.
    func connections() async throws -> TrafficTotals {
        let data = try await send(authorizedRequest("/connections"))
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["downloadTotal"] != nil, obj["uploadTotal"] != nil else {
            throw Failure.malformedReply
        }
        return TrafficTotals(
            uploadTotal: Self.uint64(obj["uploadTotal"]),
            downloadTotal: Self.uint64(obj["downloadTotal"]),
            vpnUp: Self.uint64(obj["vpnUp"]),
            vpnDown: Self.uint64(obj["vpnDown"]),
            directUp: Self.uint64(obj["directUp"]),
            directDown: Self.uint64(obj["directDown"]),
            tcpActive: Self.uint64(obj["tcpActive"]),
            udpActive: Self.uint64(obj["udpActive"]),
            dnsQueries: Self.uint64(obj["dnsQueries"])
        )
    }

    /// Streams 1-second traffic ticks from `GET /traffic`.
    func trafficStream() -> AsyncThrowingStream<TrafficTick, Error> {
        let request = authorizedRequest("/traffic")
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await Self.streamSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw Failure.malformedReply
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        throw Failure.status(http.statusCode)
                    }
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        guard let lineData = line.data(using: .utf8),
                              let tick = Self.parseTrafficTick(lineData) else { continue }
                        continuation.yield(tick)
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func parseTrafficTick(_ data: Data) -> TrafficTick? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["up"] != nil, obj["down"] != nil else { return nil }
        return TrafficTick(
            up: uint64(obj["up"]),
            down: uint64(obj["down"]),
            upTotal: uint64(obj["upTotal"]),
            downTotal: uint64(obj["downTotal"]),
            vpnUp: uint64(obj["vpnUp"]),
            vpnDown: uint64(obj["vpnDown"]),
            directUp: uint64(obj["directUp"]),
            directDown: uint64(obj["directDown"]),
            tcpActive: uint64(obj["tcpActive"]),
            udpActive: uint64(obj["udpActive"])
        )
    }

    // MARK: - Internals

    private static func uint64(_ value: Any?) -> UInt64 {
        if let n = value as? UInt64 { return n }
        if let n = value as? Int, n >= 0 { return UInt64(n) }
        if let n = value as? NSNumber { return n.uint64Value }
        return 0
    }

    private func authorizedRequest(_ path: String, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url(path))
        request.httpMethod = method
        if !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    private func escaped(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? component
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch {
            throw Failure.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.malformedReply }
        guard (200..<300).contains(http.statusCode) else {
            throw Failure.status(http.statusCode)
        }
        return data
    }
}
#endif
