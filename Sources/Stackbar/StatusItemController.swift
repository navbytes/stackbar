#if os(macOS)
import AppKit
import ApplicationServices
import Observation
import SwiftUI
import StackbarHostCore
import StackbarProtocol
import StackbarUI

/// A plugin's menu-bar item: draws the `menuBar` tree with the shared
/// SwiftUI renderer and opens the `panel` tree in a popover.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    let controller: PluginController
    private let model: AppModel
    private let windows: PluginWindows
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let hosting: PassthroughHostingView<StatusItemContent>
    private var hotKey: HotKey?
    private var hotKeySpec: String?
    /// Follows the user ⌘-dragging the item out of the menu bar.
    private var visibility: NSKeyValueObservation?
    /// When the popover last opened. A transient popover shown while the app
    /// is still activating gets a close request from that activation, which
    /// made the first click on each item open and at once close the panel.
    private var shownAt: Date?
    /// An invisible window at the text cursor that a pasting plugin's panel
    /// hangs from when its hotkey opens it.
    private lazy var caretAnchor: NSWindow = {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless, backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return window
    }()

    init(controller: PluginController, model: AppModel, windows: PluginWindows) {
        self.controller = controller
        self.model = model
        self.windows = windows
        hosting = PassthroughHostingView(rootView: StatusItemContent(controller: controller))
        super.init()
        statusItem.autosaveName = "stackbar." + controller.source.lastPathComponent
        statusItem.behavior = .removalAllowed
        // The host makes this item only when it should show. macOS remembers
        // a ⌘-drag out of the bar under the autosave name, and without this
        // the item stayed invisible for good: turning "Show in menu bar"
        // back on, or the plugin drawing again, made an item nobody saw.
        statusItem.isVisible = true
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            hosting.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: button.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            ])
            button.setAccessibilityLabel(controller.name)
        }
        observe()
        // A drag out of the bar is the user hiding it: say so in Settings,
        // whose "Show in menu bar" toggle then brings it back.
        visibility = statusItem.observe(\.isVisible) { [weak self] item, _ in
            guard !item.isVisible else { return }
            Task { @MainActor in self?.controller.hiddenFromMenuBar = true }
        }
    }

    func remove() {
        visibility?.invalidate()
        visibility = nil
        hotKey?.unregister()
        hotKey = nil
        popover.close()
        popover.contentViewController = nil
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    func showPanel(atCaret: Bool = false) {
        guard let button = statusItem.button, !popover.isShown else { return }
        // Read the caret before activating: activation moves focus to us.
        if atCaret, let caret = Self.caretRect(), let view = caretAnchor.contentView {
            caretAnchor.setFrame(caret, display: false)
            caretAnchor.orderFrontRegardless()
            present(relativeTo: view.bounds, of: view)
            return
        }
        present(relativeTo: button.bounds, of: button)
    }

    /// Mounts the panel only while open so closed popovers do not keep
    /// SwiftUI animations or timelines ticking in the background.
    private func attachPanel() -> NSHostingController<PanelView> {
        if let existing = popover.contentViewController as? NSHostingController<PanelView> {
            return existing
        }
        let panel = NSHostingController(rootView: PanelView(controller: controller, model: model, windows: windows))
        // The popover follows SwiftUI's size as the panel's content changes.
        // Without this it kept the size it had before the first layout, so the
        // 380-point panel sometimes drew shifted left and clipped until it was
        // reopened.
        panel.sizingOptions = [.preferredContentSize]
        popover.contentViewController = panel
        return panel
    }

    private func present(relativeTo rect: NSRect, of view: NSView) {
        let panel = attachPanel()
        // Size the popover from a fresh layout before it appears, so it
        // opens at the panel's real size, not the one from its last close.
        panel.view.layoutSubtreeIfNeeded()
        let size = panel.view.fittingSize
        if size.width > 0, size.height > 0 { popover.contentSize = size }
        NSApp.activate(ignoringOtherApps: true)
        shownAt = Date()
        // The popover's window is reused after the first show, so this
        // applies before every later show; the first gets it just after.
        Self.joinActiveSpace(popover.contentViewController?.view.window)
        popover.show(relativeTo: rect, of: view, preferredEdge: .minY)
        if let window = popover.contentViewController?.view.window {
            Self.joinActiveSpace(window)
            window.makeKey()
        }
    }

    /// Lets the popover open over a full-screen app. Without it the window
    /// server put the popover on the desktop Space behind the full-screen
    /// one, so clicking the item there seemed to do nothing.
    private static func joinActiveSpace(_ window: NSWindow?) {
        guard let window else { return }
        let wanted: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        guard !window.collectionBehavior.isSuperset(of: wanted) else { return }
        window.collectionBehavior.subtract([.moveToActiveSpace, .managed])
        window.collectionBehavior.formUnion(wanted)
        if window.isVisible { window.orderFrontRegardless() }
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        // Ignore the close that activation sends right after opening; a real
        // click elsewhere that soon is unlikely, and Esc or a second click
        // on the item close it without asking.
        guard let shownAt else { return true }
        return Date().timeIntervalSince(shownAt) > 0.4
    }

    /// Where the text cursor is in the focused app, in screen coordinates,
    /// through Accessibility (which pasting already needs). `nil` when
    /// there's no text field or the app doesn't say, as many web views don't.
    ///
    /// Read on the main thread, before Stackbar activates, so each message
    /// waits at most `AXWorker.timeout` for an app that doesn't answer. It
    /// asks the front app rather than the system-wide element: a timeout set
    /// on that one would change it for every element in Stackbar.
    static func caretRect() -> NSRect? {
        guard AXIsProcessTrusted(), let primary = NSScreen.screens.first,
              let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return nil }
        let application = AXWorker.timed(AXUIElementCreateApplication(front.processIdentifier))
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = AXWorker.timed(unsafeDowncast(focused, to: AXUIElement.self))
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success, let range else { return nil }
        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &bounds) == .success,
              let bounds, CFGetTypeID(bounds) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeDowncast(bounds, to: AXValue.self), .cgRect, &rect), rect.origin != .zero else { return nil }
        // Accessibility measures from the top-left of the main screen.
        let flipped = NSRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: max(rect.width, 1), height: max(rect.height, 1))
        return NSScreen.screens.contains { $0.frame.intersects(flipped) } ? flipped : nil
    }

    /// Re-sizes the item whenever what it draws changes.
    private func observe() {
        withObservationTracking {
            _ = controller.menuBar
            _ = controller.state
            _ = controller.name
            _ = controller.isWaitingForApproval
            _ = controller.missingSecrets
            _ = controller.manifest
            _ = controller.menuBarClick
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.resize()
                self?.observe()
            }
        }
        resize()
        updateHotKey()
    }

    /// Registers the manifest's `hotkey` to toggle the panel, and follows
    /// changes to it when the plugin is edited. A hotkey the manifest gives
    /// to a command is the command center's.
    private func updateHotKey() {
        let spec = CommandHotKeys.opensPanel(controller.manifest) ? controller.manifest?.hotkey : nil
        guard spec != hotKeySpec else { return }
        hotKeySpec = spec
        hotKey?.unregister()
        hotKey = spec.flatMap(HotKeySpec.init).flatMap { parsed in
            HotKey(spec: parsed) { [weak self] in self?.hotKeyPressed() }
        }
    }

    private func resize() {
        hosting.invalidateIntrinsicContentSize()
        let length = StatusItemWidth.next(current: statusItem.length, fitting: hosting.fittingSize.width)
        // Setting the length lays out the whole menu bar again, even when
        // it is the same; a bar whose text ticks rarely changes width. It is
        // set without animation: when the bar slides its items, SwiftUI
        // draws every in-between frame of each item on the CPU, and the
        // glyphs drawn at each of those positions stay cached for good.
        if statusItem.length != length {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                statusItem.length = length
            }
        }
        guard let button = statusItem.button else { return }
        if button.accessibilityLabel() != controller.name { button.setAccessibilityLabel(controller.name) }
        let tip = controller.menuBarClick.map { "\($0.title). Right-click for \(controller.name)." }
        if button.toolTip != tip { button.toolTip = tip }
    }

    /// A plugin that pastes (it has the clipboard capability) opens at the
    /// text cursor, like a completion list; others open from the menu bar.
    private func hotKeyPressed() {
        if popover.isShown {
            popover.close()
        } else {
            showPanel(atCaret: controller.manifest?.capabilities.contains(.clipboard) == true)
        }
    }

    @objc private func togglePanel(_ sender: Any?) {
        // A plugin's click action takes a plain left click; a right click,
        // ⌃ or ⌥ click, or the hotkey (no event) opens the panel.
        let event = sender == nil ? nil : NSApp.currentEvent
        let plainClick = event.map { $0.type == .leftMouseUp && $0.modifierFlags.intersection([.control, .option]).isEmpty } ?? false
        if !popover.isShown, plainClick, let click = controller.menuBarClick {
            controller.send(click.action, nil)
            return
        }
        if popover.isShown {
            popover.close()
        } else if plainClick, let window = windows.buried(controller) {
            // The icon that opened a window brings it back; click again
            // (with the window in front), or right-click, for the panel.
            windows.show(window)
        } else {
            showPanel()
        }
    }

    func popoverDidShow(_ notification: Notification) {
        controller.setVisible(.panel, true)
    }

    func popoverDidClose(_ notification: Notification) {
        shownAt = nil
        caretAnchor.orderOut(nil)
        popover.contentViewController = nil
        controller.setVisible(.panel, false)
    }
}

