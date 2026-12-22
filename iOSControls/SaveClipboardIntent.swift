import AppIntents

/// Saves what's on the clipboard. iOS lets an app read the clipboard only while it's in front, so
/// this opens PasteLens and does its work there. Both the app and the controls extension compile
/// it: the extension only names it, and iOS runs the app's copy.
struct SaveClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Clipboard"
    static let description = IntentDescription("Opens PasteLens and saves what you copied last.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor func perform() async throws -> some IntentResult {
        #if !CONTROLS
        let library = try await AppModel.shared.open()
        await Clipboard.shared.save(to: library)
        // Sent now, since the person may leave right after.
        library.writeSnapshot()
        await library.sync.flush()
        #endif
        return .result()
    }
}
