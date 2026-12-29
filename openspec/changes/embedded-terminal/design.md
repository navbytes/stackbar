# Design: Embedded Terminal

## Dependency isolation

`docs/dependencies.md` keeps `Package.swift`, `StackbarProtocol`, `StackbarKit`, `StackbarHostCore`, `StackbarUI`, and all plugins free of third-party packages. `SwiftTerm` is therefore declared only in `project.yml` (pinned by commit SHA `2ac12e98beadedc67cd56e622285a38f369075b8` for tag `v1.99.6`) and linked only to the `Stackbar` application target — identical to `Sparkle` and `Sentry`.

`StackbarUI` bridges to the app via an environment hook:

```swift
public struct TerminalRenderer: Sendable {
    public let make: @MainActor @Sendable (TerminalNode, @escaping SendAction) -> AnyView
}
```

When `stackbarSnapshot`, `stackbarReadOnly`, or `stackbarTerminal == nil` (widgets, snapshots, Linux, or SwiftPM builds without Xcode), `NodeView` renders `SnapshotTerminal(terminal:)`. In the signed macOS app (`#if canImport(SwiftTerm)`), `PluginWindowView` and `PanelView` inject a `TerminalRenderer` wired to `AppModel.terminals`.

## Persistent PTY session lifecycle

`StatusItemController` and `PluginWindows` tear down SwiftUI view hierarchies when popovers or windows close. PTY ownership therefore lives in `@MainActor final class TerminalSessionManager` on `AppModel`, keyed by `SessionKey(pluginID:session:)`.

1. **Lazy spawn on visible attach:** A PTY is only spawned when a visible `TerminalHostView` attaches for a plugin with approved `.terminal` capability. Background renders never spawn shells.
2. **Reparenting across tab switches and reopen:** `TerminalHostView` is an `NSViewRepresentable` returning a thin container `NSView`. On `makeNSView` / `updateNSView`, it obtains the session's `LocalProcessTerminalView`, detaches it from any prior container, attaches it with `[.width, .height]` autoresizing, updates font/theme/callbacks, and optionally makes it first responder when `focus == true`. On `dismantleNSView`, it detaches the view from the container without terminating the process.
3. **Explicit & automatic teardown:**
   - `Stackbar.terminalClose(session:)` terminates the child process and removes the session.
   - `PluginController.stop()` / `turnOff()` and `AppModel.remove(_:)` call `terminals.closeAll(pluginID:)`.
   - `AppModel.prepareForTermination()` calls `terminals.closeAll()`.
   - Per-plugin session cap (`maxSessionsPerPlugin = 16`) prevents runaway session creation.

## Security & capability boundaries

- **Approval required:** Both rendering a live PTY and calling `terminalSend` require the `.terminal` capability to be declared and approved in `CapabilityLedger`. Unapproved plugins render an inline lock banner instead of starting a shell.
- **No hidden terminals:** Panel terminals enforce a minimum visible height (`TerminalNode.minVisibleHeight = 120` pt).
- **No output exfiltration:** Terminal output bytes stay inside the host's `LocalProcessTerminalView`. Plugins receive only structured metadata callbacks (`onTitle`, `onDirectory`, `onExit`, `onBell`) that they opted into.
- **Safe process launch:** When `command` is `nil`, the host starts the user's login shell (`$SHELL`, fallback `/bin/zsh`, with `execName: "-<shellName>"` so login profiles load). When `command` is non-empty, `command[0]` is resolved directly via `CommandResolver.standard` (or used if absolute) with `Array(command.dropFirst())` as argv — never passed through `sh -c`.
- **Input guardrails:** `terminalSend` rejects payloads larger than `16_384` bytes, requires an already-active session owned by the calling plugin, and draws from a rate budget (`60` calls/minute).

## Window & panel layout

- In `PluginWindowView`, when `node.containsTerminal`, the outer `ScrollView` is skipped, `\.stackbarTerminalFills` is set to `true`, and outer padding is `0` so the terminal sits flush against the window edges (plugins pad their own tab/toolbar bars). New windows for terminal plugins open at `760 × 500` by default.
- In `PanelView`, `\.stackbarTerminal` is injected so popovers can also host compact quick terminals (default height `260` pt, floor `120` pt).
