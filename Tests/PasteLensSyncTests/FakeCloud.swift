import CloudKit
import CryptoKit
import Foundation
import PasteLensKit
@testable import PasteLensSync

/// An in-memory iCloud for one account. Each device talks to it through its own `FakeCloud`.
final class FakeServer: @unchecked Sendable {
    struct Stored { var record: CKRecord; var asset: Data?; var version: Int }
    let lock = NSLock()
    var zones: Set<String> = []
    var records: [CKRecord.ID: Stored] = [:]
    /// Every change in order, so a token is a place in this list.
    var log: [(id: CKRecord.ID, deleted: Bool)] = []
    var version = 0


    func names(_ prefix: String) -> [String] { lock.withLock { records.keys.map(\.recordName).filter { $0.hasPrefix(prefix) } } }

    /// What an Item record says, opened with the sync key.
    func item(_ kind: SyncRecord.Kind, _ id: String, key: SymmetricKey) throws -> SyncRecord? {
        let data = lock.withLock { records.first { $0.key.recordName == SyncEngine.itemName(kind, id) }?.value.record["data"] as? Data }
        return try data.map { try SyncMerge.decode(SyncRecord.self, from: SyncCrypto.open($0, using: key)) }
    }
    func deletedItems(key: SymmetricKey) throws -> [String] {
        try lock.withLock { records.values.map(\.record) }.filter { $0.recordType == "Item" }.compactMap { record in
            let item = try SyncMerge.decode(SyncRecord.self, from: SyncCrypto.open(record["data"] as! Data, using: key))
            return item.deleted ? item.key : nil
        }
    }
}

final class FakeCloud: SyncCloud, @unchecked Sendable {
    let server: FakeServer
    /// The version of each record this device last saw, standing in for CloudKit's change tags.
    private var seen: [CKRecord.ID: Int] = [:]
    var offline = false
    var assetDownloads = 0
    init(_ server: FakeServer) { self.server = server }

    private func check(_ zone: CKRecordZone.ID) throws {
        if offline { throw CKError(.networkUnavailable) }
        if !server.zones.contains(zone.zoneName) { throw CKError(.zoneNotFound) }
    }

    private func deliver(_ stored: FakeServer.Stored, keys: [String]?) -> CKRecord {
        let copy = stored.record.copy() as! CKRecord
        if let keys { for key in copy.allKeys() where !keys.contains(key) { copy[key] = nil } }
        if let asset = stored.asset, keys?.contains("asset") ?? true {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try! asset.write(to: file)
            copy["asset"] = CKAsset(fileURL: file)
            assetDownloads += 1
        }
        seen[stored.record.recordID] = stored.version
        return copy
    }

    func accountStatus() async throws -> CKAccountStatus { .available }
    func createZone(_ id: CKRecordZone.ID) async throws { server.lock.withLock { _ = server.zones.insert(id.zoneName) } }
    func deleteZone(_ id: CKRecordZone.ID) async throws {
        server.lock.withLock { server.zones.remove(id.zoneName); server.records = [:]; server.log = [] }
    }
    func subscribe(to zone: CKRecordZone.ID, id: String) async throws {}

    func changes(in zone: CKRecordZone.ID, since token: Data?, desiredKeys: [String]?) async throws -> SyncCloudChanges {
        try server.lock.withLock {
            try check(zone)
            let start = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
            // Small pages, so paging is tested too.
            let end = min(start + 40, server.log.count)
            var changed: [CKRecord] = [], deleted: [CKRecord.ID] = [], done: Set<CKRecord.ID> = []
            for entry in server.log[start..<end] where done.insert(entry.id).inserted {
                if let stored = server.records[entry.id] { changed.append(deliver(stored, keys: desiredKeys)) } else { deleted.append(entry.id) }
            }
            return SyncCloudChanges(changed: changed, deleted: deleted, token: Data("\(end)".utf8), moreComing: end < server.log.count)
        }
    }

    func record(for id: CKRecord.ID) async throws -> CKRecord {
        try server.lock.withLock {
            try check(id.zoneID)
            guard let stored = server.records[id] else { throw CKError(.unknownItem) }
            return deliver(stored, keys: nil)
        }
    }

