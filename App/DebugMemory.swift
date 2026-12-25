#if DEBUG
import AppKit
import Darwin
import PasteLensKit

/// Measures what clippings of pictures cost in memory. In an agent CLI test copy
/// (`APP_STORE=<folder>`), `PASTELENS_DEBUG_MEMORY=<report>` fills the library with made-up
/// pictures, then opens the library window and Quick Paste, walks through both and closes them,
/// writing the memory in use at each point, and quits.
@MainActor
enum DebugMemory {
    static func start() -> Bool {
        guard let path = ProcessInfo.processInfo.environment["PASTELENS_DEBUG_MEMORY"] else { return false }
        if ProcessInfo.processInfo.environment["PASTELENS_DEBUG_PICTURES"] == "1" {
            Task { await pictures(report: path) }
        } else {
            Task { await run(report: path) }
        }
        return true
    }

    private static func run(report path: String) async {
        var lines: [String] = []
        func note(_ step: String) {
            let use = footprint()
            lines.append("\(step): \(use.now) MB (peak \(use.peak) MB)")
            try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        func rest(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        let store = ClipStore.shared
        if store.db.totalCount < 120 {
            for i in 0..<120 {
                autoreleasepool {
                    guard let png = picture(i) else { return }
                    let content = ClipContent(representations: [ClipRepresentation(type: UTI.png, data: png)])
                    var clip = ClipBuilder.make(from: content, source: ("com.apple.Preview", "Preview"), origin: DeviceIdentity.id,
                                                now: Date().addingTimeInterval(-Double(i) * 60))
                    clip.updatedAt = Date()
                    store.addQuietly([(content, clip)])
                }
            }
            lines.append("filled the library; run again to measure")
            note("filled")
            exit(0)
        }
        await rest(2)
        note("launched, nothing opened")
        let main = MainWindow.shared
        let ids = store.recent(120).map(\.id)
        for round in 1...2 {
            main.show()
            await rest(2)
            note("round \(round), library open")
            for id in ids.prefix(30) { main.state.selection = [id]; await rest(0.25) }
            note("round \(round), 30 pictures shown")
            if let view = main.debugWindow?.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".\(round).png"))
            }
            // A list keeps only the rows near the ones on screen.
            if let table = tables(main.debugWindow?.contentView).max(by: { $0.numberOfRows < $1.numberOfRows }) {
                for row in stride(from: 0, to: table.numberOfRows, by: 6) { table.scrollRowToVisible(row); await rest(0.1) }
            }
            note("round \(round), scrolled through")
            main.debugWindow?.performClose(nil)
            await rest(1)
            QuickPastePanel.shared.show()
            for row in 0..<30 { QuickPastePanel.shared.model.selection = row; await rest(0.1) }
            note("round \(round), Quick Paste walked through")
            QuickPastePanel.shared.close()
            await rest(14)
            note("round \(round), closed for 14 s")
        }
        note("done")
        if ProcessInfo.processInfo.environment["PASTELENS_DEBUG_MEMORY_HOLD"] == "1" { await rest(45) }
        exit(0)
    }

    /// With `PASTELENS_DEBUG_PICTURES=1`: shows pictures of known colors and awkward shapes one at
    /// a time, noting each with the window's number, so a capture of the window can be checked.
    private static func pictures(report path: String) async {
        let store = ClipStore.shared
        let kinds: [(String, Int, Int, CFString, Bool)] = [
            ("srgb", 1600, 1000, CGColorSpace.sRGB, false), ("p3", 1600, 1000, CGColorSpace.displayP3, false),
            ("gray", 1600, 1000, CGColorSpace.genericGrayGamma2_2, false), ("clear", 1600, 1000, CGColorSpace.sRGB, true),
            ("wide", 6000, 60, CGColorSpace.sRGB, false), ("tall", 60, 6000, CGColorSpace.sRGB, false), ("small", 40, 30, CGColorSpace.sRGB, false),
            ("scrolled", 1200, 8000, CGColorSpace.sRGB, false),
        ]
        var lines: [String] = []
        for (name, width, height, space, clear) in kinds {
            let gray = name == "gray"
            guard let space = CGColorSpace(name: space),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            context.setFillColor(CGColor(colorSpace: space, components: gray ? [0.5, 1] : [0.9, 0.25, 0.1, clear ? 0.5 : 1])!)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            if name == "scrolled" {
                // Fine lines, which blur away if a long picture is drawn down too far.
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                for y in stride(from: 0, to: height, by: 16) { context.fill(CGRect(x: 0, y: y, width: width, height: 8)) }
            }
            guard let image = context.makeImage(),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { continue }
            let content = ClipContent(representations: [ClipRepresentation(type: UTI.png, data: png)])
            let clip = ClipBuilder.make(from: content, source: ("com.apple.Preview", "Preview"), origin: DeviceIdentity.id, now: Date())
            store.addQuietly([(content, clip)])
            MainWindow.shared.show(selecting: clip.id)
            try? await Task.sleep(for: .seconds(1.5))
            lines.append("\(name) \(MainWindow.shared.debugWindow?.windowNumber ?? 0)")
            try? lines.joined(separator: "\n").appending("\n").write(toFile: path, atomically: true, encoding: .utf8)
            try? await Task.sleep(for: .seconds(2.5))
        }
        exit(0)
    }

    private static func tables(_ view: NSView?) -> [NSTableView] {
        guard let view else { return [] }
        return (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap { tables($0) }
    }

    private static func picture(_ seed: Int) -> Data? {
        // Sizes and color profiles like real screenshots', with and without transparency.
        let (width, height) = [(2560, 1600), (1827, 3072), (2134, 1784), (2940, 1846), (1477, 2048)][seed % 5]
        let clear = seed % 2 == 0
        guard let space = CGColorSpace(name: seed % 3 == 0 ? CGColorSpace.sRGB : CGColorSpace.displayP3),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: (clear ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue) else { return nil }
        for _ in 0..<120 {
            context.setFillColor(red: .random(in: 0...1), green: .random(in: 0...1), blue: .random(in: 0...1), alpha: 1)
            context.fill(CGRect(x: .random(in: -100...2500), y: .random(in: -100...1500), width: .random(in: 50...600), height: .random(in: 50...400)))
        }
        // A grainy corner, so the file is about as big as a real screenshot's.
        for x in stride(from: 0, to: 900, by: 2) {
            for y in stride(from: 0, to: 600, by: 2) {
                context.setFillColor(gray: .random(in: 0...1), alpha: 1)
                context.fill(CGRect(x: x, y: y, width: 2, height: 2))
            }
        }
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    private static func footprint() -> (now: Int, peak: Int) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (Int(info.phys_footprint) / 1_048_576, Int(info.ledger_phys_footprint_peak) / 1_048_576)
    }
}
#endif
