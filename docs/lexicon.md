# Stackbar Lexicon & Domain Model

Shared vocabulary and conceptual domain model for Stackbar. Keep this
conceptual: anchor terms to canonical Swift types, disambiguate lookalikes, and
do not mirror struct fields here (code is the schema authority). Update only
when adding, renaming, or splitting a domain concept.

## 1. Domain Model

```mermaid
flowchart LR
    Source["PluginSource / PluginBundle"] -->|build or fetch| Helper["Helper / PrebuiltHelper"]
    Helper -->|load & sandbox| Loaded["LoadedPlugin"]
    Loaded -->|supervise| Sup["PluginSupervisor"]
    Ledger["CapabilityLedger"] -->|granted caps| Sup
    Sup -->|HostCall| Services["HostServices"]
    Services -->|SystemPorts / SecretStore| OS["OS & External Services"]
    Sup -->|ViewNode| Surfaces["Surfaces (MenuBar, Panel, Window, Widget, Settings)"]
    Sup -->|CommandSpec| Palette["CommandRegistry & Palette"]
    Sup -->|ToolSpec| MCP["MCPServer (Agent Gateway)"]
```

### Bounded Contexts

| Context | Owns | Key Types |
|---|---|---|
| **Plugin Lifecycle** | Source discovery, compilation, prebuilt helper matching, sandboxing, crash backoff, restart | `PluginSource`, `PluginBuilder`, `PrebuiltHelpers`, `PluginLoader`, `PluginSupervisor` |
| **Trust & Capabilities** | Declared vs. approved capabilities, per-plugin rate budgets, folder/secret/OAuth gates, network audit | `CapabilityLedger`, `HostServices`, `CommandRunGate`, `FolderGrants`, `NetworkAudit`, `OAuthBroker` |
| **Surfaces & Views** | Declarative UI trees, surface parity, destructive-action arming, widget snapshots & action inbox | `ViewNode`, `Surface`, `ActionConfirmer`, `WidgetSnapshotStore`, `WidgetActionInbox` |
| **Commands & Palette** | Command registration, start planning, execution, frecency ranking, root search budgeting, aliases/hotkeys | `CommandRegistry`, `CommandPreferences`, `CommandStart`, `CommandRunner`, `PaletteIndex`, `PaletteRoot`, `PaletteMemory`, `RootSearchSession` |
| **Store & Distribution** | Signed bundles, static indexes, publisher pinning, updates, revocations, plugin handovers | `PluginBundle`, `PluginIndex`, `PluginStore`, `StoreAuth`, `PluginInstaller`, `PluginInstallation`, `PluginHandover` |
| **Agent Gateway** | Authoring and runtime MCP JSON-RPC servers and per-tool user consent | `MCPServer`, `MCPToolProvider`, `AuthoringTools`, `RuntimeTools`, `AgentConsent` |

## 2. Ubiquitous Language

### Packaging & Execution
- **Plugin** (`StackbarPlugin`): User-installed Swift program built against `StackbarKit`. Exists on disk as either a **single-file plugin** (`<Name>.swift`, bundle format 1) or a **folder plugin** (`Plugin.swift` + sibling `.swift` files + optional `Resources/` read via `PluginResources`, bundle format 2).
- **Helper**: The compiled executable binary spawned for a plugin. *Not to be confused with* the plugin source or bundle.
- **Prebuilt Helper** (`HelperRecord`, `PrebuiltHelpers`): Publisher-signed helper binary listed in a store's `helpers.json`, allowing Macs without Xcode/CLT to run plugins without compiling locally.
- **Bundle** (`PluginBundle`): A signed `.stackbarplugin` archive containing source, manifest, publisher key, and Ed25519 signature.
- **Supervisor** (`PluginSupervisor`): Host actor that owns one running helper process, routes messages/triggers/events, retains last rendered trees across restarts, and enforces backoff.
- **Settled** (`settledCount`): Confirmation from a helper that it finished processing a host message; used by Settings, CLI, and tests instead of arbitrary sleeps.

