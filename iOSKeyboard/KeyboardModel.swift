import Observation
import PasteLensKit
import UIKit

@Observable
@MainActor
final class KeyboardModel {
    enum Tab: Hashable { case recent, pinned, snippets, bin(UUID) }
    enum Mode: Equatable { case browse, search, typing, fill }
    enum Contents {
        case loading
        case ready(KeyboardSnapshot)
        /// The app hasn't written anything yet, or the keyboard isn't allowed to see it.
        case missing
    }

    private(set) var contents: Contents = .loading
    var tab: Tab = .recent
    private(set) var mode: Mode = .browse
    private(set) var query = ""
    private(set) var matches: [KeyboardSnapshot.Item] = []
    var needsGlobe = false
    var shifted = false
    private(set) var returnTitle = "return"
    /// Why a snippet can't be inserted, shown in place of the list until dismissed.
    var problem: String?

    /// A clipping or snippet being read in full before it's inserted.
    enum Preview {
        case item(KeyboardSnapshot.Item)
        case snippet(Snippet)
    }
    private(set) var previewing: Preview?

    // Filling in a snippet's fields
    private(set) var snippet: Snippet?
    private(set) var fields: [Template.Field] = []
    private(set) var values: [String] = []
    private(set) var fieldIndex = 0

    @ObservationIgnored weak var controller: UIInputViewController?
    @ObservationIgnored private var itemsByID: [UUID: KeyboardSnapshot.Item] = [:]

    var hasFullAccess: Bool { controller?.hasFullAccess ?? false }
    private var proxy: (any UITextDocumentProxy)? { controller?.textDocumentProxy }

