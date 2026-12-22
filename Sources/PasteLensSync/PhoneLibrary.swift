import CryptoKit
import Foundation
import Observation
import PasteLensKit

/// The iPhone and iPad app's library: a window onto the history your Macs collect.
///
/// Everything on disk is sealed (`SealedVault`). It's opened into an in-memory `ClipDatabase`
/// when the app starts, so lists and search work as they do on the Mac without any clipping
/// being written as plaintext.
///
/// The phone keeps only the last while of History (30 days unless changed), plus everything
/// pinned or in a pastebin. Making room never writes a deletion, since that would delete the
/// clipping on every Mac; only `delete` does, when someone asks for it.
@Observable
@MainActor
public final class PhoneLibrary {
    public enum Scope: Hashable, Sendable {
        case history, pinned, all
        case pastebin(UUID)
        case smart(UUID)
    }

    /// Settings only the phone has. The synced ones it shares with Macs keep the Mac's names.
    public enum SettingKey {
        public static let historyDays = "phone.historyDays"
        public static let imagesOnCellular = "phone.imagesOnCellular"
        public static let detectSecrets = "privacy.detectSensitive"
        public static let secretMinutes = "privacy.sensitiveMinutes"
        public static let maxClipMB = "sync.maxClipMB"
        /// The synced settings that mean something here. The rest (shortcuts, Dock, menu bar,
        /// updates) are left alone in iCloud for the Macs.
        public static let synced = [detectSecrets, secretMinutes, maxClipMB]
        public static let defaults: [String: Any] = [historyDays: 30, imagesOnCellular: false, detectSecrets: true, secretMinutes: 2, maxClipMB: 25.0]
    }

    public private(set) var library = Library()
    /// Bumped on every change, so views know to read again.
    public private(set) var revision = 0
    /// The sync engine, set right after the library opens.
    @ObservationIgnored public private(set) var sync: SyncEngine!

    @ObservationIgnored public let defaults: UserDefaults
    @ObservationIgnored let db: ClipDatabase
    @ObservationIgnored private let vault: SealedVault
    @ObservationIgnored private let shared: SharedContainer?
    @ObservationIgnored private let syncKey: any SyncKeyStore
    @ObservationIgnored private let platform: any PhonePlatform
    @ObservationIgnored private let deviceID: String
    @ObservationIgnored private var contentCache: [UUID: ClipContent] = [:]
    @ObservationIgnored private var cacheOrder: [UUID] = []
    @ObservationIgnored private var snapshotScheduled = false
    @ObservationIgnored private var libraryUnsaved = false

    // MARK: Opening

    /// What reading the vault produces, made off the main thread.
    public struct Opened: Sendable {
        let vault: SealedVault
        let db: ClipDatabase
        let library: Library
        let deviceID: String
        /// The vault was sealed with a key this device doesn't have, so it starts empty.
        public let startedOver: Bool
    }

    public nonisolated static func open(folder: URL, key: SymmetricKey) throws -> Opened {
        let vault = try SealedVault(folder: folder, key: key)
        let db = try ClipDatabase.inMemory()
        try db.upsert(vault.rows(prefix: "clip/").compactMap { try? SyncMerge.decode(Clipping.self, from: $0.data) })
        try db.transaction {
            for (name, data) in vault.rows(prefix: "tomb/") {
                if let date = try? SyncMerge.decode(Date.self, from: data) { try db.setTombstone(name, at: date) }
            }
        }
        var library = vault.data(for: "library").flatMap { try? SyncMerge.decode(Library.self, from: $0) } ?? Library()
        if !library.seededDefaults {
            library.filters = DefaultContent.filters()
            library.snippets = DefaultContent.snippets()
            library.pastebins = DefaultContent.pastebins()
            library.smartPastebins = SmartPastebin.defaults
            library.seededDefaults = true
            vault.set(try SyncMerge.encode(library), for: "library")
        } else {
            // Filters added in an update, unless they were deleted here or on another device.
            let have = Set(library.filters.map(\.id))
            library.filters += DefaultContent.filters().filter { !have.contains($0.id) && db.tombstone("filter:\($0.id.uuidString)") == nil }
        }
        // The id comes from this device's own key, so a phone restored from a backup is a new device.
        let id = String(SyncCrypto.keyID(for: key).prefix(16))
        return Opened(vault: vault, db: db, library: library, deviceID: id, startedOver: vault.startedOver)
    }

