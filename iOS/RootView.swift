import PasteLensKit
import PasteLensSync
import SwiftUI

struct RootView: View {
    @State private var model = AppModel.shared
    @AppStorage("welcome.seen") private var welcomeSeen = false

    var body: some View {
        Group {
            switch model.phase {
            case .opening: ProgressView()
            case .ready(let library): LibraryView().environment(library)
            case .failed(let why):
                ContentUnavailableView {
                    Label("PasteLens couldn't open its library", systemImage: "lock.trianglebadge.exclamationmark")
                } description: {
                    Text(why)
                } actions: {
                    Button("Try Again") { Task { try? await model.open() } }.buttonStyle(.borderedProminent)
                }
            }
        }
        .task { _ = try? await model.open() }
        .overlay(alignment: .top) { NoticeView(notice: model.notice) }
        .sheet(isPresented: Binding(get: { !welcomeSeen && model.library != nil }, set: { if !$0 { welcomeSeen = true } })) {
            if let library = model.library { WelcomeView().environment(library) }
        }
    }
}

/// "Copied", briefly, at the top of the screen.
struct NoticeView: View {
    let notice: AppModel.Notice?
    var body: some View {
        ZStack {
            if let notice {
                Label(notice.text, systemImage: notice.symbol)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onAppear { AccessibilityNotification.Announcement(notice.text).post() }
                    .id(notice.id)
            }
        }
        .animation(.snappy, value: notice)
        .allowsHitTesting(false)
    }
}

/// What the sidebar can show in the list.
enum Place: Hashable {
    case clippings(PhoneLibrary.Scope)
    case snippets
}

struct LibraryView: View {
    @Environment(PhoneLibrary.self) private var library
    @State private var place: Place? = .clippings(.history)
    @State private var clip: UUID?
    @State private var snippet: UUID?
    /// An iPhone opens on History, with the sidebar one step back.
    @State private var column = Self.firstColumn
    @State private var showsSettings = false
    @State private var model = AppModel.shared

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            Sidebar(place: $place, showsSettings: $showsSettings)
        } content: {
            switch place {
            case .clippings(let scope): ClipList(scope: scope, selection: $clip).id(scope)
            case .snippets: SnippetList(selection: $snippet)
            case nil: ContentUnavailableView("Choose a pastebin", systemImage: "tray.full")
            }
        } detail: {
            NavigationStack {
                if place == .snippets {
                    if let id = snippet, let item = library.library.snippets.first(where: { $0.id == id }) {
                        SnippetDetail(snippet: item).id(id)
                    } else {
                        ContentUnavailableView("No snippet selected", systemImage: "text.badge.plus")
                    }
                } else if let clip {
                    ClipDetail(id: clip) { self.clip = nil }.id(clip)
                } else {
                    ContentUnavailableView("No clipping selected", systemImage: "doc.on.clipboard")
                }
            }
        }
        .onChange(of: place) { clip = nil; snippet = nil; if place != nil { column = .content } }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .sheet(isPresented: $model.showsSyncSetup) { SyncSetupView() }
        #if DEBUG
        .task { openForTest() }
        #endif
    }

    private static var firstColumn: NavigationSplitViewColumn {
        #if DEBUG
        if ProcessInfo.processInfo.environment["PL_SCREEN"] == "sidebar" { return .sidebar }
        #endif
        return .content
    }

    #if DEBUG
    /// Screens a test run can start on, for screenshots: PL_SCREEN=pinned, snippets, detail…
    private func openForTest() {
        let first = library.search("", in: .history, limit: 20).clips
        switch ProcessInfo.processInfo.environment["PL_SCREEN"] {
        case "pinned": place = .clippings(.pinned)
        case "snippets": place = .snippets
        case "snippet":
            place = .snippets
            Task { snippet = library.library.snippets.first { !Template.fields(in: $0.template).isEmpty }?.id; column = .detail }
        case "detail": clip = first.first?.id; column = .detail
        case "image": clip = first.first { $0.kind == .image }?.id; column = .detail
        case "secret": clip = first.first { $0.sensitive }?.id; column = .detail
        case "settings": showsSettings = true
        case "sync": model.showsSyncSetup = true
        default: break
        }
    }
    #endif
}
