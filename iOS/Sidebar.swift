import PasteLensKit
import PasteLensSync
import SwiftUI
import UniformTypeIdentifiers

enum BinColor {
    static let names = ["blue", "purple", "pink", "red", "orange", "yellow", "green", "teal", "gray"]
    static func color(_ name: String) -> Color {
        switch name {
        case "purple": .purple
        case "pink": .pink
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "teal": .teal
        case "gray": .gray
        default: .blue
        }
    }
}

struct Sidebar: View {
    @Environment(PhoneLibrary.self) private var library
    @Binding var place: Place?
    @Binding var showsSettings: Bool
    @State private var editing: Pastebin?
    @State private var deleting: Pastebin?

    private var bins: [Pastebin] { library.library.pastebins.sorted { $0.order < $1.order } }
    private var smart: [SmartPastebin] { library.library.smartPastebins.sorted { $0.order < $1.order } }

    var body: some View {
        List(selection: $place) {
            Section {
                row("History", "clock", .accentColor, .clippings(.history), count: library.count(.history))
                row("Pinned", "pin", .orange, .clippings(.pinned), count: library.count(.pinned))
                row("Snippets", "text.badge.plus", .indigo, .snippets, count: library.library.snippets.count)
            }
            Section("Pastebins") {
                ForEach(bins) { bin in
                    row(bin.name, bin.symbol, BinColor.color(bin.colorName), .clippings(.pastebin(bin.id)), count: library.count(.pastebin(bin.id)))
                        .onDrop(of: [ClipDrag.type], isTargeted: nil) { providers in ClipDrag.file(providers, in: bin.id, library) }
                        .contextMenu {
                            Button("Edit…", systemImage: "pencil") { editing = bin }
                            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = bin }
                        }
                        .swipeActions {
                            Button("Delete…", systemImage: "trash") { deleting = bin }.tint(.red)
                            Button("Edit…", systemImage: "pencil") { editing = bin }.tint(.gray)
                        }
                }
                Button("New Pastebin…", systemImage: "plus") { editing = Pastebin(name: "") }
            }
            if !smart.isEmpty {
                Section("Smart Pastebins") {
                    ForEach(smart) { bin in
                        row(bin.name, bin.symbol, BinColor.color(bin.colorName), .clippings(.smart(bin.id)), count: nil)
                    }
                }
            }
            Section {
                Button { showsSettings = true } label: { SyncStatusLabel(sync: library.sync) }
                    .foregroundStyle(.primary)
            }
        }
        .navigationTitle("PasteLens")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showsSettings = true }
            }
        }
        .sheet(item: $editing) { PastebinEditor(bin: $0) }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { bin in
            Button("Delete Pastebin", role: .destructive) {
                if place == .clippings(.pastebin(bin.id)) { place = .clippings(.history) }
                library.deletePastebin(bin.id)
            }
        } message: { _ in Text("Its clippings go back to History. This also deletes it on your other devices.") }
    }

    private func row(_ title: String, _ symbol: String, _ color: Color, _ place: Place, count: Int?) -> some View {
        NavigationLink(value: place) {
            Label { Text(title) } icon: { Image(systemName: UIImage(systemName: symbol) == nil ? "tray.full" : symbol).foregroundStyle(color) }
        }
        .badge(count.map { $0 > 0 ? Text($0, format: .number) : nil } ?? nil)
        .accessibilityIdentifier("place-\(title)")
    }
}

struct SyncStatusLabel: View {
    let sync: SyncEngine
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(sync.enabled ? "iCloud Sync" : "Sync is off")
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: symbol).foregroundStyle(color) }
    }

    private var detail: String {
        if case .off = sync.status { return "Set it up to see clippings from your Mac" }
        if case .idle = sync.status, let last = sync.lastSync { return "Up to date, \(last.formatted(.relative(presentation: .named)))" }
        return sync.status.summary
    }
    private var symbol: String {
        switch sync.status {
        case .off: "icloud.slash"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .idle: "checkmark.icloud"
        case .needsPassphrase: "key.icloud"
        case .unavailable, .failed: "exclamationmark.icloud"
        }
    }
    private var color: Color {
        switch sync.status {
        case .needsPassphrase, .unavailable, .failed: .orange
        case .off: .secondary
        default: .accentColor
        }
    }
}

struct PastebinEditor: View {
    @Environment(PhoneLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var bin: Pastebin

    private static let symbols = ["tray.full", "folder", "star", "heart", "bookmark", "tag", "briefcase", "house", "cart", "creditcard", "airplane",
                                  "book", "graduationcap", "hammer", "paintbrush", "photo", "envelope", "phone", "person", "person.2", "link",
                                  "chevron.left.forwardslash.chevron.right", "terminal", "lightbulb", "flag", "bell", "gift", "music.note"]
    private var isNew: Bool { !library.library.pastebins.contains { $0.id == bin.id } }
    private var name: String { bin.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Name", text: $bin.name) }
                Section("Color") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) {
                        ForEach(BinColor.names, id: \.self) { color in
                            Button { bin.colorName = color } label: {
                                Circle().fill(BinColor.color(color)).frame(width: 30, height: 30)
                                    .overlay { if bin.colorName == color { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.white) } }
                                    .frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(color.capitalized).accessibilityAddTraits(bin.colorName == color ? .isSelected : [])
                        }
                    }
                    .buttonStyle(.plain)
                }
                Section("Icon") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) {
                        ForEach(symbols, id: \.self) { symbol in
                            Button { bin.symbol = symbol } label: {
                                Image(systemName: symbol).font(.title3)
                                    .foregroundStyle(bin.symbol == symbol ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                                    .frame(width: 44, height: 44)
                                    .background(bin.symbol == symbol ? BinColor.color(bin.colorName) : .clear, in: .rect(cornerRadius: 10))
                            }
                            .accessibilityAddTraits(bin.symbol == symbol ? .isSelected : [])
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(isNew ? "New Pastebin" : "Edit Pastebin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", role: .confirm) {
                        bin.name = name
                        library.savePastebin(bin)
                        dismiss()
                    }
                    .disabled(name.isEmpty)
                }
            }
        }
    }

    /// The choices, plus the one it has now if a Mac picked something else.
    private var symbols: [String] {
        Self.symbols.contains(bin.symbol) || UIImage(systemName: bin.symbol) == nil ? Self.symbols : [bin.symbol] + Self.symbols
    }
}
