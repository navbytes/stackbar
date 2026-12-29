# Tasks: Embedded Terminal

- [x] Bump `StackbarProtocolVersion.current` to `32` and add `ViewNode.terminal(TerminalNode)`, `TerminalTheme`, `ViewNode.containsTerminal`, and `HostCall.terminalSend` / `terminalClose` in `StackbarProtocol`.
- [x] Add `Terminal` view and `Stackbar.terminalSend` / `Stackbar.terminalClose` in `StackbarKit`.
- [x] Wire `HostServices`, `SandboxEntitlements`, `SurfaceParity`, `docs/surface-parity.md`, `TreeTextRenderer`, `AuthoringGuide`, `llms.txt`, and `AgentNotes` in `StackbarHostCore`.
- [x] Add `TerminalRenderer` environment entry, `SnapshotTerminal`, and `NodeView` / `MenuBarView` handling in `StackbarUI`.
- [x] Pin `SwiftTerm` `v1.99.6` in `project.yml`, document in `docs/dependencies.md`, and implement `TerminalSessionManager` + `TerminalHostView` + lifecycle wiring in `Sources/Stackbar`.
- [x] Add unit tests (`ProtocolThirtyTwoTests`, `StackbarKitTests`, `SurfaceParityTests`) and verify `swift build && swift test`, `cd site && npm test`, and `xcodegen generate && xcodebuild`.
- [ ] Release `v0.91.0` and build & publish the flagship `Developer/Terminal` folder plugin in `navbytes/stackbar-plugins`.
