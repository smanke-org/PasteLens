import PasteLensKit
import SwiftUI
import UIKit

/// The PasteLens keyboard. It reads the sealed snapshot the app leaves in the shared folder
/// and never writes anything. Without Allow Full Access iOS closes the keychain to it (error
/// -25291 on a real iPhone, though not in the simulator), so it can type but can't unseal the clippings.
final class KeyboardViewController: UIInputViewController {
    private let model = KeyboardModel()
    private var height: NSLayoutConstraint?

    override func loadView() { inputView = ClickingInputView(frame: .zero, inputViewStyle: .keyboard) }

    override func viewDidLoad() {
        super.viewDidLoad()
        model.controller = self
        let host = UIHostingController(rootView: KeyboardRoot(model: model))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        // Below required, so iOS can still settle its own height while the keyboard appears.
        let height = view.heightAnchor.constraint(equalToConstant: 300)
        height.priority = .init(999)
        height.isActive = true
        self.height = height
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.load()
        model.contextChanged()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        model.needsGlobe = needsInputModeSwitchKey
        height?.constant = traitCollection.verticalSizeClass == .compact ? 214 : (traitCollection.userInterfaceIdiom == .pad ? 340 : 300)
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        model.contextChanged()
    }
}

/// Lets keys make the standard click when the person has keyboard sounds on.
private final class ClickingInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
