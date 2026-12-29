import XCTest
@testable import StackbarKit
import StackbarProtocol

final class TerminalKitTests: XCTestCase {
    @MainActor
    func testTerminalViewResolvesAndDispatchesCallbacks() async throws {
        let context = RenderContext()
        var lastTitle: String?
        var lastDir: String?
        var lastExit: Int?
        var rangBell = false
        var didFocus = false

        let theme = TerminalTheme(background: "#101014", foreground: "#EEEEEE", cursor: "#7AA2F7")
        let view = Terminal(
            session: "s1",
            command: ["zsh"],
            workingDirectory: "~/repos",
            fontSize: 13.5,
            theme: theme,
            focus: true,
            onTitle: { lastTitle = $0 },
            onDirectory: { lastDir = $0 },
            onExit: { lastExit = $0 },
            onBell: { rangBell = true },
            onFocus: { didFocus = true }
        )
        let nodes = view.resolve(in: context)
        guard case .terminal(let node) = nodes.first else {
            return XCTFail("expected terminal node")
        }
        XCTAssertEqual(node.session, "s1")
        XCTAssertEqual(node.command, ["zsh"])
        XCTAssertEqual(node.workingDirectory, "~/repos")
        XCTAssertEqual(node.fontSize, 13.5)
        XCTAssertEqual(node.theme, theme)
        XCTAssertEqual(node.focus, true)

        try await context.handlers[node.onTitle!]?(.text("vim main.swift"))
        try await context.handlers[node.onDirectory!]?(.text("/Users/test/repos"))
        try await context.handlers[node.onExit!]?(.number(0))
        try await context.handlers[node.onBell!]?(nil)
        try await context.handlers[node.onFocus!]?(nil)

        XCTAssertEqual(lastTitle, "vim main.swift")
        XCTAssertEqual(lastDir, "/Users/test/repos")
        XCTAssertEqual(lastExit, 0)
        XCTAssertTrue(rangBell)
        XCTAssertTrue(didFocus)
    }

    func testBundleDirectoryDiscoversMacAndLinuxSwiftPMResourceBundles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // macOS SwiftPM bundle layout: <pkg>_<target>.bundle/Contents/Resources/Resources
        let macExec = root.appendingPathComponent("Plugin_Terminal")
        let macRes = root.appendingPathComponent("stackbar-plugins_Plugin_Terminal.bundle/Contents/Resources/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: macRes, withIntermediateDirectories: true)
        XCTAssertEqual(PluginResources.bundleDirectory(for: macExec)?.standardizedFileURL, macRes.standardizedFileURL)

        // Linux SwiftPM bundle layout: <pkg>_<target>.resources/Resources
        let linuxExec = root.appendingPathComponent("Plugin_LinuxTerm")
        let linuxRes = root.appendingPathComponent("stackbar-plugins_Plugin_LinuxTerm.resources/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: linuxRes, withIntermediateDirectories: true)
        XCTAssertEqual(PluginResources.bundleDirectory(for: linuxExec)?.standardizedFileURL, linuxRes.standardizedFileURL)
    }
}
