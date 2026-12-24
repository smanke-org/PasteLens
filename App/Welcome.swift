import AppKit
import Combine
import PasteLensKit
import SwiftUI

/// First-launch tour: what PasteLens does, its two windows, the two permissions, and sync.
/// People who had PasteLens before the tour compared the two windows get just that part, once.
@MainActor
final class WelcomeWindow: NSObject, NSWindowDelegate {
    static let shared = WelcomeWindow()
    /// Set when the user closes the window, not when it opens: an update can relaunch PasteLens
    /// while nobody is at the Mac.
    static let seenComparisonKey = "seenWindowComparison"
    private var window: NSWindow?
    #if DEBUG
    var debugWindow: NSWindow? { window }
    #endif
    /// The app in use before PasteLens, for Quick Paste's Try It to go over.
    private var otherApp: NSRunningApplication?
    private var activationObserver: Any?

    /// The tour for a new install, or the comparison for someone who hasn't seen it.
    /// - Returns: whether a window was shown.
    func showAtLaunch(newInstall: Bool) -> Bool {
        if newInstall {
            AppDefaults.store.set(true, forKey: "welcomed")
            show()
            return true
        }
        guard !AppDefaults.store.bool(forKey: Self.seenComparisonKey) else { return false }
        showComparison()
        return true
    }

    func show() {
        open(title: "Welcome to PasteLens", WelcomeView(tryQuickPaste: { [weak self] in self?.tryQuickPaste() }) { [weak self] in self?.window?.performClose(nil) })
        AppPresence.willShowWindow()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Only the comparison, in front of other windows but without taking focus from them.
    private func showComparison() {
        open(title: "PasteLens", ComparisonView(tryQuickPaste: { [weak self] in self?.tryQuickPaste() }) { [weak self] in self?.window?.performClose(nil) })
        window?.orderFrontRegardless()
    }

    private func open(title: String, _ view: some View) {
        guard window == nil else { return }
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: hosting.fittingSize), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.delegate = self
        window.center()
        self.window = window

        otherApp = NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                               object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if let app, app != .current { WelcomeWindow.shared.otherApp = app } }
        }
    }

    /// Quick Paste pastes into the app in front, so that app comes back first, with this
    /// window still showing over it.
    private func tryQuickPaste() {
        guard NSApp.isActive, let otherApp, !otherApp.isTerminated else { return QuickPastePanel.shared.show() }
        otherApp.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.window?.orderFrontRegardless()
            QuickPastePanel.shared.show()
        }
    }

    /// The user closing it. Quitting closes windows too, but without asking them here, so an
    /// update that relaunches PasteLens with this still open shows it again.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        AppDefaults.store.set(true, forKey: Self.seenComparisonKey)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        window = nil
    }
}

/// Quick Paste and the Clipboard Library side by side: which to use when, each with its
/// shortcut and a button that opens it.
struct WindowComparison: View {
    static let quickPasteDetail = edition("Paste into the app you're using", appStore: "Copy something for the app you're using")
    static let libraryDetail = "Browse, edit and organize"

    let tryQuickPaste: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Two ways to use PasteLens").font(.title2.bold())
            HStack(spacing: 14) {
                card("In the middle of something?", "Quick Paste.", Self.quickPasteDetail, .quickPaste, picture: QuickPastePicture(), open: tryQuickPaste)
                card("Tidying up?", "Clipboard Library.", Self.libraryDetail, .mainWindow, picture: LibraryPicture()) { MainWindow.shared.show() }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(_ question: String, _ answer: String, _ detail: String, _ action: HotKeyAction,
                      picture: some View, open: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            picture.frame(height: 104).frame(maxWidth: .infinity).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(question).foregroundStyle(.secondary)
                Text(answer).font(.title3.bold())
                Text(detail).font(.callout).padding(.top, 2)
            }
            .accessibilityElement(children: .combine)
            HStack {
                if let key = Preferences.shared.hotKey(action) {
                    Text(key.display).font(.body.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.quaternary, in: .rect(cornerRadius: 6))
                        .accessibilityLabel("Shortcut: \(key.display)")
                } else {
                    Text("No shortcut").font(.callout).foregroundStyle(.secondary)
                        .help("Set one in Settings › Shortcuts")
                }
                Spacer()
                Button("Try It", action: open).accessibilityLabel("Try \(answer.dropLast())")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
    }
}

/// A document someone is writing, with Quick Paste over it.
private struct QuickPastePicture: View {
    var body: some View {
        ZStack {
            PictureWindow {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach([0.9, 0.75, 0.85, 0.6, 0.8, 0.5], id: \.self) { PictureLine(share: $0) }
                }
                .padding(10)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                    PictureLine(share: 0.4)
                }
                RoundedRectangle(cornerRadius: 3).fill(.tint).frame(height: 12)
                PictureLine(share: 0.8)
                PictureLine(share: 0.6)
            }
            .padding(8)
            .frame(width: 118)
            .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
        }
    }
}

