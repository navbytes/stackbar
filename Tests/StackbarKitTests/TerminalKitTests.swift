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
            onBell: { rangBell = true }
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

        XCTAssertEqual(lastTitle, "vim main.swift")
        XCTAssertEqual(lastDir, "/Users/test/repos")
        XCTAssertEqual(lastExit, 0)
        XCTAssertTrue(rangBell)
    }
}
