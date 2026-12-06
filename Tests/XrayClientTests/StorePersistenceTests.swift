import os

import XCTest
@testable import XrayClient

final class StorePersistenceTests: XCTestCase {
    @MainActor
    func testSlowDiskDoesNotBlockSaveAndOnlyLatestPendingSnapshotIsWritten() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-store-\(UUID())", isDirectory: true)
        let url = directory.appendingPathComponent("store.json")
        let writerStarted = expectation(description: "The writer starts off the main thread")
        let releaseWriter = DispatchSemaphore(value: 0)
        let writes = OSAllocatedUnfairLock(initialState: 0)
        let store = ServerStore(fileURL: url) { data, url in
            XCTAssertFalse(Thread.isMainThread)
            let count = writes.withLock { count in
                count += 1
                return count
            }
            if count == 1 {
                writerStarted.fulfill()
                guard releaseWriter.wait(timeout: .now() + 3) == .success else { return false }
            }
            return SecureFile.write(data, to: url)
        }
        defer {
            releaseWriter.signal()
            store.flushPendingSave()
            try? FileManager.default.removeItem(at: directory)
        }

        let server = ProxyConfig(name: "Stored node", proto: .trojan,
                                 address: "127.0.0.1", port: 443)
        store.addManualServer(server)
        await fulfillment(of: [writerStarted], timeout: 2)
        store.settings.showMenuBarIcon = false
        store.save()
        store.settings.closeToTray = false
        store.save()
        releaseWriter.signal()
        store.flushPendingSave()

        let reopened = ServerStore(fileURL: url)
        XCTAssertEqual(reopened.allServers, [server])
        XCTAssertFalse(reopened.settings.showMenuBarIcon)
        XCTAssertFalse(reopened.settings.closeToTray)
        XCTAssertEqual(writes.withLock { $0 }, 2)
    }
}
