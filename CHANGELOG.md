# Changelog

Each release's section is its release notes on GitHub and in the update
window. Write for people who use Stackbar, not for the code.

## 0.92.3

### Improved
- **Desktop widget rendering and layout.** Full-bleed widget backgrounds (including hero cards with glows or framed containers) now extend cleanly edge to edge without outer bezels or double padding, widget list rows use compact flush alignment so content doesn't clip at real desktop sizes, and widget preview snapshots show true button contrast.

## 0.92.2

### Improved
- **Instant plugin startup across Stackbar updates.** Store plugins now reuse compatible signed prebuilt helpers across Stackbar updates (including across recent protocol versions) instead of recompiling locally when a new release lands, and silently upgrade to exact helpers in the background once published. Macs without Xcode or Command Line Tools stay working seamlessly right after an update too.

## 0.92.1

### Added
- **Canonical plugin README command in `stackbarctl`.** Added `stackbarctl readme <README.md>` so plugin stores and the website share one parser for plugin descriptions, facts, highlights, FAQs, and release notes.

### Improved
- **Cleaner SwiftUI rendering and concurrency.** Replaced closure-typed SwiftUI environment keys with value-typed loaders to avoid unnecessary view redraws, removed global app singletons and Keychain reads during Settings rendering, and adopted Swift 6 `Synchronization.Mutex` across core host stores.

## 0.92.0

### Added
- **Window keyboard shortcuts for plugins.** Plugin windows now dispatch button keyboard shortcuts (`shortcut: "cmd+t"`, `"cmd+w"`, `"cmd+1"`–`"cmd+9"`, `"cmd+="`, `"cmd+-"`, `"cmd+0"`, `"cmd+d"`) cleanly even while an embedded terminal has keyboard focus (protocol 33).
- **Split-pane focus tracking for embedded terminals.** Embedded terminals now report focus changes (`onFocus`) when clicked and no longer fight over keyboard focus across split panes.

### Fixed
- **SwiftPM resource bundle discovery.** `PluginResources` now locates both macOS `.bundle` and Linux `.resources` bundles for multi-file folder plugins run under `swift test`.

## 0.91.0

### Added
- **Embedded interactive terminals for plugins.** Plugins approved for terminal access can now embed live interactive terminal sessions (`Terminal(...)`, protocol 32) directly inside a Stackbar window or popover, backed by a real pseudo-terminal with true color, mouse reporting, themes and custom font sizes.
- **Persistent sessions.** Terminal sessions stay alive in the background across closing and reopening popovers or windows and across tab switches, and shut down cleanly when closed or when the plugin stops.
- **Updated AI plugin instructions.** The in-app `Plugins/AGENTS.md` note and authoring guide now cover multi-file folder plugins, bundled `Resources/`, and embedded terminal views.

## 0.90.0

### Added
- **Multi-file folder plugins.** Plugins can now live in a folder with a `Plugin.swift` entry file and as many additional `.swift` files and subfolders as needed, right alongside existing single-file `.swift` plugins. Editing any file inside a plugin folder live-reloads it automatically.
- **Bundled `Resources/` for plugins.** Folder plugins can include read-only data and assets in `Resources/` (up to 1 MiB per file, 4 MiB total) and read them with `Stackbar.resource(_:)`, `Stackbar.resourceText(_:)` and `Stackbar.resourceJSON(_:from:)`. Resources are embedded into the compiled helper so plugins stay sandboxed with no filesystem permissions.
- **Signed folder bundles and CLI/MCP support.** `.stackbarplugin` format 2 signs and verifies multi-file plugins and resources, and `stackbarctl` (`new --folder`, `build`, `digest`, `sign`, `render`, `helper`) plus the MCP authoring server work with both single-file and folder plugins.

### Fixed
- **Seamless single-file to folder upgrades.** Updating a store plugin that switches from a single `.swift` file to a folder plugin (both automatic updates and manual Update / Update All in the Plugin Store) swaps the live plugin cleanly while keeping all saved data, approvals, secrets, aliases and hotkeys intact.

## 0.90.0-beta.2

### Added
- **Multi-file folder plugins.** Plugins can now live in a folder with a `Plugin.swift` entry file and as many additional `.swift` files and subfolders as needed, alongside existing single-file `.swift` plugins. Editing any file inside a plugin folder live-reloads it automatically, and upgrading a plugin from a single file to a folder preserves all settings, approvals and saved data.
- **Bundled `Resources/` for plugins.** Folder plugins can include read-only data and assets in `Resources/` (up to 1 MiB per file, 4 MiB total) and read them with `Stackbar.resource(_:)`, `Stackbar.resourceText(_:)` and `Stackbar.resourceJSON(_:from:)`. Resources are embedded into the compiled helper so plugins stay sandboxed with no filesystem permissions.
- **Folder plugin bundles and CLI/MCP support.** `.stackbarplugin` format 2 signs and verifies multi-file plugins and resources, and `stackbarctl` (`new --folder`, `build`, `digest`, `sign`, `render`, `helper`) plus the MCP authoring server work with both single-file and folder plugins.

## 0.90.0-beta.1

