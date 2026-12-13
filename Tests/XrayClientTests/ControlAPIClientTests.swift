import Network
import XCTest
@testable import XrayClient

/// The core's control API, over a real loopback socket — the same way the app
/// reaches it to move the selector instead of restarting the core.
final class ControlAPIClientTests: XCTestCase {

    func testSelectSendsTheMemberAndTheSecret() async throws {
        let server = try StubHTTPServer(status: 204, body: Data())
        defer { server.stop() }
        let client = ControlAPIClient(port: server.port, secret: "s3cret")

        try await client.select("srv-1234", in: ProfileTags.defaultSelector)

        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.method, "PUT")
        XCTAssertEqual(request.path, "/proxies/proxy")
        XCTAssertEqual(request.authorization, "Bearer s3cret")
        XCTAssertEqual(request.body, #"{"name":"srv-1234"}"#)
    }

    func testSelectedReadsTheCurrentMember() async throws {
        let server = try StubHTTPServer(
            status: 200,
            body: Data(#"{"proxies":{"other":{"now":"direct"},"proxy":{"type":"Selector","now":"srv-abc"}}}"#.utf8))
        defer { server.stop() }
        let client = ControlAPIClient(port: server.port, secret: "s")

        let now = try await client.selected(in: ProfileTags.defaultSelector)

        XCTAssertEqual(now, "srv-abc")
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/proxies")
        XCTAssertEqual(request.authorization, "Bearer s")
    }

    func testANonSuccessStatusIsReported() async throws {
        let server = try StubHTTPServer(status: 404, body: Data())
        defer { server.stop() }
        let client = ControlAPIClient(port: server.port, secret: "s")

        do {
            try await client.select("srv-missing", in: ProfileTags.defaultSelector)
            XCTFail("a 404 must not look like a switch")
        } catch {
            XCTAssertEqual(error as? ControlAPIClient.Failure, .status(404))
        }
    }

    func testAReplyWithoutAMemberIsNotTrusted() async throws {
        let server = try StubHTTPServer(status: 200, body: Data(#"{"proxies":{"proxy":{"type":"Selector"},"other":{"now":"wrong"}}}"#.utf8))
        defer { server.stop() }
        let client = ControlAPIClient(port: server.port, secret: "s")

        do {
            _ = try await client.selected(in: ProfileTags.defaultSelector)
            XCTFail("a reply with no `now` must not be trusted")
        } catch {
            XCTAssertEqual(error as? ControlAPIClient.Failure, .malformedReply)
        }
    }

    func testNothingListeningIsUnreachable() async throws {
        // A port nothing holds: the client has to say so rather than hang, and
        // the caller then falls back to restarting the core.
        let port = try XCTUnwrap(PortAllocator.free(count: 1, from: 39_100).first)
        let client = ControlAPIClient(port: port, secret: "s")

        do {
            _ = try await client.selected(in: ProfileTags.defaultSelector)
            XCTFail("a closed port must not look like an answer")
        } catch {
            XCTAssertEqual(error as? ControlAPIClient.Failure, .unreachable)
        }
    }
}

/// A one-request HTTP server on loopback, so the client is tested against the
/// wire rather than a stub of itself.
private final class StubHTTPServer: @unchecked Sendable {
    struct Request {
        let method: String
        let path: String
        let authorization: String?
        let body: String
    }

    let port: Int
    private let listener: NWListener
    private let queue = DispatchQueue(label: "veil.test.http")
    private let lock = NSLock()
    private var received: [Request] = []
    private let status: Int
    private let body: Data

    var requests: [Request] {
        lock.lock(); defer { lock.unlock() }
        return received
    }

    init(status: Int, body: Data) throws {
        self.status = status
        self.body = body
        let port = try XCTUnwrap(PortAllocator.free(count: 1, from: 39_000).first)
        self.port = port
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters,
                                  on: try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(port))))
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener.cancel()
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, done, _ in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.parse(buffer) {
                self.lock.lock()
                self.received.append(request)
                self.lock.unlock()
                self.reply(connection)
                return
            }
            if done {
                connection.cancel()
                return
            }
            self.receive(connection, buffer: buffer)
        }
    }

    /// Splits a request once the headers and the declared body have arrived.
    private static func parse(_ data: Data) -> Request? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = data.range(of: separator) else { return nil }
        let head = String(decoding: data[data.startIndex..<headerEnd.lowerBound], as: UTF8.self)
        let lines = head.split(separator: "\r\n").map(String.init)
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        var length = 0
        var authorization: String?
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let name = pair[0].lowercased()
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            if name == "content-length" { length = Int(value) ?? 0 }
            if name == "authorization" { authorization = value }
        }
        let bodyStart = headerEnd.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return nil }
        let body = String(decoding: data[bodyStart...].prefix(length), as: UTF8.self)
        return Request(method: String(parts[0]), path: String(parts[1]),
                       authorization: authorization, body: body)
    }

    private func reply(_ connection: NWConnection) {
        let head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "No Content")\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Content-Type: application/json\r\n"
            + "Connection: close\r\n\r\n"
        var response = Data(head.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}