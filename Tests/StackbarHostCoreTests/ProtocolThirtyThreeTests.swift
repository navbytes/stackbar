import XCTest
@testable import StackbarHostCore
import StackbarProtocol

/// Protocol 33: keyboard shortcuts on `button` / `tappable` nodes and `onFocus` on `TerminalNode`.
final class ProtocolThirtyThreeTests: XCTestCase {
    func testButtonAndTappableShortcutsCollectAndRoundTrip() throws {
        let tree = ViewNode.stack(axis: .vertical, children: [
            .stack(axis: .horizontal, children: [
                .tappable(.text("Tab 1"), action: "button/tab-1", shortcut: "cmd+1"),
                .button(title: "New", symbol: "plus", role: .primary, action: "button/new", shortcut: "cmd+t"),
                .button(title: "Close", role: .critical, action: "button/close", confirm: "close tab", shortcut: "cmd+w"),
            ]),
            .terminal(TerminalNode(session: "tab-1", focus: true, onFocus: "terminal/tab-1/focus")),
        ])

        XCTAssertEqual(tree.shortcuts.map(\.shortcut), ["cmd+1", "cmd+t", "cmd+w"])
        XCTAssertEqual(tree.shortcuts.map(\.action), ["button/tab-1", "button/new", "button/close"])
        XCTAssertTrue(tree.actions.contains("terminal/tab-1/focus"))

        let roundTrip = try JSONDecoder().decode(ViewNode.self, from: JSONEncoder().encode(tree))
        XCTAssertEqual(roundTrip, tree)

        // ActionConfirmer preserves shortcut while decorating an armed button.
        var confirmer = ActionConfirmer()
        _ = confirmer.press("button/close", surface: .window, in: tree)
        let decorated = confirmer.decorate(tree, surface: .window)
        XCTAssertEqual(decorated.shortcuts.map(\.shortcut), ["cmd+1", "cmd+t", "cmd+w"])

        let rendered = TreeTextRenderer.render(tree)
        XCTAssertTrue(rendered.contains("(cmd+t)"), rendered)
        XCTAssertTrue(rendered.contains("(cmd+w)"), rendered)
    }

    func testShortcutIsOptionalOnTheWire() throws {
        let oldButton = #"{"button":{"title":"Go","role":"primary","action":"button/Go"}}"#
        guard case .button(_, _, _, _, _, let shortcut) = try JSONDecoder().decode(ViewNode.self, from: Data(oldButton.utf8)) else {
            return XCTFail("expected button")
        }
        XCTAssertNil(shortcut)

        let oldTappable = #"{"tappable":{"_0":{"divider":{}},"action":"button/x"}}"#
        guard case .tappable(_, _, _, let tapShortcut) = try JSONDecoder().decode(ViewNode.self, from: Data(oldTappable.utf8)) else {
            return XCTFail("expected tappable")
        }
        XCTAssertNil(tapShortcut)
    }
}
