import PasteLensKit
import SwiftUI
import UIKit

/// "Save to PasteLens" in the share sheet. It leaves what was shared, sealed, in the shared
/// folder; the app adds it to the library the next time it runs.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let host = UIHostingController(rootView: ShareView(items: items) { [weak self] saved in
            if saved { self?.extensionContext?.completeRequest(returningItems: nil) }
            else { self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled)) }
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

struct ShareView: View {
    let items: [NSExtensionItem]
    let done: (Bool) -> Void

    @State private var contents: [ClipContent]?
    @State private var title = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let contents {
                    if contents.isEmpty {
                        Text("PasteLens keeps text, links and images. There's none of that here.").foregroundStyle(.secondary)
                    } else {
                        Section { ForEach(contents.indices, id: \.self) { preview(contents[$0]) } }
                        if contents.count == 1 { Section { TextField("Title (optional)", text: $title) } }
                    }
                } else { ProgressView().frame(maxWidth: .infinity) }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Save to PasteLens").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { done(false) } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", role: .confirm, action: save).disabled(contents?.isEmpty != false) }
            }
        }
        .task { await load() }
    }

    @ViewBuilder private func preview(_ content: ClipContent) -> some View {
        if let text = content.plainText {
            Text(text.prefix(1_000)).lineLimit(8)
        } else if let data = content.representations.first(where: { UTI.imageTypes.contains($0.type) })?.data, let image = Self.thumbnail(data) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 220).frame(maxWidth: .infinity).clipShape(.rect(cornerRadius: 8))
        } else {
            Label("1 item", systemImage: "doc")
        }
    }

    /// Decoded small: iOS stops share extensions that use much memory.
    private static func thumbnail(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                          kCGImageSourceThumbnailMaxPixelSize: 900] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private func load() async {
        var found: [ClipContent] = []
        for item in items {
            let providers = item.attachments ?? []
            // Safari shares a page as its address plus other forms of the same page. The address is the clipping.
            let link = providers.first { $0.hasItemConformingToTypeIdentifier(UTI.url) && !$0.hasItemConformingToTypeIdentifier(UTI.fileURL) }
            found += await ItemReader.contents(from: link.map { [$0] } ?? providers)
            if link != nil, title.isEmpty, let page = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !page.isEmpty, page.count < 200, page != found.last?.plainText { title = page }
        }
        contents = found
    }

    private func save() {
        do {
            guard let shared = try SharedAccess.open(), let contents else { throw FilterError("PasteLens's shared folder isn't available. Open PasteLens once, then try again.") }
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            for content in contents { try shared.addToInbox(InboxItem(title: contents.count == 1 && !name.isEmpty ? name : nil, content: content)) }
            done(true)
        } catch { self.error = error.localizedDescription }
    }
}
