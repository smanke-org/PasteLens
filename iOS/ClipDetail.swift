import PasteLensKit
import PasteLensSync
import SwiftUI

struct ClipDetail: View {
    @Environment(PhoneLibrary.self) private var library
    let id: UUID
    let onDelete: () -> Void

    @State private var content: ClipContent?
    @State private var loading = true
    @State private var revealed = false
    @State private var filtering = false
    @State private var image: UIImage?

    private var clip: Clipping? { _ = library.revision; return library.clip(id) }

    var body: some View {
        if let clip {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    preview(clip)
                    details(clip)
                }
                .padding()
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(clip.sensitive ? (clip.title ?? "Secret") : (clip.title ?? clip.kind.label))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !clip.sensitive, let text = shareText(clip) { ShareLink(item: text) }
                    Menu("More", systemImage: "ellipsis") { ClipMenu(clip: clip, showsCopy: false) { library.delete([id]); onDelete() } }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if clip.kind != .image, clip.kind != .file, !clip.sensitive {
                        Button("Filters", systemImage: "wand.and.sparkles") { filtering = true }
                    }
                    Spacer()
                    Button { ClipActions.copy(clip, library) } label: { Text("Copy").fontWeight(.semibold).padding(.horizontal, 12) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("c", modifiers: .command)
                }
            }
            .sheet(isPresented: $filtering) { FilterPicker(clip: clip) }
            .task(id: clip.contentHash) {
                loading = true
                content = await library.fetchedContent(for: id)
                if clip.kind == .image, let data = content.flatMap(ClipImage.data) {
                    image = await Task.detached { ClipImage.make(data, longestSide: 2400) }.value
                }
                loading = false
            }
        } else {
            ContentUnavailableView("This clipping was deleted", systemImage: "trash")
        }
    }

    @ViewBuilder private func preview(_ clip: Clipping) -> some View {
        if clip.sensitive, !revealed {
            VStack(alignment: .leading, spacing: 12) {
                Label(ClipActions.masked(clip), systemImage: "lock.fill").font(.body.monospaced())
                Text("This looks like a secret. It stays on this \(PhoneAdapter.shared.kind), isn't synced or shown in the keyboard, and is deleted \(clip.expiresAt.map { $0.formatted(.relative(presentation: .named)) } ?? "soon").")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Show") { revealed = true }.buttonStyle(.bordered)
            }
        } else if clip.kind == .image {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: CGFloat(clip.imageWidth ?? 2400), maxHeight: 560, alignment: .leading)
                    .clipShape(.rect(cornerRadius: 10))
                    .accessibilityLabel(clip.ocrText.map { "Image with text: \($0)" } ?? "Image")
            } else if loading {
                ProgressView("Downloading…").frame(maxWidth: .infinity, minHeight: 200)
            } else {
                missing
            }
        } else {
            let text = content?.plainText ?? clip.previewText
            if clip.kind == .color, let color = ColorText.parse(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                RoundedRectangle(cornerRadius: 12).fill(Color(.sRGB, red: color.r, green: color.g, blue: color.b, opacity: color.a))
                    .strokeBorder(.quaternary).frame(height: 120).accessibilityHidden(true)
            }
            Text(text.prefix(Self.shownLimit)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if text.count > Self.shownLimit {
                Text("The first \(Self.shownLimit.formatted()) of \(text.count.formatted()) characters. Copy takes all of it.").font(.footnote).foregroundStyle(.secondary)
            } else if content == nil, clip.textLength > ClipBuilder.previewLimit {
                if loading { ProgressView("Downloading the rest…") } else { missing }
            }
            if clip.kind == .url, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), ["http", "https"].contains(url.scheme?.lowercased()) {
                Link(destination: url) { Label("Open Link", systemImage: "safari") }.buttonStyle(.bordered)
            }
            if clip.kind == .file {
                Text("Only the file's location syncs. The file itself is on the Mac it was copied on.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// Laying out a very long text at once would freeze the screen.
    private static let shownLimit = 50_000

    private var missing: some View {
        Label("The original couldn't be downloaded. It may still be uploading from your Mac.", systemImage: "icloud.slash")
            .font(.subheadline).foregroundStyle(.secondary)
    }

    @ViewBuilder private func details(_ clip: Clipping) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let note = clip.note, !note.isEmpty { row("Note", note) }
            if clip.kind == .image, let text = clip.ocrText, !text.isEmpty { row("Text in image", text, selectable: true) }
            row("Kind", clip.kind.label)
            if let source = clip.sourceName { row("From", source) }
            row("Copied", clip.copiedAt.formatted(date: .abbreviated, time: .shortened))
            if clip.kind == .image, let w = clip.imageWidth, let h = clip.imageHeight { row("Size", "\(w) × \(h), \(clip.sizeBytes.formatted(.byteCount(style: .file)))") }
            else if clip.textLength > 0, !clip.sensitive { row("Length", "\(clip.textLength.formatted()) characters") }
            let bins = library.library.pastebins.filter { clip.pastebinIDs.contains($0.id) }.map(\.name)
            if !bins.isEmpty { row("In", bins.formatted(.list(type: .and))) }
        }
        .font(.subheadline)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
    }

    private func row(_ name: String, _ value: String, selectable: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
            if selectable { Text(value).textSelection(.enabled) } else { Text(value) }
        }
        .accessibilityElement(children: .combine)
    }

    private func shareText(_ clip: Clipping) -> String? {
        clip.kind == .image ? nil : library.localText(of: clip)
    }
}

