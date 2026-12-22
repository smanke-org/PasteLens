import CloudKit
import CryptoKit
import Foundation
import Testing
import PasteLensKit
@testable import PasteLensSync

private let passphrase = "correct horse battery"

@MainActor
@Suite struct PhoneSyncTests {
    let server = FakeServer()

    /// A Mac with sync on, and a phone that joined it.
    func pair(prepare: (TestMac) -> Void = { _ in }) async throws -> (TestMac, TestPhone) {
        let mac = TestMac(server)
        prepare(mac)
        try await mac.sync.setUp(passphrase: passphrase)
        await mac.syncNow()
        let phone = try TestPhone(server)
        try await phone.library.sync.setUp(passphrase: passphrase)
        await phone.syncNow()
        return (mac, phone)
    }

    @Test func phoneGetsHistoryAndLeavesContentInTheCloud() async throws {
        let png = ClipContent(representations: [.init(type: UTI.png, data: Data((0..<5_000).map { UInt8($0 % 251) }))])
        var image: Clipping!
        let (_, phone) = try await pair { mac in
            for i in 0..<120 { mac.copy(.text("Clipping number \(i)")) }
            image = mac.copy(png)
        }
        let library = phone.library!
        #expect(library.count(.history) == 121)
        #expect(library.search("number 57", in: .history).clips.first?.previewText == "Clipping number 57")
        #expect(!library.hasContent(image.id))
        #expect(phone.cloud.assetDownloads == 0)
        #expect(await library.fetchedContent(for: image.id) == png)
        #expect(phone.cloud.assetDownloads == 1)
        #expect(library.sync.devices.map(\.name) == ["Test Mac"])
    }

    @Test func wrongPassphraseIsRefused() async throws {
        let mac = TestMac(server)
        try await mac.sync.setUp(passphrase: passphrase)
        let phone = try TestPhone(server)
        await #expect(throws: SyncCrypto.CryptoError.self) { try await phone.library.sync.setUp(passphrase: "wrong") }
        #expect(phone.keys.key == nil)
        #expect(!phone.library.sync.enabled)
    }

    @Test func keepsOnlyItsWindowAndWidensIt() async throws {
        var old: Clipping!, pinned: Clipping!
        let (_, phone) = try await pair { mac in
            mac.copy(.text("today"))
            old = mac.copy(.text("two months ago"), daysAgo: 60)
            pinned = mac.copy(.text("old but pinned"), daysAgo: 60) { $0.pinned = true }
        }
        let library = phone.library!
        #expect(library.clip(old.id) == nil)
        #expect(library.clip(pinned.id) != nil)
        library.historyDays = 90
        await phone.syncNow()
        #expect(library.clip(old.id)?.previewText == "two months ago")
    }

    /// The one that matters most: making room on the phone must not touch the Macs.
    @Test(.timeLimit(.minutes(1))) func trimmingNeverDeletesElsewhere() async throws {
        let (mac, phone) = try await pair { mac in
            for i in 0..<30 { mac.copy(.text("Clipping \(i)"), daysAgo: Double(i)) }
        }
        phone.library.historyDays = 7
        phone.library.trim()
        #expect(phone.library.count(.history) == 7)
        await phone.syncNow()
        await mac.syncNow()
        #expect(mac.clips.count == 30)
        // And again after a relaunch, once sync has reconnected.
        try phone.reopen()
        phone.library.sync.start()
        while phone.library.sync.status != .idle { try await Task.sleep(for: .milliseconds(10)) }
        phone.library.add(.text("proof that sync is running"))
        phone.library.trim()
        await phone.syncNow()
        await mac.syncNow()
        #expect(mac.clips.count == 31)
        #expect(phone.library.count(.history) == 8)
        #expect(try server.deletedItems(key: mac.key!).isEmpty)
    }

    @Test func deletingOnThePhoneDeletesEverywhere() async throws {
        var clip: Clipping!
        let (mac, phone) = try await pair { mac in clip = mac.copy(.text("delete me")); mac.copy(.text("keep me")) }
        phone.library.delete([clip.id])
        await phone.syncNow()
        await mac.syncNow()
        #expect(mac.clips.values.map(\.previewText) == ["keep me"])
        #expect(server.names("Content_").count == 1)
    }

    @Test func addingAndPinningReachTheMac() async throws {
        let (mac, phone) = try await pair()
        let clip = phone.library.add(.text("from the phone"))
        phone.library.setPinned(clip.id, true)
        await phone.syncNow()
        await mac.syncNow()
        #expect(mac.clips[clip.id]?.pinned == true)
        #expect(mac.contents[clip.id]?.plainText == "from the phone")
        #expect(mac.sync.devices.first?.kind == "iPhone")
    }