### Trust & Grants
- **Declared Manifest** (`Manifest`): Identity, surfaces, triggers, and capabilities a plugin asks for. *Not to be confused with* **Granted Capabilities**.
- **Granted Capabilities** (`CapabilityLedger`): The subset of declared capabilities the user has approved (plus pinned executable paths for `.run`). `HostServices` enforces only granted capabilities; unapproved declared capabilities return an "awaiting approval" error.
- **Folder Grant** (`FolderGrants`): User-selected folder approved via `chooseFolder`, persisted separately from static `.files` manifest capabilities.
- **Host Call** (`HostCall` / `HostReply`): Typed request from a plugin to the host (HTTP, storage, secret, OS service, command run), authorized and rate-limited in `HostServices`.
- **System Ports** (`SystemPorts`): The 8 focused OS secondary port protocols (`ClipboardServices`, `PowerServices`, `CalendarServices`, `ReminderServices`, `WorkspaceServices`, `WindowAndMenuServices`, `InputServices`, `DesktopUtilityServices`) composed as `SystemServices`.

### Surfaces & Views
- **Surface** (`Surface`): Where a plugin renders — `menuBar`, `panel` (popover), `window`, `widget` (desktop WidgetKit), or `settings`. *Not to be confused with* a **Command View** (transient view inside the palette) or a **Preview** (`PreviewSpec`, static design fixture).
- **View Tree** (`ViewNode`): Serializable UI tree sent from helper to host over NDJSON and rendered natively by `StackbarUI`.
- **Action** (`ActionID`, `ActionRef`): An interactive control callback inside a `ViewNode` (button, toggle, row). *Not to be confused with* a **Command** (top-level palette/hotkey entry point).
- **Confirmation Arming** (`ActionConfirmer`): Host-managed "press again to confirm" state machine for `.critical` actions with `confirm:`.
- **Embedded Terminal** (`TerminalNode`, `TerminalSessionManager`): Persistent `SwiftTerm` PTY session embedded inside a plugin's surface (gated by `.terminal`) and controlled via `terminalSend`/`terminalClose` host calls. *Not to be confused with* `openInTerminal`, which launches an external terminal app.

### Commands & Palette
- **Command** (`CommandSpec`, `CommandKey`): Top-level invocable capability declared by a plugin — either `.run` (executes and returns a `CommandResult`) or `.view` (opens an interactive view inside the palette).
- **Command Start Plan** (`CommandStart.Plan`): Pure host decision (`.run`, `.ask`, `.openView`, `.refuse`) shared by every trigger (palette, alias, hotkey, `stackbar://` link, Spotlight/Shortcuts, text expansion, notification button).
- **Palette Root** (`PaletteRoot`): The ranked top-level list shown in the command palette (commands, favorites, panel rows, store suggestions, live root-search rows, fallbacks).
- **Root Search** (`RootSearchSession`, `RootSearchBudget`): Live `.rootSearch()` command views fed as the user types at the palette root; slow responders are temporarily benched by `RootSearchBudget`.
- **Scoped Search** (`PaletteScope`): Focusing the palette on one plugin or command via Tab/alias.
- **Fallback** (`PaletteFallbacks`): Commands offered at the bottom of the palette when a query has no direct match (e.g. web search).
- **Palette Memory** (`PaletteMemory`): Persisted usage counts, query picks, and favorites driving `PaletteRanker`.

### Store & Lifecycle
- **Store / Index** (`PluginStore`, `PluginIndex`, `OfficialIndex`): A signed static catalog (`index.json`) of bundles, optional `site.json` (`StoreSite`) metadata/renders, and optional `helpers.json`.
- **Store Auth** (`StoreAuth`): Scoped bearer-token map bound strictly to a private store's host and folder prefix; passed explicitly per store operation.
- **Withdrawal / Revocation** (`PluginIndex.Revocation`): Publisher-signed instruction in an index removing a compromised or retired plugin version; handled via `PluginInstallation.withdraw`.
- **Handover** (`PluginHandover`): One-time transfer of aliases, hotkeys, preferences, and palette memory from an old plugin to a replacement declaring `replaces:`.
- **Switch** (`PluginSwitches`): User's on/off toggle for a plugin, keyed by plugin id so it survives file moves and format upgrades.

### Agents
- **Agent Tool** (`AgentTool`, `ToolSpec`): Capability a plugin exposes to external AI agents over MCP as `<plugin>__<tool>`.
- **Agent Consent** (`AgentConsent`): User's per-plugin, per-tool (and panel-read) allow/deny policy enforced by `RuntimeTools`.
- **Authoring MCP** (`stackbarctl mcp` / `AuthoringTools`) vs. **Runtime Gateway** (`stackbarctl agent` / `RuntimeTools`): Authoring builds/renders/tests plugin source files; Runtime invokes live running plugins' tools over the app's Unix socket.
