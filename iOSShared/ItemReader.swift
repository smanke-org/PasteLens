import Foundation
import PasteLensKit
import UniformTypeIdentifiers

/// Turns what the paste button, a drop or the share sheet hands over into clippings.
enum ItemReader {
    /// In the order they're kept. One picture format is enough: the rest are the same picture again.
    private static let textual = [UTI.rtf, UTI.html]
    private static let images = [UTI.png, UTI.jpeg, UTI.heic, UTI.tiff]
    static let accepted: [UTType] = [.image, .pdf, .url, .rtf, .html, .plainText]

    /// One clipping's content for each item that holds something PasteLens keeps.
    static func contents(from providers: [NSItemProvider]) async -> [ClipContent] {
        var found: [ClipContent] = []
        for provider in providers { if let content = await content(from: provider) { found.append(content) } }
        return found
    }

    static func content(from provider: NSItemProvider) async -> ClipContent? {
        var representations: [ClipRepresentation] = []
        let types = provider.registeredTypeIdentifiers
        var text: String?
        if let type = types.first(where: { UTType($0)?.conforms(to: .plainText) == true }) {
            text = await string(from: provider)
            // The share sheet can hand over text as an archived string, which only this reads.
            if text == nil { text = await item(from: provider, type) }
        }
        if types.contains(where: { UTType($0)?.conforms(to: .url) == true }), let url = await url(from: provider), !url.isFileURL {
            representations.append(.init(type: UTI.url, data: Data(url.absoluteString.utf8)))
            // The keyboard and plain text fields paste text, so a link carries its address as text too.
            if text?.isEmpty != false { text = url.absoluteString }
        }
        if let text, !text.isEmpty { representations.insert(.init(type: UTI.plainText, data: Data(text.utf8)), at: 0) }
        for type in textual where types.contains(type) {
            if let data = await data(from: provider, type) { representations.append(.init(type: type, data: data)) }
        }
        if let type = images.first(where: types.contains) ?? types.first(where: { UTType($0)?.conforms(to: .image) == true }),
           let data = await data(from: provider, type) {
            representations.append(.init(type: type, data: data))
        } else if types.contains(UTI.pdf), let data = await data(from: provider, UTI.pdf) {
            representations.append(.init(type: UTI.pdf, data: data))
        }
        return representations.isEmpty ? nil : ClipContent(representations: representations)
    }

    private static func data(from provider: NSItemProvider, _ type: String) async -> Data? {
        await withCheckedContinuation { done in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in done.resume(returning: data) }
        }
    }

    private static func string(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: String.self) { string, _ in done.resume(returning: string) }
        }
    }

    /// Text loaded the older way, as whichever class the other app used.
    private static func item(from provider: NSItemProvider, _ type: String) async -> String? {
        await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: type) { item, _ in
                let text: String? = switch item {
                case let string as String: string
                case let string as NSAttributedString: string.string
                case let data as Data: String(data: data, encoding: .utf8)
                case let file as URL where file.isFileURL: try? String(contentsOf: file, encoding: .utf8)
                case let url as URL: url.absoluteString
                default: nil
                }
                done.resume(returning: text)
            }
        }
    }

    private static func url(from provider: NSItemProvider) async -> URL? {
        guard provider.canLoadObject(ofClass: URL.self) else { return nil }
        return await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
        }
    }
}
