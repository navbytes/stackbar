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

/// A command whose plugin waits for approval: what it asks for, right in
/// the palette. Return allows it and the command carries on; Esc goes back.
struct PaletteApproval: View {
    @Bindable var session: PaletteSession
    let entry: CommandRegistry.Entry

    var body: some View {
        VStack(spacing: 10) {
            PluginIcon(symbol: session.manifest(of: entry.pluginID)?.symbol, accent: session.accent(of: entry.pluginID), size: 40)
            Text("Allow \(entry.pluginName) to run \(entry.spec.title)?").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(entry.pluginName) asks to:").font(.callout).foregroundStyle(.secondary)
                ForEach(Array(session.pendingApproval.enumerated()), id: \.offset) { _, capability in
                    Label(capability.summary, systemImage: "checkmark.shield").font(.callout)
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
            HStack {
                Button("Review in Settings") { session.reviewInSettings() }
                Button("Allow") { session.approve() }.buttonStyle(.borderedProminent)
            }
            Text("You can take this back on its page in Settings.").font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The root: every command and panel action that matches, best first.
struct RootResults: View {
    @Bindable var session: PaletteSession

    var body: some View {
        // The root is read once for the pass; each read also checks its cache.
        let root = session.root
        let sections = root.sections
        let selected = session.selectedEntry(in: root)?.id
        // ⌘1…⌘9 count the lines as drawn.
        let numbers = session.commandHeld
            ? Dictionary(root.entries.prefix(9).enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first })
            : [:]
        ScrollViewReader { proxy in
            ScrollView {
                // One flat run of lines, each with its own identity: a row's
                // is its section's and its entry's together (see
                // `PaletteRoot.Line`), so an entry that moves from Recent to
                // Results is drawn afresh and takes the highlight.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(root.lines) { line in
                        switch line {
                        case .header(_, let title):
                            SectionHeader(title: title)
                        case .row(_, let entry):
                            PaletteRow(entry: entry, accent: session.accent(of: entry.pluginID), pluginSymbol: session.manifest(of: entry.pluginID)?.symbol,
                                       selected: entry.id == selected, number: numbers[entry.id])
                                .contentShape(Rectangle())
                                .onTapGesture { session.activate(entry) }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
            .onChange(of: selected) { _, newValue in
                if let newValue, let line = session.root.lineID(of: newValue) { proxy.scrollTo(line) }
            }
        }
        .overlay {
            if sections.isEmpty {
                Text(emptyText)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension RootResults {
    private var emptyText: String {
        if let scope = session.scope {
            return session.model.controller(for: scope.pluginID)?.supervisor == nil ? "\(scope.pluginName) isn't running" : "No matches in \(scope.pluginName)"
        }
        return session.model.palette.all.allSatisfy({ $0.pluginID == PaletteIndex.appID }) ? "No plugin has any commands or actions yet." : "No matches"
    }
}

/// A group's title over its rows, as in Raycast's root list.
struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }
}

struct PaletteRow: View {
    let entry: PaletteIndex.Entry
    let accent: Accent?
    let pluginSymbol: String?
    let selected: Bool
    /// Its ⌘ number while ⌘ is held.
    var number: Int?

    var body: some View {
        HStack(spacing: 10) {
            // The entry's symbol on a tile in its plugin's colour, so each
            // plugin is told apart at a glance.
            if entry.appIcon != nil || entry.fileIcon != nil {
                // An app's or file's own icon, as Spotlight and Raycast show it;
                // the tile until it is looked up.
                LookupIcon(appIcon: entry.appIcon, fileIcon: entry.fileIcon) { icon in
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 26, height: 26).padding(-1)
                } placeholder: {
                    SettingsIconTile(symbol: iconName, color: PluginIcon.color(accent), size: 24)
                }
            } else {
                SettingsIconTile(symbol: iconName, color: PluginIcon.color(accent), size: 24)
            }
            Text(entry.title).font(.body.weight(.medium)).lineLimit(1)
            if let subtitle {
                Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let alias = entry.alias {
                Text(alias)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 5))
            }
            if let number {
                Keycap("⌘\(number)")
            } else {
                Text(kindLabel).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(selected ? Color.primary.opacity(0.1) : .clear, in: .rect(cornerRadius: 10))
        .padding(.horizontal, 8)
    }

    /// The entry's own symbol, the plugin's, or one for its kind.
    private var iconName: String {
        for name in [entry.symbol, pluginSymbol].compactMap({ $0 }) where NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
            return name
        }
        return symbol
    }

    /// A command without its own subtitle names its plugin, as Raycast does.
    private var subtitle: String? {
        switch entry.kind {
        case .command, .showPanel: return entry.subtitle ?? entry.pluginName
        case .navigate, .action, .open, .copy, .remembered: return entry.subtitle
        }
    }

    /// Raycast's right-hand label: what the entry is, and whose.
    private var kindLabel: String {
        switch entry.kind {
        case .command: return "Command"
        case .showPanel: return "Panel"
        case .navigate, .action, .open, .copy, .remembered: return entry.pluginName
        }
    }

    private var symbol: String {
        switch entry.kind {
        case .command(let spec): return spec.kind == .view ? "list.bullet.rectangle" : "command"
        case .navigate: return "arrow.right.circle"
        case .showPanel: return "macwindow"
        case .action, .open: return "bolt"
        case .copy: return "equal"
        case .remembered: return "app"
        }
    }
}

/// A view command's search field and argument fields, in the header.
struct ViewHeader: View {
    @Bindable var view: CommandViewModel
    var focus: FocusState<PaletteView.Field?>.Binding
    let onSubmit: () -> Void

    var body: some View {
        TextField(Self.prompt(view.entry.spec.title), text: $view.query)
            .textFieldStyle(.plain)
            .focused(focus, equals: .viewSearch(ObjectIdentifier(view)))
            .onSubmit(onSubmit)
        ArgumentFields(arguments: view.entry.spec.arguments, values: $view.arguments, focus: focus, onSubmit: onSubmit)
    }

    /// "Search Pull Request Files", but "Search Browser Tabs" stays as it is
    /// rather than "Search Search Browser Tabs".
    static func prompt(_ title: String) -> String {
        title.lowercased().hasPrefix("search ") ? title : "Search \(title)"
    }
}

/// A command's arguments as small inline fields, a menu for a fixed choice.
struct ArgumentFields: View {
    let arguments: [ArgumentSpec]
    @Binding var values: [String: String]
    var focus: FocusState<PaletteView.Field?>.Binding
    let onSubmit: () -> Void

    var body: some View {
        ForEach(arguments, id: \.name) { argument in
            if let options = argument.options {
                Picker(argument.placeholder, selection: binding(argument.name)) {
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .font(.callout)
            } else {
                TextField(argument.placeholder + (argument.required && argument.defaultValue == nil ? "" : " (optional)"), text: binding(argument.name))
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .frame(width: 150)
                    .focused(focus, equals: .argument(argument.name))
                    .onSubmit(onSubmit)
            }
        }
    }

    private func binding(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
    }
}

/// A command view's tree: a list of rows driven by the palette's keyboard,
/// or anything else (a detail, a form) drawn as on a panel.
struct CommandViewBody: View {
    @Bindable var session: PaletteSession
    let view: CommandViewModel

    var body: some View {
        if let problem = view.problem {
            ContentUnavailableView(problem, systemImage: "exclamationmark.triangle")
        } else if let root = view.root {
            // Filtered once per answer and text, however often this body runs.
            let state = session.list(of: view)
            if let items = state.items {
                if let columns = state.columns {
                    tiles(items, columns: columns)
                } else if let preview = RowFilter.detail(for: session.selectedRow(of: view), hasPreviews: state.hasPreviews) {
                    // Raycast's list with a detail: the list on the left, the
                    // selected row's full text or image on the right. Once
                    // one row has a preview every row gets the pane, so the
                    // layout holds still as the selection moves.
                    HStack(spacing: 0) {
                        list(items).frame(width: PaletteView.size.width * 0.46)
                        Divider().opacity(0.6)
                        PalettePreview(preview: preview)
                            .environment(\.stackbarImageData, session.imageData(for: view.entry.pluginID))
                    }
                } else {
                    list(items)
                }
            } else if let empty = Self.emptyState(root) {
                // "No tabs open" and the like sit in the middle of the
                // palette, not at the top left of a scroll view.
                NodeView(node: empty) { _, _ in }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    NodeView(node: root) { action, value in session.send(action, value, in: view) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The view's empty state when that is all it shows, through any stack
    /// or styling around it.
    static func emptyState(_ node: ViewNode) -> ViewNode? {
        switch node {
        case .empty: return node
        case .stack(_, _, _, let children) where children.count == 1: return emptyState(children[0])
        case .styled(let child, _): return emptyState(child)
        default: return nil
        }
    }

    /// A grid of rows (an emoji picker), walked with all four arrows.
    private func tiles(_ items: [RowFilter.Item], columns: Int) -> some View {
        let rows = items.compactMap { if case .row(let row) = $0 { return row } else { return nil } }
        let selectedKey = session.selectedRow(of: view)?.key
        let grid = Array(repeating: GridItem(.flexible(), spacing: 6), count: columns)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: grid, alignment: .leading, spacing: 6) {
                    ForEach(rows, id: \.key) { row in
                        PaletteTile(row: row, selected: row.key == selectedKey)
                            .id(row.key)
                            .onTapGesture {
                                if let primary = row.actions.first { session.perform(primary, in: view) }
                            }
                    }
                }
                .padding(12)
            }
            .scrollIndicators(.never)
            .onChange(of: selectedKey) { _, newValue in
                if let newValue { proxy.scrollTo(newValue) }
            }
            .overlay {
                if rows.isEmpty {
                    Text(view.isSearching ? "Searching…" : "No results").foregroundStyle(.secondary)
                }
            }
            // Last time's list, until the plugin answers: dimmed, as it may
            // have changed since.
            .opacity(view.isShowingPlaceholder ? 0.55 : 1)
        }
    }

    private func list(_ items: [RowFilter.Item]) -> some View {
        let rows = items.compactMap { if case .row(let row) = $0 { return row } else { return nil } }
        let selectedKey = session.selectedRow(of: view)?.key
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { item in
                        switch item {
                        case .header(let title):
                            Text(title.uppercased())
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 20)
                                .padding(.top, 8)
                                .padding(.bottom, 2)
                        case .row(let row):
                            RowView(row: row) { action, _ in
                                if let ref = row.actions.first(where: { $0.id == action }) { session.perform(ref, in: view) }
                            }
                            .padding(.horizontal, 6)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .environment(\.stackbarSelectedRow, selectedKey)
            .onChange(of: selectedKey) { _, newValue in
                if let newValue { proxy.scrollTo(newValue) }
            }
            .overlay {
                if rows.isEmpty {
                    Text(view.isSearching ? "Searching…" : "No results").foregroundStyle(.secondary)
                }
            }
            // Last time's list, until the plugin answers: dimmed, as it may
            // have changed since.
            .opacity(view.isShowingPlaceholder ? 0.55 : 1)
        }
    }
}

/// One cell of a grid list. A short title (an emoji) is drawn large with the
/// subtitle under it; anything longer gets its symbol over the title.
struct PaletteTile: View {
    let row: RowNode
    let selected: Bool

    var body: some View {
        VStack(spacing: 4) {
            if row.title.count <= 2 {
                Text(row.title).font(.system(size: 30))
            } else {
                Image(systemName: row.symbol ?? "square.grid.2x2").font(.title2).foregroundStyle(.secondary)
            }
            Text(row.title.count <= 2 ? (row.subtitle ?? "") : row.title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .padding(.horizontal, 2)
        .background(selected ? Color.primary.opacity(0.12) : Color.primary.opacity(0.03), in: .rect(cornerRadius: 12))
        .overlay {
            if selected { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5) }
        }
        .contentShape(Rectangle())
        .help(row.subtitle ?? row.title)
    }
}

/// The selected row's view, full text or image, beside a list.
struct PalettePreview: View {
    let preview: RowPreview
    @Environment(\.stackbarImageData) private var imageData

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Kept images are named by their content, so the id keys the decode.
            if let id = preview.imageID, let image = DecodedImages.image(key: "kept|\(id)", data: { imageData?(id) }) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 220)
                    .clipShape(.rect(cornerRadius: 8))
            }
            if let view = preview.shownView {
                ScrollView { PreviewNodeView(node: view) }
            } else if let text = preview.text, !text.isEmpty {
                ScrollView {
                    Text(text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            Spacer(minLength: 0)
            if let caption = preview.caption {
                Divider()
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// ⌘K: what can be done with the selection, in groups, with its own search
/// field at the bottom as in Raycast.
struct ActionsPanel: View {
    @Bindable var session: PaletteSession
    var focus: FocusState<PaletteView.Field?>.Binding

    var body: some View {
        let actions = session.filteredActions
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                        // A new group: a line, then its title.
                        if action.section != (index > 0 ? actions[index - 1].section : nil) {
                            if index > 0 { Divider().padding(.vertical, 4).padding(.horizontal, 6) }
                            if let section = action.section {
                                Text(section)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.bottom, 2)
                            }
                        }
                        row(action, selected: index == session.actionSelection)
                            .onTapGesture { session.runAction(index) }
                    }
                    if actions.isEmpty {
                        Text("No matching actions")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                }
                .padding(6)
            Divider()
            TextField("Search for actions…", text: $session.actionQuery)
                .textFieldStyle(.plain)
                .focused(focus, equals: .actionSearch)
                .onSubmit { session.submit() }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
        }
        .frame(width: 300)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    private func row(_ action: PaletteSession.Action, selected: Bool) -> some View {
        HStack {
            Text(action.title).foregroundStyle(action.role == .critical ? Color.red : Color.primary)
            Spacer(minLength: 16)
            if let shortcut = action.shortcut {
                Keycap(KeyCombo.glyphs(shortcut))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(selected ? Color.primary.opacity(0.1) : .clear, in: .rect(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}

/// A key in the action bar and ⌘K, drawn as a small keycap.
struct Keycap: View {
    let key: String

    init(_ key: String) {
        self.key = key
    }

    var body: some View {
        Text(key)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 18)
            .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 5))
    }
}

/// Raycast's bottom bar: the plugin in charge (or what went wrong) on the
/// left; Return's action and ⌘K as buttons on the right.
struct ActionBar: View {
    @Bindable var session: PaletteSession

    var body: some View {
        HStack(spacing: 8) {
            if let problem = session.problem {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text(problem).font(.callout).lineLimit(1).help(problem)
            } else if let pluginID = session.currentPluginID, let name = pluginName {
                PluginIcon(symbol: session.manifest(of: pluginID)?.symbol, accent: session.accent(of: pluginID), size: 18)
                Text(name).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("Stackbar").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if let primary = session.primaryTitle {
                BarButton(title: primary, key: "↩", emphasized: true) { session.submit() }
            }
            if let target = session.scopeTarget {
                BarButton(title: PaletteScope.prompt(target), key: "⇥", emphasized: false) { session.enterScope(target) }
            }
            if let secondary = session.secondaryTitle {
                BarButton(title: secondary, key: "⌘↩", emphasized: false) { _ = session.submitSecondary() }
            }
            if !session.actions.isEmpty {
                Divider().frame(height: 16)
                BarButton(title: "Actions", key: "⌘K", emphasized: false) { session.toggleActions() }
            }
        }
    }

    private var pluginName: String? {
        switch session.top {
        case .view(let view): return view.entry.pluginName
        case .arguments(let entry, _): return entry.pluginName
        case .approval(let entry, _, _): return entry.pluginName
        case .none: return session.selectedEntry?.pluginName
        }
    }
}

/// A clickable action-bar item: its title and its key.
struct BarButton: View {
    let title: String
    let key: String
    let emphasized: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.callout.weight(emphasized ? .semibold : .regular))
                    .foregroundStyle(emphasized ? Color.primary : Color.secondary)
                Keycap(key)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(hovering ? Color.primary.opacity(0.08) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A hairline under the search field that sweeps while a plugin works, in
/// place of a spinner.
struct LoadingBar: View {
    let active: Bool
    /// How long it sweeps: a plugin that never answers would otherwise keep
    /// the window redrawing every frame until it is closed.
    static let sweepLimit: Duration = .seconds(20)
    @State private var expired = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.primary.opacity(0.08))
                if active, expired {
                    // Still waiting, no longer moving.
                    Rectangle().fill(Color.accentColor.opacity(0.35))
                } else if active {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                        let width = geometry.size.width
                        let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
                        Rectangle()
                            .fill(LinearGradient(colors: [.clear, .accentColor, .clear], startPoint: .leading, endPoint: .trailing))
                            .frame(width: width * 0.35)
                            .offset(x: -width * 0.35 + (width * 1.35) * phase)
                    }
                }
            }
        }
        .frame(height: active ? 2 : 1)
        .clipped()
        .task(id: active) {
            expired = false
            guard active else { return }
            do { try await Task.sleep(for: Self.sweepLimit) } catch { return }
            expired = true
        }
    }
}

/// A system-wide hot key through Carbon, which needs no Accessibility
/// permission (unlike a global event monitor).
@MainActor
final class HotKey {
    private var reference: EventHotKeyRef?
    private static var handlerInstalled = false
    private nonisolated(unsafe) static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1

    /// Nil when the system refuses the shortcut (taken by another app or
    /// reserved), so the caller doesn't treat it as active.
    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        Self.installHandler()
        let id = Self.nextID
        self.id = id
        Self.nextID += 1
        Self.actions[id] = action
        let hotKeyID = EventHotKeyID(signature: OSType(0x464C_5544), id: id) // 'FLUD'
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, reference != nil else {
            Self.actions[id] = nil
            return nil
        }
    }

    private let id: UInt32

    /// For a manifest's `hotkey`; `nil` when the key has no Carbon key code.
    convenience init?(spec: HotKeySpec, action: @escaping () -> Void) {
        guard let code = Self.keyCodes[spec.key] else { return nil }
        var modifiers = 0
        if spec.modifiers.contains(.command) { modifiers |= cmdKey }
        if spec.modifiers.contains(.control) { modifiers |= controlKey }
        if spec.modifiers.contains(.option) { modifiers |= optionKey }
        if spec.modifiers.contains(.shift) { modifiers |= shiftKey }
        self.init(keyCode: UInt32(code), modifiers: UInt32(modifiers), action: action)
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        Self.actions[id] = nil
    }

    private static let keyCodes: [String: Int] = {
        var codes: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
            "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
            "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
            "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
            "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "space": kVK_Space,
            "return": kVK_Return, "tab": kVK_Tab, "escape": kVK_Escape, "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
            "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
            ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period,
            "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
        ]
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (index, code) in functionKeys.enumerated() { codes["f\(index + 1)"] = code }
        return codes
    }()

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKey.actions[id]?() }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
#endif
