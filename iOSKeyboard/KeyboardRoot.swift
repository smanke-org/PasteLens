import PasteLensKit
import SwiftUI

struct KeyboardRoot: View {
    let model: KeyboardModel

    var body: some View {
        VStack(spacing: 6) {
            switch model.mode {
            case .browse:
                TabStrip(model: model)
                BrowseArea(model: model)
                BottomRow(model: model)
            case .typing:
                HStack {
                    HeaderButton(title: "Clippings", symbol: "list.clipboard") { model.show(.browse) }
                    Spacer()
                }
                KeyGrid(model: model, returnTitle: model.returnTitle)
            case .search:
                SearchHeader(model: model)
                KeyGrid(model: model, returnTitle: "insert")
            case .fill:
                FillHeader(model: model)
                KeyGrid(model: model, returnTitle: model.fieldIndex + 1 < model.fields.count ? "next" : "insert")
            }
        }
        // Hidden rather than removed, so the list is where it was after a preview.
        .opacity(model.previewing == nil ? 1 : 0).accessibilityHidden(model.previewing != nil)
        .allowsHitTesting(model.previewing == nil)
        .overlay { if model.previewing != nil { PreviewArea(model: model) } }
        .padding(.horizontal, 4).padding(.top, 8).padding(.bottom, 4)
        // A keyboard's height is fixed, so its text grows only so far.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

struct HeaderButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Label(title, systemImage: symbol).font(.subheadline.weight(.medium)).padding(.horizontal, 12).frame(height: 34).background(KeyColor.special, in: .capsule) }
            .buttonStyle(.plain)
    }
}

/// The whole text of a clipping or snippet, opened by touching and holding it.
private struct PreviewArea: View {
    let model: KeyboardModel
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                HeaderButton(title: "Cancel", symbol: "xmark") { model.closePreview() }.accessibilityIdentifier("cancel-preview")
                Text(model.previewTitle).font(.subheadline.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity)
                Button { model.insertPreviewed() } label: {
                    Text("Insert").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 34).background(Color.accentColor, in: .capsule)
                }
                .buttonStyle(.plain)
            }
            ScrollView {
                Text(model.previewText).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .scrollEdgeEffectHidden()
            .background(KeyColor.letter, in: .rect(cornerRadius: 10))
        }
        .accessibilityAddTraits(.isModal)
    }
}

