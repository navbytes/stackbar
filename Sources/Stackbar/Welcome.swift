#if os(macOS)
import AppKit
import Combine
import ServiceManagement
import StackbarHostCore
import StackbarProtocol
import StackbarUI
import SwiftUI

/// The palette's hotkey: a recorder, a one-click ⌘Space, and help for
/// freeing ⌘Space from Spotlight. In Settings › General and the welcome
/// window.
struct PaletteHotKeyPicker: View {
    var onApply: () -> Void = {}
    @State private var spec = PaletteController.chosenHotKey
    @State private var spotlightHolds = PaletteController.spotlightHoldsCommandSpace

    private var wantsCommandSpace: Bool { HotKeySpec(spec) == HotKeySpec(PaletteHotKey.spotlight) }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 8) {
                if !wantsCommandSpace {
                    Button("Use ⌘Space") { choose(PaletteHotKey.spotlight) }
                }
                HotKeyRecorder(spec: spec) { choose($0 ?? PaletteHotKey.standard) }
            }
            if wantsCommandSpace && spotlightHolds {
                Text("Spotlight still answers ⌘Space, so \(KeyCombo.glyphs(PaletteHotKey.standard)) opens the palette until you turn Spotlight's shortcut off.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 320, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Turn Off Spotlight's Shortcut…") {
                    if let url = URL(string: SpotlightShortcut.settingsURL) { NSWorkspace.shared.open(url) }
                }
                .controlSize(.small)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            spotlightHolds = PaletteController.spotlightHoldsCommandSpace
        }
    }

    private func choose(_ new: String) {
        PaletteController.chosenHotKey = new
        spec = PaletteController.chosenHotKey
        spotlightHolds = PaletteController.spotlightHoldsCommandSpace
        onApply()
    }
}

/// The first launch: pick the palette's hotkey and a few plugins, then land
/// in the palette. Drawn with the Settings pieces (`SettingsGroup`,
/// `SettingsRow`, `PluginIcon`) so it looks like the rest of Stackbar.
struct WelcomeView: View {
    nonisolated static let seenKey = "welcomeSeen"
    static let width: CGFloat = 600
    static let height: CGFloat = 640

    let starters: [Manifest]
    let applyHotKey: () -> Void
    let finish: (_ picked: Set<String>, _ openAtLogin: Bool, _ openPalette: Bool) -> Void
    @State private var picked: Set<String>
    @State private var openAtLogin = true
    @State private var sendCrashReports = false

    init(starters: [Manifest], applyHotKey: @escaping () -> Void = {}, finish: @escaping (Set<String>, Bool, Bool) -> Void) {
        self.starters = starters
        self.applyHotKey = applyHotKey
        self.finish = finish
        _picked = State(initialValue: Set(starters.map(\.id)).intersection(BundledStore.starterPluginIDs))
    }

