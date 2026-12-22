import Foundation
import PasteLensKit

/// What filters can use on the iPhone and iPad. Steps that need the Mac say so and are kept as
/// they are, so a filter still works on the Macs it came from.
public struct PhoneFilterServices: FilterServices {
    let clipboard: @Sendable () async -> String

    public init(clipboard: @escaping @Sendable () async -> String) { self.clipboard = clipboard }

    public func translate(_ text: String, to language: String) async throws -> String {
        throw FilterError("Translation isn't available on iPhone yet.")
    }
    public func generate(_ text: String, instruction: String) async throws -> String {
        throw FilterError("Apple Intelligence filters aren't available on iPhone yet.")
    }
    public func runApplicationScript(named name: String, input: String) async throws -> String {
        throw FilterError("Application Scripts run only on a Mac.")
    }
    public func clipboardText() async -> String { await clipboard() }

    /// Whether every step of a filter works here.
    public static func canRun(_ filter: Filter) -> Bool {
        filter.steps.allSatisfy { ![.translate, .ai, .appScript, .shell].contains($0.kind) }
    }
}
