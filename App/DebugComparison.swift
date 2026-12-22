#if DEBUG
import AppKit
import PasteLensKit
import ScreenCaptureKit
import SwiftUI

/// Debug builds only. `PASTELENS_DEBUG_COMPARISON=<folder>`, in a test copy (`APP_STORE`) with its
/// own `PASTELENS_DEFAULTS_SUITE`; starts nothing else, and writes report.txt. What it does is
/// `PASTELENS_DEBUG_STEP`:
///   shots         draws Welcome, the comparison, the menu, Quick Paste at its narrowest and
///                 the Library's tip to PNGs, light and dark
///   launch-close  shows whatever a launch would, then closes it as the user would
///   launch-try    shows whatever a launch would, presses both Try It buttons and the Library
///                 tip's Dismiss, then closes with Got It
///   launch-quit   shows whatever a launch would, then quits with it still open
///   store         draws the Library, Quick Paste and its filters on made-up clippings, for the
///                 App Store pictures (build Debug with APPSTORE so they show that version)
/// Windows are moved off the left of every screen; the menu shows for a moment.
@MainActor
enum DebugComparison {
    private static var out = URL(fileURLWithPath: NSTemporaryDirectory())
    private static var report = ""

    private static func note(_ line: String) {
        report += line + "\n"
        try? report.write(to: out.appending(path: "report.txt"), atomically: true, encoding: .utf8)
    }

    static func run(folder: String, menu fill: @escaping (NSMenu) -> Void) {
        let env = ProcessInfo.processInfo.environment
        guard env["PASTELENS_DEFAULTS_SUITE"] != nil else {
            NSLog("PasteLens: this test needs PASTELENS_DEFAULTS_SUITE")
            exit(2)
        }
        out = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        Task {
            switch env["PASTELENS_DEBUG_STEP"] {
            case "launch-close": await launch(); WelcomeWindow.shared.debugWindow?.performClose(nil); noteFlags("closed"); exit(0)
            case "launch-try": await launch(); await tryButtons(); exit(0)
            case "launch-quit": await launch(); noteFlags("quitting"); QuitConfirmation.quitNow()
            case "store": await storePictures(); exit(0)
            default: await shots(fill); exit(0)
            }
        }
    }

    private static func noteFlags(_ when: String) {
        let store = AppDefaults.store
        note("\(when): welcomed \(store.bool(forKey: "welcomed")), seenWindowComparison \(store.bool(forKey: WelcomeWindow.seenComparisonKey))")
    }