    public init(_ opened: Opened, defaults: UserDefaults, shared: SharedContainer?, syncKey: any SyncKeyStore,
                platform: any PhonePlatform, cloud: (any SyncCloud)? = nil) {
        vault = opened.vault
        db = opened.db
        library = opened.library
        deviceID = opened.deviceID
        self.defaults = defaults
        self.shared = shared
        self.syncKey = syncKey
        self.platform = platform
        defaults.register(defaults: SettingKey.defaults)
        if opened.startedOver { for key in ["ck.zoneReady", "ck.subscribed", "sync.stamps"] { defaults.removeObject(forKey: key) } }
        sync = cloud.map { SyncEngine(host: self, cloud: $0, zoneName: "Test") } ?? SyncEngine(host: self)
    }

    /// Housekeeping when the app starts or comes to the front.
    public func refresh() {
        importInbox()
        trim()
        scheduleSnapshot()
    }

    // MARK: Settings
    // Each reads `revision` so views showing a setting notice when it changes, here or by sync.

    /// Days of History the phone keeps; 0 keeps everything.
    public var historyDays: Int {
        get { _ = revision; return defaults.integer(forKey: SettingKey.historyDays) }
        set {
            let old = historyDays
            defaults.set(newValue, forKey: SettingKey.historyDays)
            let wider = newValue == 0 ? old != 0 : old != 0 && newValue > old
            // Older clippings were passed over before, so every record has to come down again.
            if wider { sync.fetchEverythingAgain() } else { trim() }
            changed()
        }
    }

    public var imagesOnCellular: Bool {
        get { _ = revision; return defaults.bool(forKey: SettingKey.imagesOnCellular) }
        set { defaults.set(newValue, forKey: SettingKey.imagesOnCellular); changed() }
    }

    public var detectSecrets: Bool {
        get { _ = revision; return defaults.bool(forKey: SettingKey.detectSecrets) }
        set { defaults.set(newValue, forKey: SettingKey.detectSecrets); sync.settingChanged(SettingKey.detectSecrets); changed() }
    }

    public var secretMinutes: Int {
        get { _ = revision; return max(defaults.integer(forKey: SettingKey.secretMinutes), 1) }
        set { defaults.set(newValue, forKey: SettingKey.secretMinutes); sync.settingChanged(SettingKey.secretMinutes); changed() }
    }

    public var sizeOnDisk: Int { vault.sizeOnDisk }

    // MARK: Looking things up

    public func clip(_ id: UUID) -> Clipping? { db.clip(id) }

    public func count(_ scope: Scope) -> Int {
        switch scope {
        case .history: db.count(.history)
        case .pinned: db.count(.pinned)
        case .all: db.totalCount
        case .pastebin(let id): db.count(.pastebin(id))
        case .smart(let id): smart(id).map { db.find("", matching: $0, limit: .max / 2).total } ?? 0
        }
    }

    public func search(_ query: String, in scope: Scope, limit: Int = 200) -> ClipDatabase.SearchResult {
        let query = query.trimmingCharacters(in: .whitespaces)
        switch scope {
        case .history: return db.find(query, in: .history, limit: limit)
        case .pinned: return db.find(query, in: .pinned, limit: limit)
        case .all: return db.find(query, in: .all, limit: limit)
        case .pastebin(let id): return db.find(query, in: .pastebin(id), limit: limit)
        case .smart(let id):
            guard let smart = smart(id) else { return ClipDatabase.SearchResult(clips: [], total: 0, exact: true, capped: false) }
            return db.find(query, matching: smart, limit: limit)
        }
    }

    private func smart(_ id: UUID) -> SmartPastebin? { library.smartPastebins.first { $0.id == id } }

    // MARK: Content

    public func content(for id: UUID) -> ClipContent? {
        if let cached = contentCache[id] { return cached }
        guard let data = vault.fileData(for: id), let content = try? PropertyListDecoder().decode(ClipContent.self, from: data) else { return nil }
        remember(content, for: id)
        return content
    }

    public func hasContent(_ id: UUID) -> Bool { contentCache[id] != nil || vault.hasFile(id) }