    @Test func pastebinsMadeAndDeletedOnThePhoneReachTheMac() async throws {
        var clip: Clipping!
        let (mac, phone) = try await pair { mac in clip = mac.copy(.text("shopping list"), daysAgo: 20) }
        let library = phone.library!
        var bin = Pastebin(name: "Errands")
        library.savePastebin(bin)
        library.setInPastebin(clip.id, bin.id, true)
        bin = try #require(library.library.pastebins.first { $0.id == bin.id })
        bin.name = "Chores"
        library.savePastebin(bin)
        await phone.syncNow()
        await mac.syncNow()
        #expect(mac.library.pastebins.first { $0.id == bin.id }?.name == "Chores")
        #expect(mac.clips[clip.id]?.pastebinIDs == [bin.id])

        library.deletePastebin(bin.id)
        #expect(library.clip(clip.id)?.inHistory == true)
        await phone.syncNow()
        await mac.syncNow()
        #expect(!mac.library.pastebins.contains { $0.id == bin.id })
        #expect(mac.clips[clip.id]?.inHistory == true)
        #expect(mac.clips[clip.id]?.pastebinIDs == [])
        // It stays deleted when the phone starts again.
        try phone.reopen()
        #expect(!phone.library.library.pastebins.contains { $0.id == bin.id })
    }

    /// The hash beside each clipping's content, as anyone who can read the iCloud data sees it.
    private var hashes: [String] {
        server.lock.withLock { server.records.values.compactMap { $0.record["hash"] as? String } }
    }

    @Test func contentHashesDontGiveAwayTheText() async throws {
        let (mac, phone) = try await pair { mac in mac.copy(.text("hunter2")) }
        phone.library.add(.text("swordfish"))
        await phone.syncNow()
        await mac.syncNow()
        #expect(hashes.count == 2)
        #expect(hashes.allSatisfy(SyncCrypto.isKeyedMark))
        for word in ["hunter2", "swordfish"] {
            #expect(!hashes.contains { $0.contains(SyncCrypto.sha256Hex(Data(word.utf8))) })
        }
    }

    @Test func plainHashesFromOlderVersionsAreReplaced() async throws {
        var clips: [Clipping] = []
        let (mac, phone) = try await pair { mac in for i in 0..<200 { clips.append(mac.copy(.text("Clipping \(i)"))) } }
        /// As 1.3.4 leaves them in iCloud. `announced` is whether devices still have to fetch them.
        func makePlain(_ clips: [Clipping], announced: Bool) {
            server.lock.withLock {
                for clip in clips {
                    let id = server.records.keys.first { $0.recordName == "Content_\(clip.id.uuidString)" }!
                    server.version += 1
                    server.records[id]!.record["hash"] = clip.contentHash as CKRecordValue
                    server.records[id]!.version = server.version
                    if announced { server.log.append((id, false)) }
                }
            }
        }
        func assets() -> [Data] { server.lock.withLock { server.records.values.compactMap(\.asset) }.sorted { $0.lexicographicallyPrecedes($1) } }
        let before = assets()
        // A Mac that synced all of this with 1.3.4 and was just updated.
        makePlain(clips, announced: false)
        for clip in clips { mac.bookkeeping["ck.content.\(clip.id.uuidString)"] = Data(clip.contentHash.utf8) }
        mac.bookkeeping["ck.hashesKeyed"] = nil
        await mac.syncNow()
        #expect(hashes.count == 200)
        #expect(hashes.allSatisfy(SyncCrypto.isKeyedMark))
        #expect(assets() == before)

        // One more from a Mac that hasn't been updated, noticed by the phone.
        makePlain([clips[0]], announced: true)
        await phone.syncNow()
        #expect(hashes.allSatisfy(SyncCrypto.isKeyedMark))
        #expect(await phone.library.fetchedContent(for: clips[0].id)?.plainText == "Clipping 0")

        // Changing only a clipping's details doesn't send its content again.
        phone.library.setPinned(clips[0].id, true)
        await phone.syncNow()
        await mac.syncNow()
        #expect(assets() == before)
    }

