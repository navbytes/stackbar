# Design

## PluginSource

`PluginSource` normalizes single-file (`Foo.swift`) and folder (`Foo/Plugin.swift`)
plugins behind one `Snapshot` model:

- **Discovery:** Top-level `*.swift` regular files and top-level non-hidden
  directories containing `Plugin.swift` (or `plugin.swift`, preferring
  `Plugin.swift` on case-sensitive filesystems).
- **Collected files inside a folder:**
  - Swift sources: all `*.swift` files recursively, skipping hidden entries
    (`.git`, `.build`, `.DS_Store`), `Resources/`, and `Tests/`.
  - `main.swift` at the plugin root is rejected with a clear message (Swift
    forbids combining `main.swift` with `@main`).
  - Resources: all non-hidden files recursively under `Resources/`.
  - Limits: max 128 total files, max 1 MB per resource file, max 4 MB total
    resources per plugin. All relative paths must be normalized POSIX paths with
    no `..`, leading `/`, empty/hidden segments, or control characters.
- **Canonical `sourceDigest`:**
  - Single-file plugins: `SHA256.hex(fileBytes)` (identical to format 1).
  - Folder plugins: `SHA256.hex` of a deterministic UTF-8 index:
    `stackbartree/1\n`, followed by sorted `swift\t<path>\t<sha256>\n` and
    `resource\t<path>\t<sha256>\n` lines.

## Compilation & Embedded Resources

`PluginBuilder` still compiles every plugin inside the shared `StackbarPlugins`
SwiftPM workspace so `StackbarKit` is built once:

- All Swift files in `Snapshot.swiftFiles` are written to
  `Sources/<target>/<relativePath>`, and compiler diagnostics map back to
  `<pluginDir>/<relativePath>` (or `<file>` for single-file plugins).
- When `Snapshot.resources` is non-empty, `PluginBuilder` generates
  `_StackbarResources.generated.swift` inside `Sources/<target>/`, embedding a
  base64-encoded JSON dictionary `[String: String]` exposed via
  `@_cdecl("stackbar_plugin_resources")` (with `-Xlinker --export-dynamic` on
  Linux so `dlsym(RTLD_DEFAULT, ...)` resolves it across macOS and Linux).
- `StackbarKit`'s `PluginResources` checks:
  1. The embedded `stackbar_plugin_resources` symbol (production / `PluginBuilder`
     builds — zero disk I/O, fully App Sandbox safe).
  2. `STACKBAR_PLUGIN_RESOURCES` env var or SwiftPM's adjacent `.bundle/Resources`
     (so direct `swift build` / `swift test` in `stackbar-plugins` works
     identically).

## Bundle Format 2 & Installation

`PluginBundle` accepts both `format == 1` (single-file `source`) and
`format == 2` (`files: [String: String]`, optional `resources: [String: String]`
base64):

- `signedBytes` hashes `stackbarplugin/<format>\n<canonical manifest>\n<sourceDigest>`.
- `verify()` validates every relative path, entry file presence, resource size
  limits, recomputes `sourceDigest`, and verifies the Ed25519 signature.
- `PluginInstaller.install(_:)` stages folder bundles into a hidden sibling
  `.staging-<uuid>` directory before atomically moving into place, and cleans up
  the old file/folder when upgrading between single-file and folder formats.
- `AppModel.installUpdate` replaces the live `PluginController` when an update
  changes the plugin's on-disk path (e.g. `.swift` → folder).

## Watching, Forking, CLI & MCP

- `DirectoryWatcher` tracks top-level `.swift` files and plugin folders
  (fingerprinting all `*.swift` and `Resources/**` entries recursively).
- `PluginFork` copies folder plugins into `<Base>/` and patches `id:` / `name:`
  in the entry file.
- `PluginEditor` opens coding agents inside the plugin folder with a prompt
  pointing to `Plugin.swift` and `../AGENTS.md`.
- `stackbarctl` (`new --folder`, `build`, `manifest`, `render`, `sign`, `verify`,
  `install`, `helper build/prebuild`) and `AuthoringTools` (MCP) accept both
  single-file and folder paths.
