import CloudKit
import CryptoKit
import Observation
import PasteLensKit

/// Syncs the library, clipping contents and settings between your devices through CloudKit,
/// one record per change, with every record sealed by AES-256-GCM before it leaves this device
/// (see `SyncCrypto`). Apple's servers only ever see record names, dates and ciphertext.
///
/// Records live in a custom zone of the private database:
///
///     Keyring          the data key, wrapped with the sync passphrase
///     Device_<id>      each device's name and last visit (sealed)
///     Item_<kind>_<id> a clipping's details, a pastebin, filter, snippet or setting (sealed)
///     Content_<id>     a clipping's bytes, as a sealed asset
///
/// Changes are pushed as they happen and fetched incrementally with a change token, so a
/// new copy costs one small upload no matter how big History is. Each Item carries the time
/// it last changed, and the newest version wins on every Mac; deletions travel as records
/// marked deleted, so a slower Mac can't bring something back.
///
/// The app supplies the library, settings and platform calls as a `SyncHost`.
@Observable
@MainActor
public final class SyncEngine {
    public enum Status: Equatable {
        case off
        case unavailable(String)
        /// Sync is on but this device doesn't hold the key yet (first setup, or the passphrase changed elsewhere).
        case needsPassphrase
        case syncing
        case idle
        case failed(String)

        public var summary: String {
            switch self {
            case .off: "Off"
            case .unavailable(let why): why
            case .needsPassphrase: "Enter your sync passphrase to start syncing"
            case .syncing: "Syncing…"
            case .idle: "Up to date"
            case .failed(let why): why
            }
        }
    }

    public struct Device: Identifiable, Equatable, Codable, Sendable {
        public var id: String
        public var name: String
        public var lastSeen: Date
        public var appVersion: String
        /// That device's copy and paste counts, for Settings › Activity (1.0.14 and later).
        public var activity: ActivityLog?
        /// "Mac", "iPhone" or "iPad". Missing from versions before the iPhone app, which were all Macs.
        public var kind: String?

        public var isMac: Bool { (kind ?? "Mac") == "Mac" }
        public var symbol: String {
            switch kind {
            case "iPhone": "iphone"
            case "iPad": "ipad"
            default: "desktopcomputer"
            }
        }
    }

    public private(set) var status: Status = .off
    public private(set) var lastSync: Date?
    public private(set) var devices: [Device] = []
    /// Whether a keyring already exists in iCloud (so setup means joining, not starting).
    public private(set) var keyringExists = false
    public private(set) var pendingContent = 0
    /// About how many bytes PasteLens keeps in iCloud (sealed records plus their assets), for
    /// the Clipboard Library footer. nil until this Mac has measured the zone once.
    public private(set) var cloudBytes: Int?

    public var enabled: Bool {
        get { host.defaults.bool(forKey: "sync.enabled") }
        set { host.defaults.set(newValue, forKey: "sync.enabled") }
    }

    @ObservationIgnored private var key: SymmetricKey?
    @ObservationIgnored private var outbox: Set<String> = []
    @ObservationIgnored private var pushScheduled = false
    @ObservationIgnored private var pushing = false
    @ObservationIgnored private var fetching = false
    @ObservationIgnored private var fetchAgain = false
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var missingContent: Set<UUID> = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var keyingHashes = false
    @ObservationIgnored private var activityPublishScheduled = false
    /// Bytes per record name, kept up to date as records go up, come down or are deleted.
    @ObservationIgnored private var recordSizes: [String: Int] = [:]
    @ObservationIgnored private var sizesSaveScheduled = false
    @ObservationIgnored private var measuring = false

    public nonisolated static let containerID = "iCloud.com.smanke.PasteLens"
    @ObservationIgnored private let cloud: any SyncCloud
    @ObservationIgnored private let host: any SyncHost
    private let zoneID: CKRecordZone.ID

    public init(host: any SyncHost, cloud: any SyncCloud = CloudKitSync(container: SyncEngine.containerID),
                zoneName: String = ProcessInfo.processInfo.environment["PASTELENS_CLOUD_ZONE"] ?? "PasteLens") {
        self.host = host
        self.cloud = cloud
        zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }

    private var stamps: [String: Date] {
        get { (host.defaults.dictionary(forKey: "sync.stamps") as? [String: Date]) ?? [:] }
        set { host.defaults.set(newValue, forKey: "sync.stamps") }
    }

    public var folderDescription: String { "iCloud (PasteLens's private database)" }

    #if os(macOS)
    private static let signIn = "Sign in to iCloud in System Settings to sync."
    #else
    private static let signIn = "Sign in to iCloud in the Settings app to sync."
    #endif

    // MARK: Lifecycle

