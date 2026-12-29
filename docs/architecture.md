# Stackbar Architecture

This document is Stackbar's architectural constitution: the module boundaries,
ports, and invariants every change must uphold. Keep it short and update it
only when a boundary, port, or invariant changes. See [lexicon.md](lexicon.md)
for domain terms and [dependencies.md](dependencies.md) for third-party code.

## 1. Module Layering

Dependencies point strictly inward. Nothing in the core imports UI frameworks,
AppKit, SwiftUI, WidgetKit, or third-party app SDKs.

```text
  Driving / UI Adapters (macOS / CLI / Extensions)
  ┌──────────────┐  ┌─────────────┐  ┌────────────────┐  ┌────────────┐
  │ Stackbar app │  │ stackbarctl │  │ StackbarWidget │  │ StackbarUI │
  └──────┬───────┘  └──────┬──────┘  └───────┬────────┘  └─────┬──────┘
         └─────────────────┴─────────────────┴─────────────────┘
                                     │
                                     ▼
                         ┌────────────────────┐      ┌─────────────┐
                         │  StackbarHostCore  │      │ StackbarKit │ (plugins)
                         └─────────┬──────────┘      └──────┬──────┘
                                   └────────────┬───────────┘
                                                ▼
                                     ┌────────────────────┐
                                     │  StackbarProtocol  │ (Foundation only)
                                     └────────────────────┘
```

- **`StackbarProtocol`** — Pure wire contract (`ViewNode`, `Manifest`,
  `Capability`, `HostCall`, `HostReply`, `CommandSpec`, `KeyCombo`, view-tree
  queries). Depends on `Foundation` only; builds and tests on Linux.
- **`StackbarKit`** — Plugin-facing DSL, `@Stored`, `AgentTool`, `Stackbar.*`
  host calls, and stdio runtime loop. Depends only on `StackbarProtocol`.
- **`StackbarHostCore`** — UI-free host domain, policies, and orchestration
  (building, supervising, capability enforcement, storage, palette ranking,
  command planning, store verification, MCP servers). Depends only on
  `StackbarProtocol`; must build and test on Linux.
- **`StackbarUI`** — Shared SwiftUI renderers for `ViewNode` across the app,
  widget extension, and `stackbarctl` PNG snapshots. Depends only on
  `StackbarProtocol`.
- **`Stackbar` / `StackbarWidget` / `stackbarctl`** — Thin driving adapters and
  OS bindings. Third-party SDKs (`Sparkle`, `Sentry`, `SwiftTerm`) live solely
  in the Xcode app target ([project.yml](../project.yml)), never in
  [Package.swift](../Package.swift).

## 2. Where New Code Belongs

| If the logic is… | Put it in |
|---|---|
| Wire schema, capability metadata, reply typing, pure `ViewNode` traversal/math | `StackbarProtocol` |
| Host policy, ranking, command start/run planning, store/bundle verification, security checks, state machines | `StackbarHostCore` (tested on Linux) |
| AppKit/SwiftUI windows, status items, EventKit/IOKit/AX/Vision bindings, WidgetKit timelines | `Stackbar`, `StackbarUI`, or `Widget` |
| CLI argument parsing and stdout/stderr presentation | `stackbarctl` (delegates all logic to `StackbarHostCore`) |

If logic does not need AppKit, SwiftUI, or a macOS-only framework, it belongs
in `StackbarHostCore` or `StackbarProtocol` so Linux CI tests it.

## 3. Hexagonal Boundaries (Ports & Adapters)

- **Compose at the entry point.** `AppModel` (via `AppDelegate`) and
  `stackbarctl/Support.swift` are the composition roots that wire concrete
  adapters into `HostServices` and core coordinators.
- **Keep OS ports narrow.** OS integrations enter `HostServices` through
  capability-focused ports in `SystemPorts` (`ClipboardServices`,
  `PowerServices`, `CalendarServices`, `ReminderServices`, `WorkspaceServices`,
  `WindowAndMenuServices`, `InputServices`, `DesktopUtilityServices`), with
  `SystemServices` as their composition (`MacSystem` in the app,
  `SimulatedSystem` in CLI/tests, `UnsupportedSystem` fallback). Add new OS
  calls to the matching narrow port—or a new port—rather than growing a
  monolithic protocol.
