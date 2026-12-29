#if os(macOS)
import AppKit
import Carbon.HIToolbox
import SwiftUI
import StackbarHostCore
import StackbarProtocol

import StackbarUI

/// The command palette: its hotkey (⌃⌥Space unless the user picked another)
/// from anywhere, type, return. It lists every
/// plugin's commands first, then every action plugins show on their panels
/// (see `PaletteIndex`), and hosts command views and argument fields.
@MainActor
final class PaletteController {
    private let model: AppModel
    private var panel: KeyablePanel?
    private var hotKeys: [HotKey] = []
    private var activeObserver: NSObjectProtocol?
    private var flagsMonitor: Any?
    let session: PaletteSession

    /// How long a palette closed mid-way (the hot key again, or a click
    /// elsewhere) comes back where it was, as Raycast's "pop to root" does.
    static let resumeWindow: Duration = .seconds(60)
    private var resumable = false
    private var expiry: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        session = PaletteSession(model: model)
        session.dismiss = { [weak self] in self?.hide() }
        applyHotKey()
        // Spotlight's shortcut is turned off in System Settings, so look
        // again whenever the user comes back to Stackbar.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyHotKey() }
        }
        // ⌘ held shows the ⌘1…⌘9 hints on the first rows.
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            // ⌘ alone; Caps Lock and fn don't count.
            let held = event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
            MainActor.assumeIsolated {
                guard let self else { return }
                let showing = held && self.panel?.isKeyWindow == true
                if self.session.commandHeld != showing { self.session.commandHeld = showing }
            }
            return event
        }
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// The palette's panel, once it has been shown.
    var window: NSWindow? { panel }

    /// The hotkey the user chose (Settings › General, or the welcome window).
    static var chosenHotKey: String {
        get { PaletteHotKey.spec(stored: UserDefaults.standard.string(forKey: PaletteHotKey.defaultsKey)) }
        set { UserDefaults.standard.set(newValue, forKey: PaletteHotKey.defaultsKey) }
    }

    /// Whether Spotlight still answers ⌘Space.
    static var spotlightHoldsCommandSpace: Bool {
        let hotKeys = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
        return SpotlightShortcut.holdsCommandSpace(hotKeys)
    }

    /// Registers the chosen hotkey, and ⌃⌥Space too while Spotlight still
    /// takes ⌘Space, so the palette can always be reached.
    func applyHotKey() {
        let specs = PaletteHotKey.registered(Self.chosenHotKey, spotlightHoldsCommandSpace: Self.spotlightHoldsCommandSpace)
        guard specs != registeredSpecs else { return }
        hotKeys.forEach { $0.unregister() }
        hotKeys = specs.compactMap { HotKeySpec($0) }.compactMap { spec in
            HotKey(spec: spec) { [weak self] in self?.toggle() }
        }
        // One the system refused (⌘Space while Spotlight holds it) is tried
        // again the next time the user comes back to Stackbar.
        registeredSpecs = hotKeys.count == specs.count ? specs : []
    }

    private var registeredSpecs: [String] = []

    func toggle() {
        if isVisible {
            suspend()
        } else {
            show(resume: true)
        }
    }

    /// Hides, keeping the open command and what was typed for
    /// `resumeWindow`; after that it is back at an empty root.
    func suspend() {
        panel?.orderOut(nil)
        noteLeft()
    }

    /// The open for which a stray key was last logged.
    private var loggedStrayKey = -1

    /// A key that reached the window because no field held the keyboard.
    /// A control of a plugin's view that holds it (a button, a toggle) keeps
    /// it; otherwise the palette's field takes the keyboard back, and the
    /// key does what it would have done there.
    private func strayKey(_ event: NSEvent, in panel: NSWindow) -> Bool {
        let holder = panel.firstResponder
        guard holder == nil || holder === panel || holder === panel.contentView else { return false }
        // Once per open: what was showing and what held the keyboard, so a
        // way of losing it that this doesn't foresee still shows in the log.
        if loggedStrayKey != session.shownCount {
            loggedStrayKey = session.shownCount
            let holderName = holder.map { $0 === panel ? "the window" : String(describing: type(of: $0)) } ?? "nothing"
            HostLog.shared.write(.info, "palette: a key reached the window with no field holding the keyboard (\(holderName), on \(session.stageName)); took it back")
        }
        var modifiers: PaletteStrayKey.Modifiers = []
        let flags = event.modifierFlags
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        guard let key = PaletteStrayKey(keyCode: event.keyCode, modifiers: modifiers,
                                        characters: event.charactersIgnoringModifiers,
                                        columns: session.showingActions ? nil : session.gridColumns) else {
            session.takeKeyboardBack()
            return false
        }
        session.strayKey(key)
        return true
    }

    /// The palette lost focus or was hidden part-way through something.
    private func noteLeft() {
        session.commandHeld = false
        guard !session.isIdle else { return }
        resumable = true
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: Self.resumeWindow)
            guard !Task.isCancelled, let self, !self.isVisible else { return }
            self.resumable = false
            self.session.reset()
        }
    }

    /// Opens the palette on a command's argument fields or its view, as
    /// `CommandCenter.start` planned. `context` is what the user was in
    /// when the command was triggered.
    func open(_ entry: CommandRegistry.Entry, plan: CommandStart.Plan, source: InvocationSource, context: InvocationContext?) {
        show(context: context)
        session.carryOut(plan, for: entry, source: source)
    }

    /// Whether the palette is open on this command's view.
    func isShowing(_ key: CommandKey) -> Bool {
        guard isVisible, case .view(let view) = session.top else { return false }
        return view.entry.key == key
    }

    func hide() {
        panel?.orderOut(nil)
        expiry?.cancel()
        resumable = false
        session.commandHeld = false
        session.reset()
    }

    private func show(context: InvocationContext? = nil, resume: Bool = false) {
        if !isVisible {
            expiry?.cancel()
            if !(resume && resumable) { session.reset() }
            resumable = false
            // Read before Stackbar activates, while the user's app is in front.
            session.context = context ?? model.commands.captureContext()
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // Place the whole frame, size included, on the screen the user is
        // working on. Only setting the origin left the first open off center:
        // the window still had its pre-layout size then and was resized after
        // it was placed.
        session.compact = UserDefaults.standard.bool(forKey: PaletteSession.compactKey)
        if let screen = Self.activeScreen() {
            panel.setFrame(Self.frame(on: screen.visibleFrame, height: PaletteView.height(collapsed: session.collapsed)), display: false)
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        session.shown()
    }

    /// The screen under the pointer, as Spotlight does; the main one otherwise.
    private static func activeScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Centered across, its top a quarter of the way down, in whole points.
    /// The top stays put whatever the height, so compact mode grows down.
    static func frame(on visible: NSRect, height: CGFloat = PaletteView.size.height) -> NSRect {
        let size = PaletteView.size
        let top = (visible.maxY - visible.height * 0.24).rounded()
        return NSRect(
            x: (visible.midX - size.width / 2).rounded(),
            y: top - height,
            width: size.width,
            height: height
        )
    }

    /// Compact mode: grows to the full palette once there is something to
    /// show, and shrinks back to the search field, keeping the top edge.
    private func resize(collapsed: Bool) {
        guard let panel else { return }
        let height = PaletteView.height(collapsed: collapsed)
        var frame = panel.frame
        guard frame.height != height else { return }
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }

    private func makePanel() -> KeyablePanel {
        // Borderless and clear, so the SwiftUI view's Liquid Glass is the
        // whole window, like Spotlight on macOS 26.
        let panel = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: PaletteView.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // A fixed size: SwiftUI must not resize the window after it is placed.
        let hosting = NSHostingView(rootView: PaletteView(session: session))
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: PaletteView.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.onCancel = { [weak self] in self?.session.back() ?? false }
        panel.onClose = { [weak self] in self?.hide() }
        panel.onResign = { [weak self] in self?.noteLeft() }
        panel.onStrayKey = { [weak self, weak panel] event in
            guard let self, let panel else { return false }
            return self.strayKey(event, in: panel)
        }
        session.onCollapsedChange = { [weak self] collapsed in self?.resize(collapsed: collapsed) }
        return panel
    }
}

/// A panel that can take keyboard focus without a title bar. Esc asks
/// `onCancel` first (pop a stage), and closes when it says no.
final class KeyablePanel: NSPanel {
    var onCancel: (() -> Bool)?
    var onClose: (() -> Void)?
    /// Lost key status: clicked away, or hidden.
    var onResign: (() -> Void)?
    /// A key press no view took. True when it was used.
    var onStrayKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }

    /// Only keys that nothing in the window took get here: the responder
    /// chain ends at the window. While a field holds the keyboard, SwiftUI's
    /// `onKeyPress` has them first.
    override func keyDown(with event: NSEvent) {
        if onStrayKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func resignKey() {
        super.resignKey()
        onResign?()
    }

    override func cancelOperation(_ sender: Any?) {
        if onCancel?() == true { return }
        if let onClose { onClose() } else { orderOut(nil) }
    }
}

struct PaletteView: View {
    @Bindable var session: PaletteSession
    @FocusState private var focus: Field?

    static let size = CGSize(width: 680, height: 440)
    static let cornerRadius: CGFloat = 26
    /// The search field alone, in compact mode.
    static let headerHeight: CGFloat = 58

    static func height(collapsed: Bool) -> CGFloat {
        collapsed ? headerHeight : size.height
    }

    enum Field: Hashable {
        /// The root's search field.
        case search
        /// An open view's own search field. Each view's is a value of its
        /// own: two fields sharing one value made opening a view a write of
        /// the value focus already had, which SwiftUI drops, so the new
        /// field never took the keyboard.
        case viewSearch(ObjectIdentifier)
        case argument(String)
        case actionSearch

        /// The root's search field or an open view's.
        var isSearch: Bool {
            switch self {
            case .search, .viewSearch: return true
            case .argument, .actionSearch: return false
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .frame(height: Self.headerHeight)
            if !session.collapsed {
                panelBody
            }
        }
        .frame(width: Self.size.width, height: Self.height(collapsed: session.collapsed), alignment: .top)
        .clipShape(.rect(cornerRadius: Self.cornerRadius))
        .glassEffect(.regular, in: .rect(cornerRadius: Self.cornerRadius))
        .onKeyPress(phases: [.down, .repeat]) { press in handle(press) }
        .onAppear { focusFirst() }
        .onChange(of: session.collapsed) { _, collapsed in session.onCollapsedChange(collapsed) }
        .onChange(of: session.shownCount) { _, _ in focusFirst() }
        .onChange(of: session.stack.map(\.id)) { _, _ in focusFirst() }
        // A key reached the window with no field to take it: take it back.
        .onChange(of: session.focusRequests) { _, _ in focusFirst(again: true) }
        .onChange(of: session.showingActions) { _, showing in
            if showing {
                DispatchQueue.main.async { focus = .actionSearch }
            } else {
                focusFirst()
            }
        }
    }

    /// Everything under the search field.
    @ViewBuilder private var panelBody: some View {
        LoadingBar(active: session.isLoading)
        ZStack(alignment: .bottomTrailing) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if session.showingActions {
                ActionsPanel(session: session, focus: $focus)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing)))
            }
        }
        .animation(.snappy(duration: 0.18), value: session.showingActions)
        Divider().opacity(0.6)
        ActionBar(session: session)
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .frame(height: 44)
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        HStack(spacing: 10) {
            if session.stack.isEmpty {
                Image(systemName: "magnifyingglass").font(.title2.weight(.medium)).foregroundStyle(.secondary)
                if let scope = session.scope {
                    // Searching inside one plugin: its name as a chip, as in Spotlight.
                    HStack(spacing: 5) {
                        PluginIcon(symbol: session.manifest(of: scope.pluginID)?.symbol, accent: session.accent(of: scope.pluginID), size: 16)
                        Text(scope.pluginName).lineLimit(1)
                    }
                    .font(.callout.weight(.medium))
                    .padding(.leading, 4)
                    .padding(.trailing, 8)
                    .padding(.vertical, 3)
                    .glassEffect(.regular.tint(.accentColor.opacity(0.35)), in: .capsule)
                    .help("Esc or Delete goes back to the main search")
                    .accessibilityLabel("Searching in \(scope.pluginName)")
                }
                // One field either way, so it keeps focus as the chip comes and goes.
                searchField(text: $session.query, prompt: session.scope.map(PaletteScope.prompt) ?? "Search apps, files and commands, or calculate")
            } else {
                Button {
                    _ = session.back()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .help("Back (Esc)")
                .accessibilityLabel("Back")
                ForEach(Array(session.stack.enumerated()), id: \.element.id) { index, stage in
                    Text(stage.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .glassEffect(index == session.stack.count - 1 ? .regular.tint(.accentColor.opacity(0.35)) : .regular, in: .capsule)
                }
                switch session.top {
                case .view(let view):
                    ViewHeader(view: view, focus: $focus, onSubmit: { session.submit() })
                case .arguments(let entry, _):
                    ArgumentFields(arguments: entry.spec.arguments, values: $session.argumentValues, focus: $focus, onSubmit: { session.submitArguments() })
                    Spacer(minLength: 0)
                case .approval:
                    Spacer(minLength: 0)
                case .none:
                    EmptyView()
                }
            }
        }
        .font(.title2)
    }

    private func searchField(text: Binding<String>, prompt: String) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .focused($focus, equals: .search)
            .onSubmit { session.submit() }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch session.top {
        case .none:
            RootResults(session: session)
        case .arguments(let entry, _):
            VStack(spacing: 6) {
                Image(systemName: entry.spec.symbol ?? "command").font(.largeTitle).foregroundStyle(.secondary)
                Text(entry.spec.title).font(.headline)
                Text("Fill in the fields above and press Return. Tab moves between them.").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .view(let view):
            CommandViewBody(session: session, view: view)
        case .approval(let entry, _, _):
            PaletteApproval(session: session, entry: entry)
        }
    }

    // MARK: Keys

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        // While an input method is composing, its candidates take the arrows,
        // Tab and Return (raycast/extensions#3504).
        if TextComposition.isComposing { return .ignored }
        let plain = press.modifiers.isDisjoint(with: [.command, .option, .control])
        // In a grid list the arrows move by a whole line up and down, and
        // left and right move one tile.
        let columns = session.showingActions ? nil : session.gridColumns
        // An arguments form of pickers only has no text field to submit it.
        if press.key == .return, plain, focus == nil, case .arguments = session.top {
            session.submit()
            return .handled
        }
        // An approval has no field: Return allows it.
        if press.key == .return, plain, case .approval = session.top {
            session.submit()
            return .handled
        }
        // Tab on a plugin's search or Open row searches inside the plugin,
        // as in Spotlight. Otherwise Tab with text at the root asks AI (or
        // the fallback picked in Settings), as in Raycast.
        if press.key == .tab, press.modifiers.isEmpty, focus == .search, session.tab() {
            return .handled
        }
        // Delete in an empty field leaves the plugin's search.
        if press.key == .delete, press.modifiers.isEmpty, focus == .search, session.stack.isEmpty, session.scope != nil, session.query.isEmpty {
            session.leaveScope()
            return .handled
        }
        switch press.key {
        case .downArrow where plain:
            session.move(columns ?? 1)
            return .handled
        case .upArrow where plain:
            session.move(-(columns ?? 1))
            return .handled
        case .rightArrow where plain && columns != nil:
            session.move(1)
            return .handled
        case .leftArrow where plain && columns != nil:
            session.move(-1)
            return .handled
        default:
            break
        }
        // Emacs and Vim style moves, as in Raycast: ⌃N/⌃J down, ⌃P/⌃K up.
        if press.modifiers.intersection([.command, .shift, .option, .control]) == .control {
            switch String(press.key.character).lowercased() {
            case "n", "j":
                session.move(columns ?? 1)
                return .handled
            case "p", "k":
                session.move(-(columns ?? 1))
                return .handled
            default:
                break
            }
        }
        if press.modifiers.intersection([.command, .shift, .option, .control]) == .command {
            // ⌘, opens the selected command's plugin settings, or Stackbar's.
            if press.key.character == "," {
                let controller = session.currentPluginID.flatMap { session.model.controller(for: $0) }
                if let controller, controller.manifest?.surfaces.contains(.settings) == true {
                    session.model.router.showSettingsForPlugin(controller)
                } else {
                    session.model.router.showSettings(nil)
                }
                return .handled
            }
            // ⌘⌫ clears the search field: the open command's, or the root's.
            if press.key == .delete, focus?.isSearch == true {
                if case .view(let view) = session.top {
                    guard !view.query.isEmpty else { return .ignored }
                    view.query = ""
                    return .handled
                }
                if !session.query.isEmpty {
                    session.query = ""
                    return .handled
                }
            }
        }
        if press.modifiers.intersection([.command, .shift, .option, .control]) == .command, press.key.character == "k" {
            session.toggleActions()
            return .handled
        }
        // While ⌘K is open, its list is what the keys act on; the shortcuts
        // below would act on the rows behind it.
        if session.showingActions {
            let actions = session.filteredActions
            if let index = actions.firstIndex(where: { action in action.shortcut.flatMap { KeyShortcut($0) }?.matches(press) ?? false }) {
                session.runAction(index)
                return .handled
            }
            return .ignored
        }
        if session.shortcut(matching: { KeyShortcut($0)?.matches(press) ?? false }) {
            return .handled
        }
        let modifiers = press.modifiers.intersection([.command, .shift, .option, .control])
        if modifiers == .command, press.key == .return, session.submitSecondary() {
            return .handled
        }
        if modifiers == .command, let digit = Int(String(press.characters)), (1...9).contains(digit), session.activate(line: digit) {
            return .handled
        }
        return .ignored
    }

    /// Gives the keyboard to the open stage's field. `again` is for when
    /// the window says no field holds it: focus may still name that field,
    /// and writing the value it has is no change to SwiftUI, so it is
    /// cleared first and set once a frame has passed.
    private func focusFirst(again: Bool = false) {
        // After the window is key, or focus doesn't take.
        DispatchQueue.main.async {
            if again, let current = focus, current == target {
                focus = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { focus = target }
                return
            }
            focus = target
        }
    }

    /// The field the open stage starts in, or nil for none.
    private var target: Field? {
        switch session.top {
        case .arguments(let entry, _):
            // Only text fields take focus; a picker has none, and focus
            // given to one left Return and the arrows going nowhere.
            let fields = entry.spec.arguments.filter { $0.options == nil }
            let empty = fields.first { (session.argumentValues[$0.name] ?? "").isEmpty }
            return (empty ?? fields.first).map { .argument($0.name) }
        case .view(let view):
            return .viewSearch(ObjectIdentifier(view))
        case .none:
            return .search
        case .approval:
            return nil
        }
    }
}

#endif