    private static func launch() async {
        noteFlags("start")
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        let shown = WelcomeWindow.shared.showAtLaunch(newInstall: !AppDefaults.store.bool(forKey: "welcomed"))
        moveAside(WelcomeWindow.shared.debugWindow)
        try? await Task.sleep(for: .seconds(1.5))
        let window = WelcomeWindow.shared.debugWindow
        note("shown \(shown): \(window.map { "\"\($0.title)\" \($0.frame.size), visible \($0.isVisible), key \($0.isKeyWindow)" } ?? "no window")")
        note("front app before \(front), after \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"); PasteLens active \(NSApp.isActive)")
        note("visible windows: \(NSApp.windows.filter(\.isVisible).map(\.title))")
        noteFlags("showing")
    }

    private static func tryButtons() async {
        let window = WelcomeWindow.shared.debugWindow
        // As a click on the window would.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(0.7))
        note("clicked: PasteLens active \(NSApp.isActive)")
        click(231, 305, in: window)
        try? await Task.sleep(for: .seconds(1))
        let panel = NSApp.windows.first { $0 is KeyPanel }
        note("Quick Paste open \(panel?.isVisible ?? false), key \(panel?.isKeyWindow ?? false); front app \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"), PasteLens active \(NSApp.isActive); comparison still open \(window?.isVisible ?? false)")
        QuickPastePanel.shared.close()
        try? await Task.sleep(for: .seconds(0.5))
        note("Quick Paste closed: front app \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"), key window \(NSApp.keyWindow?.title ?? "none")")
        click(490, 305, in: window)
        try? await Task.sleep(for: .seconds(1))
        let library = MainWindow.shared.debugWindow
        moveAside(library)
        note("Library open \(MainWindow.shared.isOpen), comparison still open \(window?.isVisible ?? false)")
        await capture(library, "tip-before")
        if let height = library?.frame.height { click(library!.frame.width * 553 / 1100, height - 18, in: library) }
        try? await Task.sleep(for: .seconds(0.7))
        note("tip dismissed \(AppDefaults.store.bool(forKey: QuickPasteTip.dismissedKey))")
        await capture(library, "tip-after")
        noteFlags("before Got It")
        click(502, 361, in: window)
        try? await Task.sleep(for: .seconds(0.3))
        note("comparison open \(WelcomeWindow.shared.debugWindow != nil)")
        noteFlags("closed")
    }

    /// Clicks a point in a window, measured from its top left, without moving the pointer.
    private static func click(_ x: Double, _ y: Double, in window: NSWindow?) {
        guard let window else { return }
        let point = NSPoint(x: x, y: window.frame.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    private static func shots(_ fill: @escaping (NSMenu) -> Void) async {
        let store = ClipStore.shared
        if store.db.totalCount == 0 {
            for text in ["Meeting moved to 3 pm on Thursday", "https://example.com/invoices/2041", "Thanks, that works for me.",
                         "42 Harbor Street, Portland", "SELECT name FROM customers ORDER BY name;"] { _ = store.add(.text(text)) }
        }
        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for page in 0..<4 {
                await shoot(WelcomeView(tryQuickPaste: {}, done: {}, page: page), "welcome-\(page + 1)-\(look)")
            }
            await shoot(ComparisonView(tryQuickPaste: {}, done: {}), "existing-user-\(look)")
            let keys = Preferences.shared.hotKeys
            Preferences.shared.hotKeys = [:]
            await shoot(ComparisonView(tryQuickPaste: {}, done: {}), "existing-user-no-shortcuts-\(look)")
            Preferences.shared.hotKeys = keys

            let state = MainWindow.shared.state
            MainWindow.shared.show()
            let library = MainWindow.shared.debugWindow
            library?.setContentSize(NSSize(width: 1100, height: 680))
            moveAside(library)
            for (name, section) in [("history", .clips(.history)), ("snippets", .snippets), ("filters", .filters), ("activity", .activity)] as [(String, MainState.Section)] {
                state.section = section
                try? await Task.sleep(for: .seconds(1))
                note("\(name): window title \"\(library?.title ?? "-")\", subtitle \"\(library?.subtitle ?? "-")\", isOpen \(MainWindow.shared.isOpen)")
                await capture(library, "library-\(name)-\(look)")
            }
            state.section = .clips(.history)
            state.query = "invoices"
            try? await Task.sleep(for: .seconds(1))
            note("searching: subtitle \"\(library?.subtitle ?? "-")\"")
            state.query = ""
            library?.orderOut(nil)

            QuickPastePanel.shared.show()
            let panel = NSApp.windows.first { $0 is KeyPanel }
            for width in [640.0, 880, 1100] {
                panel?.setContentSize(NSSize(width: width, height: 360))
                moveAside(panel)
                try? await Task.sleep(for: .seconds(0.7))
                await capture(panel, "quick-paste-\(Int(width))-\(look)")
            }
            panel?.setContentSize(NSSize(width: 640, height: 360))
            moveAside(panel)
            QuickPastePanel.shared.model.query = "e"
            try? await Task.sleep(for: .seconds(0.7))
            await capture(panel, "quick-paste-640-search-\(look)")
            // What the match count and the iCloud size together leave the hints at 640.
            await shoot(QuickPasteView(model: QuickPastePanel.shared.model).footer.frame(width: 510), "footer-crowded-\(look)")
            QuickPastePanel.shared.close()
            await shootMenu(fill, "menu-\(look)")
        }
        let menu = NSMenu()
        fill(menu)
        note("sent to ToolHUD: \(HubItem.items(of: menu).prefix(5).map { "\($0.title)|key \($0.key)|icon \($0.imageInTitle ?? false)" })")
        note("done")
    }

    private static func storePictures() async {
        let store = ClipStore.shared
        if store.db.totalCount == 0 { fillForStore(store) }
        AppDefaults.store.set(true, forKey: QuickPasteTip.dismissedKey)
        KeyPanel.takesKeys = false
        let clips = store.search(in: .history, limit: 50).clips
        let image = clips.first { $0.kind == .image }
        let mail = clips.first { $0.previewText.contains("quick reply") }
        for dark in [true, false] {
            let look = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let state = MainWindow.shared.state
            MainWindow.shared.show()
            let library = MainWindow.shared.debugWindow
            library?.setContentSize(NSSize(width: 1200, height: 740))
            moveAside(library)
            for (name, section) in [("history", .clips(.history)), ("snippets", .snippets), ("filters", .filters), ("activity", .activity)] as [(String, MainState.Section)] {
                state.section = section
                if name == "history", let image { state.selection = [image.id] }
                try? await Task.sleep(for: .seconds(1.2))
                await capture(library, "store-\(name)-\(look)")
            }
            library?.orderOut(nil)
            QuickPastePanel.shared.show()
            let panel = NSApp.windows.first { $0 is KeyPanel }
            panel?.setContentSize(NSSize(width: 1000, height: 560))
            moveAside(panel)
            try? await Task.sleep(for: .seconds(1))
            await capture(panel, "store-quickpaste-\(look)")
            QuickPastePanel.shared.model.filterMode = mail
            try? await Task.sleep(for: .seconds(1))
            await capture(panel, "store-quickpaste-filters-\(look)")
            QuickPastePanel.shared.model.filterMode = nil
            QuickPastePanel.shared.close()
        }
        note("done")
    }

    /// Everyday text, with no real people or other companies' apps.
    private static func fillForStore(_ store: ClipStore) {
        let mail = ("com.apple.mail", "Mail"), notes = ("com.apple.Notes", "Notes"), safari = ("com.apple.Safari", "Safari")
        let messages = ("com.apple.MobileSMS", "Messages"), preview = ("com.apple.Preview", "Preview"), terminal = ("com.apple.Terminal", "Terminal")
        func picture(_ a: NSColor, _ b: NSColor, _ text: String) -> ClipContent {
            let image = NSImage(size: NSSize(width: 1200, height: 800), flipped: true) { rect in
                NSGradient(starting: a, ending: b)?.draw(in: rect, angle: 40)
                (text as NSString).draw(at: NSPoint(x: 80, y: 80), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 180), .foregroundColor: NSColor.white])
                return true
            }
            let png = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) } ?? Data()
            return ClipContent(representations: [.init(type: UTI.png, data: png)])
        }
        let list: [(ClipContent, String?, (String, String))] = [
            (.text("Measure twice, cut once."), nil, notes),
            (.text("Guest network: Maple House\nAsk at the desk for today's code"), "Guest Wi-Fi", notes),
            (.text("Confirmation: table for four on Saturday at 7:30, near the window."), nil, mail),
            (picture(.systemOrange, .systemPink, "Trail map"), nil, preview),
            (.text("SELECT id, title FROM clips\nWHERE pinned = 1\nORDER BY copied_at DESC;"), nil, terminal),
            (.text("Olive oil\nLemons\nFresh basil\nParmesan\nSpaghetti"), "Pasta night", notes),
            (.text("#1E88E5"), nil, preview),
            (.text("https://stevemanke.com/pastelens/"), nil, safari),
            (.text("Thanks for the quick reply. Thursday at 2 works for me, and I'll send the agenda tomorrow morning."), nil, mail),
            (picture(.systemTeal, .systemIndigo, "Q3 plan"), nil, preview),
            (.text("The train leaves at 9:42 from platform 3. Can you bring the blue folder?"), nil, messages),
        ]
        // Newest last, from yesterday to two minutes ago.
        let minutesAgo = [1500.0, 700, 420, 300, 190, 130, 75, 48, 21, 9, 2]
        for ((content, title, source), minutes) in zip(list, minutesAgo) {
            let clip = store.add(content, title: title, source: (source.0, source.1), createdAt: Date().addingTimeInterval(-minutes * 60))
            if title != nil { store.setPinned([clip.id], true) }
        }
    }

    // MARK: Pictures

    private static func moveAside(_ window: NSWindow?) {
        window?.setFrameOrigin(NSPoint(x: (NSScreen.screens.map(\.frame.minX).min() ?? 0) - 3000, y: 200))
    }

    private static func shoot(_ view: some View, _ name: String) async {
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: hosting.fittingSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        moveAside(window)
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(0.7))
        await capture(window, name)
        window.close()
    }

    /// The menu tracks in a run loop of its own, where main actor tasks wait, so the picture is
    /// taken off the main actor and a timer closes the menu.
    private static func shootMenu(_ fill: (NSMenu) -> Void, _ name: String) async {
        let menu = NSMenu()
        fill(menu)
        menu.appearance = NSApp.appearance
        let url = out.appending(path: "\(name).png")
        let picture = Task.detached { () -> String in
            try? await Task.sleep(for: .seconds(0.5))
            guard let windows = try? await SCShareableContent.currentProcess.windows else { return "no window list" }
            let menus = windows.filter { $0.isOnScreen && $0.windowLayer >= Int(CGWindowLevelForKey(.popUpMenuWindow)) }
            guard let window = menus.max(by: { $0.frame.height < $1.frame.height }) else {
                return "no menu window in \(windows.map { "\($0.windowLayer) \($0.frame)" })"
            }
            return await save(window, to: url) ?? "\(window.frame.size)"
        }
        let close = Timer(timeInterval: 1.5, repeats: false) { _ in MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() } }
        RunLoop.main.add(close, forMode: .common)
        // Never leave a menu open on someone's screen.
        let stuck = DispatchWorkItem { exit(4) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: stuck)
        let screen = NSScreen.screens.first?.visibleFrame ?? .zero
        menu.popUp(positioning: nil, at: NSPoint(x: screen.minX + 20, y: screen.maxY - 20), in: nil)
        stuck.cancel()
        note("\(name): \(await picture.value)")
    }

    private static func capture(_ window: NSWindow?, _ name: String) async {
        guard let window else { return note("\(name): no window") }
        let all = try? await SCShareableContent.currentProcess.windows
        guard let match = all?.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { return note("\(name): not found") }
        if let problem = await save(match, to: out.appending(path: "\(name).png")) { note("\(name): \(problem)") }
    }

    /// An app may take pictures of its own windows without the Screen Recording permission.
    /// - Returns: what went wrong, if anything.
    nonisolated private static func save(_ window: SCWindow, to url: URL) async -> String? {
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * 2)
        configuration.height = Int(window.frame.height * 2)
        configuration.showsCursor = false
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
            return nil
        } catch { return error.localizedDescription }
    }
}
#endif
