import CryptoKit
import Foundation
import PasteLensKit

/// The folder and key the app shares with its keyboard and share extension.
///
/// An app group is also a keychain group, so the one entitlement covers both. The app's other
/// keys (the library's and the sync key) are not in it, and the extensions can't read them.
enum SharedAccess {
    static let key = DeviceKey(account: "shared", accessGroup: SharedContainer.appGroup)

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedContainer.appGroup)?
            .appendingPathComponent("Shared", isDirectory: true)
    }

    /// For the app and the share extension, whichever runs first makes the key.
    static func open() throws -> SharedContainer? {
        guard let folder else { return nil }
        return SharedContainer(folder: folder, key: try key.loadOrCreate())
    }

    /// For the keyboard, which only reads. Nil until the app has run once.
    static func openToRead() throws -> SharedContainer? {
        guard let folder, let key = try key.load() else { return nil }
        return SharedContainer(folder: folder, key: key)
    }
}
