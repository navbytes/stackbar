# Stackbar

[![Release](https://img.shields.io/github/v/release/navbytes/stackbar?sort=semver)](https://github.com/navbytes/stackbar/releases) [![Platform](https://img.shields.io/badge/macOS-26%2B%20(Apple%20Silicon)-black?logo=apple)](https://stackbar.app/download/) [![Swift](https://img.shields.io/badge/Swift-6.2-orange?logo=swift)](https://swift.org) [![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)

**A native Mac launcher you extend in one Swift file.** Press a hotkey (⌘Space
if you like) and type: apps, System Settings, files, sums and currencies,
clipboard history, snippets, quicklinks, emoji, window layouts, lock or sleep
the Mac, and every command your plugins add. The same plugins can also live in
the menu bar, a panel, a window or a desktop widget, and agents can call their
tools over MCP.

**[stackbar.app](https://stackbar.app)** · **[Plugin Store](https://stackbar.app/plugins/)** · **[Docs](https://stackbar.app/docs/getting-started/)** · **[0.9 Beta Feedback](https://github.com/navbytes/stackbar/discussions/245)**

![Stackbar — native macOS launcher you extend in one Swift file](site/public/og.png)

Stackbar is free and open source (MIT), needs no account, and is pure Swift
with Liquid Glass. Each plugin runs sandboxed in its own process and asks for
what it needs before it runs. Start with one `.swift` file for quick utilities,
or grow into a multi-file plugin folder (`Plugin.swift` + sibling `.swift`
files + bundled `Resources/`) when you or your coding agent build a larger app.

- **Palette:** frecency ranking, aliases, a hotkey per command, ⌘K actions,
  favorites, fallbacks such as web search, grids and a preview pane.
- **Store:** reviewed plugins, signed and prebuilt, so you don't need Xcode to
  use them. See [stackbar.app](https://stackbar.app) and
  [navbytes/stackbar-plugins](https://github.com/navbytes/stackbar-plugins).
- **Authoring:** `stackbarctl` builds, renders and tests a plugin without the
  app, on macOS or Linux, and serves the same loop to agents over MCP.

Stackbar is the successor to [Vee](https://github.com/navbytes/vee) (now
archived in favor of Stackbar), for developers who want native sandboxed Swift
apps rather than scripts. The original design doc is
[Stackbar: the successor to Vee](https://claude.ai/artifact/FKTDdAHT9q76TojhZkS2K9).

## Install

Apple Silicon, macOS 26 or later:

```sh
brew install --cask navbytes/tap/stackbar
```

Or without Homebrew:

```sh
curl -fsSL https://stackbar.app/install.sh | bash
```

Both install the notarized app into /Applications and put `stackbarctl` on your
PATH. On first launch Stackbar asks which hotkey opens the palette and which
plugins to start with; to use ⌘Space, it shows you where to turn Spotlight's
shortcut off. Plugins from the store, and the ones Stackbar ships with, come prebuilt,
so you don't need Xcode. To write or change a plugin you need Xcode or the
Command Line Tools (`xcode-select --install`). The installer is
[`scripts/get-stackbar.sh`](scripts/get-stackbar.sh) (`--help` for options), or
download the zip from [Releases](https://github.com/navbytes/stackbar/releases).

To run Stackbar inside a company, with your own store, signing key and Apple
team, from a private copy that keeps merging upstream, see
[docs/self-hosting.md](docs/self-hosting.md).

## A plugin

```swift
import StackbarKit
import Foundation

@main
final class Clock: StackbarPlugin {
    static let manifest = Manifest(
        id: "dev.example.clock",
        name: "Clock",
        surfaces: [.menuBar, .panel],
        triggers: [.launch, .every(.seconds(1))]
    )

    var now = Date()
    @Stored("laps") var laps: [Date] = []      // saved by the host across restarts

    func refresh() async throws { now = Date() }

    var menuBar: ViewContent {
        Label(now.formatted(date: .omitted, time: .standard), symbol: "clock")
    }

    var panel: ViewContent {
        Text(now.formatted(date: .complete, time: .omitted)).style(.headline)
        Button("Lap", symbol: "flag") { self.laps.insert(Date(), at: 0) }
        List(laps, searchable: true) { lap in
            Row(lap.formatted(date: .omitted, time: .standard), key: "\(lap.timeIntervalSince1970)")
        }
    }

    var tools: [AgentTool] {
        AgentTool("laps", description: "How many laps were recorded") { _ in "\(self.laps.count)" }
    }
}
```

State is ordinary properties. `refresh()` runs when a trigger fires, and action
closures run when the user clicks. After each, Stackbar re-renders and sends only
the surfaces that changed. Messages are handled one at a time, so plugin code
never runs concurrently with itself and needs no locks.

`stackbarctl docs` (or [`llms.txt`](llms.txt)) is the full authoring reference:
the view vocabulary, triggers, capabilities, host services and agent tools.
It is written for coding agents, and the authoring MCP server serves it too.

## First-party plugins

These utilities live in [navbytes/stackbar-plugins](https://github.com/navbytes/stackbar-plugins)
and install and update through the store, like any other plugin there. The app
carries their signed bundles so a new Mac can install them without a network
(from the Stackbar menu or Settings). Their tests live there too; the host's
tests run small purpose-built plugins under `Tests/Fixtures/`. `Examples/` are
small plugins that each teach one idea.

| Plugin | What it does | Needs |
| --- | --- | --- |
| Clipboard History | Everything you copy, searchable, with pins, ⌘1–⌘9 to paste into the app you were in, images, ignored apps (password managers by default) and a pause. ⌘⇧V opens it. | `.clipboard` |
| Stay Awake | Keeps the Mac awake indefinitely, for a while, until a time, while an app runs, or on a weekday schedule. Lets go below a battery level or in Low Power Mode. | `.power` |
| Up Next | The meeting on now or next in the menu bar with a countdown, one-click join for Zoom, Meet, Teams, Webex and more, reminders, auto-join, calendar filters. ⌃⌥J opens it. | `.calendar` |
| Quicklinks | Links and folders you open by name: each is a command (palette, Spotlight, hotkeys, links) whose placeholders ask for input or take the clipboard, the selection or the date. Imports and exports Raycast's quicklinks. No menu-bar item. | `.openURLs(["*"])`, `.clipboard`, `.context` |
| Snippets | Text you paste by name (⌃⌥S): each snippet is a command whose placeholders fill in the clipboard, the selection, the date or what you type, with `{cursor}` placing the caret. Your clipboard comes back after the paste. Imports and exports Raycast's snippets. Keywords are kept but not expanded as you type. No menu-bar item. | `.clipboard`, `.context`, `.storage(megabytes: 16)` |
| PR Cockpit | Pull requests waiting on your review and your own, with checks, review decision and conflicts; notifies on new requests, approvals and failing checks. | GitHub token |

## What the host provides

- **Surfaces:** menu bar, panel (popover), window, desktop widget (WidgetKit,
  from snapshots), and the command palette (⌃⌥Space, or the hotkey you pick) that searches
  every plugin's commands and actions. `docs/surface-parity.md` says what each
  surface does with each view, and a test keeps it in sync with the code.
- **Commands:** a plugin's `commands` are found by name in the palette, with
  up to three inline arguments, or open a live view (a list that follows what
  you type, a detail, a form). Each can have an alias and a global hotkey
  (Settings → Commands) and a `stackbar://commands/<plugin>/<command>` link.
  A plugin can have commands and no menu-bar item at all. Commands also show
  in Spotlight (⌘Space) and in Shortcuts as "Run Stackbar Command", so they
  can be automated, scheduled or given a Quick Key; `.stackbarOnly()` keeps
  one inside Stackbar. Spotlight and Shortcuts need the Xcode build
  (`scripts/install.sh`), which extracts the App Intents metadata.
- **Services:** per-plugin storage (`@Stored`), secrets (Keychain), HTTP to
  declared hosts only (`getJSON` and `postJSON` take `auth:` from a secret, and
  an unset one shows as a standard "waiting for it" state), an OAuth broker (authorization code with PKCE, refresh,
  tokens in the Keychain), pub/sub between plugins, notifications, opening URLs
  and the clipboard. Behind their own capabilities: clipboard history and
  paste, keeping the Mac awake with battery and running apps, calendar
  events, running declared command-line tools (`Stackbar.run` and
  `Stackbar.stream`, by the path the user approved, with no shell), and the
  selected text and frontmost app. Outside the app these are simulated, so
  plugins that use them are tested on Linux too.
- **Triggers:** launch, intervals, wake from sleep, watched files, topics,
  clipboard changes. A manifest can also declare a global `hotkey` that opens
  its panel.
- **Capabilities are enforced.** A plugin can only reach the hosts, secrets and
  OAuth providers its manifest declares and the user approved. New or changed
  capabilities need approval before they apply, and the network audit shows
  which declared hosts a plugin actually used.
- **Agents:** `stackbarctl mcp` is an authoring MCP server (scaffold, build,
  render, press buttons, read logs). `stackbarctl agent` is the runtime gateway: it
  exposes every running plugin's tools to an agent through the app.
- **Distribution:** signed `.stackbarplugin` bundles (Ed25519, publisher pinned on
  first use), static plugin indexes, one-click fork into your own plugins
  folder, and "Edit with …", which opens the coding agent you pick (Claude Code,
  Codex, opencode, Cursor, pi or your own command) on a plugin. The store lists the official
  index from [navbytes/stackbar-plugins](https://github.com/navbytes/stackbar-plugins)
  first, verified against the navbytes key, hides versions that need a newer
  Stackbar or that their publisher withdrew, and updates installed plugins daily.

## Running it

To build from source, on a Mac with Xcode 26 or its Command Line Tools:

```sh
scripts/install.sh                       # signed app + widget into /Applications, stackbarctl, bundled plugins
swift run Stackbar                          # run from source; offers to install the examples
scripts/bundle.sh                        # build/Stackbar.app and a zip for distribution (no widget)
```

`install.sh` needs xcodegen and Xcode signed in to the team in `project.yml`
(59J9RQXYYP). The first run on a new Mac may need
`STACKBAR_ALLOW_PROVISIONING=1` so Xcode can register the App IDs.

Releases come from the **Release** workflow (Actions tab, or push a `v*` tag
matching `StackbarVersion.current`). It runs `bundle.sh` on the macOS runner
and attaches the zip to a GitHub release. It signs with Developer ID and
notarizes when the `APPLE_CERT_P12`, `APPLE_CERT_PASSWORD`, `APPLE_ID`,
`APPLE_TEAM_ID` and `APPLE_NOTARY_PASSWORD` secrets are set, and ad-hoc signs
otherwise. With `HOMEBREW_TAP_TOKEN` set as well, a notarized release opens a
PR on navbytes/homebrew-tap that bumps `Casks/stackbar.rb`.

**Cadence.** Stable ships at most once a week. A release between stable ones
goes out with **pre-release** ticked: it reaches people who turned on Get
beta versions, not Sparkle's stable feed or Homebrew. A stable release needs
the `app` CI job (the real app driven through the first minute and an update
from the last release) green on its commit, and its notes describe only what
that job or a person checked on a Mac; anything else waits for the next week.

Plugins live in `~/Library/Application Support/Stackbar/Plugins/*.swift`. All
plugins build in one shared workspace, so StackbarKit compiles once and each new
plugin builds in seconds. Builds are cached by content.

### stackbarctl

`stackbarctl` builds and drives plugins without the app, on macOS or Linux.

```sh
stackbarctl new MyPlugin.swift --name "My Plugin"
stackbarctl build MyPlugin.swift                     # helper path, or compiler errors mapped to your file
stackbarctl render MyPlugin.swift --surface panel --event button/Lap
stackbarctl soak MyPlugin.swift --minutes 60 --press # fails if memory grows
stackbarctl doctor                                   # toolchain, StackbarKit and data directories
stackbarctl logs -n 200                              # the host log
stackbarctl secret set GITHUB_TOKEN <value>          # or Settings → the plugin → Secrets
stackbarctl manifest MyPlugin.swift --json          # the declared manifest and its problems, for scripts
stackbarctl sign MyPlugin.swift --publisher me       # a .stackbarplugin bundle (macOS)
stackbarctl install https://example.com/index.json   # or a bundle path
```

`render` prints each surface as text with the action id next to every
control, which is what you pass to `--event`. On macOS, `render`, `run`,
`commands`, `mcp`, `agent` and `soak` sign the plugin into the same App Sandbox
the app runs it in, so a missing capability fails the same way;
`--no-sandbox` runs it unsigned. `manifest --json` prints
`{"manifest", "problems", "publishingProblems"}`: `problems` stop the host
running the plugin, and `publishingProblems` (a version that isn't `x.y.z`, no
`summary` or no `minimumStackbar`) stop `sign` and `index build`, so a store's
lint can read the real manifest instead of the source. `stackbarctl` with no
arguments lists every command.

## How it fits together

See [docs/architecture.md](docs/architecture.md) for module boundaries,
hexagonal ports, and trust invariants, and [docs/lexicon.md](docs/lexicon.md)
for the domain model and vocabulary.

| Module | What it does |
| --- | --- |
| `StackbarProtocol` | The wire contract: `ViewNode`, `Manifest`, capabilities, and the host and plugin messages (newline-delimited JSON, protocol 2). Depends on nothing. |
| `StackbarKit` | What plugins import: the DSL, `StackbarPlugin`, `@Stored`, `AgentTool`, the `Stackbar` service calls, and the runtime loop. A stray `print` goes to stderr and can't corrupt the protocol. |
| `StackbarHostCore` | Everything in the host that has no UI: building, supervising, services, capability enforcement and approvals, MCP servers, palette index, bundles and the index, the host log and the soak runner. |
| `StackbarUI` | SwiftUI renderers for every surface, shared by the app, the widget and PNG snapshots. |
| `Stackbar` | The AppKit/SwiftUI app: status items, panels, windows, palette, settings, approval sheets. |
| `StackbarWidget` | The WidgetKit extension (built through `project.yml`). |
| `stackbarctl` | The CLI above. |

Each plugin runs as its own helper process, launched as a process-group
leader. A crash or leak in one plugin can't take the host down: the supervisor
keeps the last view on screen while it restarts the helper with backoff, and
gives up after repeated crashes. Stopping a plugin also stops anything it
started.

**Limits that keep one plugin from hurting the rest:** 1200 host calls and 300
HTTP requests a minute, 32 calls in flight, 10 notifications a minute, 200 log
lines per 10 seconds, 1 MB of storage, 64 KB per bus message, 16 MB per HTTP
response, and a capped line length on the protocol.

## Tests and CI

```sh
scripts/check.sh                 # what CI runs: build, every test, and a release build of the app on a Mac
swift build && swift test        # quick loop
STACKBAR_BUILD_TESTS=1 swift test   # also compiles real plugins through PluginBuilder
scripts/generate-docs.sh         # rewrite llms.txt and the docs/surface-parity.md ledger from the code
```

Everything except the app, `StackbarUI` and the widget builds and is tested on
Linux. GitHub Actions runs the Linux job in a Swift container. The macOS job runs on GitHub's `macos-26` runner, which is free for public
repositories. `.github/scripts/changes.sh` picks the jobs from the changed files, so a site, docs or openspec change skips the Swift jobs and
only app or widget changes run the Xcode build. The `CI ok` check sums them up and is the one to require.

## Status

Stackbar ships notarized macOS 26 (Apple Silicon) builds via GitHub Releases,
Sparkle auto-updates, and Homebrew (`brew install --cask navbytes/tap/stackbar`),
backed by 39 reviewed plugins in [navbytes/stackbar-plugins](https://github.com/navbytes/stackbar-plugins).
The Linux CI job tests the protocol, SDK, host core, services, OAuth, MCP
servers, bundles and soak runner; the macOS CI job builds and exercises the
real app, WidgetKit extension, App Sandbox and upgrade path on `macos-26`.
Manual pre-release verification checklists live in
[`openspec/mac-checks.md`](openspec/mac-checks.md), and the 0.9 beta → 1.0
plan lives in [`openspec/changes/launch-phase-4`](openspec/changes/launch-phase-4).
Trying the 0.9 beta? Tell me what feels off or breaks in the
[0.9 Beta Feedback thread](https://github.com/navbytes/stackbar/discussions/245).

## License

MIT. See [LICENSE](LICENSE). Plugins you write against StackbarKit are yours to license however you like.
