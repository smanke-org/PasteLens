import BackgroundTasks
import PasteLensKit
import PasteLensSync
import SwiftUI
import UIKit

@main
struct PasteLensApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup { RootView() }
            .onChange(of: phase) { _, new in
                switch new {
                case .active: Task { await cameToFront() }
                case .background: wentToBackground()
                default: break
                }
            }
            .backgroundTask(.appRefresh(BackgroundRefresh.id)) { await BackgroundRefresh.run() }
    }

    private func cameToFront() async {
        await Clipboard.shared.check()
        guard let library = try? await AppModel.shared.open() else { return }
        library.refresh()
        library.sync.pull()
    }

    private func wentToBackground() {
        BackgroundRefresh.schedule()
        guard let library = AppModel.shared.library else { return }
        library.writeSnapshot()
        // Finish sending what was just changed instead of leaving it for the next refresh.
        let work = BackgroundWork()
        Task {
            await library.sync.flush()
            work.end()
        }
    }
}

/// Asks iOS for a little more time after the app leaves the screen.
@MainActor
private final class BackgroundWork {
    private var id = UIBackgroundTaskIdentifier.invalid
    init() { id = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { self.end() } } }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        NotificationCenter.default.addObserver(forName: UIPasteboard.changedNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await Clipboard.shared.check() }
        }
        return true
    }

    /// CloudKit's silent push: something changed on another device.
    func application(_ application: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any],
                     fetchCompletionHandler done: @escaping (UIBackgroundFetchResult) -> Void) {
        Task {
            guard let library = try? await AppModel.shared.open() else { return done(.failed) }
            let before = library.revision
            await library.sync.fetchChanges()
            library.trim()
            if application.applicationState == .background { library.writeSnapshot() }
            done(library.revision == before ? .noData : .newData)
        }
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        AppModel.shared.library?.forgetCache()
    }
}

/// A catch-up every so often, for pushes iOS held back.
enum BackgroundRefresh {
    static let id = "com.smanke.PasteLens.ios.refresh"

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: id)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor static func run() async {
        schedule()
        guard let library = try? await AppModel.shared.open() else { return }
        library.refresh()
        await library.sync.fetchChanges()
        await library.sync.flush()
        library.writeSnapshot()
    }
}