    public func start() {
        loadOutbox()
        loadRecordSizes()
        guard enabled else { status = .off; return }
        loadCachedDevices()
        if !started {
            started = true
            NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restart() }
            }
        }
        Task { await connect() }
    }

    private func restart() {
        key = nil
        Task { await connect() }
    }

    /// Checks the account and keyring, then starts syncing if this Mac has the key.
    private func connect() async {
        guard enabled else { return }
        do {
            guard try await accountAvailable() else { return }
            try await ensureZone()
            let keyring = try await fetchKeyring()
            keyringExists = keyring != nil
            if devices.isEmpty { loadCachedDevices() }
            guard let keyring, let stored = host.loadSyncKey(), SyncCrypto.keyID(for: stored) == keyring.keyID else {
                key = nil
                status = .needsPassphrase
                askForPassphrase()
                return
            }
            key = stored
            await subscribe()
            startPolling()
            await fetchChanges()
            await publishDevice()
            schedulePush(after: 0.5)
        } catch {
            status = .failed(describe(error))
        }
    }

    /// Whether iCloud is usable; sets the status when it isn't.
    private func accountAvailable() async throws -> Bool {
        let account = try await cloud.accountStatus()
        switch account {
        case .available: return true
        case .noAccount: status = .unavailable(Self.signIn)
        case .restricted: status = .unavailable("iCloud is restricted on this device.")
        case .temporarilyUnavailable: status = .unavailable("iCloud is temporarily unavailable. PasteLens will try again.")
        default: status = .unavailable("iCloud isn't available right now.")
        }
        return false
    }

    /// Checks iCloud and whether a keyring exists, for the setup screen.
    public func probe() {
        Task {
            do {
                guard try await accountAvailable() else { return }
                try await ensureZone()
                keyringExists = try await fetchKeyring() != nil || host.legacyKeyring() != nil
                if case .unavailable = status { status = enabled ? .needsPassphrase : .off }
            } catch {
                status = .failed(describe(error))
            }
        }
    }

    /// Turns sync on with a passphrase: starts a new encrypted sync set, or joins the one
    /// another Mac started. Throws if the passphrase doesn't match.
    public func setUp(passphrase: String) async throws {
        guard try await accountAvailable() else { throw FilterError(status.summary) }
        try await ensureZone()
        let dataKey: SymmetricKey
        if let keyring = try await fetchKeyring() {
            dataKey = try await Task.detached { try SyncCrypto.unwrap(keyring, passphrase: passphrase) }.value
        } else if let legacy = host.legacyKeyring() {
            // 1.0.x synced through iCloud Drive; keep its key so the same passphrase works.
            dataKey = try await Task.detached { try SyncCrypto.unwrap(legacy, passphrase: passphrase) }.value
            try await saveKeyring(legacy)
        } else {
            let (keyring, fresh) = try await Task.detached { try SyncCrypto.createKeyring(passphrase: passphrase) }.value
            try await saveKeyring(keyring)
            dataKey = fresh
        }
        host.saveSyncKey(dataKey)
        key = dataKey
        keyringExists = true
        enabled = true
        // Everything here goes up once; after that, only changes.
        for (kind, id) in host.allRecordKeys() { outbox.insert(Self.itemName(kind, id)) }
        for setting in host.syncedSettingKeys where host.defaults.object(forKey: setting) != nil {
            outbox.insert(Self.itemName(.setting, setting))
        }
        saveOutbox()
        await subscribe()
        startPolling()
        await fetchChanges()
        await publishDevice()
        schedulePush(after: 0.2)
    }

    public func changePassphrase(to passphrase: String) async throws {
        guard let key else { throw SyncCrypto.CryptoError.wrongPassphrase }
        let keyring = try await Task.detached { try SyncCrypto.wrap(key, passphrase: passphrase) }.value
        try await saveKeyring(keyring)
    }

    public func turnOff() {
        enabled = false
        pollTimer?.invalidate()
        pollTimer = nil
        status = .off
        let device = CKRecord.ID(recordName: "Device_\(host.device.id)", zoneID: zoneID)
        let cloud = cloud
        Task { _ = try? await cloud.modify(saving: [], deleting: [device], savePolicy: .allKeys, atomically: true) }
        devices = []
    }

    /// Removes everything PasteLens keeps in iCloud, for every Mac. Other Macs will need a new passphrase.
    public func deleteCloudData() {
        turnOff()
        host.deleteSyncKey()
        key = nil
        keyringExists = false
        let zone = zoneID, cloud = cloud
        Task { try? await cloud.deleteZone(zone) }
        host.defaults.removeObject(forKey: "ck.zoneReady")
        host.defaults.removeObject(forKey: "ck.subscribed")
        host.setSyncData(nil, forKey: "ck.token")
        clearOutbox()
        recordSizes = [:]
        cloudBytes = nil
        host.setSyncData(nil, forKey: "ck.sizes")
        host.setSyncData(nil, forKey: "ck.sizes.measured")
    }

    // MARK: Local changes

    /// A record changed or was deleted here; it goes up shortly.
    public func mark(_ kind: SyncRecord.Kind, _ id: String) {
        outbox.insert(Self.itemName(kind, id))
        saveOutbox()
        guard enabled, key != nil else { return }
        schedulePush(after: 1.5)
    }

    /// Whether a change here hasn't gone up yet.
    public func isWaiting(_ kind: SyncRecord.Kind, _ id: String) -> Bool { enabled && outbox.contains(Self.itemName(kind, id)) }

    public func settingChanged(_ key: String) {
        guard !host.isApplyingRemoteSettings else { return }
        stamps[key] = Date()
        mark(.setting, key)
    }

    /// Clippings content toggled back on: queue every clipping so their content goes up.
    public func uploadAllContent() {
        for id in host.clippingIDs() { outbox.insert(Self.itemName(.clipping, id.uuidString)) }
        saveOutbox()
        schedulePush(after: 0.5)
    }

    public func pull() { Task { await fetchChanges() } }

    /// Sends anything waiting right away, for an app about to be suspended.
    public func flush() async { await push() }

    /// Alias kept for callers from before CloudKit.
    public func libraryChanged() { schedulePush(after: 1.5) }

    private func startPolling() {
        pollTimer?.invalidate()
        // CloudKit normally announces changes; this catches anything missed. A fetch with
        // nothing new is one small request.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pull() }
        }
    }

    private func schedulePush(after delay: TimeInterval) {
        guard !pushScheduled else { return }
        pushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                self?.pushScheduled = false
                Task { await self?.push() }
            }
        }
    }

    // MARK: Outbox

    private func loadOutbox() {
        if let data = host.syncData(forKey: "ck.outbox"), let names = try? JSONDecoder().decode([String].self, from: data) {
            outbox = Set(names)
        }
    }

    private func saveOutbox() {
        host.setSyncData(try? JSONEncoder().encode(Array(outbox)), forKey: "ck.outbox")
    }

    private func clearOutbox() {
        outbox = []
        saveOutbox()
    }

    // MARK: Record names

    nonisolated static func itemName(_ kind: SyncRecord.Kind, _ id: String) -> String { "Item_\(kind.rawValue)_\(id)" }

    nonisolated static func parseItemName(_ name: String) -> (SyncRecord.Kind, String)? {
        let parts = name.split(separator: "_", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == "Item", let kind = SyncRecord.Kind(rawValue: parts[1]) else { return nil }
        return (kind, parts[2])
    }

    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }

    /// A record ready to save: the last known server version when there is one, so CloudKit
    /// can tell whether someone else changed it meanwhile.
    private func baseRecord(_ name: String, type: String) -> CKRecord {
        if let data = host.syncData(forKey: "ck.sys.\(name)"),
           let coder = try? NSKeyedUnarchiver(forReadingFrom: data) {
            coder.requiresSecureCoding = true
            if let record = CKRecord(coder: coder) { coder.finishDecoding(); return record }
        }
        return CKRecord(recordType: type, recordID: recordID(name))
    }

    private func remember(_ record: CKRecord) {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        host.setSyncData(coder.encodedData, forKey: "ck.sys.\(record.recordID.recordName)")
        noteSize(of: record)
    }

    // MARK: iCloud usage

    /// CloudKit has no call for how much space an app's data takes, so PasteLens counts it:
    /// every record it saves or fetches is sized (its sealed fields plus its asset file), and
    /// deletions take their record out. The first time, `measureCloudUsageIfNeeded` sizes what
    /// is already there.
    private func noteSize(of record: CKRecord) {
        var bytes = 0
        var assetUnknown = false
        for key in record.allKeys() {
            switch record[key] {
            case let data as Data: bytes += data.count
            case let string as String: bytes += string.utf8.count
            case let asset as CKAsset:
                if let url = asset.fileURL, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    bytes += size
                } else {
                    assetUnknown = true
                }
            default: break
            }
        }
        let name = record.recordID.recordName
        // A record that came back without its asset file keeps the size measured before.
        if assetUnknown, recordSizes[name] != nil { return }
        setSize(bytes, for: name)
    }

    private func setSize(_ bytes: Int?, for name: String) {
        guard host.measuresCloudUsage else { return }
        guard recordSizes[name] != bytes else { return }
        recordSizes[name] = bytes
        sizesChanged()
    }

    private func sizesChanged() {
        if host.syncData(forKey: "ck.sizes.measured") != nil || cloudBytes != nil {
            cloudBytes = recordSizes.values.reduce(0, +)
        }
        guard !sizesSaveScheduled else { return }
        sizesSaveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.saveRecordSizes() }
        }
    }

    private func loadRecordSizes() {
        if let data = host.syncData(forKey: "ck.sizes"), let sizes = try? JSONDecoder().decode([String: Int].self, from: data) {
            recordSizes = sizes
        }
        if host.syncData(forKey: "ck.sizes.measured") != nil { cloudBytes = recordSizes.values.reduce(0, +) }
    }

    private func saveRecordSizes() {
        sizesSaveScheduled = false
        host.setSyncData(try? JSONEncoder().encode(recordSizes), forKey: "ck.sizes")
    }

    /// Sizes every record in the zone once, without downloading any assets: Items, Devices and
    /// the Keyring come down without them, and each Content asset is sized by sealing this Mac's
    /// copy of the clipping the same way the upload did (sealing doesn't change the size from
    /// one run to the next, only the bytes).
    private func measureCloudUsageIfNeeded() async {
        guard host.measuresCloudUsage, enabled, let key, !measuring, host.syncData(forKey: "ck.sizes.measured") == nil else { return }
        measuring = true
        defer { measuring = false }
        var sizes: [String: Int] = [:]
        var contentIDs: [String: UUID] = [:]
        do {
            var token: Data?
            var more = true
            while more {
                let changes = try await cloud.changes(in: zoneID, since: token, desiredKeys: ["data", "hash"])
                for record in changes.changed {
                    let id = record.recordID
                    var bytes = 0
                    for key in record.allKeys() {
                        if let data = record[key] as? Data { bytes += data.count }
                        if let string = record[key] as? String { bytes += string.utf8.count }
                    }
                    sizes[id.recordName] = bytes
                    if record.recordType == "Content", let uuid = UUID(uuidString: String(id.recordName.dropFirst(8))) {
                        contentIDs[id.recordName] = uuid
                    }
                }
                for deletion in changes.deleted { sizes[deletion.recordName] = nil }
                token = changes.token
                more = changes.moreComing
            }
        } catch {
            NSLog("PasteLens: couldn't measure iCloud usage: \(error.localizedDescription)")
            return
        }
        for (name, id) in contentIDs {
            // Records already sized from a real upload or download are exact; keep those.
            if let known = recordSizes[name], known > (sizes[name] ?? 0) { sizes[name] = known; continue }
            guard let content = host.content(for: id) else { continue }
            let sealed = await Task.detached(priority: .utility) { () -> Int in
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                guard let plain = try? encoder.encode(content), let sealed = try? SyncCrypto.seal(plain, using: key) else { return 0 }
                return sealed.count
            }.value
            sizes[name, default: 0] += sealed
        }
        guard enabled else { return }
        recordSizes = sizes
        host.setSyncData(Data("1".utf8), forKey: "ck.sizes.measured")
        sizesChanged()
    }

    // MARK: Pushing

    private func localSettingRecord(_ setting: String) -> SyncRecord? {
        guard let value = host.defaults.object(forKey: setting),
              let payload = try? PropertyListSerialization.data(fromPropertyList: ["v": value], format: .binary, options: 0) else { return nil }
        return SyncRecord(kind: .setting, id: setting, updatedAt: stamps[setting] ?? Date(timeIntervalSince1970: 0), payload: payload)
    }

    private func localRecord(_ kind: SyncRecord.Kind, _ id: String) -> SyncRecord? {
        kind == .setting ? localSettingRecord(id) : host.localRecord(kind, id)
    }

    private func push() async {
        guard enabled, let key, !pushing, !outbox.isEmpty else { return }
        pushing = true
        status = .syncing
        defer { pushing = false }
        let maxBytes = host.maxClipBytes
        while !outbox.isEmpty {
            let batch = Array(outbox.prefix(150))
            var saves: [CKRecord] = []
            var deletes: [CKRecord.ID] = []
            var tempFiles: [URL] = []
            for name in batch {
                guard let (kind, id) = Self.parseItemName(name), let local = localRecord(kind, id) else { continue }
                if kind == .clipping, !local.deleted {
                    guard host.syncsClippings else { continue }
                    // Very large clippings stay on this Mac.
                    if maxBytes > 0, let payload = local.payload, let clip = try? SyncMerge.decode(Clipping.self, from: payload),
                       clip.sizeBytes > maxBytes { continue }
                }
                guard let sealed = try? SyncCrypto.seal(SyncMerge.encode(local), using: key) else { continue }
                let record = baseRecord(name, type: "Item")
                record["data"] = sealed as CKRecordValue
                saves.append(record)
                if kind == .clipping, let uuid = UUID(uuidString: id) {
                    if local.deleted {
                        deletes.append(recordID("Content_\(uuid.uuidString)"))
                    } else if let content = contentRecord(for: uuid, payload: local.payload, key: key) {
                        saves.append(content.record)
                        tempFiles.append(content.file)
                    }
                }
            }
            let done = await save(saves, deleting: deletes)
            for file in tempFiles { try? FileManager.default.removeItem(at: file) }
            guard done else { saveOutbox(); return }
            outbox.subtract(batch)
            saveOutbox()
        }
        lastSync = Date()
        if case .syncing = status { status = .idle }
    }

    /// The clipping's bytes as a sealed asset, if they haven't gone up since they last changed.
    private func contentRecord(for id: UUID, payload: Data?, key: SymmetricKey) -> (record: CKRecord, file: URL)? {
        guard let payload, let clip = try? SyncMerge.decode(Clipping.self, from: payload) else { return nil }
        let mark = SyncCrypto.contentMark(clip.contentHash, using: key)
        let uploaded = host.syncData(forKey: "ck.content.\(id.uuidString)")
        // 1.3.4 and earlier noted the plain hash here, on this device.
        guard uploaded != Data(mark.utf8), uploaded != Data(clip.contentHash.utf8),
              let content = host.content(for: id) else { return nil }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let plain = try? encoder.encode(content), let sealed = try? SyncCrypto.seal(plain, using: key) else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("pastelens-\(UUID().uuidString).plclip")
        guard (try? sealed.write(to: file)) != nil else { return nil }
        let record = baseRecord("Content_\(id.uuidString)", type: "Content")
        record["asset"] = CKAsset(fileURL: file)
        record["hash"] = mark as CKRecordValue
        return (record, file)
    }

    /// Saves records, resolving conflicts by keeping whichever version changed last.
    /// Returns false when the batch should be retried later: a record that failed for any
    /// other reason stays queued, and the reason shows in Settings rather than "Up to date".
    private func save(_ records: [CKRecord], deleting: [CKRecord.ID]) async -> Bool {
        guard !records.isEmpty || !deleting.isEmpty else { return true }
        do {
            let (saveResults, deleteResults) = try await cloud.modify(saving: records, deleting: deleting,
                                                                     savePolicy: .ifServerRecordUnchanged, atomically: false)
            for (id, result) in deleteResults {
                if case .success = result { setSize(nil, for: id.recordName) }
            }
            var retry: [CKRecord] = []
            var failure: String?
            for (id, result) in saveResults {
                switch result {
                case .success(let saved):
                    remember(saved)
                    if saved.recordType == "Content", let hash = saved["hash"] as? String {
                        host.setSyncData(Data(hash.utf8), forKey: "ck.content.\(id.recordName.dropFirst(8))")
                    }
                case .failure(let error):
                    guard let ck = error as? CKError else { continue }
                    if ck.code == .serverRecordChanged, let server = ck.serverRecord,
                       let mine = records.first(where: { $0.recordID == id }) {
                        if let resolved = resolve(mine: mine, server: server) { retry.append(resolved) }
                    } else if ck.code == .zoneNotFound || ck.code == .userDeletedZone {
                        host.defaults.removeObject(forKey: "ck.zoneReady")
                        try? await ensureZone()
                        return false
                    } else {
                        NSLog("PasteLens: sync couldn't save \(id.recordName): \(ck.localizedDescription)")
                        failure = describe(ck)
                    }
                }
            }
            if !retry.isEmpty, !(await save(retry, deleting: [])) { return false }
            if let failure {
                status = .failed(failure)
                // Try again in a while; the records stay in the outbox until they go up.
                DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
                    MainActor.assumeIsolated { self?.schedulePush(after: 0) }
                }
                return false
            }
            return true
        } catch {
            status = .failed(describe(error))
            if let ck = error as? CKError, let delay = ck.retryAfterSeconds {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    MainActor.assumeIsolated { self?.schedulePush(after: 0) }
                }
            }
            return false
        }
    }

    /// Someone else changed a record since this Mac last saw it. Whichever version changed
    /// later wins; if it's theirs, it's applied here instead of saving ours.
    private func resolve(mine: CKRecord, server: CKRecord) -> CKRecord? {
        remember(server)
        guard let key else { return nil }
        if server.recordType == "Content" {
            server["asset"] = mine["asset"]
            server["hash"] = mine["hash"]
            return server
        }
        guard let mineData = mine["data"] as? Data, let theirsData = server["data"] as? Data,
              let ours = try? SyncMerge.decode(SyncRecord.self, from: SyncCrypto.open(mineData, using: key)),
              let theirs = try? SyncMerge.decode(SyncRecord.self, from: SyncCrypto.open(theirsData, using: key)) else {
            server["data"] = mine["data"]
            return server
        }
        if theirs.updatedAt > ours.updatedAt || (theirs.updatedAt == ours.updatedAt && theirs.deleted && !ours.deleted) {
            apply(theirs)
            return nil
        }
        server["data"] = mineData as CKRecordValue
        return server
    }

    // MARK: Fetching

    public func fetchChanges() async {
        guard enabled, let key else { return }
        if fetching { fetchAgain = true; return }
        fetching = true
        status = .syncing
        var token = host.syncData(forKey: "ck.token")
        if host.syncData(forKey: "ck.refetch") != nil {
            token = nil
            host.setSyncData(nil, forKey: "ck.token")
            host.setSyncData(nil, forKey: "ck.refetch")
        }
        // A phone leaves clippings' asset files in iCloud until they're wanted.
        let keys: [String]? = host.fetchesContentWithChanges ? nil : ["data", "hash"]
        var applied = 0
        var plain: [CKRecord] = []
        do {
            var more = true
            while more {
                let changes = try await cloud.changes(in: zoneID, since: token, desiredKeys: keys)
                for deletion in changes.deleted { setSize(nil, for: deletion.recordName) }
                for deletion in changes.deleted where deletion.recordName.hasPrefix("Device_") {
                    let id = String(deletion.recordName.dropFirst(7))
                    if devices.contains(where: { $0.id == id }) {
                        devices.removeAll { $0.id == id }
                        saveCachedDevices()
                    }
                }
                for record in changes.changed {
                    remember(record)
                    if handle(record, key: key) { applied += 1 }
                    if Self.hasPlainHash(record) { plain.append(record) }
                }
                token = changes.token
                more = changes.moreComing
                if let token { host.setSyncData(token, forKey: "ck.token") }
                if case .needsPassphrase = status { fetching = false; return }
            }
        } catch let error as CKError where error.code == .changeTokenExpired {
            host.setSyncData(nil, forKey: "ck.token")
            fetching = false
            await fetchChanges()
            return
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            // The sync data was deleted from another Mac.
            fetching = false
            host.defaults.removeObject(forKey: "ck.zoneReady")
            keyChangedElsewhere()
            return
        } catch {
            fetching = false
            status = .failed(describe(error))
            return
        }
        if applied > 0 { host.remoteBatchApplied() }
        await fetchMissingContent(key: key)
        lastSync = Date()
        if case .syncing = status { status = .idle }
        fetching = false
        if fetchAgain {
            fetchAgain = false
            await fetchChanges()
        }
        if Self.replacesPlainHashes { await keyContentHashes(plain, key: key) }
        await measureCloudUsageIfNeeded()
    }

    // MARK: Plain hashes from 1.3.4 and earlier

    private static func hasPlainHash(_ record: CKRecord) -> Bool {
        record.recordType == "Content" && (record["hash"] as? String).map { !SyncCrypto.isKeyedMark($0) } ?? false
    }

    /// Off while a Mac still runs 1.3.4 or earlier: that version sends the whole content again
    /// once its hash has been replaced, and every Mac downloads it again.
    public static var replacesPlainHashes = true

    /// Replaces the plain content hashes older versions left in iCloud with keyed ones: those
    /// just fetched, and once per device every record that came down before. Only the hash is
    /// sent, not the content.
    private func keyContentHashes(_ fetched: [CKRecord], key: SymmetricKey) async {
        let doneKey = "ck.hashesKeyed"
        let first = host.syncData(forKey: doneKey) == nil
        guard enabled, !keyingHashes, first || !fetched.isEmpty else { return }
        keyingHashes = true
        defer { keyingHashes = false }
        var complete = false
        do {
            var records = fetched
            if first {
                records = []
                var token: Data?
                var more = true
                while more {
                    let changes = try await cloud.changes(in: zoneID, since: token, desiredKeys: ["hash"])
                    records += changes.changed.filter(Self.hasPlainHash)
                    token = changes.token
                    more = changes.moreComing
                }
            }
            complete = true
            for start in stride(from: 0, to: records.count, by: 150) {
                // Sync may have been turned off, or started over with another key, meanwhile.
                guard enabled, self.key == key else { return }
                let batch = Array(records[start..<min(start + 150, records.count)])
                for record in batch {
                    record["hash"] = SyncCrypto.contentMark(record["hash"] as? String ?? "", using: key) as CKRecordValue
                }
                let (saved, _) = try await cloud.modify(saving: batch, deleting: [], savePolicy: .changedKeys, atomically: false)
                for (_, result) in saved { if case .failure = result { complete = false } }
            }
        } catch {
            complete = false
            NSLog("PasteLens: couldn't replace old content hashes: \(error.localizedDescription)")
        }
        // Anything that failed is looked for again after the next fetch.
        host.setSyncData(complete ? Data("1".utf8) : nil, forKey: doneKey)
    }

    /// Applies one fetched record. Returns true if something here changed.
    private func handle(_ record: CKRecord, key: SymmetricKey) -> Bool {
        switch record.recordType {
        case "Keyring":
            if let data = record["data"] as? Data, let keyring = try? SyncMerge.decode(SyncCrypto.Keyring.self, from: data),
               keyring.keyID != SyncCrypto.keyID(for: key) {
                keyChangedElsewhere()
            }
            return false
        case "Device":
            guard let data = record["data"] as? Data, let plain = try? SyncCrypto.open(data, using: key),
                  let device = try? JSONDecoder().decode(Device.self, from: plain), device.id != host.device.id else { return false }
            devices.removeAll { $0.id == device.id }
            devices.append(device)
            devices.sort { $0.name < $1.name }
            saveCachedDevices()
            return false
        case "Content":
            guard let asset = record["asset"] as? CKAsset, let url = asset.fileURL, let sealed = try? Data(contentsOf: url),
                  let plain = try? SyncCrypto.open(sealed, using: key),
                  let content = try? PropertyListDecoder().decode(ClipContent.self, from: plain),
                  let id = UUID(uuidString: String(record.recordID.recordName.dropFirst(8))) else { return false }
            if host.clip(id) != nil || missingContent.contains(id) {
                host.storeContent(content, for: id)
                missingContent.remove(id)
                if let hash = record["hash"] as? String {
                    host.setSyncData(Data(SyncCrypto.contentMark(hash, using: key).utf8), forKey: "ck.content.\(id.uuidString)")
                }
                host.clippingsChanged()
            }
            return false
        case "Item":
            guard let data = record["data"] as? Data, let plain = try? SyncCrypto.open(data, using: key),
                  let item = try? SyncMerge.decode(SyncRecord.self, from: plain) else { return false }
            return apply(item)
        default:
            return false
        }
    }

    @discardableResult
    private func apply(_ item: SyncRecord) -> Bool {
        if item.kind == .setting {
            if let local = stamps[item.id], item.updatedAt <= local { return false }
            guard host.acceptsSetting(item.id), let payload = item.payload,
                  let dict = try? PropertyListSerialization.propertyList(from: payload, format: nil) as? [String: Any],
                  let value = dict["v"] else { return false }
            host.defaults.set(value, forKey: item.id)
            var s = stamps
            s[item.id] = item.updatedAt
            stamps = s
            host.remoteSettingsChanged()
            return true
        }
        if let missing = host.applyRemote(item) { missingContent.insert(missing) }
        return true
    }

    private func fetchMissingContent(key: SymmetricKey) async {
        missingContent = Set(missingContent.filter { host.clip($0) != nil && !host.hasContent($0) })
        pendingContent = missingContent.count
        guard !missingContent.isEmpty else { return }
        let ids = missingContent.map { recordID("Content_\($0.uuidString)") }
        for start in stride(from: 0, to: ids.count, by: 100) {
            let chunk = Array(ids[start..<min(start + 100, ids.count)])
            guard let results = try? await cloud.records(for: chunk) else { continue }
            for (_, result) in results {
                if case .success(let record) = result { _ = handle(record, key: key) }
            }
        }
        pendingContent = missingContent.count
    }

    /// Brings down one clipping's bytes, for a device that leaves them in iCloud until they're
    /// wanted. Returns whether they're here now.
    @discardableResult
    public func fetchContent(_ id: UUID) async -> Bool { await fetchContent([id]) }

    @discardableResult
    public func fetchContent(_ ids: [UUID]) async -> Bool {
        let wanted = ids.filter { !host.hasContent($0) }
        guard !wanted.isEmpty else { return true }
        guard enabled, let key else { return false }
        missingContent.formUnion(wanted)
        await fetchMissingContent(key: key)
        return wanted.allSatisfy { host.hasContent($0) }
    }

    /// Forgets how far fetching got, so the next one brings every record again (a phone keeping
    /// more history than before needs the older ones).
    public func fetchEverythingAgain() {
        // A flag rather than clearing the token: a fetch already running would write it back.
        host.setSyncData(Data("1".utf8), forKey: "ck.refetch")
        pull()
    }

    private func keyChangedElsewhere() {
        host.deleteSyncKey()
        key = nil
        pollTimer?.invalidate()
        status = .needsPassphrase
        keyringExists = false
        askForPassphrase()
    }

    @ObservationIgnored private var askedThisLaunch = false

    /// Sync is on but waiting for the passphrase: nothing syncs until it's entered, so say so
    /// (on the Mac, by opening Settings at Sync, once per launch) rather than waiting to be noticed.
    private func askForPassphrase() {
        guard enabled, !askedThisLaunch else { return }
        askedThisLaunch = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.host.passphraseNeeded() }
        }
    }

    // MARK: Zone, keyring, devices, subscription

    private func ensureZone() async throws {
        if host.defaults.string(forKey: "ck.zoneReady") == zoneID.zoneName { return }
        try await cloud.createZone(zoneID)
        host.defaults.set(zoneID.zoneName, forKey: "ck.zoneReady")
    }

    private func fetchKeyring() async throws -> SyncCrypto.Keyring? {
        do {
            let record = try await cloud.record(for: recordID("Keyring"))
            remember(record)
            guard let data = record["data"] as? Data else { return nil }
            return try? SyncMerge.decode(SyncCrypto.Keyring.self, from: data)
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            host.defaults.removeObject(forKey: "ck.zoneReady")
            try await ensureZone()
            return nil
        }
    }

    /// The wrapped key isn't a secret by itself: it only opens with the passphrase.
    private func saveKeyring(_ keyring: SyncCrypto.Keyring) async throws {
        let record = baseRecord("Keyring", type: "Keyring")
        record["data"] = try SyncMerge.encode(keyring) as CKRecordValue
        let (results, _) = try await cloud.modify(saving: [record], deleting: [], savePolicy: .allKeys, atomically: true)
        for (_, result) in results { if case .success(let saved) = result { remember(saved) } }
    }

    private func publishDevice() async {
        guard let key else { return }
        let info = host.device
        let device = Device(id: info.id, name: info.name, lastSeen: Date(), appVersion: info.appVersion, activity: info.activity, kind: info.kind)
        guard let plain = try? JSONEncoder().encode(device), let sealed = try? SyncCrypto.seal(plain, using: key) else { return }
        let record = baseRecord("Device_\(info.id)", type: "Device")
        record["data"] = sealed as CKRecordValue
        if let (results, _) = try? await cloud.modify(saving: [record], deleting: [], savePolicy: .allKeys, atomically: true) {
            for (_, result) in results { if case .success(let saved) = result { remember(saved) } }
        }
    }

    /// This Mac's copy or paste counts changed: share them shortly. Counts are whole-day
    /// totals in this Mac's own record, so a late or repeated save never counts twice.
    public func activityChanged() {
        guard key != nil, !activityPublishScheduled else { return }
        activityPublishScheduled = true
        let delay = ProcessInfo.processInfo.environment["PASTELENS_ACTIVITY_DELAY"].flatMap(Double.init) ?? 30
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                self?.activityPublishScheduled = false
                Task { await self?.publishDevice() }
            }
        }
    }

    /// The other Macs as last seen. Change fetches only bring what changed, so without this
    /// a relaunch wouldn't know about Macs that haven't changed since.
    private func loadCachedDevices() {
        guard let data = host.syncData(forKey: "ck.devices"),
              let cached = try? JSONDecoder().decode([Device].self, from: data) else { return }
        devices = cached.filter { $0.id != host.device.id }
    }

    private func saveCachedDevices() {
        host.setSyncData(try? JSONEncoder().encode(devices), forKey: "ck.devices")
    }

    /// Asks CloudKit to wake PasteLens when another Mac changes something.
    private func subscribe() async {
        host.registerForRemoteNotifications()
        let id = "pastelens-zone-\(zoneID.zoneName)"
        guard host.defaults.string(forKey: "ck.subscribed") != id else { return }
        if (try? await cloud.subscribe(to: zoneID, id: id)) != nil { host.defaults.set(id, forKey: "ck.subscribed") }
    }

    public func describe(_ error: Error) -> String {
        guard let ck = error as? CKError else { return error.localizedDescription }
        switch ck.code {
        case .networkUnavailable, .networkFailure: return "Offline. PasteLens will sync when you're connected."
        case .quotaExceeded: return "Your iCloud storage is full."
        case .notAuthenticated: return Self.signIn
        case .serviceUnavailable, .requestRateLimited, .zoneBusy: return "iCloud is busy. PasteLens will try again shortly."
        case .missingEntitlement, .badContainer: return "This copy of PasteLens isn't set up for iCloud."
        case .invalidArguments where ck.localizedDescription.contains("production schema"):
            return "iCloud isn't ready for PasteLens yet. It will keep trying."
        case _ where ck.localizedDescription.contains("Invalid bundle ID"):
            // Apple can take a while to accept a newly registered app.
            return "iCloud doesn't recognize this version of PasteLens yet. Try again later."
        default: return ck.localizedDescription
        }
    }
}
