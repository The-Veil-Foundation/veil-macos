import XCTest
@testable import XrayClient

final class InstanceLockTests: XCTestCase {

    private func tempLockURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-instance-lock-\(UUID().uuidString)")
            .appendingPathComponent("instance.lock")
    }

    func testFirstInstanceAcquiresAndSecondIsBlockedUntilRelease() {
        let url = tempLockURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let first = InstanceLock()
        let second = InstanceLock()

        XCTAssertTrue(first.acquire(at: url, hasRunningApp: { false }))
        XCTAssertTrue(first.isPrimary)

        XCTAssertFalse(second.acquire(at: url, hasRunningApp: { false }))
        XCTAssertFalse(second.isPrimary)

        first.release()
        XCTAssertFalse(first.isPrimary)

        XCTAssertTrue(second.acquire(at: url, hasRunningApp: { false }))
        XCTAssertTrue(second.isPrimary)
        second.release()
    }

    func testExistingBundledInstancePreventsAcquiringLock() {
        let url = tempLockURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let lock = InstanceLock()
        XCTAssertFalse(lock.acquire(at: url, hasRunningApp: { true }))
        XCTAssertFalse(lock.isPrimary)

        // Because the first attempt didn't hold the lock, a subsequent primary
        // attempt succeeds once no other bundle is running.
        let next = InstanceLock()
        XCTAssertTrue(next.acquire(at: url, hasRunningApp: { false }))
        next.release()
    }

    @MainActor
    func testSecondaryControlServerDoesNotStartOrUnlinkSocket() {
        let server = ControlServer()
        server.ownsSocket = false
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-lock-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ServerStore(fileURL: directory.appendingPathComponent("store.json"))
        let connection = ConnectionManager()

        var settings = AppSettings()
        settings.noAI = false
        server.sync(settings: settings, store: store, connection: connection)
        XCTAssertFalse(server.isRunning)
    }
}
