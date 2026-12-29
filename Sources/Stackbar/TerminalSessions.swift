#if os(macOS)
import AppKit
import SwiftUI
import StackbarHostCore
import StackbarProtocol
import StackbarUI
#if canImport(SwiftTerm)
import SwiftTerm
#endif

/// Owns live interactive PTY sessions for plugins that render `ViewNode.terminal`.
///
/// Sessions are keyed by `(pluginID, session)` and outlive SwiftUI view
/// teardown so closing a popover, closing a window or switching tabs keeps
/// shells and TUI apps running. Sessions terminate when the plugin calls
/// `terminalClose`, stops, is turned off, is uninstalled or Stackbar quits.
@MainActor
final class TerminalSessionManager {
    static let maxSessionsPerPlugin = 16

    struct SessionKey: Hashable, Sendable {
        let pluginID: String
        let session: String
    }

    #if canImport(SwiftTerm)
    private var sessions: [SessionKey: LiveSession] = [:]
    #endif

    /// Builds a `TerminalRenderer` for a plugin's surfaces, enforcing `.terminal`
    /// capability approval before any PTY is spawned.
    func renderer(for controller: PluginController) -> TerminalRenderer {
        let pluginID = controller.pluginID
        let approved = controller.hasTerminalAccess
        return TerminalRenderer { [weak self] node, send in
            guard approved else {
                return AnyView(TerminalLockedView())
            }
            #if canImport(SwiftTerm)
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(TerminalHostView(manager: self, pluginID: pluginID, node: node, send: send))
            #else
            return AnyView(TerminalUnavailableView(node: node))
            #endif
        }
    }

    func send(pluginID: String, session: String, text: String) throws {
        #if canImport(SwiftTerm)
        let key = SessionKey(pluginID: pluginID, session: session)
        guard let live = sessions[key] else {
            throw SystemServiceError("no active terminal session \"\(session)\"")
        }
        guard live.isRunning else {
            throw SystemServiceError("terminal session \"\(session)\" has exited")
        }
        live.view.send(txt: text)
        #else
        throw SystemServiceError("embedded terminals require the Xcode app build of Stackbar")
        #endif
    }

    func close(pluginID: String, session: String) {
        #if canImport(SwiftTerm)
        let key = SessionKey(pluginID: pluginID, session: session)
        guard let live = sessions.removeValue(forKey: key) else { return }
        live.terminate()
        #endif
    }

    func closeAll(pluginID: String) {
        #if canImport(SwiftTerm)
        let matching = sessions.keys.filter { $0.pluginID == pluginID }
        for key in matching {
            sessions.removeValue(forKey: key)?.terminate()
        }
        #endif
    }

    func closeAll() {
        #if canImport(SwiftTerm)
        let all = Array(sessions.values)
        sessions.removeAll()
        for live in all { live.terminate() }
        #endif
    }

    #if canImport(SwiftTerm)
    fileprivate func session(for pluginID: String, node: TerminalNode, send: @escaping SendAction) -> LiveSession? {
        let key = SessionKey(pluginID: pluginID, session: node.session)
        if let existing = sessions[key] {
            existing.update(node: node, send: send)
            return existing
        }
        let existingCount = sessions.keys.filter { $0.pluginID == pluginID }.count
        guard existingCount < Self.maxSessionsPerPlugin else { return nil }
        let live = LiveSession(node: node, send: send)
        sessions[key] = live
        live.start(node: node)
        return live
    }
    #endif
}