    public func storeContent(_ content: ClipContent, for id: UUID) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        if let data = try? encoder.encode(content) { vault.storeFile(data, for: id) }
        remember(content, for: id)
        if let clip = clip(id), clip.kind != .image { scheduleSnapshot() }
    }

    private func remember(_ content: ClipContent, for id: UUID) {
        contentCache[id] = content
        cacheOrder.removeAll { $0 == id }
        cacheOrder.append(id)
        if cacheOrder.count > 30 { contentCache[cacheOrder.removeFirst()] = nil }
    }

    /// Lets go of clippings held in memory, when iOS asks for room.
    public func forgetCache() {
        contentCache = [:]
        cacheOrder = []
    }

    /// The whole text of a clipping, when it's here: short text travels with the clipping's
    /// details, longer text needs its content.
    public func localText(of clip: Clipping) -> String? {
        if let text = content(for: clip.id)?.plainText { return text }
        guard clip.kind != .image, clip.textLength <= ClipBuilder.previewLimit, !clip.previewText.isEmpty else { return nil }
        return clip.previewText
    }

    /// A clipping's content, brought down from iCloud if it isn't here yet.
    public func fetchedContent(for id: UUID) async -> ClipContent? {
        if let content = content(for: id) { return content }
        await sync.fetchContent(id)
        return content(for: id)
    }

    /// The content a list shows a thumbnail from: downloaded on Wi-Fi, or on cellular too when that's on.
    public func thumbnailContent(for clip: Clipping) async -> ClipContent? {
        if let content = content(for: clip.id) { return content }
        guard imagesOnCellular || !platform.isOnCellular else { return nil }
        return await fetchedContent(for: clip.id)
    }

    // MARK: Adding and changing

    /// Adds something handed to PasteLens on this device, or moves the same thing back to the
    /// top of History. What looks like a secret is masked, stays on this device and is deleted soon.
    @discardableResult
    public func add(_ content: ClipContent, title: String? = nil, imageSize: (Int, Int)? = nil, at date: Date = Date()) -> Clipping {
        let name = platform.device.name
        if var existing = db.historyClip(withHash: ClipBuilder.hash(content)) {
            existing.copiedAt = max(date, existing.copiedAt)
            existing.updatedAt = Date()
            if let title, !title.isEmpty { existing.title = title }
            save([existing], sync: true)
            return existing
        }
        var clip = ClipBuilder.make(from: content, source: (nil, name), origin: deviceID, imageSize: imageSize, now: date)
        clip.updatedAt = Date()
        clip.title = title
        if detectSecrets, let text = content.plainText, let finding = SensitiveScanner.scan(text) {
            clip.sensitive = true
            clip.title = finding.label
            clip.expiresAt = Date().addingTimeInterval(Double(secretMinutes) * 60)
        }
        storeContent(content, for: clip.id)
        save([clip], sync: true)
        return clip
    }

    public func update(_ id: UUID, _ change: (inout Clipping) -> Void) {
        guard var clip = db.clip(id) else { return }
        change(&clip)
        clip.updatedAt = Date()
        save([clip], sync: true)
    }

    public func setPinned(_ id: UUID, _ pinned: Bool) {
        update(id) { $0.pinned = pinned }
        if pinned, !hasContent(id) { Task { await sync.fetchContent(id) } }
    }

    /// Saves a clipping in a pastebin or takes it out. As on the Mac, one in a pastebin leaves
    /// the rolling History, and goes back when it's in none.
    public func setInPastebin(_ id: UUID, _ bin: UUID, _ inside: Bool) {
        update(id) { clip in
            clip.pastebinIDs.removeAll { $0 == bin }
            if inside { clip.pastebinIDs.append(bin) }
            // Back in History as if just copied, so it isn't old enough to be trimmed at once.
            if !inside, clip.pastebinIDs.isEmpty { clip.copiedAt = Date() }
            clip.inHistory = clip.pastebinIDs.isEmpty
        }
    }

    /// Adds a pastebin at the end of the list, or saves changes to one.
    public func savePastebin(_ bin: Pastebin) {
        var bin = bin
        bin.updatedAt = Date()
        if let i = library.pastebins.firstIndex(where: { $0.id == bin.id }) { library.pastebins[i] = bin } else {
            bin.order = (library.pastebins.map(\.order).max() ?? 0) + 1
            library.pastebins.append(bin)
        }
        saveLibrary()
        sync.mark(.pastebin, bin.id.uuidString)
        changed()
        scheduleSnapshot()
    }

    /// Deletes a pastebin everywhere. What was in it goes back to History.
    public func deletePastebin(_ id: UUID) {
        for clip in db.ids(.pastebin(id)) { setInPastebin(clip, id, false) }
        library.pastebins.removeAll { $0.id == id }
        let key = "pastebin:\(id.uuidString)", now = Date()
        try? db.setTombstone(key, at: now)
        vault.set([("tomb/" + key, try? SyncMerge.encode(now))])
        saveLibrary()
        sync.mark(.pastebin, id.uuidString)
        changed()
        scheduleSnapshot()
    }

    /// Deletes clippings here and on every synced device, because someone asked to.
    public func delete(_ ids: [UUID]) {
        let now = Date()
        var rows: [(String, Data?)] = []
        var synced: [UUID] = []
        for id in ids {
            rows.append(("clip/\(id.uuidString)", nil))
            if db.clip(id)?.sensitive != true {
                let key = "clipping:\(id.uuidString)"
                try? db.setTombstone(key, at: now)
                rows.append(("tomb/" + key, try? SyncMerge.encode(now)))
                synced.append(id)
            }
            forgetFile(id)
        }
        try? db.delete(ids)
        vault.set(rows)
        for id in synced { sync.mark(.clipping, id.uuidString) }
        clippingsChanged()
    }

    private func save(_ clips: [Clipping], sync shouldSync: Bool) {
        do { try db.upsert(clips) } catch { NSLog("PasteLens: couldn't save clippings: \(error.localizedDescription)") }
        vault.set(clips.map { ("clip/\($0.id.uuidString)", try? SyncMerge.encode($0)) })
        if shouldSync { for clip in clips where !clip.sensitive { sync.mark(.clipping, clip.id.uuidString) } }
        clippingsChanged()
    }

    private func forgetFile(_ id: UUID) {
        vault.removeFile(id)
        contentCache[id] = nil
        cacheOrder.removeAll { $0 == id }
    }

    /// Adds what the share sheet left for the app.
    public func importInbox() {
        shared?.drainInbox { item in
            add(item.content, title: item.title, imageSize: platform.imageSize(item.content), at: item.createdAt)
        }
    }

    // MARK: Making room

    private var oldestKept: Date? {
        historyDays > 0 ? Date().addingTimeInterval(-Double(historyDays) * 86_400) : nil
    }

    private func isKept(_ clip: Clipping) -> Bool {
        guard !clip.isKept, let oldestKept else { return true }
        return clip.copiedAt >= oldestKept
    }

    /// Takes clippings older than the window off this device. They stay in iCloud and on the
    /// Macs: this writes no deletion and marks nothing to sync. Anything still waiting to be
    /// uploaded stays until it has been. Secrets whose time is up go too; they were never synced.
    public func trim() {
        var evict: [UUID] = db.expiredSecrets()
        if oldestKept != nil {
            db.forEach(.all) { clip in
                if !self.isKept(clip), !self.sync.isWaiting(.clipping, clip.id.uuidString) { evict.append(clip.id) }
                return true
            }
        }
        self.evict(Array(Set(evict)))
    }

    private func evict(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        try? db.delete(ids)
        vault.set(ids.map { ("clip/\($0.uuidString)", nil) })
        for id in ids { forgetFile(id) }
        clippingsChanged()
    }

    /// Removes everything from this device only. Turn sync off first, or it comes back.
    public func eraseThisDevice() {
        try? db.delete(db.ids(.all))
        for key in db.tombstoneKeys() { try? db.setTombstone(key, at: nil) }
        try? vault.removeEverything()
        forgetCache()
        shared?.removeSnapshot()
        library = Library()
        library.filters = DefaultContent.filters()
        library.snippets = DefaultContent.snippets()
        library.pastebins = DefaultContent.pastebins()
        library.smartPastebins = SmartPastebin.defaults
        library.seededDefaults = true
        saveLibrary()
        clippingsChanged()
    }

    private func saveLibrary() {
        libraryUnsaved = false
        do { vault.set(try SyncMerge.encode(library), for: "library") } catch { NSLog("PasteLens: couldn't save the library: \(error.localizedDescription)") }
    }

    private func changed() { revision += 1 }

    public func clippingsChanged() {
        changed()
        scheduleSnapshot()
    }

    // MARK: Keyboard

    private func scheduleSnapshot() {
        guard shared != nil, !snapshotScheduled else { return }
        snapshotScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.writeSnapshot() }
        }
    }

    /// Writes what the keyboard shows. Called shortly after changes, and right away when the
    /// app is about to be suspended.
    public func writeSnapshot() {
        snapshotScheduled = false
        guard let shared else { return }
        do { try shared.write(makeSnapshot()) } catch { NSLog("PasteLens: couldn't update the keyboard: \(error.localizedDescription)") }
    }

    func makeSnapshot() -> KeyboardSnapshot {
        var snapshot = KeyboardSnapshot(snippets: library.snippets.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        var room = KeyboardSnapshot.totalLimit
        var included: Set<UUID> = []
        func include(_ clips: [Clipping]) -> [UUID] {
            clips.compactMap { clip in
                if included.contains(clip.id) { return clip.id }
                // Only whole text goes in: a long clipping whose content isn't here would be cut short.
                guard !clip.sensitive, clip.kind != .image, clip.kind != .file, clip.textLength <= KeyboardSnapshot.textLimit,
                      let text = localText(of: clip), !text.isEmpty, text.utf8.count <= room else { return nil }
                room -= text.utf8.count
                included.insert(clip.id)
                snapshot.items.append(.init(id: clip.id, title: clip.displayTitle, text: text, kind: clip.kind))
                return clip.id
            }
        }
        snapshot.pinned = include(db.page(.pinned, limit: KeyboardSnapshot.recentLimit))
        snapshot.recent = include(db.page(.history, limit: KeyboardSnapshot.recentLimit))
        snapshot.bins = library.pastebins.sorted { $0.order < $1.order }.map { bin in
            .init(id: bin.id, name: bin.name, symbol: bin.symbol, items: include(db.page(.pastebin(bin.id), limit: KeyboardSnapshot.recentLimit)))
        }
        return snapshot
    }
}

