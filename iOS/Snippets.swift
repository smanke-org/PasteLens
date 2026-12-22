import PasteLensKit
import PasteLensSync
import SwiftUI

struct SnippetList: View {
    @Environment(PhoneLibrary.self) private var library
    @Binding var selection: UUID?
    @State private var query = ""

    private var snippets: [Snippet] {
        let all = library.library.snippets.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return query.isEmpty ? all : all.filter { ($0.name + " " + $0.abbreviation + " " + $0.template).localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List(selection: $selection) {
            let groups = Dictionary(grouping: snippets, by: \.group)
            ForEach(groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { group in
                Section(group) {
                    ForEach(groups[group]!) { snippet in
                        NavigationLink(value: snippet.id) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(snippet.name)
                                    Spacer()
                                    if !snippet.abbreviation.isEmpty { Text(snippet.abbreviation).font(.caption.monospaced()).foregroundStyle(.secondary) }
                                }
                                Text(snippet.template).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if snippets.isEmpty {
                if query.isEmpty { ContentUnavailableView("No snippets", systemImage: "text.badge.plus", description: Text("Snippets you make on your Mac show up here and in the keyboard.")) }
                else { ContentUnavailableView.search(text: query) }
            }
        }
        .searchable(text: $query, prompt: "Search Snippets")
        .navigationTitle("Snippets")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Fills in a snippet's fields and copies the result.
struct SnippetDetail: View {
    let snippet: Snippet
    @State private var inputs: [String: String] = [:]

    private var fields: [Template.Field] { Template.fields(in: snippet.template) }
    private var usesClipboard: Bool { snippet.template.contains("{clipboard") }

    private func expand(clipboard: String) -> String {
        let filled = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, inputs[$0.name] ?? $0.defaultValue) })
        return Template.expand(snippet.template, clipboard: clipboard, inputs: filled).text
    }

    var body: some View {
        Form {
            if !fields.isEmpty {
                Section("Fill In") {
                    ForEach(fields, id: \.self) { field in
                        LabeledContent(field.name) {
                            TextField(field.name, text: Binding(get: { inputs[field.name] ?? field.defaultValue }, set: { inputs[field.name] = $0 }), prompt: Text("Required"))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
            Section("Preview") { Text(expand(clipboard: "[clipboard]")).textSelection(.enabled) }
            if !snippet.abbreviation.isEmpty {
                Section { LabeledContent("Abbreviation", value: snippet.abbreviation) } footer: { Text("Typing the abbreviation expands it on your Mac. On this \(PhoneAdapter.shared.kind), insert snippets from the PasteLens keyboard.") }
            }
        }
        .navigationTitle(snippet.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Spacer()
                Button {
                    // Asking for the clipboard only when it's needed: iOS shows a prompt for it.
                    Clipboard.shared.copy(text: expand(clipboard: usesClipboard ? UIPasteboard.general.string ?? "" : ""))
                    AppModel.shared.say("Copied")
                } label: { Text("Copy").fontWeight(.semibold).padding(.horizontal, 12) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
