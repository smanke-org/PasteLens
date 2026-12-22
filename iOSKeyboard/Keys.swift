import SwiftUI
import UIKit

enum KeyColor {
    static let letter = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.28) : .white })
    static let special = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : UIColor(white: 0.35, alpha: 0.18) })
}

struct KeyStyle: ButtonStyle {
    let fill: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(fill.opacity(configuration.isPressed ? 0.5 : 1), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
    }
}

/// Letters, numbers and symbols, so the keyboard can also type.
struct KeyGrid: View {
    let model: KeyboardModel
    let returnTitle: String
    @State private var page = 0

    private static let pages = [["qwertyuiop", "asdfghjkl", "zxcvbnm"], ["1234567890", "-/:;()$&@\"", ".,?!'"], ["[]{}#%^*+=", "_\\|~<>€£¥•", ".,?!'"]]

    var body: some View {
        VStack(spacing: 7) {
            let rows = Self.pages[page]
            letters(rows[0])
            letters(rows[1]).padding(.horizontal, page == 0 ? 16 : 0)
            HStack(spacing: 5) {
                if page == 0 {
                    SpecialKey(symbol: model.shifted ? "shift.fill" : "shift", label: "Shift") { model.shifted.toggle(); model.click() }.frame(width: 44)
                } else {
                    SpecialKey(title: page == 1 ? "#+=" : "123", label: page == 1 ? "More symbols" : "Numbers") { page = page == 1 ? 2 : 1 }.frame(width: 44)
                }
                letters(rows[2])
                DeleteKey(model: model).frame(width: 44)
            }
            HStack(spacing: 5) {
                SpecialKey(title: page == 0 ? "123" : "ABC", label: page == 0 ? "Numbers" : "Letters") { page = page == 0 ? 1 : 0 }.frame(width: 52)
                if model.needsGlobe { GlobeKey(model: model).frame(width: 44) }
                SpaceKey(model: model)
                ReturnKey(title: returnTitle, model: model).frame(width: 88)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func letters(_ row: String) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(row), id: \.self) { character in
                let text = model.shifted && page == 0 ? character.uppercased() : String(character)
                Button { model.type(text) } label: { Text(text).font(.title3).frame(maxWidth: .infinity, maxHeight: .infinity) }
                    .buttonStyle(KeyStyle(fill: KeyColor.letter))
            }
        }
    }
}

/// The row under the clippings: back to typing, and the keys needed between pastes.
struct BottomRow: View {
    let model: KeyboardModel
    var body: some View {
        HStack(spacing: 5) {
            SpecialKey(title: "ABC", label: "Letters") { model.show(.typing) }.frame(width: 52)
            if model.needsGlobe { GlobeKey(model: model).frame(width: 44) }
            SpaceKey(model: model)
            DeleteKey(model: model).frame(width: 52)
            ReturnKey(title: model.returnTitle, model: model).frame(width: 88)
        }
        .frame(height: 42)
    }
}

struct SpecialKey: View {
    var title: String?
    var symbol: String?
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Group { if let symbol { Image(systemName: symbol) } else { Text(title ?? "") } }
                .font(.callout).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(KeyStyle(fill: KeyColor.special)).accessibilityLabel(label)
    }
}

struct SpaceKey: View {
    let model: KeyboardModel
    var body: some View {
        Button { model.type(" ") } label: { Text("space").font(.callout).frame(maxWidth: .infinity, maxHeight: .infinity) }
            .buttonStyle(KeyStyle(fill: KeyColor.letter))
    }
}

struct DeleteKey: View {
    let model: KeyboardModel
    var body: some View {
        SpecialKey(symbol: "delete.left", label: "Delete") { model.deleteBackward() }.buttonRepeatBehavior(.enabled)
    }
}

struct ReturnKey: View {
    let title: String
    let model: KeyboardModel
    var body: some View {
        SpecialKey(title: title, label: title.capitalized) { model.pressReturn() }
    }
}

/// Goes to the next keyboard, or lists them when held. The system handles both, but only
/// through a UIKit control's touch events.
struct GlobeKey: UIViewRepresentable {
    let model: KeyboardModel
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "globe"), for: .normal)
        button.tintColor = .label
        button.backgroundColor = UIColor(KeyColor.special)
        button.layer.cornerRadius = 8
        button.accessibilityLabel = "Next Keyboard"
        if let controller = model.controller {
            button.addTarget(controller, action: #selector(UIInputViewController.handleInputModeList(from:with:)), for: .allTouchEvents)
        }
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {}
}
