import XCTest
@testable import XrayClient

/// Annotations live in `store.json` with the rest of the settings, and that
/// file is read by builds older and newer than the one that wrote it.
final class NodeAnnotationStoreTests: XCTestCase {

    func testAnnotationsSurviveASaveAndLoad() throws {
        let id = UUID()
        var settings = AppSettings()
        settings.nodeAnnotations[id] = NodeAnnotation(tags: ["work"], pinned: true,
                                                      nameOverride: "Home", sortIndex: 3)
        settings.listGrouping = .country

        let data = try JSONEncoder().encode(settings)
        let loaded = try JSONDecoder().decode(AppSettings.self, from: data)

        XCTAssertEqual(loaded.nodeAnnotations[id]?.tags, ["work"])
        XCTAssertEqual(loaded.nodeAnnotations[id]?.nameOverride, "Home")
        XCTAssertEqual(loaded.nodeAnnotations[id]?.sortIndex, 3)
        XCTAssertEqual(loaded.listGrouping, .country)
    }

    func testAStoreFromAnOlderBuildLoadsWithTodaysBehaviour() throws {
        let data = Data("{}".utf8)
        let loaded = try JSONDecoder().decode(AppSettings.self, from: data)

        XCTAssertTrue(loaded.nodeAnnotations.isEmpty)
        XCTAssertEqual(loaded.listGrouping, .subscription)
        XCTAssertFalse(loaded.showHiddenNodes)
    }

    func testAPartiallyWrittenAnnotationStillLoads() throws {
        let data = Data(#"{"tags":["work"]}"#.utf8)
        let annotation = try JSONDecoder().decode(NodeAnnotation.self, from: data)

        XCTAssertEqual(annotation.tags, ["work"])
        XCTAssertFalse(annotation.pinned)
        XCTAssertNil(annotation.sortIndex)
        XCTAssertNil(annotation.exitCountry)
    }

    @MainActor
    func testBatchExitCountriesPersistAcrossReloadAndDriveFiltersAndAutoGroups() throws {
        let previousVault = Keychain.swapVaultForTesting(Keychain.inMemoryVaultForTesting())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fileURL = directory.appendingPathComponent("store.json")
        defer {
            _ = Keychain.swapVaultForTesting(previousVault)
            try? FileManager.default.removeItem(at: directory)
        }

        let store = ServerStore(fileURL: fileURL)
        store.settings.autoTags = false
        let nodeA = ProxyConfig(name: "Server Alpha", proto: .vless, address: "alpha.example", port: 443)
        let nodeB = ProxyConfig(name: "Server Beta", proto: .vless, address: "beta.example", port: 443)
        store.addOrUpdateSubscription(
            name: "Sub",
            url: "https://sub.example/list",
            servers: [nodeA, nodeB],
            metadata: SubscriptionMetadata(),
            format: .links
        )

        var query = GroupQuery()
        query.countries = ["NL"]
        var autoGroup = ServerGroup(name: "NL Auto", kind: .urltest)
        autoGroup.query = query
        store.settings.serverGroups = [autoGroup]

        // Record batch exit countries including lowercase, whitespace, invalid code, and unknown id.
        store.recordExitCountries([
            nodeA.id: " nl ",
            nodeB.id: "de",
            UUID(): "US"
        ])
        store.recordExitCountry("invalid", for: nodeA)

        XCTAssertEqual(store.exitCountries, [nodeA.id: "NL", nodeB.id: "DE"])
        // Even with autoTags off, detected exit countries appear in filterCountries.
        XCTAssertEqual(Set(store.filterCountries), ["DE", "NL"])
        // Auto-group country queries match detected exitCountry when the name has no country.
        XCTAssertEqual(store.settings.serverGroups.first?.memberIDs, [nodeA.id])
        store.flushPendingSave()

        // Reload from disk and confirm persistence.
        let reloaded = ServerStore(fileURL: fileURL)
        defer { reloaded.flushPendingSave() }
        XCTAssertEqual(reloaded.exitCountries, [nodeA.id: "NL", nodeB.id: "DE"])
        XCTAssertEqual(Set(reloaded.filterCountries), ["DE", "NL"])

        // Editing a node's endpoint clears its stale cached exitCountry.
        var moved = nodeA
        moved.address = "moved.example"
        reloaded.replaceServer(moved)
        XCTAssertNil(reloaded.exitCountries[nodeA.id])
        XCTAssertEqual(reloaded.exitCountries[nodeB.id], "DE")
    }
}