/// The library's three columns.
private struct LibraryPicture: View {
    var body: some View {
        PictureWindow {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach([Color.accentColor, .orange, .green, .purple], id: \.self) { color in
                        HStack(spacing: 4) {
                            Circle().fill(color).frame(width: 6, height: 6)
                            PictureLine(share: 0.8)
                        }
                    }
                }
                .padding(8).frame(width: 56).frame(maxHeight: .infinity, alignment: .top)
                .background(.quaternary.opacity(0.6))
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    PictureLine(share: 0.8)
                    RoundedRectangle(cornerRadius: 3).fill(.tint).frame(height: 12)
                    ForEach([0.7, 0.9, 0.6], id: \.self) { PictureLine(share: $0) }
                }
                .padding(8).frame(width: 70).frame(maxHeight: .infinity, alignment: .top)
                Divider()
                VStack(alignment: .leading, spacing: 7) {
                    ForEach([0.9, 0.7, 0.8], id: \.self) { PictureLine(share: $0) }
                }
                .padding(8).frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }
}

/// A small window with a title bar.
private struct PictureWindow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                ForEach(0..<3) { _ in Circle().fill(.tertiary).frame(width: 5, height: 5) }
                Spacer()
            }
            .padding(6)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(.rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}

/// A line of text, as wide as its share of the space.
private struct PictureLine: View {
    let share: Double

    var body: some View {
        GeometryReader { Capsule().fill(.tertiary).frame(width: $0.size.width * share) }.frame(height: 4)
    }
}

/// The comparison on its own, for people who already know the rest.
struct ComparisonView: View {
    let tryQuickPaste: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            WindowComparison(tryQuickPaste: tryQuickPaste)
            HStack {
                Spacer()
                Button("Got It", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 560)
    }
}

struct WelcomeView: View {
    let tryQuickPaste: () -> Void
    let done: () -> Void
    @State var page = 0
    #if !APPSTORE
    @State private var trusted = Paster.trusted
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    #endif

    var body: some View {
        VStack(spacing: 18) {
            Group {
                switch page {
                case 0: intro
                case 1: WindowComparison(tryQuickPaste: tryQuickPaste)
                case 2: permissions
                default: finish
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                if page > 0 { Button("Back") { page -= 1 } }
                Spacer()
                ForEach(0..<4) { i in Circle().fill(i == page ? Color.accentColor : .secondary.opacity(0.3)).frame(width: 7, height: 7) }
                Spacer()
                Button(page == 3 ? "Start Using PasteLens" : "Continue") { page == 3 ? done() : (page += 1) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 560, height: 460)
        #if !APPSTORE
        .onReceive(timer) { _ in trusted = Paster.trusted }
        #endif
    }

    private var quickPasteKey: String? { Preferences.shared.hotKey(.quickPaste)?.display }

    var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Everything you copy, one keystroke away").font(.title2.bold())
            feature("clock.arrow.circlepath", "History", "PasteLens keeps what you copy. Save keepers into pastebins; smart pastebins sort the rest.")
            feature("magnifyingglass", quickPasteKey.map { "Quick Paste — \($0)" } ?? "Quick Paste", edition("Search and paste from any app. Tab switches pastebins.", appStore: "Search from any app and copy what you pick. Tab switches pastebins."))
            feature("camera.filters", "Filters — ⌘↩", "Clean up, convert, translate or rewrite text before it's pasted.")
            feature("square.stack.3d.up", "Stack", edition("Queue several clippings, then paste them one after another.", appStore: "Queue several clippings, then copy them one after another."))
            feature("text.badge.plus", "Snippets", edition("Reusable text with dates, fill-in fields and abbreviations.", appStore: "Reusable text with dates and fill-in fields."))
            feature("lock.icloud", "Encrypted sync", "Your Macs share history and settings through iCloud, encrypted end to end.")
        }
    }

    var permissions: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if APPSTORE
            Text("Pick, then paste").font(.title2.bold())
            Text("Choose a clipping in Quick Paste and PasteLens copies it and returns you to your app. Press ⌘V to paste it.")
            #else
            Text("Allow pasting").font(.title2.bold())
            Text("To paste into other apps, PasteLens sends ⌘V for you. macOS calls this Accessibility (or Device Control) permission.")
            HStack {
                if trusted {
                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("Allow Accessibility…") { Paster.requestAccess(); Paster.openAccessibilitySettings() }
                    Text("Switch PasteLens on in the list that opens.").foregroundStyle(.secondary)
                }
            }
            Text("Without it, PasteLens still records and copies; you'd press ⌘V yourself.").font(.callout).foregroundStyle(.secondary)
            #endif
            if Importer.pastebotInstalled {
                Divider()
                Text("Coming from Pastebot?").font(.headline)
                HStack {
                    Button("Import Pastebot Clippings…") { Importer.importPastebotHistory() }
                    Text("Filters can be imported in Settings › Advanced.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    var finish: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sync your Macs").font(.title2.bold())
            Text("Turn on sync to share history, pastebins, filters, snippets and settings with your other Macs through iCloud. Everything is encrypted with AES-256 on this Mac using a passphrase only you know.")
            Button("Set Up Sync…") { SettingsWindow.shared.show(tab: "Sync") }
            Divider()
            Text("Find PasteLens in the menu bar (the clipboard icon). \(quickPasteKey.map { "Press \($0) anywhere" } ?? "Choose Quick Paste there") to start.")
                .foregroundStyle(.secondary)
        }
    }

    func feature(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary)
            }
        }
    }
}