// MARK: - Sync

extension PhoneLibrary: SyncHost {
    public func localRecord(_ kind: SyncRecord.Kind, _ id: String) -> SyncRecord? {
        if let date = db.tombstone("\(kind.rawValue):\(id)") { return SyncRecord(kind: kind, id: id, updatedAt: date, deleted: true) }
        guard let uuid = UUID(uuidString: id) else { return nil }
        func record<T: Encodable>(_ item: T?, _ updatedAt: Date?) -> SyncRecord? {
            guard let item, let updatedAt else { return nil }
            return SyncRecord(kind: kind, id: id, updatedAt: updatedAt, payload: try? SyncMerge.encode(item))
        }
        switch kind {
        case .clipping:
            guard let clip = db.clip(uuid), !clip.sensitive else { return nil }
            return record(clip, clip.updatedAt)
        case .pastebin: let item = library.pastebins.first { $0.id == uuid }; return record(item, item?.updatedAt)
        case .smartPastebin: let item = smart(uuid); return record(item, item?.updatedAt)
        case .filter: let item = library.filters.first { $0.id == uuid }; return record(item, item?.updatedAt)
        case .snippet: let item = library.snippets.first { $0.id == uuid }; return record(item, item?.updatedAt)
        case .setting: return nil
        }
    }

