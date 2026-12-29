#if os(macOS)
import AppKit
import Observation
import SwiftUI
import StackbarProtocol
import StackbarUI

/// Plugin windows: the `window` surface in a resizable window, one per plugin.
/// While one (or Settings) is open Stackbar shows in the Dock and ⌘Tab, so a
/// window behind others can be found again; menu-bar only after the last.
@MainActor
@Observable
final class PluginWindows: NSObject, NSWindowDelegate {
    static let dockIconKey = "dockIconWithWindows"

    private var windows: [String: NSWindow] = [:]
    @ObservationIgnored private var controllers: [ObjectIdentifier: PluginController] = [:]
    @ObservationIgnored var onWindowClosed: ((NSWindow) -> Void)?

    func isOpen(_ pluginID: String) -> Bool {
        windows[pluginID] != nil
    }

    /// Counts every titled window, so Settings too; panels (the palette) don't.
    func updatePresence(excluding closing: NSWindow? = nil) {
        let open = NSApp.windows.contains { $0 !== closing && !($0 is NSPanel) && $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) }
        let dock = open && (UserDefaults.standard.object(forKey: Self.dockIconKey) as? Bool ?? true)
        NSApp.setActivationPolicy(dock ? .regular : .accessory)
    }

    /// The plugin's open window when it isn't already in front of you:
    /// behind other windows, minimized, or in an app you've left.
    func buried(_ controller: PluginController) -> NSWindow? {
        guard let window = windows[controller.pluginID] else { return nil }
        if window.isMiniaturized || !window.isVisible { return window }
        return NSApp.isActive && window.isKeyWindow ? nil : window
    }

    func show(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// A plugin's `showWindow`, `hideWindow` or `toggleWindow`.
    func handle(_ request: WindowRequest, for controller: PluginController) {
        switch request.action {
        case .show:
            open(controller, keepOnTop: request.keepOnTop)
        case .hide:
            close(controller.pluginID)
        case .toggle:
            if let window = windows[controller.pluginID], buried(controller) == nil, window.isVisible {
                close(controller.pluginID)
            } else {
                open(controller, keepOnTop: request.keepOnTop)
            }
        }
    }

    func open(_ controller: PluginController, keepOnTop: Bool? = nil) {
        if let window = windows[controller.pluginID] {
            show(window)
            return
        }
        let isTerminal = (controller.window ?? controller.panel)?.containsTerminal == true
        let initialRect = isTerminal ? NSRect(x: 0, y: 0, width: 780, height: 520) : NSRect(x: 0, y: 0, width: 560, height: 640)
        let window = PluginWindow(
            controller: controller,
            contentRect: initialRect,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = controller.name
        window.isReleasedWhenClosed = false
        window.hostSwiftUI(NSHostingController(rootView: PluginWindowView(controller: controller)), minSize: PluginWindowView.minSize)
        window.setFrameAutosaveName("stackbar.window." + controller.pluginID)
        window.delegate = self
        window.center()
        window.addTitlebarAccessoryViewController(PinAccessory(window: window, pluginID: controller.pluginID, suggested: keepOnTop ?? false))
        windows[controller.pluginID] = window
        controllers[ObjectIdentifier(window)] = controller
        controller.setVisible(.window, true)
        window.makeKeyAndOrderFront(nil)
        updatePresence()
        NSApp.activate()
    }

    func close(_ pluginID: String) {
        windows[pluginID]?.close()
    }

    /// Also the Settings window's delegate, so closing it updates the Dock.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if let controller = controllers.removeValue(forKey: ObjectIdentifier(window)) {
            controller.setVisible(.window, false)
            windows[controller.pluginID] = nil
        }
        onWindowClosed?(window)
        updatePresence(excluding: window)
    }
}

/// A plugin window that dispatches `shortcut:` keys declared on `Button` /
/// `tappable` nodes before `NSApp.mainMenu` runs (so `⌘W`, `⌘T`, `⌘1–9`, `⌘D`,
/// `⌘=`/`⌘-`/`⌘0` work even while an embedded terminal has first responder).
final class PluginWindow: NSWindow {
    private weak var controller: PluginController?