/// What the status item shows, including the host's own states (building,
/// failed, waiting for approval or a secret).
struct StatusItemContent: View {
    let controller: PluginController

    var body: some View {
        switch controller.state {
        case .failed:
            MenuBarView(node: nil, fallbackTitle: "", fallbackSymbol: "exclamationmark.triangle", fallbackRole: .critical)
        default:
            if controller.isWaitingForApproval || !controller.missingSecrets.isEmpty {
                MenuBarView(node: controller.menuBar, fallbackTitle: controller.name, fallbackSymbol: "lock.shield", fallbackRole: .warning)
                    .overlay(alignment: .topTrailing) { Circle().fill(Color.orange).frame(width: 5, height: 5) }
            } else if controller.menuBar == nil {
                MenuBarView(node: nil, fallbackTitle: "", fallbackSymbol: controller.building ? "hourglass" : "puzzlepiece.extension", fallbackRole: .secondary)
            } else {
                MenuBarView(node: controller.menuBar, fallbackTitle: controller.name)
            }
        }
    }
}

/// How wide a status item is. It grows at once, but shrinks only when the
/// text is clearly narrower, so a reading that ticks between "9%" and "12%"
/// doesn't make the whole menu bar shift every few seconds.
enum StatusItemWidth {
    static let minimum: CGFloat = 22
    static let slack: CGFloat = 12

    static func next(current: CGFloat, fitting: CGFloat) -> CGFloat {
        let wanted = ceil(max(fitting, minimum))
        guard current > 0 else { return wanted }
        if wanted > current || current - wanted > slack { return wanted }
        return current
    }
}

/// A hosting view that lets clicks through to the status item's button.
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
