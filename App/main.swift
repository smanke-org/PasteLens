import AppKit
import PasteLensKit
import PasteLensSync
import SwiftUI

// `pastelens <command>` (the app binary under a short name): run it against the running app
// and exit, without starting a second copy. See Agent/AgentCLI.swift.
if let code = AgentCLI.runIfRequested() { exit(code) }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(AppPresence.showInDock ? .regular : .accessory)
    app.run()
}

/// Quits PasteLens without asking: for quitting itself (installing an update, ending a test).
@MainActor
enum QuitConfirmation {
    private(set) static var confirmed = false

    static func quitNow() {
        confirmed = true
        NSApp.terminate(nil)
    }
}

/// Launch, the menu bar item, the Dock menu, URLs and shortcuts.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var pruneTimer: Timer?

    /// Quitting asks first, while "Ask before quitting" is on in Settings › General. Not when
    /// the Mac is logging out, restarting or shutting down (macOS gives the quit a reason
    /// then), and not when PasteLens quits itself to install an update.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let systemQuit = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        guard Preferences.shared.confirmQuit, !QuitConfirmation.confirmed, !systemQuit else { return .terminateNow }

        // A menu bar app needs to be a regular one for the alert to come to the front; the
        // old policy goes back a runloop turn later, once the alert is gone (AppKit ignores
        // it while the modal still holds the app active).
        let previousPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        defer { DispatchQueue.main.async { NSApp.setActivationPolicy(previousPolicy) } }

        let alert = NSAlert()
        alert.messageText = "Quit \(AppInfo.name)?"
        alert.informativeText = "What you copy isn't recorded, and shortcuts don't work, until you open \(AppInfo.name) again."
        // NSAlert puts a Cancel button on Esc, and Quit has no key, so Return does nothing:
        // quitting takes a click on Quit, never a stray keystroke.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit").keyEquivalent = ""
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        alert.layout()
        NSApp.activate(ignoringOtherApps: true)
        alert.window.makeKeyAndOrderFront(nil)

        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        if alert.suppressionButton?.state == .on { Preferences.shared.confirmQuit = false }
        return .terminateNow
    }

    /// Pastes per day for the HabitLens widget on iPhone; inert until the build carries the
    /// HabitLens CloudKit container.
    private func startHabitLens() {
        HabitPublisher.defaults = AppDefaults.store
        HabitPublisher.shared.start(app: "pasteLens") { ActivityStore.shared.pastesPerDay() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppPresence.followWindows()
        let launchStart = Date()
        func step(_ name: String) {
            if ProcessInfo.processInfo.environment["PASTELENS_TIMING"] != nil {
                NSLog("PasteLens timing: \(name) at %.0f ms", Date().timeIntervalSince(launchStart) * 1000)
            }
        }
        NSApp.mainMenu = mainMenu()
        Preferences.shared.applyAppearance()
        #if DEBUG
        // A test run of the agent CLI (APP_STORE): its own clippings and settings, and the agent
        // socket. Nothing else starts: no clipboard watching, shortcuts, sync, keychain, bridges,
        // menu bar item, ToolHUD hub, ShortcutsLens report, timers or updater.
        if AgentSocket.isTestRun {
            _ = ClipStore.shared
            // The Welcome windows, menu, Quick Paste footer and Library tip, drawn to PNGs.
            if let folder = ProcessInfo.processInfo.environment["PASTELENS_DEBUG_COMPARISON"] {
                DebugComparison.run(folder: folder, menu: menuNeedsUpdate)
                return
            }
            if DebugMemory.start() { return }
            AgentSocket.listen { await AgentRouter.handle($0) }
            // HabitLens publishing in a test copy, only when asked (HABITLENS_DEBUG_PUBLISH=1).
            if ProcessInfo.processInfo.environment["HABITLENS_DEBUG_PUBLISH"] == "1" { startHabitLens() }
            return
        }
        // A test run shares the installed app's settings unless given its own suite, so the
        // quit test starts nothing else: no capture, shortcuts, sync or bridges.
        if let how = ProcessInfo.processInfo.environment["PASTELENS_DEBUG_QUIT_TEST"] {
            DebugQuitTest.run(how)
            return
        }
        #if !APPSTORE
        // The update prompt, What's New and Settings drawn to PNGs; also starts nothing else.
        if let folder = ProcessInfo.processInfo.environment["PASTELENS_DEBUG_UPDATE_NOTES"] {
            DebugUpdateNotes.run(folder: folder)
            return
        }
        // The narrated demo video (DemoStage.swift): its own clippings and settings, clipboard
        // watching on, and nothing else (no shortcuts, sync, bridges or menu bar item).
        if let trace = ProcessInfo.processInfo.environment["PASTELENS_DEBUG_DEMO"] {
            DemoStage.run(trace: trace)
            return
        }
        #endif
        // The shortcut editor's self-test; starts nothing else either.
        if let folder = ProcessInfo.processInfo.environment["PASTELENS_DEBUG_SHORTCUT_EDITOR"] {
            DebugShortcutEditor.run(folder: folder)
            return
        }
        #endif
        let newInstall = !AppDefaults.store.bool(forKey: "welcomed")

        _ = ClipStore.shared
        step("library")
        startHabitLens()
        PasswordApps.addInstalled()
        ClipboardMonitor.shared.start()
        HotKeyCenter.shared.perform = { [weak self] target in self?.perform(target) }
        HotKeyCenter.shared.apply()
        #if !APPSTORE
        // A sandboxed app can't send a distributed notification's userInfo.
        ShortcutsLensReport.start({ HotKeyCenter.shared.reportedShortcuts }, change: { id, keyCode, modifiers in
            HotKeyCenter.shared.change(id: id, keyCode: keyCode, carbonModifiers: modifiers)
        })
        #endif
        #if !APPSTORE
        SnippetExpander.shared.refresh()
        #endif
        SyncEngine.shared.start()
        step("sync")
        BridgeHandler.start()
        // `pastelens` (the app binary) and `PasteLens mcp` talk to the app through this.
        AgentSocket.listen { await AgentRouter.handle($0) }
        ExpansionLensBridge.shared.start()
        step("bridge")

        setUpStatusItem()
        // ToolHUD can take the menu into its own while it runs.
        NotificationCenter.default.addObserver(forName: AppPresence.menuBarDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { [weak self] in self?.statusItem?.isVisible = MenuHub.shared.showsOwnIcon }
        }
        #if !APPSTORE
        // A sandboxed build can't name the message port, so the App Store version stays out.
        MenuHub.shared.start(menu: { [weak self] in
            let menu = NSMenu()
            self?.menuNeedsUpdate(menu)
            return menu
        }, icon: { [weak self] in self?.statusItem?.button?.image })
        #endif
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SyncEngine.shared.pull() }
        }
        // A password manager installed later is picked up the first time it runs.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated { if let id, PasswordApps.known.contains(id) { PasswordApps.addInstalled() } }
        }

        // Expired secrets and history limits are checked every minute.
        ClipStore.shared.pruneHistory()
        step("prune")
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { ClipStore.shared.pruneHistory() }
        }

        #if !APPSTORE
        // Test copies (with their own data folder) leave updates to the real app. So do Debug
        // builds unless an updater test asks: they share the installed app's defaults, and a
        // stray one stamping update.lastCheck every hour kept the real app from ever checking.
        let env = ProcessInfo.processInfo.environment
        #if DEBUG
        let buildAllows = env["PASTELENS_UPDATE_CHECK_SECONDS"] != nil
        #else
        let buildAllows = true
        #endif
        if buildAllows && env["PASTELENS_DATA_FOLDER"] == nil { AutoUpdater.shared.start() }
        #endif
        // One window at most: Settings would also show What's New after an update.
        if !WelcomeWindow.shared.showAtLaunch(newInstall: newInstall), !AppPresence.showInMenuBar, !AppPresence.showInDock {
            SettingsWindow.shared.show()
        }
    }

    /// CloudKit says another Mac changed something.
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        NSLog("PasteLens: CloudKit change notification")
        SyncEngine.shared.pull()
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        NSLog("PasteLens: registered for CloudKit change notifications")
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("PasteLens: no CloudKit change notifications (\(error.localizedDescription)); checking every minute instead")
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        SyncEngine.shared.pull()
    }

    func applicationWillTerminate(_ notification: Notification) {
        ClipStore.shared.saveNow()
        BridgeHandler.stop()
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = AppPresence.dockMenu(title: "Settings…", target: self, action: #selector(showSettings))
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(item("Open Clipboard Library…", #selector(showMain)), at: 0)
        menu.insertItem(item("Quick Paste", #selector(quickPaste)), at: 0)
        return menu
    }

    /// Opening the app again (from Applications, Spotlight, or the Dock tile) shows the library.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !AppPresence.showInMenuBar && !AppPresence.showInDock { SettingsWindow.shared.show() } else { MainWindow.shared.show() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// pastelens:// URLs, and filter files opened with PasteLens.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty {
            let report = Importer.importFilters(files)
            let alert = NSAlert()
            alert.messageText = "Import Filters"
            alert.informativeText = report
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        for url in urls where url.scheme == "pastelens" { handle(url) }
    }

    private func handle(_ url: URL) {
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        switch url.host {
        case "quickpaste": QuickPastePanel.shared.show()
        case "open": MainWindow.shared.show()
        case "stack": StackWindow.shared.show()
        case "settings": SettingsWindow.shared.show()
        case "snippets": QuickPastePanel.shared.show(source: .snippets)
        case "copy", "paste":
            guard let text = query["text"] else { return }
            ClipStore.shared.add(.text(text), source: (nil, "URL"))
            url.host == "paste" ? Paster.paste(text: text) : Paster.write(text: text)
        default: MainWindow.shared.show()
        }
    }

    private func perform(_ target: HotKeyCenter.Target) {
        Activity.shared.touch()
        switch target {
        case .action(let action):
            switch action {
            case .quickPaste: QuickPastePanel.shared.toggle(viaHotKey: true)
            case .mainWindow: MainWindow.shared.show(focusingSearch: true)
            case .pastePlain:
                if let text = NSPasteboard.general.string(forType: .string) {
                    Paster.write(text: text)
                    #if APPSTORE
                    Paster.picked()
                    #else
                    Paster.pasteClipboard(after: 0.05)
                    #endif
                }
            case .pasteFromStack: StackController.shared.pasteNext()
            case .showStack: StackWindow.shared.toggle()
            case .addToStack:
                #if APPSTORE
                StackController.shared.addLatestCopy()
                #else
                StackController.shared.copySelectionToStack()
                #endif
            case .togglePause: Preferences.shared.paused.toggle()
            case .snippets: QuickPastePanel.shared.toggle(source: .snippets, viaHotKey: true)
            }
        case .pastebin(let id):
            let isSmart = ClipStore.shared.library.smartPastebins.contains { $0.id == id }
            QuickPastePanel.shared.toggle(source: isSmart ? .smart(id) : .pastebin(id), viaHotKey: true)
        case .filter(let id):
            pasteFiltered(id)
        case .clipping(let id):
            if let clip = ClipStore.shared.clip(id) { Paster.paste(clip) }
        }
    }

    /// Filters the clipboard and pastes the result.
    private func pasteFiltered(_ id: UUID) {
        guard let filter = ClipStore.shared.library.filters.first(where: { $0.id == id }),
              let text = NSPasteboard.general.string(forType: .string) else { SoundPlayer.play(.error); return }
        Task {
            do { Paster.paste(text: try await FilterRunner.run(filter, on: text, services: AppFilterServices())) }
            catch { SoundPlayer.play(.error); NSLog("PasteLens: filter failed: \(error.localizedDescription)") }
        }
    }

    // MARK: Menus

    private func mainMenu() -> NSMenu {
        let menu = AppPresence.mainMenu(appName: AppInfo.name, settingsTitle: "Settings…", target: self, settings: #selector(showSettings))
        // Right below About in the app menu.
        let otherApps = NSMenuItem(title: "Our other apps…", action: #selector(showOtherApps), keyEquivalent: "")
        otherApps.target = self
        menu.items.first?.submenu?.insertItem(otherApps, at: 1)
        // Edit menu, so text fields get copy, paste and undo.
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Find", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "f").tag = 1
        editItem.submenu = edit
        menu.insertItem(editItem, at: 1)
        // Help menu, with the standard ⌘? (macOS adds its search field).
        let helpItem = NSMenuItem()
        let help = NSMenu(title: "Help")
        let open = NSMenuItem(title: "\(AppInfo.name) Help", action: #selector(showHelp), keyEquivalent: "?")
        open.target = self
        help.addItem(open)
        helpItem.submenu = help
        menu.addItem(helpItem)
        NSApp.helpMenu = help
        return menu
    }

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.isVisible = MenuHub.shared.showsOwnIcon
        let image = NSImage(systemSymbolName: "list.clipboard", accessibilityDescription: AppInfo.name)
        image?.isTemplate = true
        item.button?.image = image
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let prefs = Preferences.shared
        statusItem?.button?.appearsDisabled = prefs.paused

        if SyncEngine.shared.enabled, SyncEngine.shared.status == .needsPassphrase {
            let warn = item("Enter Sync Passphrase…", #selector(showSyncSettings))
            menu.addItem(warn.showIcon("exclamationmark.icloud"))
            let note = NSMenuItem(title: "Nothing syncs with your other Macs until you do", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            menu.addItem(.separator())
        }
        #if !APPSTORE
        if !Paster.trusted {
            let warn = item("Allow Pasting into Apps…", #selector(allowAccessibility))
            menu.addItem(warn.showIcon("exclamationmark.triangle"))
            menu.addItem(.separator())
        }
        #endif

        let quick = item("Quick Paste", #selector(quickPaste), hotKey: prefs.hotKey(.quickPaste)).showIcon("magnifyingglass")
        quick.subtitle = WindowComparison.quickPasteDetail
        menu.addItem(quick)
        let library = item("Open Clipboard Library…", #selector(showMain), hotKey: prefs.hotKey(.mainWindow)).showIcon("macwindow")
        library.subtitle = WindowComparison.libraryDetail
        menu.addItem(library)

        let recent = prefs.menuRecents ? ClipStore.shared.recent(10) : []
        if !recent.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for (index, clip) in recent.enumerated() {
                let title = clip.sensitive ? (clip.title ?? "Sensitive") + " ••••" : String(clip.displayTitle.prefix(48))
                let entry = item(title, #selector(copyRecent(_:)), key: index < 9 ? "\(index + 1)" : "")
                entry.keyEquivalentModifierMask = []
                entry.representedObject = clip.id
                entry.image = NSImage(systemSymbolName: clip.kind.symbol, accessibilityDescription: nil)
                entry.toolTip = "Copy"
                menu.addItem(entry)
            }
        }

        // Filters chosen with "Show in Menu Bar Menu", in a submenu: pinned ones first, in their pinned order.
        let filters = ClipStore.shared.library.filters.filter(\.showInMenu)
        let pinned = filters.pinned
        let others = filters.filter { !$0.isPinned }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !filters.isEmpty {
            menu.addItem(.separator())
            let submenu = NSMenu(title: "Filters")
            for filter in pinned + others {
                if filter.id == others.first?.id && !pinned.isEmpty { submenu.addItem(.separator()) }
                let entry = item(filter.name, #selector(runFilter(_:)), hotKey: filter.hotKey.map(HotKey.init))
                entry.representedObject = filter.id
                entry.toolTip = filter.details.isEmpty ? "Filter the clipboard and paste the result" : filter.details
                submenu.addItem(entry)
            }
            submenu.addItem(.separator())
            submenu.addItem(item("Edit Filters…", #selector(showFilters)))
            let parent = NSMenuItem(title: "Filters", action: nil, keyEquivalent: "")
            parent.image = NSImage(systemSymbolName: "camera.filters", accessibilityDescription: nil)
            parent.submenu = submenu
            menu.addItem(parent)
        }

        menu.addItem(.separator())
        let stackCount = StackController.shared.items.count
        menu.addItem(item(stackCount > 0 ? "Stack (\(stackCount))" : "Stack", #selector(showStack), hotKey: prefs.hotKey(.showStack), symbol: "square.stack.3d.up"))
        let pause = item(prefs.paused ? "Resume Recording" : "Pause Recording", #selector(togglePause), hotKey: prefs.hotKey(.togglePause),
                         symbol: prefs.paused ? "play.circle" : "pause.circle")
        menu.addItem(pause)
        if let skipped = ClipboardMonitor.shared.lastSkipped {
            let note = NSMenuItem(title: "Skipped a large clipping (\(skipped))", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
        }
        if SyncEngine.shared.enabled {
            let status = NSMenuItem(title: "iCloud: \(SyncEngine.shared.status.summary)", action: #selector(showSyncSettings), keyEquivalent: "")
            status.target = self
            menu.addItem(status)
        }

        menu.addItem(.separator())
        menu.addItem(item("\(AppInfo.name) Help", #selector(showHelp), symbol: "questionmark.circle"))
        menu.addItem(item("Settings…", #selector(showSettings), key: ",").showIcon("gearshape"))
        #if !APPSTORE
        if let staged = AutoUpdater.shared.staged {
            menu.addItem(item("Update to \(staged.version) Now (Otherwise Installs When Idle)", #selector(installUpdateNow)).showIcon("arrow.down.circle"))
        } else if let pending = UpdateAvailability.shared.pending {
            menu.addItem(item("Update to \(pending)…", #selector(checkForUpdates)).showIcon("arrow.down.circle"))
        } else {
            menu.addItem(item("Check for Updates…", #selector(checkForUpdates)).showIcon("arrow.down.circle"))
        }
        #endif
        menu.addItem(item("About \(AppInfo.name)", #selector(showAbout)))
        menu.addItem(item("Our other apps…", #selector(showOtherApps)))
        menu.addItem(.separator())
        let version = NSMenuItem(title: "\(AppInfo.name) \(AppInfo.displayVersion)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(item("Quit \(AppInfo.name)", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "", hotKey: HotKey? = nil, symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let shortcut = hotKey?.menuKeyEquivalent {
            item.keyEquivalent = shortcut.key
            item.keyEquivalentModifierMask = shortcut.mask
        }
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    // MARK: Actions

    @objc func quickPaste() { QuickPastePanel.shared.show() }
    @objc func showHelp() { HelpWindow.shared.show() }
    @objc func showMain() { MainWindow.shared.show() }
    @objc func showStack() { StackWindow.shared.toggle() }
    @objc func togglePause() { Preferences.shared.paused.toggle() }
    @objc func copyRecent(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let clip = ClipStore.shared.clip(id) else { return }
        _ = Paster.copy(clip)
    }
    @objc func runFilter(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        // After the menu has closed, so the paste goes to the app in front.
        DispatchQueue.main.async { self.pasteFiltered(id) }
    }
    @objc func showFilters() {
        MainWindow.shared.state.section = .filters
        MainWindow.shared.show()
    }
    #if !APPSTORE
    @objc func allowAccessibility() {
        if !Paster.requestAccess() { Paster.openAccessibilitySettings() }
    }
    #endif
    @objc func showSettings() { SettingsWindow.shared.show() }
    @objc func showSyncSettings() { SettingsWindow.shared.show(tab: "Sync") }
    #if !APPSTORE
    @objc func checkForUpdates() { UpdateController.checkForUpdates() }
    @objc func installUpdateNow() { AutoUpdater.shared.installNow() }
    #endif
    @objc func quit() { NSApp.terminate(nil) }
    /// The developer's site, which lists every app.
    @objc func showOtherApps() {
        if let url = URL(string: "https://stevemanke.com/") { NSWorkspace.shared.open(url) }
    }
    @objc func showAbout() {
        AppPresence.willShowWindow()
        NSApp.activate(ignoringOtherApps: true)
        AppInfo.showAbout()
    }
}