    func records(for ids: [CKRecord.ID]) async throws -> [CKRecord.ID: Result<CKRecord, Error>] {
        try server.lock.withLock {
            if offline { throw CKError(.networkUnavailable) }
            return Dictionary(uniqueKeysWithValues: ids.map { id in
                (id, server.records[id].map { .success(deliver($0, keys: nil)) } ?? .failure(CKError(.unknownItem)))
            })
        }
    }

    func modify(saving: [CKRecord], deleting: [CKRecord.ID], savePolicy: CKModifyRecordsOperation.RecordSavePolicy,
                atomically: Bool) async throws -> (saved: [CKRecord.ID: Result<CKRecord, Error>], deleted: [CKRecord.ID: Result<Void, Error>]) {
        try server.lock.withLock {
            if let zone = (saving.first?.recordID ?? deleting.first)?.zoneID { try check(zone) }
            var saved: [CKRecord.ID: Result<CKRecord, Error>] = [:]
            for record in saving {
                let id = record.recordID
                if let current = server.records[id], savePolicy == .ifServerRecordUnchanged, seen[id] != current.version {
                    saved[id] = .failure(NSError(domain: CKErrorDomain, code: CKError.serverRecordChanged.rawValue,
                                                 userInfo: [CKRecordChangedErrorServerRecordKey: deliver(current, keys: nil)]))
                    continue
                }
                let copy = record.copy() as! CKRecord
                // Like CloudKit, a record saved without its asset loaded keeps the one it has.
                let asset = (record["asset"] as? CKAsset)?.fileURL.flatMap { try? Data(contentsOf: $0) } ?? server.records[id]?.asset
                copy["asset"] = nil
                server.version += 1
                server.records[id] = .init(record: copy, asset: asset, version: server.version)
                server.log.append((id, false))
                seen[id] = server.version
                saved[id] = .success(copy.copy() as! CKRecord)
            }
            for id in deleting where server.records.removeValue(forKey: id) != nil { server.log.append((id, true)) }
            return (saved, Dictionary(uniqueKeysWithValues: deleting.map { ($0, .success(())) }))
        }
    }
}

/// A Mac, cut down to what sync sees of it.
@MainActor
final class TestMac: SyncHost {
    var library = Library()
    var clips: [UUID: Clipping] = [:]
    var contents: [UUID: ClipContent] = [:]
    var tombstones: [String: Date] = [:]
    var bookkeeping: [String: Data] = [:]
    var key: SymmetricKey?
    var syncedSettingKeys = ["history.maxDays", "hotkey.quickPaste", "privacy.detectSensitive"]
    let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
    let cloud: FakeCloud
    private(set) var sync: SyncEngine!

    init(_ server: FakeServer) {
        cloud = FakeCloud(server)
        library.filters = DefaultContent.filters()
        library.pastebins = DefaultContent.pastebins()
        sync = SyncEngine(host: self, cloud: cloud, zoneName: "Test")
    }

    @discardableResult
    func copy(_ content: ClipContent, daysAgo: Double = 0, change: (inout Clipping) -> Void = { _ in }) -> Clipping {
        var clip = ClipBuilder.make(from: content, source: (nil, "Safari"), origin: "mac", now: Date().addingTimeInterval(-daysAgo * 86_400))
        change(&clip)
        clips[clip.id] = clip
        contents[clip.id] = content
        sync.mark(.clipping, clip.id.uuidString)
        return clip
    }
    func syncNow() async { await sync.flush(); await sync.fetchChanges(); await sync.flush() }

