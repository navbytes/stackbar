# Proposal: Embedded Terminal (`ViewNode.terminal`, protocol 32)

## Why

Plugins can currently run non-interactive commands (`.run(commands:)`) or hand off a command to the user's external terminal app (`Stackbar.openInTerminal`). Neither lets a plugin host a real interactive terminal inside Stackbar's own floating window or panel — for example a hotkey-summoned quick shell with tabs and themes, a project/SSH/tmux session hub, or a side-by-side coding-agent terminal that stays alive while the popover or window is hidden.

## What changes

1. **Protocol 32 (`StackbarProtocol`):**
   - Add `ViewNode.terminal(TerminalNode)` and `TerminalTheme` so plugins can declaratively render an interactive terminal session keyed by a stable `session` identifier, with optional command + arguments, working directory, environment overrides, font size, theme, focus, minimum height, and lifecycle callbacks (`onTitle`, `onDirectory`, `onExit`, `onBell`).
   - Add `HostCall.terminalSend(session:text:)` (writes input to a live session owned by the plugin, gated on `.terminal`) and `HostCall.terminalClose(session:)` (terminates and removes a session owned by the plugin).
   - Add `ViewNode.containsTerminal` alongside `containsEditor` so plugin windows give terminals full height without an outer `ScrollView`.
2. **`StackbarKit`:**
   - Add `Terminal(...)` view builder node and `Stackbar.terminalSend(session:text:)` / `Stackbar.terminalClose(session:)` helpers.
3. **`StackbarHostCore` & `StackbarUI` (zero external dependencies):**
   - Update `SurfaceParity`, `docs/surface-parity.md`, `TreeTextRenderer`, `HostServices`, `HostCall+Description`, `SandboxEntitlements`, `AuthoringGuide`, `llms.txt`, and `AgentNotes`.
   - Add `TerminalRenderer` environment injection (`\.stackbarTerminal`) and `SnapshotTerminal` fallback in `StackbarUI` so `Package.swift`, Linux CI, `stackbarctl`, `StackbarWidget`, and `stackbar-plugins` remain completely zero-dependency.
4. **macOS `Stackbar` app (`project.yml`):**
   - Pin `migueldeicaza/SwiftTerm` `v1.99.6` by commit SHA in `project.yml` (app target only, matching `Sparkle` and `Sentry`) and document it in `docs/dependencies.md`.
   - Implement `@MainActor final class TerminalSessionManager` owning persistent `LocalProcessTerminalView` PTY sessions keyed by `(pluginID, session)`, keeping shells alive across window/popover close and tab switches, enforcing `.terminal` capability approval, and tearing down sessions when closed, stopped, uninstalled, or when Stackbar quits.

## Non-goals

- Streaming raw PTY output back to the sandboxed plugin process (output stays strictly in the host view so plugins cannot silently scrape credentials or scrollback).
- Running interactive terminals in widgets, menu bar items, or headless snapshots (those show a read-only placeholder or hide the node).
- Adding third-party dependencies to `Package.swift` or `StackbarKit`.
