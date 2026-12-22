import CryptoKit
import Foundation

/// What the PasteLens keyboard shows, written by the app whenever the library changes.
/// Text only (a keyboard can't insert images), and never anything that looked like a secret.
public struct KeyboardSnapshot: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID
        public var title: String
        public var text: String
        public var kind: ClipKind
        public init(id: UUID, title: String, text: String, kind: ClipKind) {
            self.id = id
            self.title = title
            self.text = text
            self.kind = kind
        }
    }

    public struct Bin: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID
        public var name: String
        public var symbol: String
        public var items: [UUID]
        public init(id: UUID, name: String, symbol: String, items: [UUID]) {
            self.id = id
            self.name = name
            self.symbol = symbol
            self.items = items
        }
    }

    public var writtenAt: Date
    /// Every clipping the lists below refer to.
    public var items: [Item]
    public var recent: [UUID]
    public var pinned: [UUID]
    public var bins: [Bin]
    public var snippets: [Snippet]

    public init(writtenAt: Date = Date(), items: [Item] = [], recent: [UUID] = [], pinned: [UUID] = [], bins: [Bin] = [], snippets: [Snippet] = []) {
        self.writtenAt = writtenAt
        self.items = items
        self.recent = recent
        self.pinned = pinned
        self.bins = bins
        self.snippets = snippets
    }

    public static let recentLimit = 200
    /// Longer text than this is left to the app.
    public static let textLimit = 20_000
    /// iOS stops keyboards that use much memory, so the whole snapshot stays small.
    public static let totalLimit = 2_000_000

    /// Items matching what's typed in the keyboard's search, best first.
    public func search(_ query: String) -> [Item] {
        FuzzySearch.rank(query, items) { $0.title + "\n" + $0.text }.matches
    }
}

/// Something saved from the share sheet, waiting for the app to add it to the library.
public struct InboxItem: Codable, Sendable, Equatable {
    public var id: UUID
    public var createdAt: Date
    public var title: String?
    public var content: ClipContent
    public init(id: UUID = UUID(), createdAt: Date = Date(), title: String? = nil, content: ClipContent) {
        self.id = id
        self.createdAt = createdAt
        self.title = title
        self.content = content
    }
}

/// The folder the iPhone app shares with its keyboard and share extension. Everything in it is
/// sealed with a key only they can read from the keychain.
public struct SharedContainer: Sendable {
    public static let appGroup = "group.com.smanke.PasteLens"

    public let folder: URL
    private let key: SymmetricKey

    public init(folder: URL, key: SymmetricKey) {
        self.folder = folder
        self.key = key
    }

    private var snapshotFile: URL { folder.appendingPathComponent("Keyboard.sealed") }
    private var inbox: URL { folder.appendingPathComponent("Inbox", isDirectory: true) }

    // MARK: Keyboard

    public func write(_ snapshot: KeyboardSnapshot) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try SyncCrypto.seal(SyncMerge.encode(snapshot), using: key).write(to: snapshotFile, options: .atomic)
    }

    /// nil before the app has written one.
    public func readSnapshot() throws -> KeyboardSnapshot? {
        guard FileManager.default.fileExists(atPath: snapshotFile.path) else { return nil }
        return try SyncMerge.decode(KeyboardSnapshot.self, from: SyncCrypto.open(Data(contentsOf: snapshotFile), using: key))
    }

    public func removeSnapshot() { try? FileManager.default.removeItem(at: snapshotFile) }

    // MARK: Share sheet

    public func addToInbox(_ item: InboxItem) throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try SyncCrypto.seal(encoder.encode(item), using: key).write(to: inbox.appendingPathComponent(item.id.uuidString), options: .atomic)
    }

    /// Hands over each waiting item, oldest first, and removes it once `add` returns.
    public func drainInbox(_ add: (InboxItem) -> Void) {
        let files = (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
        let items = files.compactMap { file -> (URL, InboxItem)? in
            guard let sealed = try? Data(contentsOf: file), let plain = try? SyncCrypto.open(sealed, using: key),
                  let item = try? PropertyListDecoder().decode(InboxItem.self, from: plain) else { return nil }
            return (file, item)
        }
        for (file, item) in items.sorted(by: { $0.1.createdAt < $1.1.createdAt }) {
            add(item)
            try? FileManager.default.removeItem(at: file)
        }
    }
}