    public func allRecordKeys() -> [(SyncRecord.Kind, String)] {
        var keys: [(SyncRecord.Kind, String)] = db.ids(.all).map { (.clipping, $0.uuidString) }
        keys += library.pastebins.map { (.pastebin, $0.id.uuidString) }
        keys += library.smartPastebins.map { (.smartPastebin, $0.id.uuidString) }
        keys += library.filters.map { (.filter, $0.id.uuidString) }
        keys += library.snippets.map { (.snippet, $0.id.uuidString) }
        for key in db.tombstoneKeys() {
            let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2, let kind = SyncRecord.Kind(rawValue: parts[0]), kind != .setting { keys.append((kind, parts[1])) }
        }
        return keys
    }

    /// Takes a record from another device if it's newer. Unlike a Mac, the phone never tidies up
    /// duplicates itself, so nothing it does on its own can delete a clipping elsewhere.
    public func applyRemote(_ record: SyncRecord) -> UUID? {
        if let local = localRecord(record.kind, record.id) {
            if record.updatedAt < local.updatedAt { return nil }
            if record.updatedAt == local.updatedAt && (local.deleted || !record.deleted) { return nil }
        }
        guard let uuid = UUID(uuidString: record.id) else { return nil }
        let row = "tomb/" + record.key
        if record.kind != .clipping { libraryUnsaved = true }
        if record.deleted {
            try? db.setTombstone(record.key, at: record.updatedAt)
            vault.set(try? SyncMerge.encode(record.updatedAt), for: row)
            switch record.kind {
            case .clipping: evict([uuid])
            case .pastebin: library.pastebins.removeAll { $0.id == uuid }
            case .smartPastebin: library.smartPastebins.removeAll { $0.id == uuid }
            case .filter: library.filters.removeAll { $0.id == uuid }
            case .snippet: library.snippets.removeAll { $0.id == uuid }
            case .setting: break
            }
            return nil
        }
        guard let payload = record.payload else { return nil }
        if db.tombstone(record.key) != nil {
            try? db.setTombstone(record.key, at: nil)
            vault.set(nil, for: row)
        }
        func upsert<T: Identifiable & Decodable>(_ type: T.Type, _ list: inout [T]) {
            guard let item = try? SyncMerge.decode(type, from: payload) else { return }
            if let i = list.firstIndex(where: { $0.id == item.id }) { list[i] = item } else { list.append(item) }
        }
        switch record.kind {
        case .clipping:
            guard var clip = try? SyncMerge.decode(Clipping.self, from: payload) else { return nil }
            clip.sensitive = false
            let old = db.clip(clip.id)
            guard isKept(clip) else {
                if old != nil { evict([clip.id]) }
                return nil
            }
            // Edited elsewhere: the bytes here are out of date.
            if let old, old.contentHash != clip.contentHash { forgetFile(clip.id) }
            save([clip], sync: false)
            return hasContent(clip.id) || !wantsContent(clip) ? nil : clip.id
        case .pastebin: upsert(Pastebin.self, &library.pastebins)
        case .smartPastebin: upsert(SmartPastebin.self, &library.smartPastebins)
        case .filter: upsert(Filter.self, &library.filters)
        case .snippet: upsert(Snippet.self, &library.snippets)
        case .setting: break
        }
        return nil
    }