private struct TabStrip: View {
    let model: KeyboardModel
    var body: some View {
        HStack(spacing: 6) {
            Button { model.show(.search) } label: {
                Image(systemName: "magnifyingglass").font(.body.weight(.medium)).frame(width: 40, height: 34).background(KeyColor.special, in: .capsule)
            }
            .buttonStyle(.plain).accessibilityLabel("Search")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    tab("Recent", "clock", .recent)
                    tab("Pinned", "pin", .pinned)
                    tab("Snippets", "text.badge.plus", .snippets)
                    if case .ready(let snapshot) = model.contents {
                        ForEach(snapshot.bins.filter { !$0.items.isEmpty }) { bin in tab(bin.name, bin.symbol, .bin(bin.id)) }
                    }
                }
            }
            // Otherwise iOS blurs the tabs, being so near the keyboard's top edge.
            .scrollEdgeEffectHidden()
        }
    }

    private func tab(_ title: String, _ symbol: String, _ tab: KeyboardModel.Tab) -> some View {
        let chosen = model.tab == tab
        return Button { model.tab = tab; model.problem = nil } label: {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium)).lineLimit(1)
                .padding(.horizontal, 12).frame(height: 34)
                .foregroundStyle(chosen ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .background(chosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(KeyColor.special), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct BrowseArea: View {
    let model: KeyboardModel

    var body: some View {
        Group {
            if let problem = model.problem {
                message(problem, button: ("OK", { model.problem = nil }))
            } else {
                switch model.contents {
                case .loading: Color.clear
                case .missing:
                    message(model.hasFullAccess
                            ? "Open PasteLens to fill the keyboard with your clippings."
                            : "To see your clippings here, turn on Allow Full Access in Settings › Apps › PasteLens › Keyboards. Typing works without it.")
                case .ready(let snapshot): list(snapshot)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func list(_ snapshot: KeyboardSnapshot) -> some View {
        let items = model.items(snapshot)
        let empty = model.tab == .snippets ? snapshot.snippets.isEmpty : items.isEmpty
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 6, alignment: .top)], spacing: 6) {
                if model.tab == .snippets {
                    ForEach(snapshot.snippets) { snippet in ItemKey(title: snippet.name, text: snippet.template, symbol: "text.badge.plus", preview: { model.preview(.snippet(snippet)) }) { model.insert(snippet) } }
                } else {
                    ForEach(items) { item in ItemKey(item: item, preview: { model.preview(.item(item)) }) { model.insert(item) } }
                }
            }
            Text(empty ? "Nothing here yet" : "Updated \(snapshot.writtenAt.formatted(.relative(presentation: .named)))")
                .font(.caption).foregroundStyle(.secondary).padding(.vertical, empty ? 30 : 6)
        }
        .scrollEdgeEffectHidden()
        .id(model.tab)
    }

    private func message(_ text: String, button: (String, () -> Void)? = nil) -> some View {
        VStack(spacing: 10) {
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let button { Button(button.0, action: button.1).buttonStyle(.bordered) }
        }
        .padding(.horizontal, 24)
    }
}

private struct ItemKey: View {
    var title: String?
    var text: String
    var symbol: String
    let preview: () -> Void
    let action: () -> Void

    init(title: String?, text: String, symbol: String, preview: @escaping () -> Void, action: @escaping () -> Void) {
        self.title = title
        self.text = text
        self.symbol = symbol
        self.preview = preview
        self.action = action
    }
    init(item: KeyboardSnapshot.Item, preview: @escaping () -> Void, action: @escaping () -> Void) {
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The title is usually the first line again; show it only when it says something else.
        self.init(title: text.hasPrefix(item.title) ? nil : item.title, text: text, symbol: item.kind.symbol, preview: preview, action: action)
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol).font(.footnote).foregroundStyle(.secondary).frame(width: 18).padding(.top, 2)
                VStack(alignment: .leading, spacing: 1) {
                    if let title { Text(title).font(.subheadline.weight(.medium)).lineLimit(1) }
                    Text(text.prefix(200)).font(title == nil ? .subheadline : .caption).foregroundStyle(title == nil ? .primary : .secondary).lineLimit(title == nil ? 2 : 1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(KeyStyle(fill: KeyColor.letter))
        .previewOnHold(preview)
        .accessibilityHint("Inserts it")
    }
}

private extension View {
    func previewOnHold(_ preview: @escaping () -> Void) -> some View {
        simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in preview() })
            .accessibilityAction(named: "Preview", preview)
    }
}

private struct SearchHeader: View {
    let model: KeyboardModel
    var body: some View {
        VStack(spacing: 6) {
            FieldLine(symbol: "magnifyingglass", label: nil, text: model.query, placeholder: "Search clippings", close: { model.show(.browse) })
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.matches) { item in
                        Button { model.insert(item) } label: {
                            Text(item.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80).replacingOccurrences(of: "\n", with: " "))
                                .font(.subheadline).lineLimit(1).frame(maxWidth: 220).padding(.horizontal, 12).frame(height: 36)
                        }
                        .buttonStyle(KeyStyle(fill: KeyColor.letter))
                        .previewOnHold { model.preview(.item(item)) }
                    }
                    if model.matches.isEmpty {
                        Text(model.query.isEmpty ? "Type to search what's in the keyboard" : "No matches").font(.subheadline).foregroundStyle(.secondary).frame(height: 36).padding(.horizontal, 8)
                    }
                }
            }
            .scrollEdgeEffectHidden()
        }
    }
}

private struct FillHeader: View {
    let model: KeyboardModel
    var body: some View {
        if model.fields.indices.contains(model.fieldIndex) {
            let field = model.fields[model.fieldIndex]
            VStack(spacing: 6) {
                HStack {
                    Text(model.snippet?.name ?? "").font(.subheadline.weight(.medium)).lineLimit(1)
                    Spacer()
                    if model.fields.count > 1 { Text("\(model.fieldIndex + 1) of \(model.fields.count)").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 8)
                FieldLine(symbol: "character.cursor.ibeam", label: field.name, text: model.values[model.fieldIndex], placeholder: "", close: { model.show(.browse) })
            }
        }
    }
}

/// Shows what's typed for the keyboard itself. A keyboard can't use a real text field: that
/// would need another keyboard.
private struct FieldLine: View {
    let symbol: String
    let label: String?
    let text: String
    let placeholder: String
    let close: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            if let label { Text(label).foregroundStyle(.secondary).lineLimit(1) }
            HStack(spacing: 1) {
                Text(text).lineLimit(1).truncationMode(.head)
                Rectangle().fill(Color.accentColor).frame(width: 2, height: 18)
                if text.isEmpty { Text(placeholder).foregroundStyle(.tertiary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Button("Cancel", systemImage: "xmark.circle.fill", action: close).labelStyle(.iconOnly).foregroundStyle(.secondary)
        }
        .font(.body).padding(.horizontal, 12).frame(height: 36)
        .background(KeyColor.letter, in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }
}