    func load() {
        previewing = nil
        Task {
            let snapshot = await Task.detached(priority: .userInitiated) { () -> KeyboardSnapshot? in
                do { return try SharedAccess.openToRead()?.readSnapshot() } catch {
                    NSLog("PasteLens keyboard: couldn't read the clippings: \(error.localizedDescription)")
                    return nil
                }
            }.value
            guard let snapshot else { contents = .missing; return }
            itemsByID = Dictionary(snapshot.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            contents = .ready(snapshot)
            if case .bin(let id) = tab, !snapshot.bins.contains(where: { $0.id == id }) { tab = .recent }
        }
    }

    func items(_ snapshot: KeyboardSnapshot) -> [KeyboardSnapshot.Item] {
        switch tab {
        case .recent: snapshot.recent.compactMap { itemsByID[$0] }
        case .pinned: snapshot.pinned.compactMap { itemsByID[$0] }
        case .bin(let id): snapshot.bins.first { $0.id == id }?.items.compactMap { itemsByID[$0] } ?? []
        case .snippets: []
        }
    }

    // MARK: Modes

    func show(_ new: Mode) {
        mode = new
        problem = nil
        if new == .search { query = ""; matches = [] }
        if new != .fill { snippet = nil }
        contextChanged()
    }

    /// The return key's label and whether the next letter starts a sentence.
    func contextChanged() {
        returnTitle = switch proxy?.returnKeyType {
        case .go: "go"
        case .search, .google, .yahoo: "search"
        case .send: "send"
        case .next: "next"
        case .done: "done"
        case .join: "join"
        case .route: "route"
        case .continue: "continue"
        default: "return"
        }
        guard mode == .typing else { shifted = false; return }
        let before = proxy?.documentContextBeforeInput ?? ""
        switch proxy?.autocapitalizationType ?? .sentences {
        case .allCharacters: shifted = true
        case .words: shifted = before.isEmpty || before.last?.isWhitespace == true
        case .sentences:
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            shifted = trimmed.isEmpty || before.last?.isNewline == true || (before.last == " " && ".!?".contains(trimmed.last!))
        default: shifted = false
        }
    }

    // MARK: Keys

    func click() { UIDevice.current.playInputClick() }

    /// A typed key goes to the document, the search, or the snippet field being filled in.
    func type(_ text: String) {
        click()
        switch mode {
        case .browse, .typing:
            proxy?.insertText(text)
            contextChanged()
        case .search: setQuery(query + text)
        case .fill: values[fieldIndex] += text
        }
        if mode != .typing { shifted = false }
    }

    func deleteBackward() {
        click()
        switch mode {
        case .browse, .typing:
            proxy?.deleteBackward()
            contextChanged()
        case .search: setQuery(String(query.dropLast()))
        case .fill: values[fieldIndex] = String(values[fieldIndex].dropLast())
        }
    }

    func pressReturn() {
        click()
        switch mode {
        case .browse, .typing: proxy?.insertText("\n"); contextChanged()
        case .search: if let first = matches.first { insert(first) }
        case .fill: nextField()
        }
    }

    private func setQuery(_ new: String) {
        query = new
        guard case .ready(let snapshot) = contents else { return }
        matches = new.trimmingCharacters(in: .whitespaces).isEmpty ? [] : Array(snapshot.search(new).prefix(30))
    }

    // MARK: Previewing

    func preview(_ new: Preview) {
        click()
        previewing = new
    }

    func closePreview() { previewing = nil }

    func insertPreviewed() {
        let previewed = previewing
        previewing = nil
        switch previewed {
        case .item(let item): insert(item)
        case .snippet(let snippet): insert(snippet)
        case nil: break
        }
    }

    var previewTitle: String {
        switch previewing {
        case .item(let item): item.title
        case .snippet(let snippet): snippet.name
        case nil: ""
        }
    }

    /// Snippets show their dates filled in, and the names of what's still to be filled in.
    var previewText: String {
        switch previewing {
        case .item(let item): return item.text
        case .snippet(let snippet):
            let inputs = Dictionary(Template.fields(in: snippet.template).map { ($0.name, "[\($0.name)]") }, uniquingKeysWith: { first, _ in first })
            return Template.expand(snippet.template, clipboard: "[Clipboard]", inputs: inputs).text
        case nil: return ""
        }
    }

    // MARK: Inserting

    func insert(_ item: KeyboardSnapshot.Item) {
        // Lifting the finger that opened a preview isn't a tap.
        guard previewing == nil else { return }
        click()
        proxy?.insertText(item.text)
        if mode == .search { show(.browse) }
    }

    func insert(_ snippet: Snippet) {
        guard previewing == nil else { return }
        click()
        if snippet.template.contains("{clipboard"), !hasFullAccess {
            problem = "“\(snippet.name)” inserts what's on the clipboard. iOS lets a keyboard read that only with Allow Full Access on, in Settings › Apps › PasteLens › Keyboards."
            return
        }
        fields = Template.fields(in: snippet.template)
        values = fields.map(\.defaultValue)
        fieldIndex = 0
        guard fields.isEmpty else {
            show(.fill)
            self.snippet = snippet
            return
        }
        finish(snippet)
    }

    func nextField() {
        guard let snippet else { return show(.browse) }
        if fieldIndex + 1 < fields.count { fieldIndex += 1 } else { finish(snippet) }
    }

    func previousField() { if fieldIndex > 0 { fieldIndex -= 1 } else { show(.browse) } }

    private func finish(_ snippet: Snippet) {
        let clipboard = snippet.template.contains("{clipboard") ? UIPasteboard.general.string ?? "" : ""
        let inputs = Dictionary(zip(fields.map(\.name), values), uniquingKeysWith: { first, _ in first })
        let expansion = Template.expand(snippet.template, clipboard: clipboard, inputs: inputs)
        proxy?.insertText(expansion.text)
        if let back = expansion.cursorFromEnd, back > 0 {
            // The app has to take in the text before the cursor can move within it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.proxy?.adjustTextPosition(byCharacterOffset: -back) }
        }
        show(.browse)
    }
}
