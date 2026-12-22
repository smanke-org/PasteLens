import XCTest

/// Drives the app on sample clippings in a test library. Needs the simulator only.
@MainActor
final class PhoneUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    /// A new library name each time, so nothing is left over from an earlier run.
    private func launch(samples: Bool = true, screen: String? = nil, extra: [String: String] = [:]) {
        app.launchEnvironment = ["PL_TEST": "ui-\(UUID().uuidString.prefix(6))"].merging(extra) { $1 }
        if samples, extra["PL_SAMPLES"] == nil { app.launchEnvironment["PL_SAMPLES"] = "1" }
        if let screen { app.launchEnvironment["PL_SCREEN"] = screen }
        app.launch()
    }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func see(_ text: String, _ timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        let match = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: timeout), "can't see “\(text)”", file: file, line: line)
    }

    /// A row in one of the app's lists, not the same clipping in the PasteLens keyboard.
    private func row(_ text: String) -> XCUIElement {
        app.cells.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func place(_ name: String) -> XCUIElement { app.descendants(matching: .any)["place-\(name)"].firstMatch }

    /// The sidebar is one step back on an iPhone, and slides over the list on an upright iPad.
    private func showSidebar() {
        guard !place("History").isHittable else { return }
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(place("History").waitForExistence(timeout: 5))
    }

    private func go(to name: String) {
        showSidebar()
        place(name).tap()
        if UIDevice.current.userInterfaceIdiom == .pad {
            // Tapping beside it puts the sidebar away.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
    }

    func testBrowseCopyAndFilter() {
        launch()
        see("The train leaves")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'ghp_'")).firstMatch.exists, "a secret shows unmasked")

        // Back to the sidebar and into another list.
        showSidebar()
        see("Smart Pastebins")
        shoot("sidebar")
        go(to: "Pinned")
        see("Apple's old address")
        XCTAssertTrue(row("The train leaves").waitForNonExistence(timeout: 3))
        go(to: "History")
        see("The train leaves")

        // Open one, copy it, and run a filter on it.
        row("banana").tap()
        app.buttons["Copy"].tap()
        see("Copied")
        app.buttons["Filters"].tap()
        let search = app.searchFields["Search Filters"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        shoot("filters")
        search.tap()
        search.typeText("uppercase")
        row("UPPERCASE").tap()
        see("BANANA")
        shoot("filter-result")
        app.buttons["copy-result"].tap()
        see("Copied")
    }

    func testSearch() {
        launch()
        see("The train leaves")
        let search = app.searchFields["Search History"]
        search.tap()
        search.typeText("platform")
        see("The train leaves")
        XCTAssertTrue(row("banana").waitForNonExistence(timeout: 3))
        shoot("search")
    }

    func testAddEditAndDelete() {
        launch(samples: false)
        dismissWelcome()
        see("Nothing here yet")
        shoot("empty")
        app.buttons["New Clipping"].tap()
        app.textViews.firstMatch.tap()
        app.textViews.firstMatch.typeText("Written on the phone")
        app.buttons["Save"].tap()
        XCTAssertTrue(row("Written on the phone").waitForExistence(timeout: 5))

        row("Written on the phone").swipeLeft()
        app.buttons["Pin"].tap()
        showSidebar()
        app.buttons["New Pastebin…"].tap()
        app.textFields["Name"].tap()
        app.textFields["Name"].typeText("Errands")
        shoot("new-pastebin")
        app.buttons["Save"].tap()
        XCTAssertTrue(place("Errands").waitForExistence(timeout: 5))

        go(to: "Pinned")
        row("Written on the phone").tap()
        app.buttons["More"].tap()
        app.buttons["Delete"].tap()
        see("No pinned clippings")
    }

    func testSettingsStick() {
        launch(samples: false, screen: "settings")
        dismissWelcome()
        let cellular = app.switches["Download Images on Cellular"].switches.firstMatch
        XCTAssertTrue(cellular.waitForExistence(timeout: 5))
        XCTAssertEqual(cellular.value as? String, "0")
        cellular.tap()
        XCTAssertEqual(cellular.value as? String, "1", "the switch doesn't follow the setting")
        app.buttons["Done"].tap()
    }

    /// Turns the keyboard on in Settings, as people do. Allow Full Access stays off, which only
    /// the simulator lets the keyboard show clippings with.
    private func turnOnKeyboard() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        settings.launch()
        func open(_ label: String) {
            let target = settings.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND (elementType == 9 OR elementType == 75 OR elementType == 48)", label)).firstMatch
            for _ in 0..<6 where !(target.exists && target.isHittable) { settings.swipeUp(velocity: .slow) }
            XCTAssertTrue(target.waitForExistence(timeout: 5), "no “\(label)” in Settings")
            target.tap()
        }
        open("General")
        open("Keyboard")
        // The screen's own title says Keyboards too, so this takes the row.
        let list = settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Keyboards' AND (elementType == 9 OR elementType == 75)")).firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        list.tap()
        sleep(1)
        shoot("settings-keyboards")
        let mine = settings.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'PasteLens'")).firstMatch
        if !mine.exists {
            settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Add New Keyboard'")).firstMatch.tap()
            XCTAssertTrue(mine.waitForExistence(timeout: 5), "PasteLens isn't among the keyboards to add")
            mine.tap()
            sleep(1)
        }
        settings.terminate()
    }

    func testKeyboardInsertsAndTypes() throws {
        turnOnKeyboard()
        launch()
        see("The train leaves")
        app.buttons["New Clipping"].tap()
        let editor = app.textViews.firstMatch
        editor.tap()
        sleep(2)
        for _ in 0..<4 where !app.buttons["Snippets"].exists {
            let next = app.buttons["Next keyboard"]
            guard next.waitForExistence(timeout: 3) else { shoot("no-globe"); break }
            next.tap()
            sleep(1)
            // "Quickly Change Keyboards", the first time.
            if app.buttons["Continue"].exists { app.buttons["Continue"].tap(); sleep(1) }
        }
        guard app.buttons["Snippets"].waitForExistence(timeout: 5) else { shoot("keyboard-missing"); throw XCTSkip("the PasteLens keyboard isn't turned on in this simulator") }
        sleep(1)
        shoot("keyboard")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Cupertino'")).firstMatch.tap()
        XCTAssertTrue((editor.value as? String ?? "").contains("Cupertino"), "tapping a clipping didn't insert it")

        // Touch and hold shows all of it, and inserts only when asked.
        let before = editor.value as? String ?? ""
        // The app's own list, behind the sheet, has the same clipping as "Text, The train…".
        let train = app.buttons.matching(NSPredicate(format: "label CONTAINS 'platform 3' AND NOT label BEGINSWITH 'Text'")).firstMatch
        train.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Insert"].waitForExistence(timeout: 3), "holding a clipping didn't open the preview")
        shoot("keyboard-preview")
        XCTAssertEqual(editor.value as? String, before, "opening the preview inserted the clipping")
        app.buttons["cancel-preview"].tap()
        XCTAssertTrue(app.buttons["Insert"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(editor.value as? String, before)
        train.press(forDuration: 1)
        app.buttons["Insert"].tap()
        XCTAssertTrue((editor.value as? String ?? "").contains("platform 3"), "Insert in the preview didn't insert it")
        // Dragging that starts on a clipping still scrolls.
        let top = train.frame.minY
        train.swipeUp(velocity: .slow)
        XCTAssertTrue(!train.exists || train.frame.minY < top - 10, "the list no longer scrolls")
        XCTAssertFalse(app.buttons["Insert"].exists, "scrolling opened a preview")

        app.buttons["Letters"].tap()
        shoot("keyboard-typing")
        app.buttons["h"].tap(); app.buttons["i"].tap()
        XCTAssertTrue((editor.value as? String ?? "").hasSuffix("hi"), "typing doesn't work")
        app.buttons["Clippings"].tap()

        app.buttons["Search"].tap()
        for key in ["t", "r", "a", "i", "n"] { app.buttons[key].tap() }
        shoot("keyboard-search")
        app.buttons["Insert"].tap()
        XCTAssertEqual((editor.value as? String ?? "").components(separatedBy: "platform 3").count, 3, "search didn't insert the first match")

        app.buttons["Snippets"].tap()
        shoot("keyboard-snippets")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Email Signature'")).firstMatch.tap()
        for key in ["s", "a", "m"] { app.buttons[key].tap() }
        shoot("keyboard-fill")
        app.buttons["Insert"].tap()
        XCTAssertTrue((editor.value as? String ?? "").contains("sam"), "the snippet's field wasn't filled in")
    }

    /// Pictures of the keyboard for the App Store, taken in Messages on the store's sample clippings.
    /// Runs only when asked: TEST_RUNNER_PL_STORE=1 xcodebuild test …
    func testStorePictures() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PL_STORE"] == "1", "only for App Store pictures")
        turnOnKeyboard()
        launch(extra: ["PL_SAMPLES": "store"])
        see("The train leaves")
        showSidebar()
        sleep(1)
        shoot("store-sidebar")
        let messages = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")
        messages.launch()
        sleep(2)
        shoot("store-messages")
        let thread = messages.cells.firstMatch
        if thread.waitForExistence(timeout: 5) { thread.tap(); sleep(2) }
        let field = messages.textFields.firstMatch.exists ? messages.textFields.firstMatch : messages.textViews.firstMatch
        field.tap()
        sleep(2)
        for _ in 0..<4 where !messages.buttons["Snippets"].exists {
            let next = messages.buttons["Next keyboard"]
            guard next.waitForExistence(timeout: 3) else { shoot("store-no-globe"); break }
            next.tap()
            sleep(1)
            if messages.buttons["Continue"].exists { messages.buttons["Continue"].tap(); sleep(1) }
        }
        sleep(2)
        shoot("store-keyboard")
        let train = messages.buttons.matching(NSPredicate(format: "label CONTAINS 'platform 3'")).firstMatch
        guard train.waitForExistence(timeout: 5) else { return XCTFail("the keyboard shows no clippings") }
        train.press(forDuration: 1)
        sleep(1)
        shoot("store-keyboard-preview")
    }

    /// Adds the Save Clipboard button to Control Center, taps it, and finds the text in PasteLens.
    func testControlCenterButton() throws {
        launch(samples: false)
        let copied = "Copied for Control Center \(Int.random(in: 1000...9999))"
        UIPasteboard.general.string = copied
        XCUIDevice.shared.press(.home)
        sleep(1)
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func any(_ format: String) -> XCUIElement { board.descendants(matching: .any).matching(NSPredicate(format: format)).firstMatch }
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.005)).press(forDuration: 0.05, thenDragTo: board.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.6)))
        sleep(1)
        shoot("control-center")
        let save = any("label CONTAINS 'Save Clipboard'")
        if !save.exists {
            let dump = XCTAttachment(string: board.debugDescription); dump.name = "control-center-tree"; dump.lifetime = .keepAlways; add(dump)
            any("label == 'Add Controls' OR label == 'Edit' OR label == 'Add' OR identifier == 'add-controls'").tap()
            sleep(1)
            shoot("control-center-editing")
            any("label == 'Add a Control'").tap()
            sleep(2)
            let search = board.searchFields.firstMatch
            if search.waitForExistence(timeout: 3) { search.tap(); search.typeText("PasteLens"); sleep(2) }
            shoot("control-gallery")
            let gallery = XCTAttachment(string: board.debugDescription); gallery.name = "gallery-tree"; gallery.lifetime = .keepAlways; add(gallery)
            save.tap()
            sleep(1)
            shoot("control-added")
            XCUIDevice.shared.press(.home)
            sleep(1)
        }
        shoot("control-ready")
        save.tap()
        for _ in 0..<5 {
            let allow = any("label == 'Allow Paste'")
            if allow.waitForExistence(timeout: 1) { allow.tap(); break }
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "the button didn't open PasteLens")
        shoot("control-saved")
        see(copied)
    }

    func testPasteOffer() {
        UIPasteboard.general.string = "Copied in another app"
        launch()
        see("New text on the clipboard")
        shoot("paste-offer")
        app.buttons["Paste"].firstMatch.tap()
        XCTAssertTrue(row("Copied in another app").waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["New text on the clipboard"].exists)
        // Copying from PasteLens itself isn't something new to add.
        row("banana").swipeRight()
        app.buttons["Copy"].firstMatch.tap()
        XCTAssertFalse(app.staticTexts["New text on the clipboard"].waitForExistence(timeout: 2))
    }

    /// Shares a clipping's text back to PasteLens, with a title, through the real share sheet.
    func testShareSheet() {
        launch()
        row("Thanks for the quick reply").tap()
        shoot("text-detail")
        let share = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Share'")).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        _ = app.otherElements["ActivityListView"].waitForExistence(timeout: 5)
        shoot("share-sheet")
        let target = app.cells.matching(NSPredicate(format: "label CONTAINS 'PasteLens'")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5), "not in the share sheet")
        target.tap()
        sleep(2)
        shoot("share-opened")
        let title = app.textFields["Title (optional)"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        title.typeText("From the share sheet")
        shoot("share-extension")
        app.buttons["Save"].firstMatch.tap()
        // The app takes it in when it comes back to the front.
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        see("From the share sheet", 8)
    }

    /// Runs Add Text from the Shortcuts app while PasteLens is closed. Shortcuts starts it without
    /// the test library, so this one checks the simulator's own. Shortcuts refuses apps without a
    /// team, and simulator builds have none unless they're signed again with a certificate:
    /// codesign -f -s "Apple Development" --preserve-metadata=identifier,entitlements, extensions first.
    func testShortcutsAddText() throws {
        let text = "From Shortcuts \(UUID().uuidString.prefix(6))"
        app.launchEnvironment = [:]
        app.launch()
        dismissWelcome()
        app.terminate()
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        sleep(3)
        shoot("shortcuts")
        let button = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label == 'Continue'")).firstMatch
        if button.exists { button.tap(); sleep(1) }
        let mine = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'PasteLens'")).firstMatch
        for _ in 0..<4 where !mine.exists { shortcuts.swipeUp() }
        XCTAssertTrue(mine.waitForExistence(timeout: 5), "no PasteLens actions in Shortcuts")
        mine.tap()
        sleep(2)
        shoot("shortcuts-pastelens")
        let action = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Add Text'")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
        sleep(3)
        shoot("shortcuts-ask")
        if shortcuts.staticTexts["Unable to run App Shortcut"].exists { throw XCTSkip("the simulator build isn't signed with a team") }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for host in [shortcuts, springboard] {
            let field = host.descendants(matching: .any).matching(NSPredicate(format: "elementType == 49 OR elementType == 52")).firstMatch
            guard field.exists else { continue }
            field.tap()
            field.typeText(text)
            host.buttons["Done"].firstMatch.tap()
            break
        }
        sleep(3)
        shoot("shortcuts-done")
        app.launch()
        see(text)
    }

    private func dismissWelcome() {
        let later = app.buttons["Not Now"]
        if later.waitForExistence(timeout: 4) { shoot("welcome"); later.tap() }
    }
}
