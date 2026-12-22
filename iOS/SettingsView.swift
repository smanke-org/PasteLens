import PasteLensKit
import PasteLensSync
import SwiftUI

struct SettingsView: View {
    @Environment(PhoneLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var days = 30
    @State private var erasing = false

    private var device: String { PhoneAdapter.shared.kind }

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            Form {
                Section {
                    NavigationLink { SyncSettingsView() } label: { SyncStatusLabel(sync: library.sync) }
                }
                Section {
                    Picker("Keep History", selection: $days) {
                        Text("7 Days").tag(7)
                        Text("30 Days").tag(30)
                        Text("90 Days").tag(90)
                        Text("1 Year").tag(365)
                        Text("Everything").tag(0)
                        // A number set some other way still shows.
                        if ![7, 30, 90, 365, 0].contains(days) { Text("\(days) Days").tag(days) }
                    }
                    LabeledContent("Used on This \(device)", value: library.sizeOnDisk.formatted(.byteCount(style: .file)))
                } footer: {
                    Text("Older clippings leave this \(device) only; they stay in iCloud and on your Macs. Pinned clippings and pastebins are always kept.")
                }
                Section {
                    Toggle("Download Images on Cellular", isOn: $library.imagesOnCellular)
                } footer: {
                    Text("When this is off, images you haven't opened show as icons until you're on Wi-Fi. Opening one always downloads it.")
                }
                Section {
                    Toggle("Protect Secrets", isOn: $library.detectSecrets)
                    if library.detectSecrets {
                        Picker("Delete Secrets After", selection: $library.secretMinutes) {
                            ForEach(Set([1, 2, 5, 10, 30, library.secretMinutes]).sorted(), id: \.self) { Text($0 == 1 ? "1 Minute" : "\($0) Minutes").tag($0) }
                        }
                    }
                } footer: {
                    Text("Passwords, card numbers and keys you add are masked, never synced and soon deleted. These two settings apply to all your devices.")
                }
                Section("Set Up") {
                    NavigationLink { KeyboardHelp() } label: { Label("PasteLens Keyboard", systemImage: "keyboard") }
                    NavigationLink { ShortcutHelp() } label: { Label("Save Clipboard Button", systemImage: "doc.on.clipboard") }
                }
                Section {
                    Button("Erase PasteLens on This \(device)…", role: .destructive) { erasing = true }
                } footer: {
                    Text("Turns sync off here and removes every clipping from this \(device). Your Macs and iCloud keep theirs.")
                }
                Section {
                    LabeledContent("Version", value: "\(AppInfo.version) (\(AppInfo.build))")
                    Link("Website", destination: URL(string: "https://stevemanke.com")!)
                    Link("Privacy Policy", destination: URL(string: "https://stevemanke.com/pastelens-privacy-policy/")!)
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { dismiss() } } }
            .onAppear { days = library.historyDays }
            .onChange(of: days) { _, new in if new != library.historyDays { library.historyDays = new } }
            .confirmationDialog("Erase PasteLens on this \(device)?", isPresented: $erasing, titleVisibility: .visible) {
                Button("Erase", role: .destructive) {
                    library.sync.turnOff()
                    library.deleteSyncKey()
                    library.eraseThisDevice()
                    dismiss()
                }
            } message: { Text("Clippings that haven't synced yet are lost.") }
        }
    }
}

struct SyncSettingsView: View {
    @Environment(PhoneLibrary.self) private var library
    @State private var setUp = false
    @State private var changing = false
    @State private var deleting = false
    @State private var turningOff = false

