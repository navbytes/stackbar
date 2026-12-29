# Folder plugins and bundled resources

## Why

Stackbar's single-file `.swift` plugin model keeps small utilities effortless,
but complex plugins in `navbytes/stackbar-plugins` have already grown to
1,000–3,000+ lines in a single file (`PRCockpit.swift` is 3,064 lines;
`Emoji.swift` is 2,182 lines mostly due to an inline emoji dataset). Supporting
multi-file plugin folders with optional bundled `Resources/` lets authors and
AI coding agents build full multi-view apps cleanly while preserving Stackbar's
fast shared-workspace builds, App Sandbox isolation, and signed readable-source
distribution.

## What changes

- **Dual plugin layout (single-file + folder):** Keep single-file `*.swift`
  plugins working unchanged, and add folder plugins containing a `Plugin.swift`
  entry file (case-insensitively matching `plugin.swift`), sibling/nested
  `*.swift` files, and an optional `Resources/` folder for read-only data and
  assets.
- **Compile-time embedded resources (`StackbarKit`):** Add `Stackbar.resource(_:)`,
  `Stackbar.resourceText(_:)`, `Stackbar.resourceJSON(_:from:decoder:)`, and
  `Stackbar.resourcePaths`. `PluginBuilder` embeds `Resources/` directly into
  the compiled helper binary so plugins stay single-file sandboxed executables
  with no filesystem entitlements, while `swift test` / SwiftPM builds fall back
  to SwiftPM `.copy("Resources")` bundles or `STACKBAR_PLUGIN_RESOURCES`.
- **Bundle format 2 (`.stackbarplugin`):** Keep `format = 1` for single-file
  plugins (100% backward compatible) and add `format = 2` carrying `files`
  (`relativePath -> UTF-8 Swift source`), optional `resources` (`relativePath ->
  base64 bytes`), and a canonical tree `sourceDigest` signed with Ed25519.
- **Seamless upgrades, live reload & tooling:** Atomic folder installation
  (including single-file ↔ folder upgrades preserving `manifest.id`-keyed
  storage, approvals, and settings), recursive live-reload watching, folder
  forking, editor/agent support, `stackbarctl` CLI, MCP authoring tools, and
  `stackbar-plugins` tooling + `PRCockpit` multi-file pilot refactor.

## Out of scope

- Arbitrary third-party SwiftPM dependencies (`Package.swift` per plugin):
  excluded deliberately to preserve 1–3s shared-workspace builds, offline
  compilation, and auditable signed source.
