import AppKit
import CloudKit
import CryptoKit
import PasteLensKit
import PasteLensSync
import Security

extension SyncEngine {
    /// The Mac's sync engine.
    static let shared = SyncEngine(host: MacSyncHost())
}

/// Connects the shared sync engine to the Mac app's library, settings and keychain.
@MainActor
final class MacSyncHost: SyncHost {
    private var store: ClipStore { ClipStore.shared }

    func localRecord(_ kind: SyncRecord.Kind, _ id: String) -> SyncRecord? { store.localRecord(kind, id) }
    func allRecordKeys() -> [(SyncRecord.Kind, String)] { store.allRecordKeys() }
    func applyRemote(_ record: SyncRecord) -> UUID? { store.applyRemote(record) }
    func remoteBatchApplied() { store.remoteBatchApplied() }
    func clip(_ id: UUID) -> Clipping? { store.clip(id) }
    func clippingIDs() -> [UUID] { store.db.ids(.all) }
    func content(for id: UUID) -> ClipContent? { store.content(for: id) }
    func hasContent(_ id: UUID) -> Bool { store.hasContent(id) }
    func storeContent(_ content: ClipContent, for id: UUID) { store.storeContent(content, for: id) }
    func clippingsChanged() { store.clippingsChanged() }

    func syncData(forKey key: String) -> Data? { store.db.data(forKey: key) }
    func setSyncData(_ data: Data?, forKey key: String) { try? store.db.set(data, forKey: key) }
    var defaults: UserDefaults { AppDefaults.store }

    var syncedSettingKeys: [String] { Preferences.syncedKeys }
    /// Every setting is kept, including any a newer version adds.
    func acceptsSetting(_ key: String) -> Bool { true }
    func remoteSettingsChanged() {
        Preferences.shared.reloadFromDefaults()
        #if !APPSTORE
        Preferences.shared.applyingRemote = true
        AutoUpdater.shared.reloadPolicy()
        Preferences.shared.applyingRemote = false
        #endif
    }
    var isApplyingRemoteSettings: Bool { Preferences.shared.applyingRemote }
    var syncsClippings: Bool { Preferences.shared.syncContents }
    var maxClipBytes: Int { Int(Preferences.shared.syncMaxClipMB * 1_048_576) }

    var device: SyncDeviceInfo {
        SyncDeviceInfo(id: DeviceIdentity.id, name: DeviceIdentity.name, kind: "Mac", appVersion: AppInfo.version,
                       activity: ActivityStore.shared.log)
    }
    let fetchesContentWithChanges = true
    let measuresCloudUsage = true
    func registerForRemoteNotifications() { NSApp.registerForRemoteNotifications() }
    func passphraseNeeded() { SettingsWindow.shared.show(tab: "Sync") }

    /// 1.0.x kept its keyring in iCloud Drive; read it so upgrading Macs keep their passphrase.
    func legacyKeyring() -> SyncCrypto.Keyring? {
        #if APPSTORE
        return nil
        #else
        if ProcessInfo.processInfo.environment["PASTELENS_DATA_FOLDER"] != nil { return nil } // test runs
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/PasteLens/Keyring.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? SyncMerge.decode(SyncCrypto.Keyring.self, from: data)
        #endif
    }

    func loadSyncKey() -> SymmetricKey? { Keychain.loadKey() }
    func saveSyncKey(_ key: SymmetricKey) { Keychain.saveKey(key) }
    func deleteSyncKey() { Keychain.deleteKey() }
}

/// The sync data key, kept in this Mac's login keychain.
enum Keychain {
    static let service = "com.smanke.PasteLens.sync"
    /// Test runs pointed at their own data folder keep their key apart from the real one.
    static let account: String = {
        let env = ProcessInfo.processInfo.environment
        #if DEBUG
        // An agent CLI test copy never syncs, but if anything asked, it gets a key of its own.
        if AgentSocket.isTestRun { return "data-key-agenttest" }
        #endif
        guard env["PASTELENS_DATA_FOLDER"] != nil else { return "data-key" }
        return "data-key-test" + (env["PASTELENS_DEFAULTS_SUITE"].map { "-" + $0 } ?? "")
    }()

    static func saveKey(_ key: SymmetricKey) {
        deleteKey()
        let data = key.withUnsafeBytes { Data($0) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "PasteLens sync key",
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess { NSLog("PasteLens: couldn't save the sync key (\(status))") }
    }

    static func loadKey() -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data, data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    static func deleteKey() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}