    var body: some View {
        let sync = library.sync!
        Form {
            Section {
                SyncStatusLabel(sync: sync)
                if !sync.enabled || sync.status == .needsPassphrase {
                    Button(sync.enabled ? "Enter Passphrase…" : "Set Up Sync…") { setUp = true }
                } else {
                    Button("Sync Now") { sync.pull() }.disabled(sync.status == .syncing)
                }
            }
            if sync.enabled {
                Section("Other Devices") {
                    if sync.devices.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(sync.devices) { device in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                Text("Last seen \(device.lastSeen.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: device.symbol) }
                    }
                }
                Section {
                    if sync.status != .needsPassphrase { Button("Change Passphrase…") { changing = true } }
                    Button("Turn Off Sync…") { turningOff = true }
                    Button("Delete Synced Data…", role: .destructive) { deleting = true }
                }
            }
            Section {
            } footer: {
                Text("Everything is encrypted on this device before it's uploaded, with a key that only your passphrase unlocks. The passphrase isn't stored in iCloud, so neither Apple nor the developer can read your clippings. If you forget it, delete the synced data and start again; each device keeps its own copy.")
            }
        }
        .navigationTitle("iCloud Sync").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $setUp) { SyncSetupView() }
        .sheet(isPresented: $changing) { ChangePassphraseView() }
        .confirmationDialog("Turn off sync on this \(PhoneAdapter.shared.kind)?", isPresented: $turningOff, titleVisibility: .visible) {
            Button("Turn Off Sync") { sync.turnOff() }
        } message: { Text("What's here stays here. Your other devices keep syncing.") }
        .confirmationDialog("Delete everything PasteLens keeps in iCloud?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete Synced Data", role: .destructive) { sync.deleteCloudData() }
        } message: { Text("Sync stops on all your devices until you set it up again with a new passphrase. Each one keeps the clippings it has.") }
    }
}

/// Turning sync on: a new passphrase, or the one already used on a Mac.
struct SyncSetupView: View {
    @Environment(PhoneLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var passphrase = ""
    @State private var confirm = ""
    @State private var error: String?
    @State private var working = false

    private var joining: Bool { library.sync.keyringExists }
    private var ready: Bool { joining ? !passphrase.isEmpty : passphrase.count >= 8 && passphrase == confirm }
    private var unavailable: String? { if case .unavailable(let why) = library.sync.status { why } else { nil } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Passphrase", text: $passphrase).textContentType(joining ? .password : .newPassword).submitLabel(joining ? .go : .next)
                        .onSubmit { if ready { start() } }
                    if !joining { SecureField("Confirm Passphrase", text: $confirm).textContentType(.newPassword).onSubmit { if ready { start() } } }
                } header: {
                    Text(joining ? "Enter the passphrase you chose on your other device." : "Choose a passphrase. You'll enter the same one on each device you want to sync.")
                        .font(.subheadline).foregroundStyle(.secondary).textCase(nil)
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) }
                    else if let unavailable { Text(unavailable).foregroundStyle(.orange) }
                    else if !joining, !passphrase.isEmpty, passphrase.count < 8 { Text("At least 8 characters.") }
                    else if !joining, !confirm.isEmpty, confirm != passphrase { Text("The passphrases don't match.").foregroundStyle(.red) }
                    else { Text("PasteLens can't recover a forgotten passphrase.") }
                }
                Section {
                    Button { start() } label: {
                        HStack { Spacer(); if working { ProgressView() } else { Text(joining ? "Join" : "Turn On Sync").bold() }; Spacer() }
                    }
                    .disabled(!ready || working || unavailable != nil)
                }
            }
            .navigationTitle("iCloud Sync").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not Now", role: .cancel) { dismiss() } } }
            .interactiveDismissDisabled(working)
            .onAppear { library.sync.probe() }
        }
    }

    private func start() {
        guard !working else { return }
        working = true
        error = nil
        Task {
            do {
                try await library.sync.setUp(passphrase: passphrase)
                AppModel.shared.say("Sync is on", symbol: "checkmark.icloud.fill")
                dismiss()
            } catch { self.error = library.sync.describe(error) }
            working = false
        }
    }
}

