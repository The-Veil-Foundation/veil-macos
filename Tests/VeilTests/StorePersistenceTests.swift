import os

import XCTest
@testable import Veil

final class StorePersistenceTests: XCTestCase {
    @MainActor
    func testSubscriptionRemovalRechecksActiveServerAndGroupAtConfirmation() throws {
        let previous = Keychain.swapVaultForTesting(Keychain.inMemoryVaultForTesting())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ServerStore(fileURL: directory.appendingPathComponent("store.json"))
        defer {
            store.flushPendingSave()
            _ = Keychain.swapVaultForTesting(previous)
            try? FileManager.default.removeItem(at: directory)
        }
        let node = ProxyConfig(name: "Alpha", proto: .vless, address: "node.example", port: 443)
        let group = ServerGroup(name: "Fastest", kind: .urltest, memberIDs: [node.id])
        let id = try XCTUnwrap(store.addOrUpdateSubscription(name: "Panel", url: "https://panel.example/sub",
                                                            servers: [node], groups: [group],
                                                            metadata: .init(), format: .links))
        store.select(group.id)
        store.setChainEntry(node.id)
        store.annotate(node.id) { $0.tags = ["Pinned"] }
        XCTAssertTrue(store.canRemoveSubscription(id: id, protecting: []))
        // A connection started after the menu opened.
        for active in [node.id, group.id] {
            XCTAssertFalse(store.canRemoveSubscription(id: id, protecting: [active]))
            store.removeSubscription(id: id, protecting: [active])
            XCTAssertEqual(store.subscriptions.first?.id, id)
            XCTAssertEqual(store.selectedServerID, group.id)
            XCTAssertEqual(store.annotation(for: node.id).tags, ["Pinned"])
        }
        store.removeSubscription(id: id, protecting: [])
        XCTAssertTrue(store.subscriptions.isEmpty)
        XCTAssertNil(store.selectedServerID)
        XCTAssertNil(store.settings.lastSelectedServerID)
        XCTAssertNil(store.settings.chainEntryServerID)
        XCTAssertNil(store.settings.nodeAnnotations[node.id])
        XCTAssertFalse(store.canRemoveSubscription(id: id, protecting: []))

        store.addManualServer(node)
        let manual = try XCTUnwrap(store.subscriptions.first?.id)
        store.removeSubscription(id: manual, protecting: [])
        XCTAssertEqual(store.allServers.first?.id, node.id)
    }

    @MainActor
    func testUndoAndRedoManualDeletionPreserveSelectionOrderAndLaterEdits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ServerStore(fileURL: directory.appendingPathComponent("store.json"))
        defer {
            store.flushPendingSave()
            try? FileManager.default.removeItem(at: directory)
        }
        let nodes = ["A", "B", "C", "D"].map {
            ProxyConfig(name: $0, proto: .trojan, address: "node.example", port: 443)
        }
        store.addManualServers(Array(nodes.prefix(3)))
        store.select(nodes[2].id)
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        store.deleteManualServers(ids: [nodes[0].id, nodes[2].id], undoManager: undo, action: "Delete")
        undo.endUndoGrouping()
        XCTAssertNil(store.selectedServerID)
        XCTAssertNil(store.settings.lastSelectedServerID)
        store.addManualServer(nodes[3])
        undo.undo()
        XCTAssertEqual(store.allServers, nodes)
        XCTAssertEqual(store.selectedServerID, nodes[2].id)
        XCTAssertEqual(store.settings.lastSelectedServerID, nodes[2].id)
        undo.redo()
        XCTAssertEqual(store.allServers, [nodes[1], nodes[3]])
    }

    @MainActor
    func testStaleRefreshCannotReviveOrReplaceSubscription() throws {
        let previousVault = Keychain.swapVaultForTesting(Keychain.inMemoryVaultForTesting())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ServerStore(fileURL: directory.appendingPathComponent("store.json"))
        let url = "https://panel.example/test"
        defer {
            for sub in store.subscriptions { store.removeSubscription(id: sub.id) }
            store.flushPendingSave()
            _ = Keychain.swapVaultForTesting(previousVault)
            try? FileManager.default.removeItem(at: directory)
        }
        func add(_ name: String, updating id: UUID? = nil) -> UUID? {
            store.addOrUpdateSubscription(name: name, url: url, servers: [], metadata: .init(),
                                          format: .links, updating: id)
        }
        let id = try XCTUnwrap(add("First"))
        let older = try XCTUnwrap(store.beginRefresh(id: id, url: url))
        let newer = try XCTUnwrap(store.beginRefresh(id: id, url: url))
        store.finishRefresh(older, id: id)
        XCTAssertFalse(store.isCurrentRefresh(older, id: id, url: url))
        XCTAssertTrue(store.isCurrentRefresh(newer, id: id, url: url))
        store.removeSubscription(id: id)
        XCTAssertNil(add("Stale", updating: id))
        let newID = try XCTUnwrap(add("Second"))
        XCTAssertNotEqual(id, newID)
        XCTAssertNil(add("Stale", updating: id))
        XCTAssertFalse(store.isCurrentRefresh(newer, id: id, url: url))
        XCTAssertEqual(store.subscriptions.map(\.name), ["Second"])
        store.mutateSubscription(id: newID) { $0.url = "https://panel.example/other" }
        XCTAssertNil(add("Stale", updating: newID))
    }

    func testSubscriptionDeviceIDChoiceHonorsPanelAndGlobalPreferences() {
        var sub = Subscription(name: "Panel", url: "https://panel.example/sub")
        XCTAssertFalse(sub.sendsDeviceID(global: false))
        XCTAssertTrue(sub.sendsDeviceID(global: true))
        sub.sendHWID = false
        XCTAssertFalse(sub.sendsDeviceID(global: true))
        sub.sendHWID = true
        XCTAssertTrue(sub.sendsDeviceID(global: false))
        sub.hwidStatus = .notSupported
        XCTAssertFalse(sub.sendsDeviceID(global: true))
    }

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

    @MainActor
    func testResetSettingsKeepsServersSelectionAndAnnotations() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-reset-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("store.json")
        let store = ServerStore(fileURL: url)
        let server = ProxyConfig(name: "Kept", proto: .trojan, address: "127.0.0.1", port: 443)
        store.addManualServer(server)
        store.select(server.id)
        store.settings.nodeAnnotations[server.id] = NodeAnnotation(nameOverride: "My Node")
        store.settings.socksPort = 12345
        store.settings.notifyOnConnect = false
        store.settings.userAgentOverride = "Custom/1.0"
        store.settings.applyExperienceMode(.advanced)
        store.save()

        store.resetSettings()
        store.flushPendingSave()

        let reopened = ServerStore(fileURL: url)
        XCTAssertEqual(reopened.allServers, [server])
        XCTAssertEqual(reopened.selectedServerID, server.id)
        XCTAssertEqual(reopened.settings.nodeAnnotations[server.id]?.nameOverride, "My Node")
        XCTAssertEqual(reopened.settings.socksPort, 10808)
        XCTAssertTrue(reopened.settings.notifyOnConnect)
        XCTAssertEqual(reopened.settings.experienceMode, .simple)
        XCTAssertFalse(reopened.settings.showSourcesTab)
        XCTAssertEqual(reopened.settings.userAgentOverride, "")
    }
}
