import CryptoKit
import Foundation
import PasteLensKit

/// The device a sync engine runs on, as the others see it.
public struct SyncDeviceInfo: Sendable {
    public var id: String
    public var name: String
    /// "Mac", "iPhone" or "iPad".
    public var kind: String
    public var appVersion: String
    public var activity: ActivityLog?

    public init(id: String, name: String, kind: String, appVersion: String, activity: ActivityLog? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.appVersion = appVersion
        self.activity = activity
    }
}

/// What the sync engine needs from the app it runs in: the library, the settings, a place to
/// keep the key, and a few things only the platform can do.
@MainActor
public protocol SyncHost: AnyObject {
    // MARK: The library

    /// The local version of a record: its payload (nil when deleted) and when it last changed.
    func localRecord(_ kind: SyncRecord.Kind, _ id: String) -> SyncRecord?
    /// Every record this device would publish, for the first upload.
    func allRecordKeys() -> [(SyncRecord.Kind, String)]
    /// Applies a record if it's newer than what's here. Returns the id of a clipping whose
    /// content should be fetched now.
    func applyRemote(_ record: SyncRecord) -> UUID?
    /// A batch of remote changes was applied.
    func remoteBatchApplied()
    func clip(_ id: UUID) -> Clipping?
    func clippingIDs() -> [UUID]
    func content(for id: UUID) -> ClipContent?
    func hasContent(_ id: UUID) -> Bool
    func storeContent(_ content: ClipContent, for id: UUID)
    func clippingsChanged()

    // MARK: Bookkeeping

    /// Sync's own data (change token, outbox, record versions), kept beside the library.
    func syncData(forKey key: String) -> Data?
    func setSyncData(_ data: Data?, forKey key: String)
    /// Where the synced settings and sync's on/off switch live.
    var defaults: UserDefaults { get }

    // MARK: Settings

    /// The settings this device publishes when sync is first turned on.
    var syncedSettingKeys: [String] { get }
    /// Whether a setting from another device means anything here. One that doesn't is left
    /// alone in iCloud, so it keeps syncing between the devices that use it.
    func acceptsSetting(_ key: String) -> Bool
    /// Settings values arrived in `defaults`.
    func remoteSettingsChanged()
    /// True while values from another device are being applied, so they aren't sent back.
    var isApplyingRemoteSettings: Bool { get }
    var syncsClippings: Bool { get }
    /// Clippings over this many bytes stay on this device; 0 means no limit.
    var maxClipBytes: Int { get }

    // MARK: Device and platform

    var device: SyncDeviceInfo { get }
    /// Macs take every clipping's bytes with the changes. A phone leaves them in iCloud until
    /// they're wanted (see `SyncEngine.fetchContent`).
    var fetchesContentWithChanges: Bool { get }
    /// Whether to work out how much iCloud storage sync uses, which needs every clipping's bytes.
    var measuresCloudUsage: Bool { get }
    func registerForRemoteNotifications()
    /// Sync is on but waiting for the passphrase.
    func passphraseNeeded()
    /// A keyring from before CloudKit sync, if this device has one.
    func legacyKeyring() -> SyncCrypto.Keyring?
    func loadSyncKey() -> SymmetricKey?
    func saveSyncKey(_ key: SymmetricKey)
    func deleteSyncKey()
}
