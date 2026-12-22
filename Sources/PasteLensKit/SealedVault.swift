import CryptoKit
import Foundation
import SQLite3

/// Data on disk that is never plaintext: rows in an SQLite file and one file per clipping, each
/// sealed with AES-256-GCM in the same "PLE1" format sync uses. The iPhone app keeps its library
/// here and opens it into memory.
///
/// Row names (record kinds and random ids) are readable; nothing anyone copied is.
public final class SealedVault: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let key: SymmetricKey
    public let folder: URL
    /// True when the vault was sealed with another key (restored from a backup onto a new
    /// phone, say) and had to start empty. Sync brings the library back.
    public private(set) var startedOver = false

    private static let check = "vault.check"
    private var filesFolder: URL { folder.appendingPathComponent("Content", isDirectory: true) }

    public init(folder: URL, key: SymmetricKey) throws {
        self.folder = folder
        self.key = key
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Content"), withIntermediateDirectories: true)
        // A backup would hold data only this device's key opens, so leave it out.
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        try open()
        if rowExists(Self.check), data(for: Self.check) == nil {
            try removeEverything()
            startedOver = true
        }
        if !rowExists(Self.check) { set(Data("PasteLens".utf8), for: Self.check) }
    }

    deinit { sqlite3_close(db) }

    private func open() throws {
        let path = folder.appendingPathComponent("Vault.sqlite").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              sqlite3_exec(db, "PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; CREATE TABLE IF NOT EXISTS rows (name TEXT PRIMARY KEY, sealed BLOB NOT NULL) WITHOUT ROWID", nil, nil, nil) == SQLITE_OK else {
            throw FilterError("Couldn't open the PasteLens library: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    // MARK: Rows

    public func set(_ data: Data?, for name: String) { set([(name, data)]) }

    /// Writes (or, with nil, removes) several rows in one transaction.
    public func set(_ items: [(String, Data?)]) {
        guard !items.isEmpty else { return }
        lock.withLock {
            sqlite3_exec(db, "BEGIN", nil, nil, nil)
            for (name, data) in items {
                if let data {
                    guard let sealed = try? SyncCrypto.seal(data, using: key) else { continue }
                    run("INSERT INTO rows (name, sealed) VALUES (?, ?) ON CONFLICT(name) DO UPDATE SET sealed = excluded.sealed", name, sealed)
                } else {
                    run("DELETE FROM rows WHERE name = ?", name, nil)
                }
            }
            if sqlite3_exec(db, "COMMIT", nil, nil, nil) != SQLITE_OK {
                NSLog("PasteLens: couldn't save to the library: \(String(cString: sqlite3_errmsg(db)))")
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            }
        }
    }

    public func data(for name: String) -> Data? {
        lock.withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT sealed FROM rows WHERE name = ?", -1, &statement, nil) == SQLITE_OK else { return nil }
            bind(name, to: statement, at: 1)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return try? SyncCrypto.open(blob(statement, 0), using: key)
        }
    }

    /// Every row whose name starts with `prefix`, with the prefix taken off. Rows that don't open are skipped.
    public func rows(prefix: String) -> [(name: String, data: Data)] {
        let sealed: [(String, Data)] = lock.withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT name, sealed FROM rows WHERE name >= ? AND name < ?", -1, &statement, nil) == SQLITE_OK else { return [] }
            bind(prefix, to: statement, at: 1)
            bind(prefix + "\u{10FFFF}", to: statement, at: 2)
            var found: [(String, Data)] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                found.append((String(cString: sqlite3_column_text(statement, 0)), blob(statement, 1)))
            }
            return found
        }
        return sealed.compactMap { name, data in
            (try? SyncCrypto.open(data, using: key)).map { (String(name.dropFirst(prefix.count)), $0) }
        }
    }

    // MARK: Files

    private func file(_ id: UUID) -> URL { filesFolder.appendingPathComponent(id.uuidString + ".sealed") }

    @discardableResult
    public func storeFile(_ data: Data, for id: UUID) -> Bool {
        guard let sealed = try? SyncCrypto.seal(data, using: key) else { return false }
        return (try? sealed.write(to: file(id), options: .atomic)) != nil
    }

    public func fileData(for id: UUID) -> Data? {
        (try? Data(contentsOf: file(id))).flatMap { try? SyncCrypto.open($0, using: key) }
    }

    public func hasFile(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }
    public func removeFile(_ id: UUID) { try? FileManager.default.removeItem(at: file(id)) }

    public func fileIDs() -> [UUID] {
        ((try? FileManager.default.contentsOfDirectory(atPath: filesFolder.path)) ?? [])
            .compactMap { UUID(uuidString: ($0 as NSString).deletingPathExtension) }
    }

    /// How much room the vault takes on this device.
    public var sizeOnDisk: Int {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])?.compactMap { $0 as? URL } ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Empties the vault.
    public func removeEverything() throws {
        try lock.withLock {
            sqlite3_exec(db, "DELETE FROM rows; VACUUM", nil, nil, nil)
            try? FileManager.default.removeItem(at: filesFolder)
            try FileManager.default.createDirectory(at: filesFolder, withIntermediateDirectories: true)
        }
        set(Data("PasteLens".utf8), for: Self.check)
    }

    // MARK: SQLite

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func rowExists(_ name: String) -> Bool {
        lock.withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT 1 FROM rows WHERE name = ?", -1, &statement, nil) == SQLITE_OK else { return false }
            bind(name, to: statement, at: 1)
            return sqlite3_step(statement) == SQLITE_ROW
        }
    }

    private func run(_ sql: String, _ name: String, _ data: Data?) {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        bind(name, to: statement, at: 1)
        if let data { _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), Self.transient) } }
        if sqlite3_step(statement) != SQLITE_DONE { NSLog("PasteLens: couldn't save \(name): \(String(cString: sqlite3_errmsg(db)))") }
    }

    private func bind(_ text: String, to statement: OpaquePointer?, at index: Int32) {
        sqlite3_bind_text(statement, index, text, -1, Self.transient)
    }

    private func blob(_ statement: OpaquePointer?, _ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
}
