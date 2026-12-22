import CryptoKit
import Foundation
import Security

/// A random key kept in the iPhone's keychain, readable only on this device once it has been
/// unlocked after a restart. Never synced to iCloud Keychain.
public struct DeviceKey: Sendable {
    public var service: String
    public var account: String
    /// A keychain group to share the key with the app's extensions; nil keeps it to the app.
    public var accessGroup: String?

    public init(service: String = "com.smanke.PasteLens.ios", account: String, accessGroup: String? = nil) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
    }

    public struct KeychainError: LocalizedError {
        public var status: OSStatus
        public var errorDescription: String? {
            "The keychain didn't answer (\((SecCopyErrorMessageString(status, nil) as String?) ?? "error") \(status))."
        }
    }

    private var query: [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecUseDataProtectionKeychain as String: true]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    /// The key, or nil when there isn't one. Throws when the keychain can't be read (before the
    /// first unlock, or without access), which is not the same as there being no key.
    public func load() throws -> SymmetricKey? {
        var query = query
        query[kSecReturnData as String] = true
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else { throw KeychainError(status: status) }
        return SymmetricKey(data: data)
    }

    public func save(_ key: SymmetricKey) throws {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete() { SecItemDelete(query as CFDictionary) }

    /// The key, made the first time it's asked for.
    public func loadOrCreate() throws -> SymmetricKey {
        if let key = try load() { return key }
        let key = SymmetricKey(size: .bits256)
        try save(key)
        return key
    }
}