    init(controller: PluginController, contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        self.controller = controller
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let relevant = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if !relevant.isDisjoint(with: [.command, .control, .option]),
           let controller,
           let root = controller.window ?? controller.panel {
            for (spec, action) in root.shortcuts {
                if let combo = KeyCombo(spec), Self.matches(combo, event: event, modifiers: relevant) {
                    controller.send(action, nil)
                    return true
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    private static func matches(_ combo: KeyCombo, event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
        var expected: NSEvent.ModifierFlags = []
        if combo.modifiers.contains(.command) { expected.insert(.command) }
        if combo.modifiers.contains(.shift) { expected.insert(.shift) }
        if combo.modifiers.contains(.option) { expected.insert(.option) }
        if combo.modifiers.contains(.control) { expected.insert(.control) }
        let raw = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // Allow both ⌘= and ⇧⌘= (⌘+) to match `cmd+=` for zoom-in convenience.
        if case .character("=") = combo.key, expected == [.command],
           (modifiers == [.command] || modifiers == [.command, .shift]),
           (raw == "=" || raw == "+") {
            return true
        }
        guard modifiers == expected else { return false }
        switch combo.key {
        case .character(let ch):
            return raw == String(ch).lowercased()
        case .return: return event.keyCode == 36 || event.keyCode == 76
        case .delete: return event.keyCode == 51
        case .forwardDelete: return event.keyCode == 117
        case .escape: return event.keyCode == 53
        case .space: return event.keyCode == 49
        case .tab: return event.keyCode == 48
        case .up: return event.keyCode == 126
        case .down: return event.keyCode == 125
        case .left: return event.keyCode == 123
        case .right: return event.keyCode == 124
        case .function: return false
        }
    }
}

struct PluginWindowView: View {
    static let minSize = NSSize(width: 320, height: 240)
    let controller: PluginController

    var body: some View {
        Group {
            if let node = controller.window ?? controller.panel, node.containsTerminal {
                // A terminal scrolls itself and sits flush against the window edges.
                NodeView(node: node, send: controller.send)
                    .environment(\.stackbarTerminalFills, true)
                    .environment(\.stackbarEditorFills, node.containsEditor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let node = controller.window ?? controller.panel, node.containsEditor {
                // An editor scrolls itself and takes the window's height.
                NodeView(node: node, send: controller.send)
                    .environment(\.stackbarEditorFills, true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(12)
            } else {
                ScrollView {
                    Group {
                        if let node = controller.window ?? controller.panel {
                            NodeView(node: node, send: controller.send)
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(16)
                }
            }
        }
        .frame(minWidth: Self.minSize.width, minHeight: Self.minSize.height)
        .environment(\.stackbarImageData, AppModel.previewImages(for: controller))
        .environment(\.stackbarRemoteImage, controller.remoteImages)
        .environment(\.stackbarTerminal, controller.terminalRenderer)
    }
}
/// The title bar's "Keep on top" pin: a pinned window floats above other
/// apps' windows (not over full-screen apps), for things you glance at while
/// working, like the day's meetings during a call. Remembered per plugin
/// once you set it; until then a plugin's `keepOnTop` suggestion decides.
final class PinAccessory: NSTitlebarAccessoryViewController {
    private let pluginID: String
    private weak var target: NSWindow?
    private let button = NSButton()

    private var key: String { "stackbar.pinned." + pluginID }
    private let suggested: Bool
    private var pinned: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? suggested }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    init(window: NSWindow, pluginID: String, suggested: Bool = false) {
        self.pluginID = pluginID
        self.suggested = suggested
        target = window
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .trailing
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.target = self
        button.action = #selector(toggle)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 30, height: 22))
        button.frame = container.bounds.insetBy(dx: 4, dy: 1)
        button.autoresizingMask = [.width, .height]
        container.addSubview(button)
        view = container
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func toggle() {
        pinned.toggle()
        apply()
    }

    private func apply() {
        target?.level = pinned ? .floating : .normal
        let title = pinned ? "Unpin: stop keeping on top" : "Keep on top of other windows"
        button.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: title)
        button.contentTintColor = pinned ? .controlAccentColor : .secondaryLabelColor
        button.toolTip = title
        button.setAccessibilityLabel(title)
    }
}

extension NSWindow {
    /// Shows SwiftUI in a window the user sizes. The hosting controller's
    /// default sizing ties the window's frame to SwiftUI's min, ideal and
    /// max sizes through constraints. Content in a scroll view whose height
    /// follows its width (wrapping text, a plugin list that just refreshed)
    /// then changed those sizes on every pass: the window resized, the
    /// scroll view asked for layout again, and AppKit gave up after more
    /// passes than the window has views and threw, which ended the app
    /// (0.40.1, after hours open). The window keeps its own frame instead,
    /// with the floor set here rather than read from SwiftUI each pass.
    func hostSwiftUI<Content: View>(_ host: NSHostingController<Content>, minSize: NSSize) {
        // Setting a view controller sizes the window to its view, which
        // without sizing options has no size yet; keep the one asked for.
        let size = contentRect(forFrameRect: frame).size
        host.sizingOptions = []
        contentViewController = host
        contentMinSize = minSize
        setContentSize(NSSize(width: max(size.width, minSize.width), height: max(size.height, minSize.height)))
    }
}
#endif
