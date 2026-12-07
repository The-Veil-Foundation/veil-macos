// macOS-only: talks to the core the Mac app runs.
#if os(macOS)
import Foundation

/// The core's Clash-compatible API, over loopback.
///
/// sing-box cannot reload a configuration, but its default selector can be
/// pointed at another member of the same one — which is what switching servers
/// is. Moving the selection keeps the tunnel and its routes up, so a switch
/// costs a request instead of a core restart.
struct ControlAPIClient: Sendable {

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

    /// Points `selector` at `tag`.
    func select(_ tag: String, in selector: String) async throws {
        var request = URLRequest(url: url("/proxies/\(escaped(selector))"))
        request.httpMethod = "PUT"
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": tag])
        _ = try await send(request)
    }

    /// The member `selector` currently resolves to.
    func selected(in selector: String) async throws -> String {
        var request = URLRequest(url: url("/proxies/\(escaped(selector))"))
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        let data = try await send(request)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let now = object["now"] as? String else { throw Failure.malformedReply }
        return now
    }

    // MARK: - Internals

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