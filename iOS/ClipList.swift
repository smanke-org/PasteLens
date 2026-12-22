import PasteLensKit
import PasteLensSync
import SwiftUI
import UniformTypeIdentifiers

struct ClipList: View {
    @Environment(PhoneLibrary.self) private var library
    let scope: PhoneLibrary.Scope
    @Binding var selection: UUID?

    @State private var query = ""
    @State private var result = ClipDatabase.SearchResult(clips: [], total: 0, exact: true, capped: false)
    @State private var loaded = false
    @State private var limit = Self.page
    @State private var writing = false
    @State private var clipboard = Clipboard.shared
    @State private var dropTargeted = false
    private static let page = 100

    private struct Request: Equatable { var query: String; var limit: Int; var revision: Int }

    private var bin: UUID? { if case .pastebin(let id) = scope { id } else { nil } }

    var body: some View {
        List(selection: $selection) {
            if clipboard.waiting != nil, query.isEmpty, canAdd { ClipboardOffer(bin: bin) }
            ForEach(result.clips) { clip in
                NavigationLink(value: clip.id) { ClipRow(clip: clip) }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button("Copy", systemImage: "doc.on.doc") { ClipActions.copy(clip, library) }.tint(.blue)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) { delete(clip) }
                        Button(clip.pinned ? "Unpin" : "Pin", systemImage: clip.pinned ? "pin.slash" : "pin") { library.setPinned(clip.id, !clip.pinned) }
                            .tint(.orange)
                    }
                    .contextMenu { ClipMenu(clip: clip, onDelete: { delete(clip) }) }
                    .onDrag { ClipDrag.provider(clip, library) }
                    .onAppear { if clip.id == result.clips.last?.id, result.clips.count >= limit { limit += Self.page } }
            }
        }
        .listStyle(.plain)
        .overlay { if loaded, result.clips.isEmpty { empty } }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search \(title)")
        .refreshable { await library.sync.fetchChanges() }
        .toolbar {
            if canAdd {
                ToolbarItem(placement: .primaryAction) { Button("New Clipping", systemImage: "plus") { writing = true } }
            }
        }
        .sheet(isPresented: $writing) { NewClippingView(bin: bin) }
        .onDrop(of: canAdd ? ItemReader.accepted : [], isTargeted: $dropTargeted) { providers in
            // A clipping dragged within its own list isn't something new.
            guard !providers.contains(where: { $0.hasItemConformingToTypeIdentifier(ClipDrag.type.identifier) }) else { return false }
            Task { await clipboard.add(providers, to: library, bin: bin) }
            return true
        }
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 3).padding(4).allowsHitTesting(false) } }
        .task(id: Request(query: query, limit: limit, revision: library.revision)) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            result = library.search(query, in: scope, limit: limit)
            loaded = true
        }
        .onChange(of: query) { limit = Self.page }
    }

    /// Things can be added to History and to a pastebin; Pinned and smart pastebins fill themselves.
    private var canAdd: Bool { scope == .history || bin != nil }

    private var title: String {
        switch scope {
        case .history: "History"
        case .pinned: "Pinned"
        case .all: "All Clippings"
        case .pastebin(let id): library.library.pastebins.first { $0.id == id }?.name ?? "Pastebin"
        case .smart(let id): library.library.smartPastebins.first { $0.id == id }?.name ?? "Smart Pastebin"
        }
    }

    private func delete(_ clip: Clipping) {
        if selection == clip.id { selection = nil }
        library.delete([clip.id])
    }

    @ViewBuilder private var empty: some View {
        if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if scope == .history {
            ContentUnavailableView {
                Label("Nothing here yet", systemImage: "clipboard")
            } description: {
                Text(library.sync.enabled ? "What you copy on your Mac shows up here. On this \(PhoneAdapter.shared.kind), save things with the share sheet or the paste button."
                                          : "Set up sync to see what you copy on your Mac, or save something here with the share sheet or the paste button.")
            } actions: {
                if !library.sync.enabled { Button("Set Up Sync") { AppModel.shared.showsSyncSetup = true }.buttonStyle(.borderedProminent) }
            }
        } else if scope == .pinned {
            ContentUnavailableView("No pinned clippings", systemImage: "pin", description: Text("Pinned clippings are kept until you unpin them."))
        } else {
            ContentUnavailableView("No clippings", systemImage: "tray")
        }
    }
}

