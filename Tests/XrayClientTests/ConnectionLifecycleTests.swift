import os
import XCTest
@testable import XrayClient

final class ConnectionLifecycleTests: XCTestCase {
    @MainActor
    func testOldSuccessfulAttemptDoesNotCompleteNewAttempt() async {
        await checkSupersededAttempt(fails: false)
    }

    @MainActor
    func testOldFailedAttemptDoesNotFailNewAttempt() async {
        await checkSupersededAttempt(fails: true)
    }

    @MainActor
    func testDisconnectDuringNativeStartStopsThePendingCore() async {
        let started = expectation(description: "Native core start requested")
        let stopped = expectation(description: "Native core stopped")
        let release = DispatchSemaphore(value: 0)
        let manager = ConnectionManager(nativeCore: .init(
            start: { _, _ in
                started.fulfill()
                _ = release.wait(timeout: .now() + 4)
            },
            stop: { stopped.fulfill() }, log: { nil }
        ))
        manager.mode = .tun
        manager.autoReconnect = false
        defer { release.signal() }

        manager.connect(to: server("Pending"))
        await fulfillment(of: [started], timeout: 2)
        manager.disconnect()
        release.signal()
        await fulfillment(of: [stopped], timeout: 2)

        XCTAssertEqual(manager.state, .disconnected)
        XCTAssertNil(manager.activeServerID)
    }

    @MainActor
    private func checkSupersededAttempt(fails: Bool) async {
        let firstStarted = expectation(description: "First helper request started")
        let secondStarted = expectation(description: "Second helper request started")
        let releaseFirst = DispatchSemaphore(value: 0)
        let releaseSecond = DispatchSemaphore(value: 0)
        let starts = OSAllocatedUnfairLock(initialState: 0)
        let manager = ConnectionManager(nativeCore: .init(
            start: { _, _ in
                let index = starts.withLock { count in
                    count += 1
                    return count
                }
                if index == 1 {
                    firstStarted.fulfill()
                    _ = releaseFirst.wait(timeout: .now() + 4)
                    if fails { throw CocoaError(.fileReadUnknown) }
                } else {
                    secondStarted.fulfill()
                    _ = releaseSecond.wait(timeout: .now() + 4)
                }
            },
            stop: {}, log: { nil }
        ))
        manager.mode = .tun
        manager.autoReconnect = false
        let first = server("First")
        let second = server("Second")
        defer {
            releaseFirst.signal()
            releaseSecond.signal()
            manager.disconnect()
        }

        manager.connect(to: first)
        await fulfillment(of: [firstStarted], timeout: 2)
        manager.connect(to: second)
        releaseFirst.signal()
        await fulfillment(of: [secondStarted], timeout: 2)

        // The helper has returned the first result and is now waiting on the
        // second request. Give the main actor a turn to process the old reply.
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(manager.state, .connecting)
        XCTAssertNil(manager.activeServerID)

        releaseSecond.signal()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while manager.state == .connecting, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(manager.state, .connected)
        XCTAssertEqual(manager.activeServerID, second.id)
    }

    @MainActor
    func testLocalConnectReturnsWhileTheTransportQueueIsBusy() async throws {
        guard CoreBinary.locate(for: .singbox) != nil else { throw XCTSkip("sing-box not available") }
        let busy = expectation(description: "Transport queue is busy")
        let release = DispatchSemaphore(value: 0)
        ConnectionManager.transportQueue.async {
            busy.fulfill()
            _ = release.wait(timeout: .now() + 2)
        }
        defer { release.signal() }
        await fulfillment(of: [busy], timeout: 1)

        let manager = ConnectionManager()
        manager.autoReconnect = false
        let start = ContinuousClock.now
        manager.connect(to: server("Local"))
        let duration = start.duration(to: .now)
        manager.disconnect()
        release.signal()
        await ConnectionManager.onTransport {}
        XCTAssertLessThan(duration, .seconds(1))
        XCTAssertEqual(manager.state, .disconnected)
    }

    private func server(_ name: String) -> ProxyConfig {
        var server = ProxyConfig(name: name, proto: .trojan, address: "127.0.0.1", port: 443)
        server.password = "sample"
        return server
    }
}
