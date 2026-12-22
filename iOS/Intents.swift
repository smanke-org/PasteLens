import AppIntents
import PasteLensKit
import PasteLensSync

/// Shortcuts actions. They open the library themselves, so they work with the app closed.

struct ClippingEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Clipping"
    static let defaultQuery = ClippingQuery()
    var id: UUID
    @Property(title: "Text") var text: String
    @Property(title: "Kind") var kind: String
    @Property(title: "Copied") var copiedAt: Date
    @Property(title: "Source") var source: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(String(text.prefix(80)))", subtitle: "\(kind)") }

    @MainActor init(_ clip: Clipping, _ library: PhoneLibrary) {
        id = clip.id
        text = clip.sensitive ? "(hidden)" : (library.localText(of: clip) ?? clip.ocrText ?? clip.previewText)
        kind = clip.kind.label
        copiedAt = clip.copiedAt
        source = clip.sourceName ?? ""
    }
}

struct ClippingQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [ClippingEntity] {
        let library = try await AppModel.shared.open()
        return identifiers.compactMap(library.clip).map { ClippingEntity($0, library) }
    }
    @MainActor func entities(matching string: String) async throws -> [ClippingEntity] {
        let library = try await AppModel.shared.open()
        return library.search(string, in: .all, limit: 30).clips.map { ClippingEntity($0, library) }
    }
    @MainActor func suggestedEntities() async throws -> [ClippingEntity] {
        let library = try await AppModel.shared.open()
        return library.search("", in: .history, limit: 20).clips.map { ClippingEntity($0, library) }
    }
}

struct PastebinEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Pastebin"
    static let defaultQuery = PastebinQuery()
    var id: UUID
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct PastebinQuery: EntityQuery {
    @MainActor private func all() async throws -> [PastebinEntity] {
        try await AppModel.shared.open().library.pastebins.sorted { $0.order < $1.order }.map { PastebinEntity(id: $0.id, name: $0.name) }
    }
    func entities(for identifiers: [UUID]) async throws -> [PastebinEntity] { try await all().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [PastebinEntity] { try await all() }
}

struct AddTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Text"
    static let description = IntentDescription("Saves text to PasteLens. Use it after Get Clipboard to save what you just copied.")
    @Parameter(title: "Text", inputOptions: .init(multiline: true), inputConnectionBehavior: .connectToPreviousIntentResult) var text: String
    @Parameter(title: "Pastebin") var pastebin: PastebinEntity?
    @Parameter(title: "Title") var name: String?

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$text) to PasteLens") { \.$pastebin; \.$name } }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<ClippingEntity> {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FilterError("There's no text to save.") }
        let library = try await AppModel.shared.open()
        let clip = library.add(.text(text), title: name)
        if let pastebin { library.setInPastebin(clip.id, pastebin.id, true) }
        // The app may be closed again right after this.
        library.writeSnapshot()
        await library.sync.flush()
        return .result(value: ClippingEntity(library.clip(clip.id) ?? clip, library))
    }
}

struct CopyClippingIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy Clipping"
    static let description = IntentDescription("Puts a clipping on the clipboard.")
    @Parameter(title: "Clipping") var clipping: ClippingEntity

    static var parameterSummary: some ParameterSummary { Summary("Copy \(\.$clipping)") }

    @MainActor func perform() async throws -> some IntentResult {
        let library = try await AppModel.shared.open()
        guard let clip = library.clip(clipping.id) else { throw FilterError("That clipping isn't on this device anymore.") }
        guard let content = await library.fetchedContent(for: clip.id) ?? library.localText(of: clip).map(ClipContent.text),
              Clipboard.shared.copy(content, secretUntil: clip.expiresAt, isSecret: clip.sensitive) else { throw FilterError("That clipping couldn't be copied.") }
        return .result()
    }
}

struct SearchClippingsIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Clippings"
    static let description = IntentDescription("Finds clippings that match some text. Leave the text empty for the most recent ones.")
    @Parameter(title: "Search") var query: String?
    @Parameter(title: "Pastebin") var pastebin: PastebinEntity?
    @Parameter(title: "Limit", default: 10, inclusiveRange: (1, 200)) var limit: Int

    static var parameterSummary: some ParameterSummary { Summary("Search clippings for \(\.$query)") { \.$pastebin; \.$limit } }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[ClippingEntity]> {
        let library = try await AppModel.shared.open()
        let scope: PhoneLibrary.Scope = pastebin.map { .pastebin($0.id) } ?? .all
        return .result(value: library.search(query ?? "", in: scope, limit: limit).clips.map { ClippingEntity($0, library) })
    }
}

struct PasteLensShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SearchClippingsIntent(), phrases: ["Search \(.applicationName)", "Search clippings in \(.applicationName)"], shortTitle: "Search Clippings", systemImageName: "magnifyingglass")
        AppShortcut(intent: AddTextIntent(), phrases: ["Add text to \(.applicationName)", "Save to \(.applicationName)"], shortTitle: "Add Text", systemImageName: "plus")
        AppShortcut(intent: CopyClippingIntent(), phrases: ["Copy a clipping from \(.applicationName)"], shortTitle: "Copy Clipping", systemImageName: "doc.on.doc")
    }
}
