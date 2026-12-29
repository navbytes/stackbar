#if os(macOS)
import AppKit
import ApplicationServices
import StackbarHostCore
import StackbarProtocol

extension MacSystem {
    // MARK: Context

    func context() async -> InvocationContext {
        let target = await MainActor.run { () -> (context: InvocationContext, pid: pid_t)? in
            let frontmost = NSWorkspace.shared.frontmostApplication
            // Stackbar's own palette or panel is in front: the user's app is
            // the one before it.
            guard let app = frontmost?.processIdentifier == getpid() ? previousApp : frontmost else { return nil }
            return (MacContext.app(app), app.processIdentifier)
        }
        guard let target else { return InvocationContext() }
        // The title and selection are messages to that app: off the main thread.
        return await AXWorker.run { MacContext.accessibility(target.context, pid: target.pid) }
    }

    func finderSelection() async throws -> [String] {
        try await MacContext.finderSelection()
    }
}

/// Reads what the user is in: the app, its focused window's title and the
/// selected text through Accessibility, and Finder's selection through Apple
/// Events. Nothing here is logged; it goes only to the plugin that asked.
@MainActor
enum MacContext {
    /// Read when a command is triggered, before any Stackbar window takes
    /// focus. Without Accessibility access the title and selection are nil.
    static func capture() -> InvocationContext {
        let frontmost = NSWorkspace.shared.frontmostApplication
        return read(frontmost?.processIdentifier == getpid() ? nil : frontmost)
    }

    /// Synchronous, on the main thread: the palette and hotkeys read it
    /// before Stackbar takes focus. Each message waits at most
    /// `AXWorker.timeout` for an app that doesn't answer.
    static func read(_ app: NSRunningApplication?) -> InvocationContext {
        guard let app else { return InvocationContext() }
        return accessibility(Self.app(app), pid: app.processIdentifier)
    }

    /// The app alone, without what Accessibility reads.
    static func app(_ app: NSRunningApplication) -> InvocationContext {
        InvocationContext(frontmostApp: .init(bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? ""))
    }

    /// Adds the focused window's title and the selected text of the app
    /// `pid`. Without Accessibility access they stay nil.
    nonisolated static func accessibility(_ context: InvocationContext, pid: pid_t) -> InvocationContext {
        var context = context
        guard AXIsProcessTrusted() else { return context }
        // An app that doesn't answer must not hold up the hotkey. The
        // timeout is per element, so each one read gets it too.
        let element = AXWorker.timed(AXUIElementCreateApplication(pid))
        if let window = AXWorker.element(element, kAXFocusedWindowAttribute) {
            context.windowTitle = AXWorker.string(window, kAXTitleAttribute).flatMap { $0.isEmpty ? nil : $0 }
        }
        if let focused = AXWorker.element(element, kAXFocusedUIElementAttribute),
           let selected = AXWorker.string(focused, kAXSelectedTextAttribute), !selected.isEmpty {
            context.selectedText = InvocationContext.capped(selected)
        }
        return context
    }

    /// Asks Finder through `osascript`, off the main thread: the first time,
    /// macOS asks the user to let Stackbar control Finder, and a call must
    /// not block the app while that question is up.
    nonisolated static func finderSelection() async throws -> [String] {
        let script = """
        tell application "Finder"
            set out to ""
            repeat with chosen in (get selection)
                set out to out & POSIX path of (chosen as alias) & linefeed
            end repeat
            return out
        end tell
        """
        let gate = CommandRunGate(root: StackbarPaths.runDirectory)
        let request = RunRequest(command: "/usr/bin/osascript", arguments: ["-e", script], timeout: 60)
        switch await gate.run(request, id: 0, grant: .init(pluginID: "io.navbytes.stackbar.finder")) {
        case .failure(let refusal):
            throw SystemServiceError("could not ask Finder: \(refusal)")
        case .success(let result) where !result.succeeded:
            if result.errorText.contains("-1743") {
                throw SystemServiceError("Stackbar isn't allowed to read Finder's selection: System Settings > Privacy & Security > Automation > Stackbar > Finder")
            }
            throw SystemServiceError("Finder did not answer: \(result.errorText.trimmingCharacters(in: .whitespacesAndNewlines))")
        case .success(let result):
            return result.text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        }
    }
}
#endif
