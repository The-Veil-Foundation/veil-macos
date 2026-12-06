import XCTest
@testable import XrayClient

final class KeychainVaultTests: XCTestCase {
    func testFailedWriteCanNeverBeReportedAsSavedOnRetry() {
        var allowWrite = false
        var disk: [String: String] = [:]
        var vault = Keychain.Vault(
            read: { disk }, readLegacy: { [:] },
            write: { values in
                guard allowWrite else { return false }
                disk = values
                return true
            },
            deleteLegacy: { _ in true }
        )

        XCTAssertFalse(vault.set("subscription", account: "url"))
        XCTAssertFalse(vault.set("subscription", account: "url"))
        XCTAssertNil(vault.get(account: "url"))
        XCTAssertNil(disk["url"])

        allowWrite = true
        XCTAssertTrue(vault.set("subscription", account: "url"))
        XCTAssertEqual(disk["url"], "subscription")
    }

    func testFailedLegacyMigrationLeavesOldItemsReadableUntilWriteSucceeds() {
        var allowWrite = false
        var disk: [String: String] = [:]
        var legacy = ["old": "legacy value"]
        var vault = Keychain.Vault(
            read: { disk }, readLegacy: { legacy },
            write: { values in
                guard allowWrite else { return false }
                disk = values
                return true
            },
            deleteLegacy: { legacy.removeValue(forKey: $0) != nil }
        )

        XCTAssertEqual(vault.get(account: "old"), "legacy value")
        XCTAssertFalse(vault.set("legacy value", account: "old"))
        XCTAssertNotNil(legacy["old"])

        allowWrite = true
        XCTAssertTrue(vault.set("new value", account: "new"))
        XCTAssertEqual(disk, ["old": "legacy value", "new": "new value"])
        XCTAssertTrue(legacy.isEmpty)
    }

    func testFailedRemoveKeepsThePersistedValueReadable() {
        var vault = Keychain.Vault(
            read: { ["old": "saved value"] }, readLegacy: { [:] },
            write: { _ in false }, deleteLegacy: { _ in true }
        )
        XCTAssertFalse(vault.remove(account: "old"))
        XCTAssertEqual(vault.get(account: "old"), "saved value")
    }

    func testFailedReadDoesNotOverwriteExistingSecrets() {
        var allowRead = false
        var disk = ["old": "saved value"]
        var vault = Keychain.Vault(
            read: { allowRead ? disk : nil }, readLegacy: { [:] },
            write: { disk = $0; return true }, deleteLegacy: { _ in true }
        )

        XCTAssertFalse(vault.set("new value", account: "new"))
        XCTAssertEqual(disk, ["old": "saved value"])

        allowRead = true
        XCTAssertTrue(vault.set("new value", account: "new"))
        XCTAssertEqual(disk, ["old": "saved value", "new": "new value"])
    }
}
