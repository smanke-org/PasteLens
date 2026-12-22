import ImageIO
import Network
import PasteLensKit
import PasteLensSync
import UIKit

/// The parts of the library that need UIKit.
@MainActor
final class PhoneAdapter: PhonePlatform {
    static let shared = PhoneAdapter()

    private let monitor = NWPathMonitor()
    private(set) var isOnCellular = false

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            // A personal hotspot or Low Data Mode counts too: the point is not to spend data.
            let costly = path.isExpensive || path.isConstrained
            Task { @MainActor in self?.isOnCellular = costly }
        }
        monitor.start(queue: DispatchQueue(label: "com.smanke.PasteLens.network"))
    }

    /// "iPhone" or "iPad": iOS doesn't tell apps the name the person gave their device.
    var kind: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    var device: SyncDeviceInfo {
        SyncDeviceInfo(id: "", name: UIDevice.current.name, kind: kind, appVersion: AppInfo.version)
    }

    func imageSize(_ content: ClipContent) -> (Int, Int)? { ClipImage.pixelSize(content) }
    func registerForRemoteNotifications() { UIApplication.shared.registerForRemoteNotifications() }
    func passphraseNeeded() { AppModel.shared.showsSyncSetup = true }
}

enum AppInfo {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
}

/// Reads images without decoding them at full size.
enum ClipImage {
    static func data(_ content: ClipContent) -> Data? {
        content.representations.first { UTI.imageTypes.contains($0.type) }?.data
    }

    static func pixelSize(_ content: ClipContent) -> (Int, Int)? {
        guard let data = data(content), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    static func make(_ data: Data, longestSide: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return pdfPage(data, longestSide: longestSide) }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: longestSide]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return pdfPage(data, longestSide: longestSide) }
        return UIImage(cgImage: image)
    }

    private static func pdfPage(_ data: Data, longestSide: Int) -> UIImage? {
        guard let provider = CGDataProvider(data: data as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = CGFloat(longestSide) / max(box.width, box.height)
        let size = CGSize(width: box.width * scale, height: box.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            context.cgContext.translateBy(x: 0, y: size.height)
            context.cgContext.scaleBy(x: scale, y: -scale)
            context.cgContext.drawPDFPage(page)
        }
    }
}
