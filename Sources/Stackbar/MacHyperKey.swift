#if os(macOS)
import AppKit
import ApplicationServices
import StackbarHostCore
import StackbarUI
import SwiftUI

/// Marks the events the Hyper key sends, so its own listener lets them by.
private let hyperEventMarker: Int64 = 0x5374_6B48 // "StkH"

/// Caps Lock as ⌃⌥⇧⌘ (`HyperKey` has the how). Runs only while the setting
/// is on and Accessibility is allowed: without the listener, Caps Lock is
/// left alone rather than turned into a key that does nothing.
@MainActor
final class MacHyperKey {
    static let shared = MacHyperKey()

    private lazy var eventTap = MacEventTap(
        name: "hyper key",
        place: .headInsertEventTap,
        options: .defaultTap,
        events: [.keyDown, .keyUp],
        isWanted: { [weak self] in self?.isOn ?? false },
        onStart: { [weak self] in self?.remap(true) },
        onStop: { [weak self] in
            self?.state.reset()
            // A remap left by a crash is cleared on the next launch too.
            self?.remap(false)
        },
        onReset: { [weak self] in self?.state.reset() },
        onEvent: { [weak self] type, event in self?.handle(type, event) ?? false }
    )
    private var state = HyperKey.State(escapeOnTap: true)

    var isOn: Bool { UserDefaults.standard.bool(forKey: HyperKey.defaultsKey) }
    var listening: Bool { eventTap.isListening }

    /// Matches the listener and the remap to the setting.
    func sync() {
        state.escapeOnTap = UserDefaults.standard.object(forKey: HyperKey.escapeDefaultsKey) as? Bool ?? true
        eventTap.sync()
    }

    /// Puts Caps Lock back and stops listening (setting off, or quitting).
    func stop() {
        eventTap.stop()
    }

    /// Whether Caps Lock may still be remapped by us: set when we remap it,
    /// cleared once it is put back. Missing (first launch of a version that
    /// keeps it) counts as maybe, so a remap an older version left is found.
    private static let remappedKey = "hyperKeyRemapped"

    private func remap(_ on: Bool) {
        let defaults = UserDefaults.standard
        // Turning off with nothing of ours to undo: no `hidutil` run. This is
        // every launch with the setting off, and it ran on the main thread.
        if !on, defaults.object(forKey: Self.remappedKey) != nil, !defaults.bool(forKey: Self.remappedKey) { return }
        let current = HyperKey.mappings(fromHidutil: Self.hidutil(["property", "--get", "UserKeyMapping"]) ?? "")
        let wanted = HyperKey.mappings(current, hyper: on)
        if wanted != current, Self.hidutil(["property", "--set", HyperKey.hidutilJSON(wanted)]) == nil {
            HostLog.shared.write(.warning, "hyper key: hidutil could not \(on ? "remap" : "restore") Caps Lock")
            // A failed restore is tried again next time.
            if !on { return }
        }
        defaults.set(on, forKey: Self.remappedKey)
    }

    /// `hidutil`'s output, or nil when it failed.
    private static func hidutil(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    // MARK: Presses

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .keyDown, .keyUp:
            if event.getIntegerValueField(.eventSourceUserData) == hyperEventMarker { return false }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let time = ProcessInfo.processInfo.systemUptime
            let output = state.handle(type == .keyDown ? .keyDown(code: code, at: time) : .keyUp(code: code, at: time))
            switch output {
            case .pass:
                return false
            case .swallow:
                return true
            case .withHyper:
                guard let copy = event.copy() else { return false }
                copy.flags.formUnion([.maskCommand, .maskControl, .maskAlternate, .maskShift])
                post(copy)
                return true
            case .escape:
                let source = CGEventSource(stateID: .hidSystemState)
                for down in [true, false] {
                    if let escape = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(HyperKey.escapeKeyCode), keyDown: down) { post(escape) }
                }
                return true
            }
        default:
            return false
        }
    }

    /// Sent from the top, so global hotkeys see it like a real press.
    private func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: hyperEventMarker)
        event.post(tap: .cghidEventTap)
    }
}

/// Settings › General › Keyboard.
struct HyperKeySettings: View {
    @AppStorage(HyperKey.defaultsKey) private var on = false
    @AppStorage(HyperKey.escapeDefaultsKey) private var escape = true
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        SettingsGroup("Keyboard", footer: "Every hotkey can then use Caps Lock, such as Caps Lock-Space for the palette. Caps Lock stops locking capitals while this is on, and comes back when you turn it off or quit Stackbar.") {
            Toggle("Caps Lock is a Hyper key (⌃⌥⇧⌘)", isOn: $on)
                .toggleStyle(TrailingSwitchStyle())
                .onChange(of: on) {
                    if on, !AXIsProcessTrusted() {
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                    }
                    MacHyperKey.shared.sync()
                    trusted = AXIsProcessTrusted()
                }
            Toggle("Tap Caps Lock alone for Escape", isOn: $escape)
                .toggleStyle(TrailingSwitchStyle())
                .disabled(!on)
                .onChange(of: escape) { MacHyperKey.shared.sync() }
            if on, !trusted {
                Text("Waiting for Accessibility access in System Settings › Privacy & Security › Accessibility.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { trusted = AXIsProcessTrusted() }
    }
}
#endif