private struct TerminalLockedView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Terminal Access Needed", systemImage: "lock.shield")
        } description: {
            Text("Allow terminal access in this plugin's approval banner to start an interactive shell.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TerminalUnavailableView: View {
    let node: TerminalNode

    var body: some View {
        ContentUnavailableView {
            Label("Embedded Terminal Unavailable", systemImage: "terminal")
        } description: {
            Text("Session \"\(node.session)\" requires the signed Stackbar app build with SwiftTerm.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if canImport(SwiftTerm)
@MainActor
private final class LiveSession: NSObject, LocalProcessTerminalViewDelegate {
    let view: LocalProcessTerminalView
    private(set) var isRunning = false
    private var node: TerminalNode
    private var send: SendAction
    private var appliedFontSize: Double?
    private var appliedTheme: TerminalTheme?
    private var lastTitle: String?
    private var lastDirectory: String?

    init(node: TerminalNode, send: @escaping SendAction) {
        self.node = node
        self.send = send
        self.view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        super.init()
        view.processDelegate = self
        view.optionAsMetaKey = true
        view.allowMouseReporting = true
        view.autoresizingMask = [.width, .height]
        applyAppearance(node: node, force: true)
    }

    func notifyFocused() {
        guard let action = node.onFocus else { return }
        send(action, nil)
    }

    func start(node: TerminalNode) {
        isRunning = true
        let cwd = Self.resolveDirectory(node.workingDirectory)
        let env = Self.buildEnvironment(extra: node.environment)
        if let command = node.command, let first = command.first, !first.trimmingCharacters(in: .whitespaces).isEmpty {
            let executable = Self.resolveExecutable(first)
            let args = Array(command.dropFirst())
            view.startProcess(executable: executable, args: args, environment: env, execName: nil, currentDirectory: cwd)
        } else {
            let shell = Self.defaultShell()
            let loginName = "-" + URL(fileURLWithPath: shell).lastPathComponent
            view.startProcess(executable: shell, args: [], environment: env, execName: loginName, currentDirectory: cwd)
        }
    }

    func update(node: TerminalNode, send: @escaping SendAction) {
        self.node = node
        self.send = send
        applyAppearance(node: node, force: false)
    }

    func terminate() {
        isRunning = false
        view.processDelegate = nil
        view.terminate()
        view.removeFromSuperview()
    }

    private func applyAppearance(node: TerminalNode, force: Bool) {
        let clampedSize = min(max(node.fontSize ?? TerminalNode.defaultFontSize, 9), 28)
        if force || appliedFontSize != clampedSize {
            appliedFontSize = clampedSize
            view.font = NSFont.monospacedSystemFont(ofSize: CGFloat(clampedSize), weight: .regular)
        }
        if force || appliedTheme != node.theme {
            appliedTheme = node.theme
            if let theme = node.theme {
                view.nativeBackgroundColor = theme.background.flatMap(Self.nsColor) ?? .textBackgroundColor
                view.nativeForegroundColor = theme.foreground.flatMap(Self.nsColor) ?? .textColor
                if let cursor = theme.cursor.flatMap(Self.nsColor) {
                    view.caretColor = cursor
                }
                if let selection = theme.selection.flatMap(Self.nsColor) {
                    view.selectedTextBackgroundColor = selection
                }
                if let palette = theme.palette, palette.count == 16 {
                    let colors = palette.compactMap(Self.termColor)
                    if colors.count == 16 {
                        view.installColors(colors)
                    }
                }
            } else {
                view.configureNativeColors()
                view.caretColor = .controlAccentColor
            }
        }
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard title != lastTitle else { return }
        lastTitle = title
        if let action = node.onTitle {
            send(action, .text(title))
        }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory, !directory.isEmpty else { return }
        let path: String
        if let url = URL(string: directory), url.isFileURL {
            path = url.path
        } else {
            path = directory
        }
        guard path != lastDirectory else { return }
        lastDirectory = path
        if let action = node.onDirectory {
            send(action, .text(path))
        }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        isRunning = false
        let code = exitCode.map(Int.init) ?? -1
        source.feed(text: "\r\n\u{1B}[2m[Process exited with code \(code)]\u{1B}[0m\r\n")
        if let action = node.onExit {
            send(action, .number(Double(code)))
        }
    }

    func processFailedToStart(source: LocalProcessTerminalView, error: LocalProcessError) {
        isRunning = false
        if let action = node.onExit {
            send(action, .number(-1))
        }
    }

    func bellRang(source: LocalProcessTerminalView, style: BellStyle) {
        if style.playsSound { source.playDefaultBell() }
        if let action = node.onBell {
            send(action, nil)
        }
    }

    // MARK: - Helpers

    private static func defaultShell() -> String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"], !shell.isEmpty,
           FileManager.default.isExecutableFile(atPath: shell) {
            return shell
        }
        return "/bin/zsh"
    }

    private static func resolveExecutable(_ program: String) -> String {
        if program.hasPrefix("/") { return program }
        if program.hasPrefix("~/") { return NSString(string: program).expandingTildeInPath }
        return CommandResolver.standard.resolve(program) ?? program
    }

    private static func resolveDirectory(_ path: String?) -> String {
        let home = NSHomeDirectory()
        guard let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return home }
        let expanded = NSString(string: path).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue else {
            return home
        }
        return expanded
    }

    private static func buildEnvironment(extra: [String: String]?) -> [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Stackbar"
        if env["LANG"]?.isEmpty ?? true { env["LANG"] = "en_US.UTF-8" }
        let defaultPath = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let current = env["PATH"], !current.isEmpty {
            if !current.contains("/opt/homebrew/bin") {
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + current
            }
        } else {
            env["PATH"] = defaultPath
        }
        if let extra {
            for (key, value) in extra {
                guard !key.isEmpty, !key.contains("="), !key.contains("\0"), !value.contains("\0") else { continue }
                env[key] = value
            }
        }
        return env.map { "\($0.key)=\($0.value)" }
    }

    private static func parseHex(_ hex: String) -> (UInt8, UInt8, UInt8)? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        return (UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF))
    }

    private static func nsColor(_ hex: String) -> NSColor? {
        guard let (r, g, b) = parseHex(hex) else { return nil }
        return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    private static func termColor(_ hex: String) -> SwiftTerm.Color? {
        guard let (r, g, b) = parseHex(hex) else { return nil }
        return SwiftTerm.Color(red: UInt16(r) * 257, green: UInt16(g) * 257, blue: UInt16(b) * 257)
    }
}

private struct TerminalHostView: NSViewRepresentable {
    let manager: TerminalSessionManager
    let pluginID: String
    let node: TerminalNode
    let send: SendAction

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TerminalContainerView {
        let container = TerminalContainerView(frame: NSRect(x: 0, y: 0, width: 600, height: 360))
        attach(to: container, coordinator: context.coordinator)
        return container
    }

    func updateNSView(_ container: TerminalContainerView, context: Context) {
        attach(to: container, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ container: TerminalContainerView, coordinator: Coordinator) {
        // Detach only; the PTY stays alive inside TerminalSessionManager.
        if let attached = coordinator.attachedView, attached.superview === container {
            attached.removeFromSuperview()
        }
        coordinator.attachedView = nil
        coordinator.sessionID = nil
    }

    private func attach(to container: TerminalContainerView, coordinator: Coordinator) {
        guard let live = manager.session(for: pluginID, node: node, send: send) else { return }
        let sessionChanged = coordinator.sessionID != node.session
        let focusBecameTrue = node.focus == true && !coordinator.lastWantsFocus
        coordinator.sessionID = node.session
        coordinator.lastWantsFocus = node.focus == true
        container.wantsFocus = node.focus == true
        container.onDidFocus = { [weak live] in live?.notifyFocused() }
        if live.view.superview !== container {
            if let old = coordinator.attachedView, old !== live.view, old.superview === container {
                old.removeFromSuperview()
            }
            live.view.removeFromSuperview()
            live.view.frame = container.bounds
            live.view.autoresizingMask = [.width, .height]
            container.addSubview(live.view)
            coordinator.attachedView = live.view
            container.terminalView = live.view
        }
        // Only pull focus when opening/switching to a session or when `focus` flips
        // false -> true, so split panes don't steal focus back on unrelated re-renders.
        if node.focus == true && (sessionChanged || focusBecameTrue) {
            container.requestFocus()
        }
    }

    @MainActor
    final class Coordinator {
        var sessionID: String?
        var lastWantsFocus = false
        weak var attachedView: LocalProcessTerminalView?
    }
}

private final class TerminalContainerView: NSView {
    weak var terminalView: LocalProcessTerminalView?
    var wantsFocus = false
    var onDidFocus: (() -> Void)?
    private var firstResponderObservation: NSKeyValueObservation?
    private var wasFocused = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        firstResponderObservation?.invalidate()
        firstResponderObservation = nil
        wasFocused = false
        guard let window else { return }
        firstResponderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self, let terminalView = self.terminalView else { return }
                let isFocused = window.firstResponder === terminalView
                if isFocused && !self.wasFocused {
                    self.wasFocused = true
                    self.onDidFocus?()
                } else if !isFocused {
                    self.wasFocused = false
                }
            }
        }
        if wantsFocus { requestFocus() }
    }

    func requestFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, let terminalView = self.terminalView else { return }
            if window.firstResponder !== terminalView {
                window.makeFirstResponder(terminalView)
            }
        }
    }
}
#endif
#endif