    var body: some View {
        VStack(spacing: 0) {
            // The groups scroll, so a long starter list or the Spotlight note
            // never pushes the buttons out of the window.
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    SettingsPageHeader(title: "Welcome to Stackbar", subtitle: "Apps, files, sums and every plugin's commands, one keystroke away.") {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 60, height: 60)
                            .accessibilityHidden(true)
                    } trailing: {
                        EmptyView()
                    }
                    SettingsGroup("Command Palette", footer: "Coming from Spotlight? Use ⌘Space here, and Spotlight can keep ⌥⌘Space: System Settings › Keyboard › Keyboard Shortcuts › Spotlight. Most people coming from Raycast or Alfred use ⌘Space too.") {
                        SettingsRow(title: "Open the palette", caption: "Click to record another hotkey.") {
                            PaletteHotKeyPicker(onApply: applyHotKey)
                        }
                    }
                    if !starters.isEmpty {
                        SettingsGroup("Start With These Plugins", footer: "Applications, Calculator and File Search are already in. Find more in the Store.") {
                            HStack(spacing: 8) {
                                ForEach(BundledStore.starterSets) { set in
                                    Button(set.name) { picked = set.pluginIDs.intersection(starters.map(\.id)) }
                                        .help(set.summary)
                                }
                                Spacer()
                            }
                            .controlSize(.small)
                            ForEach(starters, id: \.id) { manifest in
                                starterRow(manifest)
                            }
                        }
                    }
                    WelcomePermissions()
                    SettingsGroup("Startup") {
                        Toggle("Open Stackbar at login", isOn: $openAtLogin)
                            .toggleStyle(TrailingSwitchStyle())
                        if CrashReports.isAvailable {
                            Toggle(isOn: $sendCrashReports) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Send crash reports")
                                    Text("Only when Stackbar itself crashes. No plugin names, logs or files.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(TrailingSwitchStyle())
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 16)
            }
            Divider()
            HStack {
                Button("Skip") { finish([], false, false) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open the Palette") {
                    if CrashReports.isAvailable { CrashReports.isAllowed = sendCrashReports }
                    finish(picked, openAtLogin, true)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
        }
        .frame(width: Self.width)
        .frame(minHeight: 360, maxHeight: .infinity)
    }

    private func starterRow(_ manifest: Manifest) -> some View {
        Toggle(isOn: binding(manifest.id)) {
            HStack(spacing: 10) {
                PluginIcon(manifest: manifest, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(manifest.name)
                    if let summary = manifest.summary {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .toggleStyle(TrailingSwitchStyle())
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { picked.contains(id) }, set: { on in if on { picked.insert(id) } else { picked.remove(id) } })
    }
}

/// The one permission most of Stackbar leans on, asked up front so it
/// doesn't interrupt the first snap or paste, and a map of the rest.
struct WelcomePermissions: View {
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        SettingsGroup("Permissions", footer: "Stackbar asks for anything else (Automation, Calendars, Screen Recording) only when a feature first needs it.") {
            SettingsRow(title: "Accessibility", caption: "Moving windows, pasting from Clipboard and Snippets, text expansion, the App Switcher and menu search. Optional: the palette, apps, files and sums work without it.") {
                if trusted {
                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("Allow…") {
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                    }
                }
            }
            if let help = Distribution.current.links.permissionsHelp {
                SettingsRow(title: "What each permission is for", caption: "Which feature needs which, and how to take one back.") {
                    Button("Open") { NSWorkspace.shared.open(help) }
                }
            }
        }
        // Back from System Settings: show the new state.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = AXIsProcessTrusted()
        }
    }
}

extension AppDelegate {
    /// Shows the welcome window once per user.
    func welcomeIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: WelcomeView.seenKey) else { return }
        showWelcome()
    }

    func showWelcome() {
        // A plain titled window at a fixed size; its groups scroll inside.
        // Measuring the SwiftUI content instead came back near zero (the
        // root is height-flexible), so 0.27.0 showed a clipped strip. A
        // transparent full-size title bar with `.preferredContentSize`
        // sizing made AppKit throw (0.22.0 crash), so neither is used.
        let screen = NSScreen.main?.visibleFrame.height ?? WelcomeView.height + 120
        let height = min(WelcomeView.height, max(360, screen - 120))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: WelcomeView.width, height: height), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Welcome to Stackbar"
        window.isReleasedWhenClosed = false
        let starters = model.bundledStore.starters()
        let view = WelcomeView(starters: starters, applyHotKey: { [weak self] in self?.palette.applyHotKey() }) { [weak self, weak window] picked, openAtLogin, openPalette in
            window?.close()
            guard let self else { return }
            if !picked.isEmpty { self.model.installStarters(picked) }
            if openAtLogin {
                do { try SMAppService.mainApp.register() } catch {
                    // Settings says why when its toggle fails; so does this.
                    Platform.notify(HostNotification(pluginID: "stackbar", pluginName: "Stackbar", title: "Couldn't turn on Open at Login", body: "Only an installed Stackbar.app can open at login: \(error.localizedDescription)"), router: self.notifications)
                }
            }
            if openPalette { self.palette.toggle() }
        }
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: WelcomeView.width, height: height))
        window.center()
        window.delegate = windows
        // Seen however it is dismissed: a button, ⎋ or the close button.
        // Only the buttons used to count, so closing it brought it back on
        // every launch.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            UserDefaults.standard.set(true, forKey: WelcomeView.seenKey)
        }
        welcomeWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        windows.updatePresence()
    }
}
#endif
