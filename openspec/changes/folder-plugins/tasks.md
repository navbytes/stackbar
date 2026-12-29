# Tasks

## 1. Core & StackbarKit
- [x] 1.1 Add `PluginResources` and `Stackbar.resource*` APIs in `StackbarKit` (embedded symbol + SwiftPM/env fallback)
- [x] 1.2 Add `PluginSource` in `StackbarHostCore` (single-file + folder discovery, validation, canonical tree digest)

## 2. Build, Bundles, Watcher, Installer & Tooling
- [x] 2.1 Update `PluginBuilder` & `PrebuiltHelpers` for folder sources, multi-file diagnostic mapping, and `_StackbarResources.generated.swift`
- [x] 2.2 Add `PluginBundle` format 2 (`files` + `resources`), signing, verification, and atomic folder installation (`PluginInstaller` / `AppModel` single-file ↔ folder upgrades)
- [x] 2.3 Update `DirectoryWatcher`, `PluginLoader`, `PluginFork`, `PluginEditor`, `AppModel`, `SettingsView`, `AuthoringTools` (MCP), `AuthoringGuide`, and `stackbarctl`
- [x] 2.4 Add comprehensive unit & integration tests (multi-file build, diagnostic mapping, embedded resources execution, bundle v2 sign/verify/tamper/traversal, folder watcher, single-file → folder upgrade, fork)

## 3. Beta Release & `stackbar-plugins` Pilot
- [x] 3.1 Ship `0.90.0-beta.2` pre-release
- [x] 3.2 Update `stackbar-plugins` (`Package.swift`, `scripts/lint.py`, `scripts/publish.sh`, `scripts/helpers.sh`) to support folder plugins (`Plugin.swift` + sibling files + `Resources/`)
- [x] 3.3 Refactor `Developer/PRCockpit` into a clean multi-file folder plugin (`Plugin.swift` + domain/view modules) and verify `swift build`, `swift test`, `lint.py`, and `stackbarctl render`