    @Test func somethingWaitingToUploadIsNotTrimmed() async throws {
        let (mac, phone) = try await pair()
        phone.cloud.offline = true
        let clip = phone.library.add(.text("written on a plane"), at: Date().addingTimeInterval(-40 * 86_400))
        await phone.library.sync.flush()
        phone.library.trim()
        #expect(phone.library.clip(clip.id) != nil)
        phone.cloud.offline = false
        await phone.syncNow()
        await mac.syncNow()
        #expect(mac.clips[clip.id] != nil)
        phone.library.trim()
        #expect(phone.library.clip(clip.id) == nil)
    }

    @Test func secretsStayOnThePhone() async throws {
        let (mac, phone) = try await pair()
        let secret = "ghp_" + String(repeating: "a1B2", count: 9)
        let clip = phone.library.add(.text(secret))
        #expect(clip.sensitive)
        #expect(clip.expiresAt != nil)
        #expect(!phone.library.makeSnapshot().items.contains { $0.id == clip.id })
        await phone.syncNow()
        await mac.syncNow()
        #expect(mac.clips.isEmpty)
        #expect(server.names("Item_clipping_").isEmpty)
    }

    @Test func macSettingsAreLeftAlone() async throws {
        let (mac, phone) = try await pair { mac in
            mac.defaults.set("cmd-shift-v", forKey: "hotkey.quickPaste")
            mac.defaults.set(500, forKey: "history.maxDays")
            mac.sync.settingChanged("hotkey.quickPaste")
        }
        #expect(phone.defaults.object(forKey: "hotkey.quickPaste") == nil)
        #expect(phone.library.historyDays == 30)
        phone.library.detectSecrets = false
        await phone.syncNow()
        await mac.syncNow()
        #expect(mac.defaults.string(forKey: "hotkey.quickPaste") == "cmd-shift-v")
        #expect(mac.defaults.integer(forKey: "history.maxDays") == 500)
        #expect(mac.defaults.bool(forKey: "privacy.detectSensitive") == false)
        let shortcut = try #require(try server.item(.setting, "hotkey.quickPaste", key: mac.key!))
        #expect(!shortcut.deleted)
    }

    /// Joining with freshly seeded filters used to overwrite the ones people had edited or deleted.
    @Test func joiningKeepsEditedAndDeletedFilters() async throws {
        var edited: Filter!, deleted: Filter!
        let (mac, phone) = try await pair { mac in
            mac.library.filters[0].name = "My Plain Text"
            mac.library.filters[0].updatedAt = Date().addingTimeInterval(-3_600)
            edited = mac.library.filters[0]
            deleted = mac.library.filters.remove(at: 1)
            mac.tombstones["filter:\(deleted.id.uuidString)"] = Date().addingTimeInterval(-3_600)
        }
        await mac.syncNow()
        #expect(phone.library.library.filters.first { $0.id == edited.id }?.name == "My Plain Text")
        #expect(!phone.library.library.filters.contains { $0.id == deleted.id })
        #expect(mac.library.filters.first { $0.id == edited.id }?.name == "My Plain Text")
        #expect(!mac.library.filters.contains { $0.id == deleted.id })
        try phone.reopen()
        #expect(!phone.library.library.filters.contains { $0.id == deleted.id })
    }

    @Test func shellFiltersSurviveThePhone() async throws {
        let shell = Filter(name: "Shout", steps: [FilterStep(.shell, text1: "tr a-z A-Z")])
        let (mac, phone) = try await pair { $0.library.filters.append(shell) }
        let here = try #require(phone.library.library.filters.first { $0.id == shell.id })
        #expect(here.steps == shell.steps)
        await #expect(throws: FilterError.self) { try await FilterRunner.run(here, on: "x", services: PhoneFilterServices(clipboard: { "" })) }
        await phone.syncNow()
        await mac.syncNow()
        #expect(mac.library.filters.first { $0.id == shell.id }?.steps == shell.steps)
    }

    @Test func editedElsewhereReplacesTheContentHere() async throws {
        var clip: Clipping!
        let long = String(repeating: "first ", count: 600), newer = String(repeating: "second ", count: 600)
        let (mac, phone) = try await pair { mac in clip = mac.copy(.text(long)) { $0.pinned = true } }
        #expect(phone.library.localText(of: phone.library.clip(clip.id)!) == long)
        var changed = ClipBuilder.make(from: .text(newer), source: (nil, nil), origin: "mac")
        changed.id = clip.id
        changed.pinned = true
        mac.clips[clip.id] = changed
        mac.contents[clip.id] = .text(newer)
        mac.sync.mark(.clipping, clip.id.uuidString)
        await mac.syncNow()
        await phone.syncNow()
        #expect(phone.library.localText(of: phone.library.clip(clip.id)!) == newer)
    }
}

