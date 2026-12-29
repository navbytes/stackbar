# Stackbar — notes for AI sessions

Stackbar is a native macOS menu-bar host for live plugins written in Swift. It is
a separate app from Vee (navbytes/vee) and shares no code with it yet.
`README.md` explains the architecture.

**Planned work lives in `openspec/`.** A change with a directory under
`openspec/changes/` has its proposal, design and tasks there. Those are the
authority, so keep `tasks.md` ticked as you go.

**Writing a plugin?** Start with one `.swift` file, or use a folder plugin
(`Plugin.swift` + additional `.swift` files + optional `Resources/`) for
larger apps. Both import `StackbarKit`. Use `stackbarctl build`, `render`, and
`render --event <id>` (with either the `.swift` file or plugin folder) to check
it without the app.

Run this check before you call a change done:

```sh
swift build && swift test
```

The `Stackbar` app target only compiles on macOS. On Linux everything else builds
and is tested, and the macOS CI job covers the app.