    func localRecord(_ kind: SyncRecord.Kind, _ id: String) -> SyncRecord? {
        if let date = tombstones["\(kind.rawValue):\(id)"] { return SyncRecord(kind: kind, id: id, updatedAt: date, deleted: true) }
        let uuid = UUID(uuidString: id)
        switch kind {
        case .clipping: return clips[uuid!].map { SyncRecord(kind: kind, id: id, updatedAt: $0.updatedAt, payload: try! SyncMerge.encode($0)) }
        case .filter: return library.filters.first { $0.id == uuid }.map { SyncRecord(kind: kind, id: id, updatedAt: $0.updatedAt, payload: try! SyncMerge.encode($0)) }
        case .pastebin: return library.pastebins.first { $0.id == uuid }.map { SyncRecord(kind: kind, id: id, updatedAt: $0.updatedAt, payload: try! SyncMerge.encode($0)) }
        default: return nil
        }
    }
    func allRecordKeys() -> [(SyncRecord.Kind, String)] {
        clips.keys.map { (.clipping, $0.uuidString) } + library.filters.map { (.filter, $0.id.uuidString) } + library.pastebins.map { (.pastebin, $0.id.uuidString) }
            + tombstones.keys.map { let p = $0.split(separator: ":"); return (SyncRecord.Kind(rawValue: String(p[0]))!, String(p[1])) }
    }
    func applyRemote(_ record: SyncRecord) -> UUID? {
        if let local = localRecord(record.kind, record.id), record.updatedAt <= local.updatedAt { return nil }
        let uuid = UUID(uuidString: record.id)!
        if record.deleted {
            tombstones[record.key] = record.updatedAt
            clips[uuid] = nil
            contents[uuid] = nil
            library.filters.removeAll { $0.id == uuid }
            library.pastebins.removeAll { $0.id == uuid }
            return nil
        }
        tombstones[record.key] = nil
        switch record.kind {
        case .clipping: clips[uuid] = try! SyncMerge.decode(Clipping.self, from: record.payload!); return contents[uuid] == nil ? uuid : nil
        case .filter:
            library.filters.removeAll { $0.id == uuid }
            library.filters.append(try! SyncMerge.decode(Filter.self, from: record.payload!))
        case .pastebin:
            library.pastebins.removeAll { $0.id == uuid }
            library.pastebins.append(try! SyncMerge.decode(Pastebin.self, from: record.payload!))
        default: break
        }
        return nil
    }
    func remoteBatchApplied() {}
    func clip(_ id: UUID) -> Clipping? { clips[id] }
    func clippingIDs() -> [UUID] { Array(clips.keys) }
    func content(for id: UUID) -> ClipContent? { contents[id] }
    func hasContent(_ id: UUID) -> Bool { contents[id] != nil }
    func storeContent(_ content: ClipContent, for id: UUID) { contents[id] = content }
    func clippingsChanged() {}
    func syncData(forKey key: String) -> Data? { bookkeeping[key] }
    func setSyncData(_ data: Data?, forKey key: String) { bookkeeping[key] = data }
    func acceptsSetting(_ key: String) -> Bool { true }
    func remoteSettingsChanged() {}
    var isApplyingRemoteSettings: Bool { false }
    var syncsClippings: Bool { true }
    var maxClipBytes: Int { 0 }
    var device: SyncDeviceInfo { SyncDeviceInfo(id: "mac", name: "Test Mac", kind: "Mac", appVersion: "1") }
    var fetchesContentWithChanges: Bool { true }
    var measuresCloudUsage: Bool { true }
    func registerForRemoteNotifications() {}
    func passphraseNeeded() {}
    func legacyKeyring() -> SyncCrypto.Keyring? { nil }
    func loadSyncKey() -> SymmetricKey? { key }
    func saveSyncKey(_ key: SymmetricKey) { self.key = key }
    func deleteSyncKey() { key = nil }
}

@MainActor
final class TestKeys: SyncKeyStore {
    var key: SymmetricKey?
    func load() -> SymmetricKey? { key }
    func save(_ key: SymmetricKey) { self.key = key }
    func delete() { key = nil }
}

@MainActor
final class TestPhone: PhonePlatform {
    var device = SyncDeviceInfo(id: "", name: "Test iPhone", kind: "iPhone", appVersion: "1")
    var isOnCellular = false
    func imageSize(_ content: ClipContent) -> (Int, Int)? { nil }
    func registerForRemoteNotifications() {}
    func passphraseNeeded() {}

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phone-\(UUID().uuidString)")
    let storeKey = SymmetricKey(size: .bits256)
    let keys = TestKeys()
    let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
    let cloud: FakeCloud
    let shared: SharedContainer
    private(set) var library: PhoneLibrary!

    init(_ server: FakeServer) throws {
        cloud = FakeCloud(server)
        shared = SharedContainer(folder: folder.appendingPathComponent("Group"), key: SymmetricKey(size: .bits256))
        try FileManager.default.createDirectory(at: shared.folder, withIntermediateDirectories: true)
        try reopen()
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func reopen(key: SymmetricKey? = nil) throws {
        library = PhoneLibrary(try PhoneLibrary.open(folder: folder.appendingPathComponent("Vault"), key: key ?? storeKey),
                               defaults: defaults, shared: shared, syncKey: keys, platform: self, cloud: cloud)
    }
    func syncNow() async { await library.sync.flush(); await library.sync.fetchChanges(); await library.sync.flush() }
}
