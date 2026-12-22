#if DEBUG
import PasteLensKit
import PasteLensSync
import UIKit

/// Made-up clippings for a test run, as if a Mac had synced them.
extension TestRun {
    @MainActor func fill(_ library: PhoneLibrary) {
        let samples = ProcessInfo.processInfo.environment["PL_SAMPLES"]
        guard samples == "1" || samples == "store", library.count(.all) == 0 else { return }
        UserDefaults.standard.set(true, forKey: "welcome.seen")
        if samples == "store" { return fillForStore(library) }
        var minutes = 0.0
        @discardableResult func add(_ content: ClipContent, from source: String, title: String? = nil, after gap: Double) -> UUID {
            minutes += gap
            let clip = library.add(content, title: title, imageSize: ClipImage.pixelSize(content), at: Date().addingTimeInterval(-minutes * 60))
            library.update(clip.id) { $0.sourceName = source }
            return clip.id
        }
        add(.text("The train leaves at 9:42 from platform 3. Can you bring the blue folder?"), from: "Messages", after: 2)
        add(.text("https://developer.apple.com/documentation/uikit/uipastecontrol"), from: "Safari", after: 6)
        add(ClipContent(representations: [.init(type: UTI.png, data: picture(.systemTeal, .systemIndigo, "Q3"))]), from: "Preview", after: 11)
        add(.text("#1E88E5"), from: "Sketch", after: 9)
        let query = add(.text("SELECT id, title FROM clips\nWHERE pinned = 1\nORDER BY copied_at DESC;"), from: "TablePlus", after: 20)
        add(.text("Thanks for the quick reply. Thursday at 2 works for me, and I'll send the agenda tomorrow morning."), from: "Mail", after: 45)
        add(.text("banana\napple\ncherry\napple"), from: "Notes", after: 70)
        let address = add(.text("1 Infinite Loop\nCupertino, CA 95014"), from: "Contacts", title: "Apple's old address", after: 200)
        add(ClipContent(representations: [.init(type: UTI.png, data: picture(.systemOrange, .systemPink, "Map"))]), from: "Snipping", after: 300)
        add(.text((1...400).map { "Line \($0) of a long log that goes on for a while." }.joined(separator: "\n")), from: "Terminal", after: 500)
        library.setPinned(address, true)
        if let bin = library.library.pastebins.first { library.setInPastebin(query, bin.id, true) }
        library.add(.text("ghp_" + String((0..<36).map { _ in "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789".randomElement()! })))
    }

    /// Clippings for the App Store screenshots: everyday text, with no real people or other companies' apps.
    @MainActor private func fillForStore(_ library: PhoneLibrary) {
        var minutes = 0.0
        @discardableResult func add(_ content: ClipContent, from source: String, title: String? = nil, after gap: Double) -> UUID {
            minutes += gap
            let clip = library.add(content, title: title, imageSize: ClipImage.pixelSize(content), at: Date().addingTimeInterval(-minutes * 60))
            library.update(clip.id) { $0.sourceName = source }
            return clip.id
        }
        add(.text("The train leaves at 9:42 from platform 3. Can you bring the blue folder?"), from: "Messages", after: 2)
        add(ClipContent(representations: [.init(type: UTI.png, data: picture(.systemTeal, .systemIndigo, "Q3 plan"))]), from: "Preview", after: 4)
        add(.text("https://stevemanke.com/pastelens/"), from: "Safari", after: 6)
        add(.text("Thanks for the quick reply. Thursday at 2 works for me, and I'll send the agenda tomorrow morning."), from: "Mail", after: 9)
        add(.text("#1E88E5"), from: "Preview", after: 12)
        let list = add(.text("Olive oil\nLemons\nFresh basil\nParmesan\nSpaghetti"), from: "Notes", title: "Pasta night", after: 20)
        let query = add(.text("SELECT id, title FROM clips\nWHERE pinned = 1\nORDER BY copied_at DESC;"), from: "Terminal", after: 31)
        add(ClipContent(representations: [.init(type: UTI.png, data: picture(.systemOrange, .systemPink, "Trail map"))]), from: "Preview", after: 45)
        add(.text("Confirmation: table for four on Saturday at 7:30, near the window."), from: "Mail", after: 80)
        let wifi = add(.text("Guest network: Maple House\nAsk at the desk for today's code"), from: "Notes", title: "Guest Wi-Fi", after: 200)
        add(.text("Measure twice, cut once."), from: "Notes", after: 300)
        library.setPinned(list, true)
        library.setPinned(wifi, true)
        if let bin = library.library.pastebins.first { library.setInPastebin(query, bin.id, true) }
    }

    private func picture(_ a: UIColor, _ b: UIColor, _ text: String) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 800), format: format).pngData { context in
            let gradient = CGGradient(colorsSpace: nil, colors: [a.cgColor, b.cgColor] as CFArray, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1200, y: 800), options: [])
            (text as NSString).draw(at: CGPoint(x: 80, y: 80), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 220), .foregroundColor: UIColor.white])
        }
    }
}
#endif