    /// Which content comes down without being asked for: what's pinned (so it works offline),
    /// and text too long for its preview but short enough for the keyboard. Everything else
    /// waits in iCloud until it's opened.
    private func wantsContent(_ clip: Clipping) -> Bool {
        if clip.kind == .image { return clip.pinned && (imagesOnCellular || !platform.isOnCellular) }
        if clip.pinned { return true }
        return clip.textLength > ClipBuilder.previewLimit && clip.textLength <= KeyboardSnapshot.textLimit && clip.sizeBytes < 262_144
    }

    public func remoteBatchApplied() {
        if libraryUnsaved { saveLibrary() }
        clippingsChanged()
    }

    public func clippingIDs() -> [UUID] { db.ids(.all) }

    public func syncData(forKey key: String) -> Data? { vault.data(for: "sync/" + key) }
    public func setSyncData(_ data: Data?, forKey key: String) {
        // The token says "everything up to here is saved", so what it covers is saved first:
        // iOS can stop the app at any point.
        if key == "ck.token", libraryUnsaved { saveLibrary() }
        vault.set(data, for: "sync/" + key)
    }

    public var syncedSettingKeys: [String] { SettingKey.synced }
    public func acceptsSetting(_ key: String) -> Bool { SettingKey.synced.contains(key) }
    public func remoteSettingsChanged() { changed() }
    public var isApplyingRemoteSettings: Bool { false }
    public var syncsClippings: Bool { true }
    public var maxClipBytes: Int { Int(defaults.double(forKey: SettingKey.maxClipMB) * 1_048_576) }

    public var device: SyncDeviceInfo {
        var info = platform.device
        info.id = deviceID
        return info
    }
    public var fetchesContentWithChanges: Bool { false }
    public var measuresCloudUsage: Bool { false }
    public func registerForRemoteNotifications() { platform.registerForRemoteNotifications() }
    public func passphraseNeeded() { platform.passphraseNeeded() }
    public func legacyKeyring() -> SyncCrypto.Keyring? { nil }
    public func loadSyncKey() -> SymmetricKey? { syncKey.load() }
    public func saveSyncKey(_ key: SymmetricKey) { syncKey.save(key) }
    public func deleteSyncKey() { syncKey.delete() }
}

/// Where the phone keeps the sync data key.
@MainActor
public protocol SyncKeyStore {
    func load() -> SymmetricKey?
    func save(_ key: SymmetricKey)
    func delete()
}

/// The parts of the phone app that need UIKit.
@MainActor
public protocol PhonePlatform {
    /// The id is filled in by the library.
    var device: SyncDeviceInfo { get }
    var isOnCellular: Bool { get }
    func imageSize(_ content: ClipContent) -> (Int, Int)?
    func registerForRemoteNotifications()
    func passphraseNeeded()
}