### Highlights
- **First pre-1.0 beta release.** Includes everything shipped through 0.42.4 — per-size desktop widgets, 39 first-party plugins in the Plugin Store, community plugin publishing, faster command palette search, unified keyboard shortcuts and low idle CPU usage.
- **Delivered on the beta channel.** Turn on **Get beta versions** in **Settings › Store & Updates** to receive beta builds ahead of 1.0. Please send any issues or feedback via **Help › Report a Problem…**.

## 0.42.4

### Fixed
- **Stackbar stays quiet when panels and windows are closed.** Menu-bar popovers, floating panels, Settings and the Plugin Store now tear down their views as soon as they close, so animated icons and live panels no longer use CPU in the background.
- **Finished timers and progress indicators stop redrawing.** Countdowns and timed progress bars now stop ticking once they reach the end, and menu-bar progress rings update once a second instead of 30 times a second.
- **More reliable keyboard shortcuts and remaps.** Key layers, text expansion and Hyper Key now share one event tap, improving recovery when macOS temporarily pauses keyboard taps.

## 0.42.3

### Fixed
- **Clipboard monitoring no longer stalls Stackbar when another app holds a slow pasteboard.** Reading clipboard changes now happens off the main thread so the palette, panels and menus stay responsive.
- **Timed-out system commands no longer hold up plugins.** Commands that cannot be stopped immediately after timing out (such as setuid tools like `ps`) now finish after the grace period instead of stalling a plugin for a minute or more.
- **Crash reporting no longer files upstream plugin errors.** Transient 5xx responses from third-party APIs that plugins talk to are no longer sent as Stackbar error reports.

## 0.42.2

### Fixed
- **Stackbar no longer quits while Settings, the Store or a plugin's window is open.** A window whose contents kept changing size, such as a list that refreshes, could get stuck re-measuring itself until macOS stopped Stackbar. These windows now keep the size you give them.
- **Plugins without a menu-bar icon, such as Dictionary, no longer crash Stackbar when their panel opens.** The floating panel hit the same re-measuring loop when its contents had wrapping text, like a long definition. The panel now fits itself to its contents after they are drawn.

## 0.42.1

### Fixed
- **Widget text shows again.** Plain text and values in desktop widgets showed as yellow boxes with a no-entry sign, and only looked right while you dragged the widget.
- **Widgets stay readable when windows cover the desktop.** In that faded mode, coloured cards turned into solid pale slabs, and the white text on them, such as World Clock's times, vanished until you dragged the widget. Cards now draw as light, see-through panels.

## 0.42.0

### Added
- **Widgets can have a layout for each size.** A plugin can now draw its small, medium and large desktop widgets differently, the way Scriptable widgets do, instead of squeezing one layout into every size. Stackbar asks plugins only for the sizes you have on your desktop. Plugin authors write `func widget(_ size: WidgetSize)`; plugins that don't keep one layout. Plugins use protocol 31.
- **Backgrounds fill the whole widget.** A widget with its own background, such as Music's album art or a colour gradient, now fills the widget edge to edge rather than sitting as a card inside a grey frame.
- **For people who run their own copy of the store:** `stackbarctl index build` can point plugin homepage links at your own repository, and the self-hosting guide covers building helpers without GitHub Actions.

### Fixed
- **Widgets now look like their previews.** Album covers, avatars and other pictures show in widgets; before, they stayed grey placeholders. Text fields, pickers and sliders draw properly, and app icons appear in rows.
- **Clocks and timers in widgets keep time.** They used to stop at the time of the last refresh until macOS redrew the widget.
- **Large widgets show more.** Lists show 3 rows in a small widget, 4 in a medium one and 9 in a large one, and content is no longer padded twice.

## 0.41.1

### Added
- **`invocation.isOpening` for plugin authors.** A view's first search now says it is the one the view opened with, so a view that acts on the text it was given (Ask AI asking the question you typed in the palette) does it once, not on every keystroke after. It lives in StackbarKit, so it works with any Stackbar.
- **`.debounce()` on view commands.** `Command(...).view(...).debounce(.milliseconds(250))` waits until typing pauses before a plugin's search runs, so a search that goes to the network sends one request per pause rather than one per letter. The first search when the view opens still runs at once. Also in StackbarKit.

### Fixed
- **Tab goes into any plugin command.** Tab only searched inside plugins whose search also answers the main search, so on a row like PR Cockpit's Search Pull Requests it handed your text to Ask AI instead. Tab on a command with its own list, form or fields now opens it, as Return does; plugins with a main-search search still get the "Search <Plugin>" chip.
- **↑ and ↓ work as soon as a plugin's list opens.** Now and then, opening a plugin's search in the palette left the keyboard with no field, so the arrows and Return did nothing until you pressed Tab. The palette now catches any key that no field takes, so the arrows, Return and typing still work, and it hands the keyboard back to the search field. When that happens, the log says what was open, so the cause can be tracked down.

## 0.41.0

### Added
- **The palette shows when a plugin is still loading.** The loading bar under the search field now stays on while a plugin fetches fresh data behind the list it shows, not only while it answers what you typed, so a list that may be out of date never looks finished.
- **`Stackbar.cached`, `Stackbar.updating` and row keywords for plugin authors.** `cached` shows what a plugin already has at once and fetches fresh in the background; `updating` turns the palette's loading bar on while your own fetch runs; `Row(...).keywords([...])` lets a searchable list match words it doesn't show, such as a tab's full address. Plugins use protocol 30.

