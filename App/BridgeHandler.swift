import AppKit
import PasteLensKit
import PasteLensSync

/// Answers the `pastelens` command-line tool and the MCP helper.
@MainActor
enum BridgeHandler {
    private static var server: BridgeServer?

    static func start() {
        // macOS only lets the system create a group container; asking for its URL does that.
        _ = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Bridge.appGroup)
        let server = BridgeServer { command, args in try await BridgeHandler.handle(command, args) }
        do {
            try server.start()
            self.server = server
        } catch {
            NSLog("PasteLens: command-line bridge unavailable: \(error.localizedDescription)")
        }
    }

    static func stop() { server?.stop() }

    static func handle(_ command: String, _ args: [String: String]) async throws -> Any {
        let store = ClipStore.shared
        func clip(_ key: String = "id") throws -> Clipping {
            guard let raw = args[key], let id = UUID(uuidString: raw), let clip = store.clip(id) else {
                throw Bridge.Failure("Clipping not found: \(args[key] ?? "(no id)")")
            }
            return clip
        }
        func scope() throws -> ClipStore.Scope {
            guard let scope = ClipStore.Scope(id: args["pastebin-id"]) else { throw Bridge.Failure("Pastebin not found: \(args["pastebin-id"] ?? "")") }
            return scope
        }

        switch Bridge.command(named: command)?.name ?? command {
        case "get-pastebins":
            let lib = store.library
            var bins: [[String: Any]] = [
                ["id": "history", "name": "History", "kind": "history", "count": store.count(.history) ?? 0],
                ["id": "pinned", "name": "Pinned", "kind": "pinned", "count": store.count(.pinned) ?? 0],
            ]
            bins += lib.pastebins.map { ["id": $0.id.uuidString, "name": $0.name, "kind": "pastebin",
                                          "count": store.count(.pastebin($0.id)) ?? 0] }
            bins += lib.smartPastebins.map { ["id": $0.id.uuidString, "name": $0.name, "kind": "smart",
                                               "count": store.clippings(in: .smart($0.id), limit: 10_000).count] }
            return bins

        case "get-clippings":
            let offset = max(Int(args["offset"] ?? "") ?? 0, 0)
            let limit = min(max(Int(args["limit"] ?? "") ?? 20, 1), 500)
            var items = store.clippings(in: try scope(), query: args["query"] ?? "", limit: args["since"] == nil ? offset + limit : 10_000)
            if let since = args["since"] {
                guard let date = ISO8601DateFormatter().date(from: since) ?? ISO8601DateFormatter.dateOnly.date(from: since) else {
                    throw Bridge.Failure("--since must be an ISO 8601 date")
                }
                items = items.filter { $0.copiedAt >= date }
            }
            return items.dropFirst(offset).prefix(limit).map(describe)

        case "get-clipping-by-index":
            guard let index = Int(args["index"] ?? ""), index >= 0 else { throw Bridge.Failure("--index must be a number from 0") }
            let items = store.clippings(in: try scope(), limit: index + 1)
            guard items.indices.contains(index) else { throw Bridge.Failure("No clipping at index \(index) (there are \(items.count)).") }
            return describe(items[index])

        case "get-clipping-text":
            let c = try clip()
            guard let text = store.text(of: c.id) ?? (c.ocrText?.isEmpty == false ? c.ocrText : nil) else {
                throw Bridge.Failure("This clipping has no text.")
            }
            return ["id": c.id.uuidString, "text": text]

        case "get-clipping-image":
            let c = try clip()
            guard let content = store.content(for: c.id) else { throw Bridge.Failure("The clipping's content isn't on this Mac yet.") }
            if let png = content.data(for: UTI.png) { return ["mime_type": "image/png", "data": png.base64EncodedString()] }
            if let jpeg = content.data(for: UTI.jpeg) { return ["mime_type": "image/jpeg", "data": jpeg.base64EncodedString()] }
            guard let image = Recognizer.cgImage(from: content),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw Bridge.Failure("This clipping has no image.")
            }
            return ["mime_type": "image/png", "data": png.base64EncodedString()]

        case "get-clipping-data":
            let c = try clip()
            guard let type = args["type"], let data = store.content(for: c.id)?.data(for: type) else {
                throw Bridge.Failure("No \(args["type"] ?? "") data. Available types: \(c.types.joined(separator: ", "))")
            }
            return ["type": type, "size_bytes": data.count, "data": data.base64EncodedString()]

        case "list-filters":
            return store.library.filters.map {
                ["id": $0.id.uuidString, "name": $0.name, "group": $0.group, "description": $0.details,
                 "steps": $0.steps.map(\.summary)] as [String: Any]
            }

        case "apply-filter":
            guard let filter = store.filter(named: args["filter-id"] ?? "") else { throw Bridge.Failure("Filter not found: \(args["filter-id"] ?? "")") }
            let input: String
            if let text = args["text"] { input = text }
            else if args["id"] != nil {
                guard let t = FilterApplier.sourceText(for: try clip()) else { throw Bridge.Failure("This clipping has no text.") }
                input = t
            } else { throw Bridge.Failure("Give --id or --text.") }
            return ["text": try await FilterRunner.run(filter, on: input, services: AppFilterServices())]

        case "list-snippets":
            return store.library.snippets.map {
                ["id": $0.id.uuidString, "name": $0.name, "abbreviation": $0.abbreviation, "group": $0.group, "template": $0.template,
                 "fields": Template.fields(in: $0.template).map(\.name)] as [String: Any]
            }

        case "expand-snippet":
            let key = args["snippet-id"] ?? ""
            guard let snippet = store.library.snippets.first(where: { $0.id.uuidString.caseInsensitiveCompare(key) == .orderedSame || $0.name == key || $0.abbreviation == key }) else {
                throw Bridge.Failure("Snippet not found: \(key)")
            }
            var inputs: [String: String] = [:]
            if let raw = args["inputs"], let data = raw.data(using: .utf8), let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                inputs = dict.mapValues { "\($0)" }
            }
            return ["text": SnippetPaster.expand(snippet, inputs: inputs)]

        case "write-to-pasteboard":
            if args["id"] != nil {
                guard Paster.copy(try clip()) else { throw Bridge.Failure("The clipping's content isn't on this Mac yet.") }
                return ["ok": true]
            }
            if let text = args["text"] {
                let new = store.add(.text(text), source: (nil, "pastelens"))
                Paster.write(text: text)
                return ["ok": true, "id": new.id.uuidString]
            }
            if let base64 = args["image-base64"], let data = Data(base64Encoded: base64) {
                let mime = args["mime-type"] ?? "image/png"
                let type = mime.contains("jpeg") || mime.contains("jpg") ? UTI.jpeg : mime.contains("tiff") ? UTI.tiff : mime.contains("pdf") ? UTI.pdf : UTI.png
                let content = ClipContent(representations: [ClipRepresentation(type: type, data: data)])
                let new = store.add(content, source: (nil, "pastelens"))
                Paster.write(content)
                return ["ok": true, "id": new.id.uuidString]
            }
            throw Bridge.Failure("Give --id, --text or --image-file.")

        case "add-clipping":
            var bins: [UUID] = []
            if let raw = args["pastebin-id"] {
                guard let id = UUID(uuidString: raw), store.library.pastebins.contains(where: { $0.id == id }) else { throw Bridge.Failure("Pastebin not found: \(raw)") }
                bins = [id]
            }
            var source: (String?, String?) = (nil, "pastelens")
            #if DEBUG
            // Staging screenshots: pretend the clipping came from another app.
            if let bundle = args["source-bundle"], let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                source = (bundle, FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
            }
            #endif
            var content = ClipContent.text(args["text"] ?? "")
            #if DEBUG
            if let path = args["image-path"], let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                content = ClipContent(representations: [ClipRepresentation(type: UTI.png, data: data)])
            }
            #endif
            let new = store.add(content, title: args["title"], source: source, inHistory: bins.isEmpty, pastebins: bins)
            if let minutes = args["minutes-ago"].flatMap(Double.init) {
                store.update(new.id) { $0.copiedAt = Date().addingTimeInterval(-minutes * 60); $0.createdAt = $0.copiedAt }
            }
            if args["pin"] == "true" { store.setPinned([new.id], true) }
            if args["secret"] == "true" {
                store.update(new.id) { $0.sensitive = true; $0.title = "API key or token"; $0.expiresAt = Date().addingTimeInterval(120) }
            }
            return describe(store.clip(new.id) ?? new)

        #if DEBUG
        case "debug-sync-setup":
            try await SyncEngine.shared.setUp(passphrase: args["passphrase"] ?? "")
            return ["ok": true]
        case "debug-sync-status":
            let sync = SyncEngine.shared
            return ["status": sync.status.summary, "devices": sync.devices.map(\.name), "pending": sync.pendingContent,
                    "clippings": store.db.totalCount, "hasContent": store.db.ids(.all).filter { store.hasContent($0) }.count,
                    "cloudBytes": sync.cloudBytes ?? -1]
        case "debug-activity":
            // Adds counts on a past day, and reports what every Mac has shared.
            if let kind = args["kind"].flatMap(ActivityKind.init(rawValue:)) {
                let date = Date().addingTimeInterval(-(args["days-ago"].flatMap(Double.init) ?? 0) * 86_400)
                for _ in 0..<(args["count"].flatMap(Int.init) ?? 1) { ActivityStore.shared.record(kind, at: date) }
            }
            let log = ActivityStore.shared.log
            return ["copies": log.lifetime(.copy), "pastes": log.lifetime(.paste), "firstDay": log.firstDay ?? "",
                    "macs": SyncEngine.shared.devices.map { ["name": $0.name, "copies": $0.activity?.lifetime(.copy) ?? -1,
                                                             "pastes": $0.activity?.lifetime(.paste) ?? -1] }]
        case "debug-show":
            switch args["window"] ?? "" {
            case "quickpaste":
                QuickPastePanel.shared.show()
                // Clippings to pick, as ⌘-click would, separated by commas. The search field writes
                // its text back once it has focus, which clears picks, so pick after that.
                if let ids = args["pick"]?.split(separator: ",").compactMap({ UUID(uuidString: String($0)) }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { QuickPastePanel.shared.model.marked = Set(ids) }
                }
            case "quickpaste-filter":
                QuickPastePanel.shared.show()
                let model = QuickPastePanel.shared.model
                if let index = args["index"].flatMap(Int.init) { model.selection = index }
                model.filterMode = model.selectedClip
                // After the search field settles, since focusing it resets the selection.
                if let name = args["filter-name"], let i = model.filters.firstIndex(where: { $0.name == name }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.selection = i }
                }
                if args["retina"] == "true" { moveWindowsToRetinaScreen() }
                return ["ok": true]
            case "quickpaste-source":
                QuickPastePanel.shared.show()
                if args["source"] == "snippets" { QuickPastePanel.shared.model.source = .snippets }
            case "main": MainWindow.shared.state.section = .clips(.history); MainWindow.shared.state.query = ""
                MainWindow.shared.show(focusingSearch: args["hotkey"] == "true")
            case "filters": MainWindow.shared.state.section = .filters; MainWindow.shared.state.query = ""
                MainWindow.shared.show(focusingSearch: args["hotkey"] == "true")
            case "snippets": MainWindow.shared.state.section = .snippets; MainWindow.shared.state.query = ""
                MainWindow.shared.show(focusingSearch: args["hotkey"] == "true")
            case "activity": MainWindow.shared.state.section = .activity; MainWindow.shared.state.activityMac = args["mac"]; MainWindow.shared.show()
            case "stack": StackWindow.shared.show()
            case "welcome": WelcomeWindow.shared.show()
            case "help":
                HelpWindow.shared.show(topic: args["topic"])
                if let query = args["query"] { HelpWindow.shared.state.query = query }
            case "close": NSApp.windows.forEach { $0.orderOut(nil) }
            default: SettingsWindow.shared.show(tab: args["window"])
            }
            if args["retina"] == "true" { moveWindowsToRetinaScreen() }
            // One clipping id, or several separated by commas.
            if let ids = args["select"]?.split(separator: ",").compactMap({ UUID(uuidString: String($0)) }), !ids.isEmpty {
                MainWindow.shared.state.selection = Set(ids)
            }
            if let name = args["select-filter"], let f = store.filter(named: name) { MainWindow.shared.state.selection = [f.id] }
            if let name = args["select-snippet"], let sn = store.library.snippets.first(where: { $0.name == name }) { MainWindow.shared.state.selection = [sn.id] }
            if let q = args["query"] { MainWindow.shared.state.query = q }
            if let size = args["size"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2,
               let window = NSApp.windows.first(where: { $0.isVisible && $0.title != "" && !($0 is NSPanel) }) {
                var frame = window.frame
                frame.size = NSSize(width: size[0], height: size[1])
                window.setFrame(frame, display: true)
            }
            return ["ok": true]
        case "debug-main-section":
            // Where the Clipboard Library's sidebar selection sits, as an index into its rows.
            let state = MainWindow.shared.state
            return ["index": MainWindow.shared.sidebarSections().firstIndex(of: state.section) ?? -1,
                    "count": MainWindow.shared.sidebarSections().count,
                    "firstResponder": NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "none",
                    "selected": MainWindow.shared.selectedRows(), "activityMac": state.activityMac ?? ""]
        case "debug-focus":
            // Puts focus in the key window's first view of a kind (NSSearchField, NSTextView, NSTextField).
            guard let window = NSApp.keyWindow, let root = window.contentView?.superview else { return ["ok": false] }
            // "list" and "sidebar" are the Clipboard Library's two tables.
            if let table = args["class"] == "list" ? MainWindow.shared.listTable : args["class"] == "sidebar" ? MainWindow.shared.sidebarTable : nil {
                return ["ok": window.makeFirstResponder(table)]
            }
            func find(_ view: NSView) -> NSView? {
                if String(describing: type(of: view)) == args["class"] { return view }
                for sub in view.subviews { if let hit = find(sub) { return hit } }
                return nil
            }
            guard let view = find(root) else {
                var kinds = Set<String>()
                func collect(_ view: NSView) { kinds.insert(String(describing: type(of: view))); view.subviews.forEach(collect) }
                collect(root)
                return ["ok": false, "classes": kinds.filter { $0.contains("Text") || $0.contains("Search") }.sorted()]
            }
            return ["ok": window.makeFirstResponder(view)]
        case "debug-generate":
            // Adds made-up text clippings, for measuring how PasteLens copes with a big history.
            let count = Int(args["count"] ?? "") ?? 1000
            let words = ["invoice", "meeting", "project", "launch", "budget", "design", "review", "harbor", "friday", "update",
                         "client", "report", "draft", "summary", "schedule", "travel", "receipt", "notes", "plan", "team"]
            var rng = SystemRandomNumberGenerator()
            let start = Date()
            var batch: [(ClipContent, Clipping)] = []
            for i in 0..<count {
                let text = (0..<Int.random(in: 20...120, using: &rng)).map { _ in words.randomElement(using: &rng)! }.joined(separator: " ") + " #\(i)"
                let content = ClipContent.text(text)
                var clip = ClipBuilder.make(from: content, source: ("com.apple.Notes", "Notes"), origin: DeviceIdentity.id,
                                            now: Date().addingTimeInterval(-Double(i) * 60))
                clip.updatedAt = Date()
                batch.append((content, clip))
                if batch.count == 2_000 { store.addQuietly(batch); batch = [] }
            }
            store.addQuietly(batch)
            return ["added": count, "seconds": Date().timeIntervalSince(start)]

        case "debug-bench":
            func time(_ work: () -> Void) -> Double { let t = Date(); work(); return Date().timeIntervalSince(t) * 1000 }
            var r: [String: Any] = ["clippings": store.db.totalCount]
            r["search_ms"] = ["harbr", "budget friday", "zzzz", "#4242"].map { q in time { _ = store.clippings(in: .history, query: q) } }
            r["list_page_ms"] = time { _ = store.clippings(in: .history, limit: 200) }
            r["count_ms"] = time { _ = store.count(.history) }
            if let first = store.recent(1).first { r["save_ms"] = time { store.update(first.id, sync: false) { $0.note = "bench" } } }
            r["db_bytes"] = (try? FileManager.default.attributesOfItem(atPath: store.folder.appendingPathComponent("PasteLens.sqlite").path)[.size] as? Int) ?? 0
            return r

        case "debug-sync-delete":
            SyncEngine.shared.deleteCloudData()
            try? await Task.sleep(for: .seconds(3))
            return ["ok": true]
        case "debug-snapshot":
            // Renders one of PasteLens's own windows to a PNG, for checking layout.
            guard let title = args["title"], let path = args["path"],
                  let window = NSApp.windows.first(where: { $0.isVisible && $0.title == title }),
                  let view = window.contentView?.superview,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return ["ok": false] }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            return ["ok": FileManager.default.fileExists(atPath: path), "size": "\(Int(view.bounds.width))x\(Int(view.bounds.height))"]
        case "debug-press-help":
            // Clicks the round Help button in the frontmost Settings pane, as a user would.
            func find(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.bezelStyle == .helpButton, !button.isHiddenOrHasHiddenAncestor { return button }
                for sub in view.subviews { if let hit = find(sub) { return hit } }
                return nil
            }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentViewController is SettingsTabs }),
                  let root = window.contentView, let button = find(root) else { return ["pressed": false] }
            button.performClick(nil)
            return ["pressed": true, "pane": window.title]
        case "debug-help":
            // Every topic, with any {hotkey:} token left unresolved, and the search's matches.
            let query = (args["query"] ?? "").lowercased()
            return ["topics": Help.topics.map { topic in
                let text = topic.blocks.map(\.searchText).joined(separator: " ")
                return ["id": topic.id, "title": topic.title, "unresolved": text.contains("{hotkey:"),
                        "matches": query.isEmpty || text.lowercased().contains(query) || topic.title.lowercased().contains(query)]
            }, "selection": HelpWindow.shared.state.selection ?? "", "visible": HelpWindow.shared.window?.isVisible == true,
               "sidebarRows": { () -> Int in
                   func rows(_ view: NSView) -> Int? {
                       if let table = view as? NSTableView { return table.numberOfRows }
                       for sub in view.subviews { if let n = rows(sub) { return n } }
                       return nil
                   }
                   return HelpWindow.shared.window?.contentView.flatMap(rows) ?? -1
               }(),
               "shortcuts": Help.resolve(HotKeyAction.allCases.map { "\($0.title)={hotkey:\($0.rawValue)}" }.joined(separator: "; "))]
        case "debug-menu":
            let menu = NSMenu()
            (NSApp.delegate as? AppDelegate)?.menuNeedsUpdate(menu)
            // Submenus are listed indented under their item, with each entry's action.
            func lines(_ menu: NSMenu, _ indent: String) -> [String] {
                menu.items.flatMap { item -> [String] in
                    let title = item.isSeparatorItem ? "—" : item.plainTitle
                    let action = item.action.map { " [\(NSStringFromSelector($0))\((item.target as AnyObject?)?.responds(to: $0) == true ? "" : " UNHANDLED")]" } ?? ""
                    return [indent + title + action] + (item.submenu.map { lines($0, indent + "    ") } ?? [])
                }
            }
            return lines(menu, "")
        case "debug-filter-menu":
            // Sets a filter's Show in Menu Bar Menu option, as its editor's switch does.
            guard let name = args["name"], var filter = store.filter(named: name) else { return ["ok": false] }
            filter.showInMenu = args["value"] != "false"
            store.upsertFilter(filter)
            return ["ok": true]
        case "debug-filter-pin":
            // Pins or unpins a filter, as its Pin to Top menu item does; --to N then drags it to row N of the pinned list.
            guard let name = args["name"], let filter = store.filter(named: name) else { return ["ok": false] }
            store.setFilterPinned(filter.id, args["value"] != "false")
            if let to = args["to"].flatMap(Int.init), let from = store.library.filters.pinned.firstIndex(where: { $0.id == filter.id }) {
                store.movePinnedFilters(from: [from], to: to)
            }
            return ["ok": true, "pinned": store.library.filters.pinned.map(\.name)]
        case "debug-set":
            if let key = args["key"], let value = args["value"] {
                let parsed: Any = value == "true" ? true : value == "false" ? false : Int(value).map { $0 as Any } ?? value
                AppDefaults.store.set(parsed, forKey: key)
                Preferences.shared.reloadFromDefaults()
                if args["as-user"] == "true" { SyncEngine.shared.settingChanged(key) }
            }
            return ["ok": true]
        case "debug-sync-pull":
            SyncEngine.shared.pull()
            return ["ok": true]
        #endif

        case "paste-clipboard":
            #if APPSTORE
            throw Bridge.Failure("The App Store version of PasteLens copies but doesn't paste. Press ⌘V to paste.")
            #else
            guard Paster.trusted else {
                Paster.requestAccess()
                throw Bridge.Failure("PasteLens needs Accessibility permission to paste. Allow it in System Settings › Privacy & Security › Accessibility.")
            }
            Paster.pasteClipboard(after: 0.02)
            return ["ok": true]
            #endif

        case "add-to-stack":
            let ids = (args["ids"] ?? "").split(separator: ",").compactMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) }
                .filter { store.clip($0) != nil }
            guard !ids.isEmpty else { throw Bridge.Failure("No known clipping ids given.") }
            StackController.shared.add(ids)
            return ["ok": true, "stack_size": StackController.shared.items.count]

        case "move-to-pastebin":
            let ids = (args["ids"] ?? "").split(separator: ",").compactMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) }
                .filter { store.clip($0) != nil }
            guard !ids.isEmpty else { throw Bridge.Failure("No known clipping ids given.") }
            let target = args["pastebin-id"] ?? ""
            if target.lowercased() == "history" {
                for id in ids { for bin in store.clip(id)?.pastebinIDs ?? [] { store.remove([id], from: bin) } }
            } else {
                guard let bin = UUID(uuidString: target), store.library.pastebins.contains(where: { $0.id == bin }) else {
                    throw Bridge.Failure("Pastebin not found: \(target)")
                }
                store.move(ids, to: bin)
            }
            return ["ok": true]

        case "pin-clipping":
            let c = try clip()
            store.setPinned([c.id], args["pinned"].map { $0 != "false" && $0 != "0" } ?? true)
            return ["ok": true]

        case "delete-clipping":
            store.delete([try clip().id])
            return ["ok": true]

        case "clear-pastebin":
            store.clearHistory()
            return ["ok": true]

        default:
            throw Bridge.Failure("Unknown command: \(command)")
        }
    }

    #if DEBUG
    /// Screenshots: moves the shown windows to the first Retina screen, centered, so they're captured at 2×.
    private static func moveWindowsToRetinaScreen() {
        guard let screen = NSScreen.screens.first(where: { $0.backingScaleFactor >= 2 }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            for window in NSApp.windows where window.isVisible && window.frame.width > 100 {
                let area = screen.visibleFrame
                window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2))
            }
        }
    }
    #endif

    static func describe(_ clip: Clipping) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        var out: [String: Any] = [
            "id": clip.id.uuidString,
            "pastebin_ids": (clip.inHistory ? ["history"] : []) + clip.pastebinIDs.map(\.uuidString),
            "size_bytes": clip.sizeBytes,
            "created_at": iso.string(from: clip.createdAt),
            "copied_at": iso.string(from: clip.copiedAt),
            "types": clip.types,
            "preferred_type": clip.preferredType,
            "kind": clip.kind.rawValue,
            "pinned": clip.pinned,
        ]
        if let note = clip.note { out["note"] = note }
        if let title = clip.title { out["title"] = title }
        if clip.sourceBundleID != nil || clip.sourceName != nil {
            out["source_app"] = ["bundle_id": clip.sourceBundleID ?? "", "name": clip.sourceName ?? ""]
        }
        if clip.sensitive {
            out["sensitive"] = true
            out["text"] = "(hidden: looks like a secret)"
            return out
        }
        switch clip.kind {
        case .image:
            out["image"] = ["mime_type": clip.preferredType == UTI.jpeg ? "image/jpeg" : "image/png", "width": clip.imageWidth ?? 0, "height": clip.imageHeight ?? 0]
            if let ocr = clip.ocrText, !ocr.isEmpty { out["recognized_text"] = String(ocr.prefix(2_048)) }
        case .file:
            out["url"] = clip.previewText.split(separator: "\n").first.map { URL(fileURLWithPath: String($0)).absoluteString } ?? ""
        default:
            if !clip.previewText.isEmpty {
                out["text"] = clip.previewText
                if clip.textLength > clip.previewText.count { out["text_truncated"] = true }
            }
        }
        return out
    }
}

extension ISO8601DateFormatter {
    static let dateOnly: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        return f
    }()
}
