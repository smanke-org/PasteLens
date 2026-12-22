import AppIntents
import SwiftUI
import WidgetKit

@main
struct PasteLensControls: WidgetBundle {
    var body: some Widget { SaveClipboardControl() }
}

/// The Save Clipboard button for Control Center, the Lock Screen and the Action button.
struct SaveClipboardControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.smanke.PasteLens.ios.save-clipboard") {
            ControlWidgetButton(action: SaveClipboardIntent()) {
                Label("Save Clipboard", systemImage: "doc.on.clipboard")
            }
        }
        .displayName("Save Clipboard")
        .description("Opens PasteLens and saves what you copied last.")
    }
}
