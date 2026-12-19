import os
import VeilHelperKit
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
        XCTAssertTrue(manager.modeLocked)
        XCTAssertTrue(manager.tunActive)
        XCTAssertEqual(manager.activeServerID, second.id)
    }

    @MainActor
    func testLocalConnectReturnsWhileTheTransportQueueIsBusy() async throws {
        try XCTSkipUnless(CoreBinary.locate("veil-core") != nil, "veil-core not available")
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

    @MainActor
    func testClearedCoreLogsDoNotReappearAfterReconnect() async {
        let logTail = OSAllocatedUnfairLock(initialState: "stale-yesterday\n")
        let starts = OSAllocatedUnfairLock(initialState: 0)
        let manager = ConnectionManager(nativeCore: .init(
            start: { _, _ in
                let count = starts.withLock { c -> Int in c += 1; return c }
                if count == 1 {
                    logTail.withLock { $0 += "old-line-1\nold-line-2\n" }
                } else {
                    logTail.withLock { $0 += "new-line-3\n" }
                }
            },
            stop: {},
            log: { logTail.withLock { $0 } }
        ))
        manager.mode = .tun
        manager.autoReconnect = false
        defer {
            manager.setLogVisible(false)
            manager.disconnect()
        }

        let target = server("Node")
        manager.setLogVisible(true)
        manager.connect(to: target)

        let firstDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !manager.logs.contains("old-line-2"), ContinuousClock.now < firstDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(manager.logs.contains("stale-yesterday"))
        XCTAssertTrue(manager.logs.contains("old-line-1"))
        XCTAssertTrue(manager.logs.contains("old-line-2"))

        manager.clearLogs()
        XCTAssertEqual(manager.logs, "")
        // Mirror the real helper, where output from the new core can only
        // arrive after its start request on the transport queue.
        await ConnectionManager.onTransport {}

        manager.disconnect()
        manager.connect(to: target)

        let secondDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !manager.logs.contains("new-line-3"), ContinuousClock.now < secondDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(manager.logs.contains("new-line-3"))
        XCTAssertFalse(manager.logs.contains("old-line-1"))
        XCTAssertFalse(manager.logs.contains("old-line-2"))
        XCTAssertFalse(manager.logs.contains("stale-yesterday"))
    }

    @MainActor
    func testHidingLogStopsHelperReadsAndReopeningResumesAtCursor() async throws {
        try XCTSkipUnless(CoreBinary.locate("veil-core") != nil, "veil-core not available")
        let readsAfterStart = OSAllocatedUnfairLock(initialState: 0)
        let started = OSAllocatedUnfairLock(initialState: false)
        let manager = ConnectionManager(nativeCore: .init(
            start: { _, _ in started.withLock { $0 = true } },
            stop: {},
            log: {
                guard started.withLock({ $0 }) else { return "" }
                return readsAfterStart.withLock { count in
                    count += 1
                    return count == 1 ? "before-hide\n" : "before-hide\nafter-show\n"
                }
            }
        ))
        manager.mode = .tun
        manager.autoReconnect = false
        manager.setLogVisible(true)
        defer { manager.setLogVisible(false); manager.disconnect() }
        manager.connect(to: server("Hidden"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !manager.logs.contains("before-hide"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(manager.runningCores.map(\.name), ["veil-core"])
        XCTAssertTrue(manager.logs.contains("before-hide"))
        manager.setLogVisible(false)
        // Longer than the two-second poll interval including its tolerance.
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(readsAfterStart.withLock { $0 }, 1)
        manager.setLogVisible(true)
        let resumed = ContinuousClock.now.advanced(by: .seconds(2))
        while !manager.logs.contains("after-show"), ContinuousClock.now < resumed {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(manager.logs.contains("after-show"))
        XCTAssertEqual(manager.logs.components(separatedBy: "before-hide").count, 2)
    }

    @MainActor
    func testFailedClearSnapshotDiscardsUnreadHistoryAfterRecovery() async throws {
        let contents = OSAllocatedUnfairLock<String?>(initialState: "")
        let recovered = expectation(description: "Helper recovered")
        let manager = ConnectionManager(nativeCore: .init(
            start: { _, _ in contents.withLock { $0 = "seen\n" } },
            stop: {},
            log: {
                let text = contents.withLock { $0 }
                if text == "seen\nunread\n" { recovered.fulfill() }
                return text
            }
        ))
        manager.mode = .tun
        manager.autoReconnect = false
        manager.setLogVisible(true)
        defer { manager.setLogVisible(false); manager.disconnect() }
        manager.connect(to: server("Logs"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !manager.logs.contains("seen"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(manager.logs.contains("seen"))
        manager.setLogVisible(false)
        contents.withLock { $0 = nil }
        manager.clearLogs()
        await ConnectionManager.onTransport {}
        contents.withLock { $0 = "seen\nunread\n" }
        manager.setLogVisible(true)
        await fulfillment(of: [recovered], timeout: 3)
        contents.withLock { $0 = "seen\nunread\nfresh\n" }
        let resumed = ContinuousClock.now.advanced(by: .seconds(4))
        while !manager.logs.contains("fresh"), ContinuousClock.now < resumed {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(manager.logs.contains("fresh"))
        XCTAssertFalse(manager.logs.contains("unread"))
    }

    @MainActor
    func testFailedRestartOnlyShowsNewCoreOutput() async {
        let contents = OSAllocatedUnfairLock(initialState: "cleared\n")
        let manager = ConnectionManager(nativeCore: .init(
            start: { _, _ in
                contents.withLock { $0 += "new error\n" }
                throw CocoaError(.fileReadUnknown)
            }, stop: {}, log: { contents.withLock { $0 } }
        ))
        manager.mode = .tun
        manager.autoReconnect = false
        manager.clearLogs()
        manager.connect(to: server("Failed"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !manager.logs.contains("ERROR ["), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard case .failed = manager.state else { return XCTFail("Expected failure") }
        XCTAssertFalse(manager.modeLocked)
        XCTAssertTrue(manager.logs.contains("[core] new error"))
        XCTAssertFalse(manager.logs.contains("cleared"))
        XCTAssertNotNil(manager.lastFailure)
        XCTAssertEqual(manager.lastFailure?.stage, "tun")
    }

    @MainActor
    func testLastFailureSurvivesRetryAndNoisyOutputUntilExplicitClear() async throws {
        let shouldFail = OSAllocatedUnfairLock(initialState: true)
        let manager = ConnectionManager(nativeCore: .init(
            start: { _, _ in
                if shouldFail.withLock({ $0 }) {
                    throw CocoaError(.fileReadUnknown)
                }
            }, stop: {}, log: { nil }
        ))
        manager.mode = .tun
        manager.autoReconnect = false
        manager.connect(to: server("First"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while manager.lastFailure == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let original = try XCTUnwrap(manager.lastFailure)

        // Successful retry clears UI `logs`, NOT `lastFailure`.
        shouldFail.withLock { $0 = false }
        manager.connect(to: server("Second"))
        let up = ContinuousClock.now.advanced(by: .seconds(3))
        while !manager.isConnected, ContinuousClock.now < up {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(manager.lastFailure?.id, original.id)
        XCTAssertNotNil(manager.visiblePreviousFailure)

        // Dismissing hides the notice without deleting the snapshot.
        manager.dismissPreviousFailure()
        XCTAssertNil(manager.visiblePreviousFailure)
        XCTAssertEqual(manager.lastFailure?.id, original.id)

        // Noisy core output must not evict lifecycleEvents or lastFailure.
        for i in 0..<250 {
            manager.appendLog("core noise line \(i)\n")
        }
        XCTAssertEqual(manager.lastFailure?.id, original.id)
        XCTAssertFalse(manager.lifecycleEvents.isEmpty)

        // Explicit clear removes both UI logs and failure snapshot.
        manager.clearLogs()
        XCTAssertNil(manager.lastFailure)
        XCTAssertTrue(manager.lifecycleEvents.isEmpty)
    }

    @MainActor
    func testLateReadCannotUndoClearOrMoveTheCursorBackwards() async {
        let reading = expectation(description: "First read is in flight")
        let released = DispatchSemaphore(value: 0)
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let manager = ConnectionManager(nativeCore: .init(
            start: { _, _ in }, stop: {}, log: {
                let read = reads.withLock { count in count += 1; return count }
                switch read {
                case 1:
                    reading.fulfill()
                    _ = released.wait(timeout: .now() + 4)
                    return "before\n"
                case 2: return "before\nmarker\n"
                default: return "before\nmarker\nfresh\nmarker\n"
                }
            }
        ))
        manager.mode = .tun
        manager.autoReconnect = false
        manager.setLogVisible(true)
        defer { released.signal(); manager.setLogVisible(false); manager.disconnect() }
        manager.connect(to: server("Logs"))
        await fulfillment(of: [reading], timeout: 3)
        manager.clearLogs()
        await ConnectionManager.onTransport {}
        released.signal()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !manager.logs.contains("fresh"), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(manager.logs.contains("before"))
        XCTAssertTrue(manager.logs.contains("[core] fresh\n[core] marker"))
        XCTAssertEqual(manager.logs.components(separatedBy: "[core] marker").count, 2)
    }

    private func server(_ name: String) -> ProxyConfig {
        var server = ProxyConfig(name: name, proto: .trojan, address: "127.0.0.1", port: 443)
        server.password = "sample"
        return server
    }
}

// In-memory test logs model the complete contents of a single file.
extension ConnectionManager.NativeCore {
    init(start: @escaping @Sendable (Data, Bool) throws -> Void,
         stop: @escaping @Sendable () -> Void,
         log: @escaping @Sendable () -> String?) {
        self.init(start: start, stop: stop, snapshot: { _ in
            log().map { CoreLogSnapshot(file: "memory", start: 0, bytes: Data($0.utf8)) }
        })
    }
}