- **Use explicit secondary ports for infrastructure:**
  - `HostServices.Platform` for UI/shell side effects (notifications, alerts,
    HUD, URL opening, plugin windows, embedded terminal `terminalSend`/`terminalClose`).
  - `SecretStore` for credentials (`KeychainSecretStore`, `FileSecretStore`,
    `MemorySecretStore`, `EnvironmentSecretStore`).
  - `HostLogger` for diagnostics (inject into core stores/services; do not call
    `HostLog.shared` directly inside core methods).
  - `StoreAuth` passed explicitly into store/index/helper fetches (never re-add
    global mutable auth state), with injectable `PluginIndex.HTTPFetch` and
    `OAuthBroker.TokenFetch` transports for in-memory testing.
  - `PluginReadme` as the canonical store README parser (`stackbarctl readme`),
    feeding `site.json`'s `about` for both the in-app Store and the website.
  - `MCPToolProvider` for MCP servers (`AuthoringTools`, `RuntimeTools`).
  - `RootSearchView` and injectable `now: () -> Date` / `UserDefaults` seams
    for time- and preference-dependent logic (e.g. `CommandResolver.standard(defaults:)`).
- **No Service Locator cycles or custom singletons in app models/views.**
  `AppModel`, `StoreModel`, `CommandCenter`, `PaletteSession`, `NotificationRouter`,
  `AlertPresenter`, and Settings/Store/Panel views communicate outward to the app
  shell via injected `AppRouter` / callbacks—never `AppDelegate.shared` (which is
  only retained for OS-instantiated `AppIntent` bridges in `CommandIntents.swift`).
  macOS shell adapters (`HUD`, `AlertPresenter`, `NotificationRouter`, `MacHyperKey`,
  `MacKeyLayer`, `MacTextExpansion`, `InstalledApps`) are owned by `AppDelegate` or
  `AppModel`/`MacSystem` rather than `.shared` singletons.
- **Compiler-checked concurrency.** Prefer Swift 6 `Synchronization.Mutex` over
  `NSLock` + `@unchecked Sendable` for pure-state thread-safe host types, and
  prefer Swift Testing (`import Testing`) for new unit tests.

## 4. Process, Sandbox & Trust Invariants

1. **Process isolation.** Every plugin runs as its own helper process and
   process-group leader (`PluginSupervisor` / `ChildProcess`). A plugin crash
   must never take down the host; stopping a plugin terminates its descendants
   and calls `HostServices.release(pluginID:)`.
2. **Single capability gate.** Every `HostCall` is authorized, validated, and
   rate-limited in `HostServices.handle` against **granted** (user-approved)
   capabilities—never raw declared capabilities—before reaching any OS port.
3. **Fixed command lookup.** `CommandResolver` resolves `.run` executables only
   on its fixed search path plus user-configured folders, never the ambient
   shell `PATH`; `CommandRunGate` propagates `resolver.directories` as child
   `PATH` and invokes programs directly with no shell.
4. **Signed supply chain.** Store bundles and prebuilt helpers verify Ed25519
   signatures and SHA-256 digests before install, and `PluginInstallation.confirm`
   verifies that the built helper's manifest matches the signed bundle's id and
   capabilities.
5. **Protocol discipline.** Any new `HostCall` or `ViewNode` bumps
   `StackbarProtocolVersion.current`, keeps wire additions backward-compatible
   back to `StackbarProtocolVersion.minimumSupported` (so signed prebuilt
   helpers keep running immediately across Stackbar updates), declares its
   requirement/budget in `HostCall+Description.swift`, updates
   `AuthoringGuide.swift`, and regenerates `llms.txt` and
   `docs/surface-parity.md` via `scripts/generate-docs.sh`.

## 5. Verification Gates

- `swift build && swift test` — fast local check (Linux and macOS).
- `scripts/check.sh` — full local gate (`STACKBAR_BUILD_TESTS=1` + release app build on macOS).
- `scripts/check-duplication.sh` — static Swift clone scan via `jscpd` (`.jscpd.json`).
- `scripts/generate-docs.sh` — keeps `llms.txt` and `docs/surface-parity.md` in sync with code.
