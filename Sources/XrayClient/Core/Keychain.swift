import Foundation
import Security

/// Thin wrapper over the generic-password keychain.
///
/// Everything that is a credential — subscription URLs (the path segment is the
/// bearer token), per-subscription HWIDs, and any future API token — lives here
/// rather than in `store.json`, so a file copy of Application Support does not
/// hand over the account.
///
/// All of it is kept in **one** keychain item holding a small JSON dictionary,
/// read once per launch and cached in memory. Veil is signed ad hoc, so its
/// code hash changes with every build and every release, and macOS then asks
/// for the keychain password again — with one item that is a single dialog you
/// can answer with "Always Allow", instead of one per subscription per launch.
enum Keychain {

    /// Service under which every Veil item is filed.
    static let service = "com.veil.client"

    /// Account of the item that holds every secret.
    private static let vaultAccount = "vault.v1"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var vault = makeDefaultVault()

    private static func makeDefaultVault() -> Vault {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return inMemoryVaultForTesting()
        }
        #endif
        return Vault(
            read: readVault,
            readLegacy: readLegacyItems,
            write: writeVault,
            deleteLegacy: { account in
                let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
                return status == errSecSuccess || status == errSecItemNotFound
            }
        )
    }

    #if DEBUG
    /// Replaces the backing vault during tests so `swift test` never touches or
    /// prompts on the user's real login Keychain.
    @discardableResult
    static func swapVaultForTesting(_ replacement: Vault) -> Vault {
        lock.lock()
        defer { lock.unlock() }
        let previous = vault
        vault = replacement
        return previous
    }

    static func inMemoryVaultForTesting() -> Vault {
        final class MemoryBox: @unchecked Sendable {
            var data: [String: String] = [:]
        }
        let box = MemoryBox()
        return Vault(
            read: { box.data },
            readLegacy: { [:] },
            write: { next in
                box.data = next
                return true
            },
            deleteLegacy: { _ in true }
        )
    }
    #endif

    @discardableResult
    static func set(_ value: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return vault.set(value, account: account)
    }

    static func get(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return vault.get(account: account)
    }

    @discardableResult
    static func remove(account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return vault.remove(account: account)
    }

    /// True when the keychain is actually usable. An unsigned or sandboxed-away
    /// build can fail every write; callers fall back to file storage rather
    /// than silently dropping the user's subscriptions.
    static var isAvailable: Bool {
        let probe = "__veil_probe__"
        guard set(UUID().uuidString, account: probe) else { return false }
        defer { remove(account: probe) }
        return get(account: probe) != nil
    }

    // MARK: - The vault

    struct Vault {
        private let read: () -> [String: String]?
        private let readLegacy: () -> [String: String]
        private let write: ([String: String]) -> Bool
        private let deleteLegacy: (String) -> Bool
        private var persisted: [String: String]?
        private var legacy: [String: String] = [:]

        init(read: @escaping () -> [String: String]?, readLegacy: @escaping () -> [String: String],
             write: @escaping ([String: String]) -> Bool, deleteLegacy: @escaping (String) -> Bool) {
            self.read = read
            self.readLegacy = readLegacy
            self.write = write
            self.deleteLegacy = deleteLegacy
        }

        mutating func get(account: String) -> String? {
            loadIfNeeded()
            return persisted?[account] ?? legacy[account]
        }

        mutating func set(_ value: String, account: String) -> Bool {
            loadIfNeeded()
            guard let persisted else { return false }
            if persisted[account] == value { return true }
            var values = mergedValues
            values[account] = value
            return commit(values)
        }

        mutating func remove(account: String) -> Bool {
            loadIfNeeded()
            guard let persisted else { return false }
            var values = mergedValues
            guard values.removeValue(forKey: account) != nil else { return true }
            if legacy[account] != nil, persisted[account] == nil {
                guard commit(mergedValues) else { return false }
            }
            if legacy[account] != nil {
                guard deleteLegacy(account) else { return false }
                legacy.removeValue(forKey: account)
            }
            return commit(values)
        }

        private var mergedValues: [String: String] {
            (persisted ?? [:]).merging(legacy) { current, _ in current }
        }

        private mutating func loadIfNeeded() {
            guard persisted == nil, let values = read() else { return }
            persisted = values
            legacy = readLegacy()
            if !legacy.isEmpty { _ = commit(mergedValues) }
        }

        private mutating func commit(_ values: [String: String]) -> Bool {
            guard write(values) else { return false }
            persisted = values
            // Legacy entries still provide a fallback if the vault write fails.
            legacy = legacy.filter { account, _ in !deleteLegacy(account) }
            return true
        }
    }

    private static func readVault() -> [String: String]? {
        let (status, data) = readItem(account: vaultAccount)
        if status == errSecItemNotFound { return [:] }
        guard let data else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    private static func writeVault(_ vault: [String: String]) -> Bool {
        guard let data = try? JSONEncoder().encode(vault) else { return false }

        let query = baseQuery(account: vaultAccount)
        let status = SecItemUpdate(query as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }

        var add = query
        add[kSecValueData as String] = data
        // The item is only needed while someone is using the Mac, and it must
        // never travel to another device via iCloud Keychain.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        add[kSecAttrSynchronizable as String] = false
        add[kSecAttrLabel as String] = "Veil"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// Reads the pre-vault items for migration.
    private static func readLegacyItems() -> [String: String] {
        var query = baseQuery(account: nil)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true

        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [:] }

        var found: [String: String] = [:]
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  account != vaultAccount,
                  let data = readItem(account: account).data,
                  let value = String(data: data, encoding: .utf8) else { continue }
            found[account] = value
        }
        return found
    }

    private static func readItem(account: String) -> (status: OSStatus, data: Data?) {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, status == errSecSuccess ? item as? Data : nil)
    }

    private static func baseQuery(account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }
}

/// Keychain account names used by the app, in one place so nothing collides.
enum KeychainAccount {
    /// The URL of a subscription, keyed by its stable identifier.
    static func subscriptionURL(_ id: UUID) -> String { "sub.url.\(id.uuidString)" }
    /// The HWID Veil presents to one subscription's panel.
    static func subscriptionHWID(_ id: UUID) -> String { "sub.hwid.\(id.uuidString)" }
    /// Bearer token of the old HTTP control API. Only read to delete it.
    static let legacyAPIToken = "api.token"
}