/// "New on clipboard", with the system paste button, which reads it without a prompt.
struct ClipboardOffer: View {
    @Environment(PhoneLibrary.self) private var library
    let bin: UUID?
    @State private var clipboard = Clipboard.shared

    var body: some View {
        HStack(spacing: 4) {
            // At the other end from Paste, so neither is tapped for the other.
            Button { withAnimation { clipboard.dismiss() } } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
            .padding(.leading, -14) // lines the X itself up with the rows below
            VStack(alignment: .leading, spacing: 2) {
                Text(clipboard.waiting ?? "").font(.subheadline.weight(.semibold))
                Text("Tap Paste to add it").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            PasteButton(supportedContentTypes: ItemReader.accepted) { providers in
                Task { @MainActor in
                    await clipboard.add(providers, to: library, bin: bin)
                    clipboard.dismiss()
                }
            }
            .buttonBorderShape(.capsule)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.accentColor.opacity(0.10))
        .selectionDisabled()
    }
}

struct ClipRow: View {
    let clip: Clipping

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ClipThumbnail(clip: clip).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).lineLimit(2).font(.body)
                HStack(spacing: 4) {
                    if clip.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange).accessibilityLabel("Pinned") }
                    if clip.sensitive, let gone = clip.expiresAt {
                        Text("Deleted \(gone, format: .relative(presentation: .named))")
                    } else {
                        if let source = clip.sourceName { Text(source).lineLimit(1); Text("·") }
                        Text(clip.copiedAt, format: .relative(presentation: .named)).lineLimit(1)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        if clip.sensitive { return ClipActions.masked(clip) }
        if let title = clip.title, !title.isEmpty { return title }
        let text = clip.previewText.prefix(300).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? clip.displayTitle : text
    }
}

/// A picture for images, a swatch for colors, an icon for everything else.
struct ClipThumbnail: View {
    @Environment(PhoneLibrary.self) private var library
    @Environment(\.displayScale) private var scale
    let clip: Clipping
    @State private var image: UIImage?
    private static let cache = NSCache<NSUUID, UIImage>()

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6))
            if clip.sensitive {
                Image(systemName: "lock.fill").foregroundStyle(.red)
            } else if clip.kind == .color, let color = ColorText.parse(clip.previewText.trimmingCharacters(in: .whitespacesAndNewlines)) {
                RoundedRectangle(cornerRadius: 8).fill(Color(.sRGB, red: color.r, green: color.g, blue: color.b, opacity: color.a))
                RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFill().frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 8))
            } else {
                Image(systemName: clip.kind.symbol).foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(clip.kind.label)
        .task(id: clip.id) {
            guard clip.kind == .image, !clip.sensitive else { return }
            if let cached = Self.cache.object(forKey: clip.id as NSUUID) { image = cached; return }
            guard let content = await library.thumbnailContent(for: clip), let data = ClipImage.data(content) else { return }
            let side = Int(40 * scale * 1.5)
            guard let small = await Task.detached(operation: { ClipImage.make(data, longestSide: side) }).value else { return }
            Self.cache.setObject(small, forKey: clip.id as NSUUID)
            image = small
        }
    }
}

struct NewClippingView: View {
    @Environment(PhoneLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    let bin: UUID?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            TextEditor(text: $text).focused($focused).padding(.horizontal)
                .navigationTitle("New Clipping").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", role: .confirm) {
                            let clip = library.add(.text(text))
                            if let bin { library.setInPastebin(clip.id, bin, true) }
                            dismiss()
                        }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .onAppear { focused = true }
        }
    }
}