struct ChangePassphraseView: View {
    @Environment(PhoneLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var passphrase = ""
    @State private var confirm = ""
    @State private var error: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("New Passphrase", text: $passphrase).textContentType(.newPassword)
                    SecureField("Confirm Passphrase", text: $confirm).textContentType(.newPassword)
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) } else { Text("At least 8 characters. Devices that already sync keep working; new ones need the new passphrase.") }
                }
            }
            .navigationTitle("Change Passphrase").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Change", role: .confirm) {
                        working = true
                        Task {
                            do { try await library.sync.changePassphrase(to: passphrase); AppModel.shared.say("Passphrase changed"); dismiss() }
                            catch { self.error = library.sync.describe(error) }
                            working = false
                        }
                    }
                    .disabled(passphrase.count < 8 || passphrase != confirm || working)
                }
            }
        }
    }
}

struct KeyboardHelp: View {
    var body: some View {
        Form {
            Section("Turn It On") {
                Text("1. Open Settings, then Apps, then PasteLens, then Keyboards.")
                Text("2. Turn on PasteLens.")
                Text("3. Turn on Allow Full Access.")
                Text("4. In any app, hold the globe key and choose PasteLens.")
                if let url = URL(string: UIApplication.openSettingsURLString) { Link("Open Settings", destination: url) }
            }
            Section {
            } footer: {
                Text("The keyboard inserts recent and pinned clippings, pastebins and snippets. Tap one to insert it, or touch and hold to read all of it first. It works without a network connection. It shows what the app last saved for it, so open PasteLens now and then to keep it current.\n\nYour clippings are stored encrypted, and iOS gives a keyboard the key only with Allow Full Access on. Without it, the keyboard can still type. It never sends anything anywhere and never records what you type.")
            }
        }
        .navigationTitle("Keyboard").navigationBarTitleDisplayMode(.inline)
    }
}

struct ShortcutHelp: View {
    var body: some View {
        Form {
            Section {
                Text("1. Open Control Center and tap + in the top corner.")
                Text("2. Tap Add a Control and search for PasteLens.")
                Text("3. Choose Save Clipboard.")
            } header: { Text("Control Center") } footer: {
                Text("The button opens PasteLens and saves what you copied last. You can also put it on the Lock Screen or the Action button.\n\niOS asks before PasteLens reads the clipboard. To stop it asking, use the button once, then open Settings, Apps, PasteLens, Paste from Other Apps, and choose Allow.")
            }
            Section {
                Text("1. In the Shortcuts app, make a new shortcut.")
                Text("2. Add the “Get Clipboard” action.")
                Text("3. Add “Add Text” from PasteLens after it.")
                if let url = URL(string: "shortcuts://create-shortcut") { Link("Make It in Shortcuts", destination: url) }
            } header: { Text("Without Opening PasteLens") } footer: {
                Text("This shortcut saves text only. Put it in Control Center, on the Action button or on Back Tap (Settings, Accessibility, Touch).")
            }
        }
        .navigationTitle("Save Clipboard").navigationBarTitleDisplayMode(.inline)
    }
}

struct WelcomeView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 28) {
            Text("Welcome to PasteLens").font(.largeTitle.bold()).multilineTextAlignment(.center).padding(.top, 48)
            VStack(alignment: .leading, spacing: 22) {
                point("desktopcomputer.and.arrow.down", "Your Mac's clippings, here", "History, pastebins, pins and snippets sync through iCloud, encrypted with a passphrase only you know.")
                point("keyboard", "A keyboard for pasting", "Search and insert clippings and snippets in any app.")
                point("square.and.arrow.down", "Save from any app", "Use Save to PasteLens in the share sheet, or the paste button in the app. iOS doesn't let apps watch the clipboard in the background.")
            }
            Spacer()
            VStack(spacing: 12) {
                Button { dismiss(); Task { try? await Task.sleep(for: .milliseconds(600)); AppModel.shared.showsSyncSetup = true } } label: {
                    Text("Set Up Sync").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button("Not Now") { dismiss() }
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: 520)
        .interactiveDismissDisabled(false)
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
