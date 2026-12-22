import Observation
import PasteLensKit
import PasteLensSync
import UIKit
import UniformTypeIdentifiers

/// The iPhone's clipboard. iOS lets apps notice that it changed and what sort of thing is on
/// it without asking; reading it needs the person to tap a paste button.
@Observable
@MainActor
final class Clipboard {
    static let shared = Clipboard()

    /// What's waiting to be added, such as "Link on the clipboard". Nil when there's nothing new.
    private(set) var waiting: String?

    private static let seenKey = "clipboard.seenChange"
    @ObservationIgnored private var seen: Int {
        get { UserDefaults.standard.integer(forKey: Self.seenKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.seenKey) }
    }

    /// Looks again when the app comes to the front or something is copied in it.
    func check() async {
        let board = UIPasteboard.general
        let change = board.changeCount
        guard change != seen else { waiting = nil; return }
        let hint: String
        if board.hasImages { hint = "New image on the clipboard" }
        else if board.hasURLs { hint = "New link on the clipboard" }
        else if board.hasStrings {
            let found = try? await board.detectedPatterns(for: [\.probableWebURL, \.emailAddresses, \.phoneNumbers])
            if found?.contains(\.probableWebURL) == true { hint = "New link on the clipboard" }
            else if found?.contains(\.emailAddresses) == true { hint = "New text with an email address" }
            else if found?.contains(\.phoneNumbers) == true { hint = "New text with a phone number" }
            else { hint = "New text on the clipboard" }
        } else { waiting = nil; return }
        // Unless something else was copied, or this was saved or dismissed, in the meantime.
        if board.changeCount == change, change != seen { waiting = hint }
    }

    /// Hides the offer until something else is copied.
    func dismiss() {
        seen = UIPasteboard.general.changeCount
        waiting = nil
    }

    /// Adds what the paste button handed over.
    func add(_ providers: [NSItemProvider], to library: PhoneLibrary, bin: UUID? = nil) async {
        let contents = await ItemReader.contents(from: providers)
        for content in contents {
            let clip = library.add(content, imageSize: ClipImage.pixelSize(content))
            if let bin { library.setInPastebin(clip.id, bin, true) }
        }
        if contents.isEmpty {
            AppModel.shared.say("PasteLens can't keep that kind of item", symbol: "exclamationmark.triangle.fill")
        } else {
            AppModel.shared.say(contents.count == 1 ? "Added" : "Added \(contents.count) clippings")
        }
    }

    /// Adds what's on the clipboard without a paste button, for the Save Clipboard control. iOS asks
    /// the person first, unless they've allowed it in Settings.
    func save(to library: PhoneLibrary) async {
        // iOS refuses to hand over the clipboard until the app is fully in front.
        for _ in 0..<30 where UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(100)) }
        let board = UIPasteboard.general
        guard board.numberOfItems > 0 else { return AppModel.shared.say("The clipboard is empty", symbol: "clipboard") }
        let contents = await ItemReader.contents(from: board.itemProviders)
        guard !contents.isEmpty else {
            let keeps = board.hasStrings || board.hasURLs || board.hasImages
            return AppModel.shared.say(keeps ? "PasteLens wasn't allowed to paste" : "PasteLens can't keep that kind of item", symbol: "exclamationmark.triangle.fill")
        }
        for content in contents { library.add(content, imageSize: ClipImage.pixelSize(content)) }
        dismiss()
        AppModel.shared.say(contents.count == 1 ? "Saved" : "Saved \(contents.count) clippings")
    }

    // MARK: Copying

    /// Puts a clipping on the clipboard with every format other apps here can use. A secret
    /// stays off the person's other devices and leaves the clipboard when it's deleted here.
    @discardableResult
    func copy(_ content: ClipContent, secretUntil: Date? = nil, isSecret: Bool = false) -> Bool {
        let item = Self.item(for: content)
        guard !item.isEmpty else { return false }
        var options: [UIPasteboard.OptionsKey: Any] = [:]
        if isSecret {
            options[.localOnly] = true
            options[.expirationDate] = secretUntil ?? Date().addingTimeInterval(120)
        }
        UIPasteboard.general.setItems([item], options: options)
        dismiss()
        return true
    }

    @discardableResult
    func copy(text: String) -> Bool { copy(.text(text)) }

    static func item(for content: ClipContent) -> [String: Any] {
        var item: [String: Any] = [:]
        for representation in content.representations {
            switch representation.type {
            case UTI.url: item[UTI.url] = String(data: representation.data, encoding: .utf8).flatMap(URL.init(string:))
            case UTI.rtf, UTI.rtfd, UTI.html, UTI.png, UTI.jpeg, UTI.heic, UTI.pdf: item[representation.type] = representation.data
            case UTI.tiff:
                // Few iPhone apps take TIFF, which is what Macs copy screenshots as.
                if content.data(for: UTI.png) == nil { item[UTI.png] = UIImage(data: representation.data)?.pngData() }
            default: break
            }
        }
        if let text = content.plainText, !text.isEmpty { item[UTI.plainText] = text }
        return item
    }
}