### Fixed
- **Plugin searches open full.** Opening a plugin's search in the palette again (Browser Tabs, Docker, PR Cockpit and the like) shows the list it had last time straight away, instead of an empty palette while the plugin looks again; the fresh list replaces it when it lands. Press Return on a row before then and it runs on that same row once the fresh list is in. Every plugin gets this with the update.
- **Plugins answer clicks and Return while they search.** In a plugin's palette view, picking a row or pressing Return no longer waits for the search behind it (a slow API, a browser with many tabs) to finish, and typing a newer query or leaving the view stops the old search instead of letting it finish first. Every plugin gets this with the update; none has to change.
- **`stackbarctl render` works on installed plugins.** Run from your PATH (the installer's link), stackbarctl looked for StackbarKit in the folder Stackbar was built in instead of the copy inside the app, so building any plugin failed with "the package at '/Users/runner/work/stackbar/stackbar' cannot be accessed".
- **The log names slow plugins.** When a plugin takes a second or more to answer the palette, the log says which command it was and how long it took, and a command a plugin runs is logged only when it is slow, fails or times out. Before, every run was logged, so a plugin that checks something every few seconds filled the log within hours and pushed out the lines that mattered.
- **Typing Japanese, Chinese or Korean in the palette works.** While an input method was composing, ↑ and ↓ moved the palette's selection instead of choosing a candidate, and Tab left for Ask AI. The palette and plugins' Filter fields now leave every key to the input method until the text is confirmed.
- **Esc goes back to the row you came from.** Leaving a command with Esc used to put the palette back on its first result; it now returns to the row that opened the command, at every level.
- **A settings file Stackbar can't read is kept, not overwritten.** If a file such as plugin approvals, command aliases and hotkeys, folder grants or the installed-plugin list was damaged, or was written by a newer Stackbar before you went back to an older one, Stackbar started it empty and the next save replaced it. It is now moved aside as `<name>.corrupt-<time>` and the log says so, so what it held can be put back.

## 0.40.1

### Added
- **Plugin settings pages say what the plugin is doing.** Under the header: "Applying your change…" while a setting is being handled, the latest error in plain words with Try Again, or when it last updated. A secret the plugin actually asked for shows at the top under "Needs you"; the others it could use are no longer orange. Long settings get a filter, links to each section and sections you can fold away, for every plugin with no changes to it. Permissions are folded away, and Diagnostics shows the plugin's log with Copy Log.
- **`Stackbar.refresh()` and `Stackbar.isRefreshing` for plugin authors.** Refresh from a Try Again button without an older fetch landing over the new one, and show a spinner while a refresh runs. Both live in the kit, so they work with any Stackbar.
- **`Stackbar.redraw()` for plugin authors.** A plugin can fetch in its own task, so clicks never wait behind a slow refresh, and show the result the moment it lands. It lives in the kit, so it works with any Stackbar.

### Fixed
- **Plugins answer clicks while they fetch.** Switching a tab or pressing a button in a plugin no longer waits for its background refresh (GitHub, Jira, Linear, Docker and the like) to finish. Every plugin gets this with the update; none has to change.
- **"Needs GITHUB_TOKEN" goes away when a plugin stops needing it.** Turning on PR Cockpit's Sign in with gh left the orange dot and "Needs GITHUB_TOKEN" in place until Stackbar was relaunched. A settings change, a restart or rebuild of the plugin, or turning it off now clears it, and a secret the plugin still needs comes back on its next read.
- **The app you named comes first.** A plugin's hidden search words no longer beat an app or command with that word in its name: "chrome" opens Google Chrome, not Search Browser Tabs; "zoom" opens zoom.us; "sleep" puts the Mac to sleep; "monitor" opens Activity Monitor. A test now checks over 100 everyday queries against the store's plugins on every change.
- **Stackbar starts faster.** With the Hyper key off (the default), launch no longer stops to check the keyboard's Caps Lock mapping.
- **System Monitor's temperatures are lighter on the app.** Stackbar now keeps one connection to the Mac's temperature sensors instead of opening a new one on every reading (every few seconds while System Monitor runs).
- **Stackbar no longer grows by about 100 MB a day.** Text in the menu bar animated between readings and items slid along whenever a reading changed width; each in-between frame left its letters cached in memory for good. Nothing in the menu bar animates now, a timer there simply changes once a second, and a reading that ticks (System Monitor's CPU, say) keeps its width, so the menu bar no longer slides every few seconds.

## 0.40.0

A pre-release; everything in it is listed under 0.40.1.

## 0.39.0

### Added
- **Richer previews beside results.** Plugins can now show a real view in the palette's preview pane, not just text: coloured check lists, release steps, color swatches, status and details at a glance as you arrow through results.

- **Edit plugins with any coding agent.** Settings › Agents › Edit Plugins With picks Claude Code, Codex, opencode, Cursor, pi or your own command. Each agent starts in the plugins folder with an AGENTS.md that tells it how to build and check plugins, and Copy Agent Prompt hands the same instructions to anything else.
- **Run your organization's own copy.** A company can build Stackbar and its plugin store under its own name, signing and store address by adding config files, without changing the code (docs/self-hosting.md).

### For plugin authors
- `Row.preview(text:caption:) { … }` (protocol 29) puts a view in the preview pane, drawn display-only; `PreviewDetail` and `Metadata` give it the usual shape. At most 150 nodes; `text` stays the search text and what older hosts show.

## 0.38.0

### Added
- **Plugins can be note pads.** A plugin window can now hold a real editor: Markdown styled as you type (headings, bold, code, quotes, lists, checklists), ⌘B and ⌘I, Return continues a list, ⌘Return or a click ticks a task, and your words are saved as you go, even if you close the window mid-sentence. The new Notes plugin in the store is built on it.
- **Windows on a hotkey.** A plugin can show or hide its own window from a command, so a hotkey (or a click on its menu-bar icon) brings it up over whatever you are doing and puts it away again.
- **Search inside a plugin.** Type a plugin's name and press Tab, as in Spotlight: its name becomes a chip and what you type next searches only that plugin, with all its results. Esc, or Delete in the empty field, goes back. The bar at the bottom shows "Search <Plugin> ⇥" when Tab will do this; from any other row Tab still asks AI.

### Fixed
- **The palette highlight no longer skips rows.** After you typed, commands you had used recently could take the arrow keys and Return without lighting up, until the selection moved past them. Every row now shows when it is selected.
- **Store plugins start faster after an update.** After Stackbar updates, store plugins now wait for their prebuilt helpers instead of compiling themselves on a Mac with the developer tools. Each one starts as soon as its helper arrives.

### For plugin authors
- `TextEditor(text:document:placeholder:markdown:minHeight:focus:)` (protocol 28): the host keeps the typing and sends the whole text after a pause and on leaving. In a window it fills the window.
- `Stackbar.showWindow(keepOnTop:)`, `hideWindow()`, `toggleWindow(keepOnTop:)` need `.window` in surfaces. `keepOnTop` is a suggestion; the user's pin wins.

## 0.37.0

### Changed
- **A cleaner main search.** Like Raycast, the palette now lists commands, apps, files and sums, not every button, toggle and row on your plugins' panels. Those stay on the panel, and every plugin has an "Open <Plugin>" row to get there.
- **You choose which plugins answer as you type.** Settings › General › Main Search lists every plugin that can add results, with a switch each. Applications, Calculator and File Search are on, as are plugins that only answer text of their own shape (`ABC-123`, `#123`). Others, like Git Sync and Recent Projects, start off.
- **Aliases search one plugin.** Type a plugin's alias, a space and text (`gs stackbar`) to see only that plugin's results, even when it is off for the main search. Plugins can suggest an alias; change it or clear it in Settings. Aliases can be symbols now, like `#`.
- **Your fallbacks, your order.** Settings › General › Fallbacks picks which "Use … with" commands show and in what order (Search Google and Ask AI to start). They show when fewer than three results match. Tab still asks AI.
- Store suggestions show only when nothing you have installed matches.

### For plugin authors
- Panel affordances are no longer in the palette's main search: declare a command for anything worth reaching by keyboard. `.hiddenFromPalette()` has nothing left to do on 0.37.0.
- `Command.alias("gs")` suggests a default alias (protocol 27).
- `.rootSearch()` without `matching:` is off by default for non-core plugins; the user turns it on.

## 0.36.0

### Added
- **Tab asks AI.** With text typed in the palette, Tab hands it to the Ask AI plugin (or any fallback you pick in Settings › Command Palette).
- **Longer commands.** A plugin's run command can ask for up to ten minutes with `.timeout(_:)`, instead of 30 seconds. Script Commands uses it.
- **More folders for commands.** Settings › Terminal adds folders such as ~/.cargo/bin to where plugins and scripts find programs, after Homebrew and the system folders.
- **Hyper key.** Settings › General › Keyboard turns Caps Lock into ⌃⌥⇧⌘ for hotkeys, and Escape when tapped alone. No Karabiner needed.
- **Starter sets in Welcome.** Launcher, Developer, and Windows & Keys switch on a matching group of plugins in one click.
- **Permissions step in Welcome.** It shows whether Accessibility is allowed and asks for it in place, with a link to the Permissions page.
- **Switch guides** for Spotlight, Rectangle and Hammerspoon users, next to the Raycast one, and a "make ⌘Space open Stackbar" path in Welcome.
- **Pin apps and files to the palette.** ⌘⇧F (or ⌘K › Add to Favorites) now works on an app, a file or any other plugin result, not only commands, so your favourite apps are one Return away before you type.
- **Frequently Used.** With nothing typed, the palette lists the apps you open most from it, under Favorites.
- **Type a command's name, then the text.** `search pull requests react` or `jira ABC-123` opens the command with the text filled in, without setting up an alias first.
- Copying from any plugin now shows "Copied to Clipboard", so you know it worked.
- **Pick your terminal.** Settings › General › Terminal sets where a plugin's Open in Terminal runs: Terminal, iTerm, Warp, Ghostty, kitty or WezTerm.
- **Importing settings merges.** Your own aliases, favourites and plugin data stay, and the file wins where both have a value. Choose Replace to restore a backup as it was.
- **Settings from Terminal.** `stackbarctl settings export <file> [--only commands,preferences,…]` and `stackbarctl settings import <file>` keep two Macs, or a team, on the same setup through iCloud Drive or a dotfiles repository.
- **Private stores.** A plugin source can name its signing key (`#key=`), so its updates and withdrawals are trusted, and a token from Stackbar's secrets (`#auth=`), sent only to that store. New docs page: Run your own store.
- **Plugins can react to more of your Mac** (protocol 26): the screen locking or unlocking, the Mac going to sleep, another app coming to the front, switching between battery and adapter, headphones or another sound device, the network changing, and disks being mounted or ejected. For plugin authors: the `.lock`, `.sleep`, `.frontApp`, `.power`, `.audio`, `.network` and `.volumes` triggers.
- **`stackbarctl call <plugin> <command> [--arg name=value]`** runs a command in the running app and prints its result, for scripts, cron jobs and git hooks. It asks once like a link, unless Links May Run It Without Asking is on. The palette docs now cover `stackbar://` links.
- Two identical monitors without serial numbers are told apart by where they are arranged (left one first), not by the order macOS lists them, so window layouts saved for them come back to the right screen after a reconnect. Layouts saved before this for such a pair may need saving once more.
- Plugins that run `docker` find Docker Desktop's and OrbStack's own copy when it isn't linked into /usr/local/bin.

### Fixed
- An alias in Settings › Commands is saved when you click away, not only when you press Return.

## 0.35.1

### Fixed
- Opening a command's view from the palette puts the cursor in its search field, so the arrow keys move through the list at once instead of after pressing Tab.
- In the palette, a view with nothing to show ("No tabs open") puts its message in the middle, and a view called "Search …" no longer has a search field that says "Search Search …".
- For plugin authors: `stackbarctl render` and demo frames (`--frames`) show a held action as "Press again to …", as the app draws it, so a demo of a destructive action shows the question.

## 0.35.0

### Added
- **Stackbar asks before a plugin does something you can't undo.** Stopping a process, removing containers or clearing history now takes a second press: the first one changes the button or row to "Press again to …", shows it on screen and tells VoiceOver, and does nothing else. After 10 seconds, or if what it would do changes (three containers become four), it goes back to normal. In the palette Return twice runs it and Esc forgets it. A widget button that would ask opens the plugin's panel instead. Every plugin now asks the same way, where before each one did it a little differently.
- For plugin authors: `confirm:` on `Row.action`, `Button`, `ActionButton` and `IconButton` (`confirm: "stop web (pid 412)"`), protocol 25. On older Stackbar versions the kit asks itself. `stackbarctl soak --press` never presses these, and `stackbarctl render --event` holds the first press as the app does (`--confirm` sends at once).

### Fixed
- **Installing the command-line tool no longer freezes Stackbar.** While the password prompt was up, the menu bar, palette and every window stopped responding. Settings now waits for the prompt without holding up the rest of the app.

## 0.34.0

### Added
- **Plugins can ask for a folder, and only that folder.** A plugin can show an Open panel for a folder, and the folder you pick is the one its commands may run in. Each plugin's Settings page lists the folders you chose, with Remove. The upcoming Git Sync plugin uses this for your code folders. For plugin authors: `Stackbar.chooseFolder()` and `Stackbar.grantedFolders()`, protocol 24.
- **Commands can use your SSH agent.** A plugin with the new SSH agent permission gets `SSH_AUTH_SOCK`, so `git fetch` over SSH works with the macOS agent, 1Password or Secretive. For plugin authors: `.sshAgent`.

## 0.33.0

### Fixed
- For plugin authors: `Stackbar.open(url)` now opens the links and files a plugin declares in `.openURLs`, as `Stackbar.open(url, with:)` already did. Before, it opened only https, http, mailto, tel and meeting links, so a System Settings pane from `installedApps()` did nothing, although the guide said to open it this way.
- For plugin authors: `stackbarctl render`, `run`, `soak` and the other commands that run a plugin keep its saved values in a scratch folder, so trying a plugin no longer overwrites what the app saved. `--real-storage` uses the app's, and `STACKBAR_HOME` still moves everything.
- For plugin authors: `stackbarctl soak --press` no longer presses buttons that upgrade, update, install, stop, kill, prune, force, approve, merge, send or publish. One run on a real Mac started Homebrew's Upgrade All.

## 0.32.0

### Fixed
- **Safari shows up in Applications search.** Safari and a few other Apple apps live in a part of the system the app scan didn't look in; /Applications only holds a link to them. Any browser macOS knows about is now listed too.
- **Applications finds every app Spotlight knows**, not just the ones in a few folders: Finder, Screen Sharing and the other system apps, Xcode's Simulator and Instruments, apps nested in subfolders and apps on other drives. Helpers inside other apps, updaters and backups stay out.
- **The palette finds apps, files and sums on a new Mac's first search.** Applications, Calculator and File Search come with Stackbar and are now approved as they are installed, instead of waiting for an approval in Settings that most people never found. Their page in Settings still lists what they can do.
- **File Search finds iCloud Drive, Dropbox, OneDrive and Google Drive files.** They live in your Library folder, which File Search skipped. Their folders read as "iCloud Drive/…" and "Dropbox/…".
- **Window snaps no longer run out.** A plugin could move windows only 10 times a minute, so a busy morning of ⌃⌥← and ⌃⌥→ stopped working. It is now 120 a minute, and a snap reads only the windows of the app it moves.

### Added
- **Allow a plugin right from the palette.** Running a command of a plugin that waits for your approval now shows what it asks for in the palette: press Return to allow it and the command carries on, or Esc to go back. A hotkey or link for such a command opens the palette to ask. Before, the command failed and you had to find the plugin in Settings.
- **Hotkeys can use the arrows, Return, Tab, Escape, Delete and punctuation keys**, so a Rectangle-style keymap such as ⌃⌥← for the left half works. ⌘Tab stays the app switcher's. For plugin authors: manifest hotkeys accept these keys from 0.32.0.
- **Plugins can show a clock that keeps time on its own.** A plugin's menu bar can now show the time of day the way the macOS clock does, ticking on the minute (or the second) without waiting for the plugin, and keeping one width so the bar doesn't shift. World Clock uses it. For plugin authors: `Clock("EEE d MMM HH:mm", timeZone:)`, protocol 23.
- **Sliders can follow your finger.** A plugin can ask for a slider that updates while you drag it rather than when you let go, so World Clock's time-travel slider moves every clock as you scrub. For plugin authors: `Slider(..., live: true)`.
- **New docs:** a [Permissions](https://stackbar.app/docs/permissions/) page listing what macOS asks for and why, a Hyper key section (Karabiner-Elements works with every Stackbar hotkey), and "Coming from Spotlight" in Getting started.

### Changed
- **Agent tools are off on a new Mac** until you turn them on in Settings › Agents. A Mac that already ran Stackbar keeps its setting.

## 0.31.0

### Fixed
- **Clipboard history no longer floods the palette.** Copies (and their Copy, Pin and Delete actions) showed in the palette's results even with Clipboard's "Show matching copies in the palette's results" off, because the palette also lists what a plugin's panel can do. A plugin can now keep rows of its own data out of the palette; Clipboard 1.10.0 does.
- For plugin authors: `Row(...).hiddenFromPalette()` keeps a row out of the palette's own results while it still shows and acts in your panel (protocol 22).

## 0.30.0

### Fixed
- **A plugin dragged out of the menu bar can come back.** ⌘-dragging an item off the menu bar hid it for good: macOS remembered it, so turning "Show in menu bar" back on in Settings, or a plugin like Clipboard turning its own icon on, made an item you couldn't see. Dragging one out now turns "Show in menu bar" off for that plugin, and turning it on brings the item back.
- **Typing in the palette does less work per key.** The palette no longer re-filters and re-ranks every row several times for each keystroke, and its saved picks and usage are written in the background.
- **Copying a big screenshot no longer stutters.** Clipboard images are decoded, converted and saved off the main thread, and old ones are cleaned up gradually.
- **A slow or frozen app can't freeze Stackbar.** Menu search, window lists, the plugin context read and the cycle-windows key now talk to other apps in the background with a time limit. The cycle-windows key no longer does that work while it holds the keyboard.
- **Stackbar can no longer crash from a bad paste or sign-in request.** A plugin pasting with a negative cursor offset, or a malformed request to the sign-in page, used to quit the app.
- **A network blip while refreshing a sign-in no longer opens your browser.** Stackbar only asks you to sign in again when the service says the sign-in is no longer valid.
- **Plugins save less often and read faster.** Saved values are written about a second after a plugin's last change, as one write, and are read from memory. Nothing is lost on quit.
- **A plugin waiting on an answer that never comes recovers.** Host calls now give up after a time limit instead of freezing the plugin.
- **A plugin whose view has an invalid number still updates.** The number is shown as 0 instead of the whole update being dropped.
- **Large downloads stop at the size limit** instead of being read in full first.
- **Desktop widgets refresh more gently.** Repeated identical updates are dropped, and widgets reload at most every five seconds.
- **Global shortcuts that macOS refuses now say so** in Settings instead of looking active, and the shortcut conflict check uses your palette shortcut rather than the default.
- Fewer wakeups at idle: one shared clipboard check for all plugins, and a plugin only scans its child processes when it has some.
- Removing a plugin whose files can't all be moved to the Trash keeps it listed so you can try again. Settings import and export include plugins' latest saved values.
- A pasted item that asked to restore the clipboard no longer replaces your clipboard when Stackbar lacks Accessibility access.
- If an edited plugin fails to build, its previous copy stops instead of carrying on behind the error.

## 0.29.0

### Fixed
- **Removing a plugin removes all of it, from anywhere.** Removing a plugin from the Store window, or when its publisher withdraws it, now also clears what you approved it to do, as removing it in Settings already did. Install it again and Stackbar asks again. Deleting its data from the Store window now signs it out too.
- **The palette keeps what it learned when a plugin is replaced.** When one plugin takes over from another (like Windows from Window Layouts), what you taught the palette by picking its results now moves over with your shortcuts and pins, including rows its searches show.
- **Clear Search History takes effect at once.** A palette reopened within a minute of clearing it in Settings no longer shows the old order.
- **Stackbar links open in Stackbar.** A `stackbar://` link from the palette or a plugin is now handled by the running app directly. Before, it went out through macOS, which could hand it to another copy of Stackbar, such as an old build. Command links still ask before running a command, as before.
- A plugin installed or updated from the Store is checked once it is built: if its code asks for different permissions than its publisher signed for, the install is undone.
- For plugin authors: the authoring guide (`stackbarctl docs`, llms.txt) now lists every rate limit a plugin can run into, including the ones calls share: switching, hiding and focusing apps and pressing menu items share 120 a minute.
- For plugin authors: `stackbarctl render --event` and the authoring MCP tools now treat a command view the way the palette does. They say when a submitted form finished (where the palette closes), reopen the view with what was typed after a plugin restarts, and say when the plugin stopped instead of waiting.

## 0.28.0

### Fixed
- **Commands start the same way from everywhere.** A hotkey, typed keyword, link, Spotlight, Shortcuts and a notification button now follow one rule: a command runs once it has what it needs, and otherwise opens in the palette. Picking a command in the palette still shows its optional fields first. Text you type after a command that shows a list now goes into its search from Spotlight too, as it does in the palette, and a link can no longer run a command you switched off in Settings.
- **The Store names every permission correctly.** A plugin page showed "Opening Links" for a plugin that opens Terminal, and left Sensors, Menus, Screen Text, System Actions, Text Expansion and Adding Calendar Events out of "Asks For". Each permission now shows its own kind.
- **Shortcuts read the same everywhere.** Keycaps in ⌘K, Settings and the menu now draw modifiers in the Mac's own order (⇧⌘K). For plugin authors: a shortcut can also be written with symbols (`⌘⇧K`), and `stackbarctl render` points out a row action shortcut it can't read, like `cmd+shft+k`, which never fired.
- **⌘K shortcuts work on the palette's first screen.** A shortcut listed in ⌘K for a row on the root list, like a plugin result's, now runs straight from the list without opening ⌘K first.

## 0.27.1

### New
- **Optional crash reports.** Stackbar can now send a report to its developer when it crashes, so crashes get fixed faster. It's off until you turn it on, in the Welcome window or Settings › Privacy & Secrets. A report has where Stackbar crashed, its version, the macOS version and the Mac model, never plugin names, logs, files or your computer's name.

### Fixed
- **Palette answers keep up with your typing.** A plugin's answer in the palette, like Calculator's, sometimes showed the result for the text before your last keystroke: `(54*8)+33` showed the answer to `(54*8)+3`. The palette now redraws whenever a plugin's answer changes.
- **The Welcome window shows in full, once.** It opened as a clipped strip and came back on every launch. It now shows the whole starter list and stays closed once you close it.

## 0.27.0

### New
- **The palette learns what you pick.** Choose Slack twice after typing "s" and it comes first for "s" from then on, for apps, files and commands alike. The best match from anywhere sits at the top, initials work ("vsc" finds Visual Studio Code), and an alias you have started typing ranks first. ⌘K › Reset Ranking forgets one result, and Settings › Command Palette › Search history clears it all.
- **A plugin's hotkey can open it in the palette.** Clipboard History's ⌘⇧V opens your history in the palette, with the preview beside it and ⌘K for every action, and closes it on a second press. Its popup is still there from the menu bar icon.
- For plugin authors: `Manifest(hotkey:, hotkeyCommand:)` gives the manifest hotkey to one of the plugin's own commands (0.27.0).

### Fixed
- **The desktop widget lists your plugins.** In the downloaded app, choosing a plugin for the Stackbar widget showed an empty list, because macOS kept the widget out of the folder where Stackbar leaves each plugin's widget. Stackbar now uses a shared folder that the signed download is allowed to open. After updating, open Stackbar once so it fills the widget's list, then edit the widget and pick a plugin.
- The widget's placeholder and its "No plugin" message show Stackbar's stack symbol instead of Fluid's old drop.
- **Palette lists with a preview pane hold still.** In a list like Clipboard History, moving between a long copy and a short one no longer flips the list between half and full width: once any row has a preview, every row gets the pane.

## 0.26.0

### New
- **Notification buttons that do something.** A plugin's notification can carry buttons that run its own commands, so you can snooze a meeting reminder or start your break right from the notification. A command that needs more opens in the palette.
- **Plugins can do more for you,** each only after you allow it: add events to your calendar, open a command in your terminal app, read the text in a copied image or in a part of the screen you drag over (on your Mac, with Apple's text recognition), and show your Mac's temperatures and fan speeds. Store updates to Up Next, Pomodoro, Docker, Clipboard History, Translate and System Monitor use them.
- **Get beta versions.** Settings › Store & Updates has a switch to try new versions before everyone else. Turn it off to go back to the next regular release.
- **VoiceOver reads every button** in plugin panels, the palette and the Store, including the ones that show only an icon.
- **Community plugins in the Store.** Plugins people publish under their own name get a Community section, and their page says who wrote them with a link to their GitHub.
- For plugin authors (protocol 21): `Stackbar.pickColor()` and `Stackbar.define(_:)` (no capability; Color Picker and Dictionary in the Store use them); `NotificationAction(title, command:, arguments:)`; `Stackbar.saveCalendarEvent` and `writableCalendars` (`.calendarWrite`); `Stackbar.openInTerminal`, every word quoted by Stackbar (`.terminal`); `Stackbar.recognizeText` on a kept clipboard image (`.clipboard`) and `Stackbar.captureScreenText` (`.screenText`); `Stackbar.sensors` (`.sensors`).

## 0.25.1

### Fixed
- **Return on the palette's first result works while you type.** If a plugin was still answering your latest letters, Return could act on a result from the earlier answer that the plugin had already dropped, close the palette and do nothing. The palette now waits for the answer and runs the same result, or says it went away.
- In ⌘K, a shortcut such as ⌘⇧C now runs the action shown in the list, not something on the row behind it. ⌘⌫ clears an open command's search field too.
- Better ordering: a plugin's name no longer pushes all its rows above results whose own title matches, a whole match always ranks above a scattered one, ties keep a stable order, and an alias no longer takes over when you type another command's full name.
- **An open command survives its plugin restarting.** The list says it is reconnecting and comes back with what you typed, instead of spinning until you reopen it; a plugin that fails or is turned off says so, and its results leave the root list.
- A command that is slow to open no longer appears after you closed the palette or pressed Esc, and Esc now cancels it.
- Rows that share a title (two "Untitled" notes) can each be reached with the arrows.
- In compact mode, Return and the arrows do nothing until results show, so Return no longer runs a command you can't see.
- A command whose only arguments are pickers opens its form with Return working, and the first text field takes focus.
- Before you type, the root lists every command again, so Stackbar Settings and the Store aren't cut off. "Recent" means used in the last week, and how often you use something can lift it among similar matches but no longer above a better match.
- Two plugins whose root sections share a name are both shown, under their plugin's name; a plugin's root results are timed from when it answers, not from its start, so a slow launch doesn't hide them; Store suggestions match every word you type.

## 0.25.0

### New
- **Keys you know from Raycast in the palette.** ⌃N and ⌃J move down, ⌃P and ⌃K move up, ⌘, opens the selected plugin's settings, and ⌘⌫ clears the search.
- **Move to Applications.** Opened from Downloads or a disk image, Stackbar offers to move itself, so it can update and open at login.
- **Install the command-line tool** from Settings › General: it puts `stackbarctl` in /usr/local/bin.
- **Remove all data** in Settings › General moves Stackbar's plugins, data, caches and logs to the Trash, deletes its secrets and settings, and quits.
- For plugin authors: `Stackbar.focusWindow` brings any open window forward, and the new `.menus` capability reads the front app's menu items (`Stackbar.menuItems()`) and chooses one (`Stackbar.pressMenuItem`) (protocol 20). Switch Windows and Search Menu Items in the Store use them.
- **Merged plugins hand over cleanly.** When a plugin takes another one over (Window Layouts and Workspaces are now one plugin, Windows), your hotkeys, aliases and favourites for its commands move across, the old plugin is turned off, and its Settings page offers to uninstall it. The Store stops listing it. For plugin authors: `replaces:` in the manifest, and `Stackbar.open` takes `stackbar://store/<plugin-id>` and `stackbar://settings` links without asking for the scheme.

### Fixed
- **Typing "settings" in the palette opens Stackbar Settings.** Return used to open whatever file or System Settings pane came first. The palette now has Stackbar Settings, Commands & Hotkeys, Privacy & Secrets and Plugin Store, and typing a command's whole name or keyword puts it first. `stackbar://settings` (or `stackbar://settings/commands`) and `stackbar://store` links open them too.

## 0.24.0

### New
- **Snippets expand as you type.** Give a snippet a keyword like `;sig`, type it in any app, and Stackbar replaces it with the snippet. Stackbar watches only for the keywords you set up, never in password fields, and plugins never see what you type. Settings › Privacy & Secrets has a switch to stop it and a list of apps to skip (password managers are skipped from the start).
- For plugin authors: `Stackbar.setExpansions` and the `.textExpansion` capability (protocol 19).

## 0.23.0

### New
- **Stackbar updates itself.** It checks once a day and asks before it installs a new version. Settings › Store & Updates has Check for Updates… and a switch to stop the daily check. Stackbar's menus have Check for Updates… too.
- **The desktop widget ships in the download.** Releases are now the full build, with the widget and App Intents for Shortcuts.
- **Move to another Mac.** Settings › General exports your plugins, what they saved, aliases, hotkeys and favourites to one file, and imports it on the other Mac. Secrets and plugin permissions never go in the file. Coming from Raycast? The same place imports Raycast's snippet and quicklink exports.
- **Crash reports, if you want them.** Off unless you turn them on in the welcome window or Settings › Privacy. A report has where Stackbar crashed and the versions, never plugin names, logs or files.
- **Report a Problem…** in the Help menu opens a GitHub issue with your Stackbar and macOS versions and a health check filled in. You read it before anything is sent.

### Fixed
- Stackbar no longer crashes on first launch while showing the welcome window (0.22.0).

## 0.22.0

### New
- **Choose the palette's hotkey**, including ⌘Space. If Spotlight still holds ⌘Space, Stackbar says so and opens the setting that frees it.
- **A welcome window** on first launch: pick the hotkey and a few starter plugins, and turn on Open at Login.
- **System Commands** in the Store: lock, sleep, restart, shut down, log out, empty the Trash, toggle dark mode, hide or quit other apps, eject disks.
- **Calculator converts currencies** (daily rates) and time zones.
- Plugins can show a brief HUD (`Stackbar.hud`) and run system actions (`Stackbar.system`).
- Settings › General lists what the palette replaces Spotlight for.

## 0.21.0

### New
- Plugins can draw on more surfaces: more ways to show the same plugin in the menu bar, a panel, a window and the widget.

## 0.20.1

### Fixed
- File Search no longer crashes Stackbar.

## 0.20.0

### New
- Applications, Calculator and File Search are now plugins, installed for you. Clipboard, Quicklinks, Window Layouts and Emoji work in the palette's root search.

Earlier releases are on [GitHub Releases](https://github.com/navbytes/stackbar/releases).