@MainActor
@Suite struct PhoneStorageTests {
    let phone: TestPhone
    init() throws { phone = try TestPhone(FakeServer()) }

    @Test func nothingIsStoredAsPlaintext() throws {
        let marker = "Zanzibar quokka 4821"
        phone.library.add(.text(marker + " short"), title: "Title " + marker)
        phone.library.add(.text(String(repeating: marker + " ", count: 400)))
        try phone.shared.addToInbox(InboxItem(title: marker, content: .text(marker + " shared")))
        phone.library.writeSnapshot()
        var files = 0
        for case let file as URL in FileManager.default.enumerator(at: phone.folder, includingPropertiesForKeys: nil)! {
            guard let data = try? Data(contentsOf: file) else { continue }
            files += 1
            for word in ["Zanzibar", "quokka"] {
                #expect(data.range(of: Data(word.utf8)) == nil, "\(file.lastPathComponent) holds plaintext")
                #expect(data.range(of: word.data(using: .utf16LittleEndian)!) == nil)
            }
        }
        #expect(files >= 4)
    }

    @Test func comesBackAfterRelaunch() throws {
        let clip = phone.library.add(.text("still here"), title: "Kept")
        let bin = phone.library.library.pastebins[0].id
        phone.library.setInPastebin(clip.id, bin, true)
        try phone.reopen()
        #expect(phone.library.search("still", in: .pastebin(bin)).clips.map(\.title) == ["Kept"])
        #expect(phone.library.count(.history) == 0)
        #expect(phone.library.content(for: clip.id)?.plainText == "still here")
    }

    @Test func anotherKeyStartsEmpty() throws {
        phone.library.add(.text("sealed with the old key"))
        try phone.reopen(key: SymmetricKey(size: .bits256))
        #expect(phone.library.count(.all) == 0)
        phone.library.add(.text("new"))
        #expect(phone.library.count(.all) == 1)
    }

    @Test func keyboardGetsWholeTextOnly() throws {
        let short = phone.library.add(.text("hello"))
        let long = phone.library.add(.text(String(repeating: "x", count: 5_000)))
        let huge = phone.library.add(.text(String(repeating: "y", count: 30_000)))
        phone.library.setPinned(short.id, true)
        phone.library.writeSnapshot()
        let snapshot = try #require(try phone.shared.readSnapshot())
        #expect(snapshot.pinned == [short.id])
        #expect(Set(snapshot.recent) == [short.id, long.id])
        #expect(!snapshot.items.contains { $0.id == huge.id })
        #expect(snapshot.items.first { $0.id == long.id }?.text.count == 5_000)
        #expect(snapshot.snippets.count == DefaultContent.snippets().count)
        #expect(snapshot.search("hel").first?.id == short.id)
    }

    @Test func shareSheetItemsAreAddedOnce() throws {
        try phone.shared.addToInbox(InboxItem(createdAt: Date().addingTimeInterval(-60), content: .text("shared first")))
        try phone.shared.addToInbox(InboxItem(content: .text("https://example.com")))
        phone.library.importInbox()
        phone.library.importInbox()
        #expect(phone.library.search("", in: .history).clips.map(\.previewText) == ["https://example.com", "shared first"])
    }

    @Test func expiredSecretsGo() throws {
        let clip = phone.library.add(.text("ghp_" + String(repeating: "a1B2", count: 9)))
        phone.library.update(clip.id) { $0.expiresAt = Date().addingTimeInterval(-1) }
        phone.library.trim()
        #expect(phone.library.clip(clip.id) == nil)
    }

    @Test func opensAMonthOfHistoryQuickly() throws {
        let vault = try SealedVault(folder: phone.folder.appendingPathComponent("Big"), key: phone.storeKey)
        let rows: [(String, Data?)] = try (0..<5_000).map { i in
            let text = "Clipping \(i) " + String(repeating: "lorem ipsum dolor ", count: 25)
            let clip = ClipBuilder.make(from: .text(text), source: (nil, "Safari"), origin: "mac", now: Date().addingTimeInterval(-Double(i)))
            return ("clip/\(clip.id.uuidString)", try SyncMerge.encode(clip))
        }
        vault.set(rows)
        let clock = ContinuousClock()
        var opened: PhoneLibrary.Opened?
        let time = try clock.measure { opened = try PhoneLibrary.open(folder: phone.folder.appendingPathComponent("Big"), key: phone.storeKey) }
        print("Opened 5,000 clippings in \(time)")
        #expect(opened?.db.totalCount == 5_000)
        #expect(time < .seconds(5))
    }
}
