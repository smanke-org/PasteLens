import PasteLensKit
import PasteLensSync
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum ClipActions {
    static func masked(_ clip: Clipping) -> String {
        SensitiveScanner.mask(clip.previewText, finding: nil).replacingOccurrences(of: "Sensitive", with: clip.title ?? "Sensitive")
    }

    /// Copies a clipping, bringing its content down from iCloud first if it isn't here.
    static func copy(_ clip: Clipping, _ library: PhoneLibrary) {
        Task {
            if !library.hasContent(clip.id), library.localText(of: clip) == nil { AppModel.shared.say("Downloading…", symbol: "icloud.and.arrow.down") }
            // Short text is always here, even when the original can't be downloaded right now.
            let content = await library.fetchedContent(for: clip.id) ?? library.localText(of: clip).map(ClipContent.text)
            guard let content else { return AppModel.shared.say("Couldn't download it. Check your connection.", symbol: "exclamationmark.icloud.fill") }
            if Clipboard.shared.copy(content, secretUntil: clip.expiresAt, isSecret: clip.sensitive) {
                AppModel.shared.say("Copied")
            } else {
                AppModel.shared.say(clip.kind == .file ? "Files stay on the Mac they were copied on" : "Nothing here can be pasted on iOS",
                                    symbol: "exclamationmark.triangle.fill")
            }
        }
    }
}

/// The actions on one clipping, for its context menu and the More button.
struct ClipMenu: View {
    @Environment(PhoneLibrary.self) private var library
    let clip: Clipping
    var showsCopy = true
    let onDelete: () -> Void

    var body: some View {
        if showsCopy { Button("Copy", systemImage: "doc.on.doc") { ClipActions.copy(clip, library) } }
        if clip.sensitive {
            Button("Not a Secret", systemImage: "lock.open") {
                library.update(clip.id) { $0.sensitive = false; $0.expiresAt = nil; $0.title = nil }
            }
        } else {
            Button(clip.pinned ? "Unpin" : "Pin", systemImage: clip.pinned ? "pin.slash" : "pin") { library.setPinned(clip.id, !clip.pinned) }
            Menu("Pastebins", systemImage: "tray.full") {
                ForEach(library.library.pastebins.sorted { $0.order < $1.order }) { bin in
                    Toggle(bin.name, isOn: Binding(get: { clip.pastebinIDs.contains(bin.id) }, set: { library.setInPastebin(clip.id, bin.id, $0) }))
                }
            }
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
    }
}

/// Dragging a clipping out to another app, or onto a pastebin in the sidebar.
@MainActor
enum ClipDrag {
    static let type = UTType(exportedAs: "com.smanke.pastelens.clipping-id")

    static func provider(_ clip: Clipping, _ library: PhoneLibrary) -> NSItemProvider {
        let provider = NSItemProvider()
        let id = clip.id
        // Only this app can see the id, which is how the sidebar knows it's one of its own.
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(id.uuidString.utf8), nil)
            return nil
        }
        guard !clip.sensitive else { return provider }
        let types = clip.types.filter { [UTI.rtf, UTI.html, UTI.png, UTI.jpeg, UTI.heic, UTI.tiff, UTI.pdf, UTI.url].contains($0) }
        for type in types {
            provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { done in
                Task { @MainActor in done(await library.fetchedContent(for: id)?.data(for: type), nil) }
                return nil
            }
        }
        if clip.kind != .image {
            provider.registerDataRepresentation(forTypeIdentifier: UTI.plainText, visibility: .all) { done in
                Task { @MainActor in
                    let text = await library.fetchedContent(for: id)?.plainText ?? library.localText(of: clip)
                    done(text.map { Data($0.utf8) }, nil)
                }
                return nil
            }
        }
        provider.suggestedName = clip.displayTitle
        return provider
    }

    /// Saves dropped clippings in a pastebin.
    static func file(_ providers: [NSItemProvider], in bin: UUID, _ library: PhoneLibrary) -> Bool {
        for provider in providers {
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                guard let id = data.flatMap({ String(data: $0, encoding: .utf8) }).flatMap(UUID.init) else { return }
                Task { @MainActor in library.setInPastebin(id, bin, true) }
            }
        }
        return !providers.isEmpty
    }
}