/// Runs a filter on a clipping and offers the result to copy.
struct FilterPicker: View {
    @Environment(PhoneLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    let clip: Clipping
    @State private var query = ""

    private var filters: [Filter] {
        let all = library.library.filters.filter(PhoneFilterServices.canRun)
        return query.isEmpty ? all : all.filter { ($0.name + " " + $0.details + " " + $0.group).localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                let pinned = filters.pinned
                if !pinned.isEmpty { Section("Pinned") { ForEach(pinned) { link($0) } } }
                let groups = Dictionary(grouping: filters.filter { !$0.isPinned }, by: \.group)
                ForEach(groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { group in
                    Section(group.isEmpty ? "Other" : group) {
                        ForEach(groups[group]!.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { link($0) }
                    }
                }
            }
            .overlay { if filters.isEmpty { ContentUnavailableView.search(text: query) } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Filters")
            .navigationTitle("Copy with Filter").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } } }
            .navigationDestination(for: Filter.self) { FilterResult(filter: $0, clip: clip) { dismiss() } }
        }
    }

    private func link(_ filter: Filter) -> some View {
        NavigationLink(value: filter) {
            VStack(alignment: .leading, spacing: 2) {
                Text(filter.name)
                if !filter.details.isEmpty { Text(filter.details).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
        }
    }
}

struct FilterResult: View {
    @Environment(PhoneLibrary.self) private var library
    let filter: Filter
    let clip: Clipping
    let done: () -> Void
    @State private var outcome: Result<String, Error>?

    var body: some View {
        ScrollView {
            switch outcome {
            case .success(let text):
                Text(text.isEmpty ? "The result is empty." : String(text.prefix(50_000)))
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
            case .failure(let error):
                ContentUnavailableView("The filter didn't work", systemImage: "exclamationmark.triangle", description: Text(error.localizedDescription))
            case nil: ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .navigationTitle(filter.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                if case .success(let text) = outcome, !text.isEmpty {
                    Button {
                        library.add(.text(text))
                        AppModel.shared.say("Saved")
                        done()
                    } label: { Text("Save as Clipping").padding(.horizontal, 6) }
                    Spacer()
                    Button { Clipboard.shared.copy(text: text); AppModel.shared.say("Copied"); done() } label: {
                        Text("Copy").fontWeight(.semibold).padding(.horizontal, 12)
                    }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("copy-result")
                }
            }
        }
        .task {
            do {
                guard let text = await library.fetchedContent(for: clip.id)?.plainText ?? library.localText(of: clip) else {
                    throw FilterError("The clipping's text couldn't be downloaded.")
                }
                outcome = .success(try await FilterRunner.run(filter, on: text, services: PhoneFilterServices { await MainActor.run { UIPasteboard.general.string ?? "" } }))
            } catch { outcome = .failure(error) }
        }
    }
}
