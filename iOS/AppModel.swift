import CryptoKit
import Foundation
import Observation
import PasteLensKit
import PasteLensSync

/// Opens the library once, for the app, its Shortcuts actions and background refreshes alike.
@Observable
@MainActor
final class AppModel {
    static let shared = AppModel()

    enum Phase {
        case opening
        case ready(PhoneLibrary)
        case failed(String)
    }

    private(set) var phase: Phase = .opening
    /// Set when sync needs the passphrase, so the app can ask for it.
    var showsSyncSetup = false
    /// A short confirmation such as "Copied", shown over whatever is on screen.
    private(set) var notice: Notice?

    struct Notice: Equatable {
        var id = UUID()
        var text: String
        var symbol: String
    }

    @ObservationIgnored private var opening: Task<PhoneLibrary, Error>?

    var library: PhoneLibrary? {
        if case .ready(let library) = phase { library } else { nil }
    }

    /// The library, opened first if this is the first use since the app started.
    @discardableResult
    func open() async throws -> PhoneLibrary {
        if let library { return library }
        let task = opening ?? Task { try await self.load() }
        opening = task
        do {
            let library = try await task.value
            phase = .ready(library)
            return library
        } catch {
            // Not kept, so opening is tried again: right after a restart nothing can be read
            // until the phone has been unlocked once.
            opening = nil
            phase = .failed(error.localizedDescription)
            throw error
        }
    }

    private func load() async throws -> PhoneLibrary {
        let test = TestRun.current
        #if LIVE_ICLOUD
        // A development build on the live iCloud: kept apart from the library that synced with
        // the development one, and leaves the Macs' records as they are.
        let live = ".live"
        SyncEngine.replacesPlainHashes = false
        #else
        let live = ""
        #endif
        let folder = test?.folder ?? URL.applicationSupportDirectory.appendingPathComponent("PasteLens\(live)", isDirectory: true)
        let keyName = test == nil ? "library\(live)" : "library.test"
        let opened = try await Task.detached(priority: .userInitiated) {
            try PhoneLibrary.open(folder: folder, key: DeviceKey(account: keyName).loadOrCreate())
        }.value
        var shared: SharedContainer?
        do { shared = try SharedAccess.open() } catch {
            // The app still works without its keyboard and share sheet.
            NSLog("PasteLens: the shared folder isn't available: \(error.localizedDescription)")
        }
        #if !targetEnvironment(simulator)
        // There's one keyboard, so on a real phone a test run leaves it showing the real library.
        if test != nil { shared = nil }
        #endif
        let library = PhoneLibrary(opened, defaults: test?.defaults ?? (live.isEmpty ? .standard : UserDefaults(suiteName: "PasteLens\(live)") ?? .standard), shared: shared,
                                   syncKey: KeychainSyncKey(account: test == nil ? "sync\(live)" : "sync.test"), platform: PhoneAdapter.shared)
        #if DEBUG
        if let test { test.fill(library) }
        #endif
        library.refresh()
        library.sync.start()
        return library
    }

    func say(_ text: String, symbol: String = "checkmark.circle.fill") {
        let new = Notice(text: text, symbol: symbol)
        notice = new
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            if notice == new { notice = nil }
        }
    }
}

/// The sync data key, in this app's own part of the keychain, on this device only.
struct KeychainSyncKey: SyncKeyStore {
    let store: DeviceKey
    init(account: String) { store = DeviceKey(account: account) }
    func load() -> SymmetricKey? { try? store.load() }
    func save(_ key: SymmetricKey) {
        do { try store.save(key) } catch { NSLog("PasteLens: couldn't save the sync key: \(error.localizedDescription)") }
    }
    func delete() { store.delete() }
}

/// A Debug build started with PL_TEST=<name> uses its own library and settings, filled with
/// samples when PL_SAMPLES=1, so screenshots and checks never touch the real one.
struct TestRun: Sendable {
    let name: String
    var folder: URL { URL.temporaryDirectory.appendingPathComponent("PasteLensTest-\(name)", isDirectory: true) }
    var defaults: UserDefaults { UserDefaults(suiteName: "PasteLensTest-\(name)") ?? .standard }

    static let current: TestRun? = {
        #if DEBUG
        ProcessInfo.processInfo.environment["PL_TEST"].map(TestRun.init)
        #else
        nil
        #endif
    }()
}
