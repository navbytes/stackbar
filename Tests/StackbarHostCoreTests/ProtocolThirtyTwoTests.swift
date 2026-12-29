import XCTest
@testable import StackbarHostCore
import StackbarProtocol

/// Protocol 32: the embedded terminal node and session control calls.
final class ProtocolThirtyTwoTests: XCTestCase {
    private let terminal = ViewNode.terminal(TerminalNode(
        session: "tab-1",
        command: ["tmux", "attach"],
        workingDirectory: "~/repos",
        environment: ["EDITOR": "nvim"],
        fontSize: 14,
        theme: TerminalTheme(background: "#1A1B26", foreground: "#C0CAF5", cursor: "#7AA2F7", selection: "#33467C", palette: Array(repeating: "#15161E", count: 16)),
        minHeight: 300,
        focus: true,
        onTitle: "terminal/tab-1/title",
        onDirectory: "terminal/tab-1/directory",
        onExit: "terminal/tab-1/exit",
        onBell: "terminal/tab-1/bell"
    ))

    func testTerminalRendersAsTextAndIsHiddenInMenuBar() {
        XCTAssertEqual(TreeTextRenderer.render(terminal), "Terminal tab-1 (tmux attach in ~/repos)")
        XCTAssertEqual(TreeTextRenderer.render(.terminal(TerminalNode(session: "shell"))), "Terminal shell")
        XCTAssertEqual(terminal.actions, [
            "terminal/tab-1/title",
            "terminal/tab-1/directory",
            "terminal/tab-1/exit",
            "terminal/tab-1/bell",
        ])
        XCTAssertTrue(terminal.isBlankInMenuBar)
        XCTAssertEqual(SurfaceParity.Kind(terminal), .terminal)
        XCTAssertTrue(ViewNode.stack(axis: .vertical, children: [.text("Tabs"), terminal]).containsTerminal)
        XCTAssertFalse(ViewNode.text("Tabs").containsTerminal)
    }

    func testTerminalRoundTripsWithMinimalAndFullFields() throws {
        XCTAssertEqual(try JSONDecoder().decode(ViewNode.self, from: JSONEncoder().encode(terminal)), terminal)
        let bare = #"{"terminal":{"_0":{"session":"main"}}}"#
        guard case .terminal(let decoded) = try JSONDecoder().decode(ViewNode.self, from: Data(bare.utf8)) else {
            return XCTFail("expected terminal node")
        }
        XCTAssertEqual(decoded.session, "main")
        XCTAssertNil(decoded.command)
        XCTAssertNil(decoded.workingDirectory)
        XCTAssertNil(decoded.theme)
        XCTAssertNil(decoded.onTitle)
        XCTAssertNil(decoded.onExit)
    }

    func testTerminalSendNeedsCapabilityAndValidatesInput() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = TerminalCallRecorder()
        let services = HostServices.local(
            directory: directory,
            secrets: MemorySecretStore([:]),
            platform: .init(
                terminalSend: { pluginID, session, text in recorder.recordSend(pluginID, session, text) },
                terminalClose: { pluginID, session in recorder.recordClose(pluginID, session) }
            )
        )

        let bare = Manifest(id: "dev.test.plain", name: "Plain", surfaces: [.menuBar, .window])
        guard case .failure(let missingMessage) = await services.handle(.terminalSend(session: "s1", text: "ls\n"), for: bare) else {
            return XCTFail("terminalSend must require .terminal")
        }
        XCTAssertTrue(missingMessage.contains("terminal"), missingMessage)

        // Closing a session is allowed without .terminal so revoked plugins can clean up.
        let closedWithoutCap = await services.handle(.terminalClose(session: "s1"), for: bare)
        XCTAssertEqual(closedWithoutCap, .ok)
        XCTAssertEqual(recorder.closes.count, 1)
        XCTAssertEqual(recorder.closes.first?.pluginID, "dev.test.plain")
        XCTAssertEqual(recorder.closes.first?.session, "s1")

        let granted = Manifest(id: "dev.test.term", name: "Term", surfaces: [.menuBar, .window], capabilities: [.terminal])
        let sent = await services.handle(.terminalSend(session: "s1", text: "clear\n"), for: granted)
        XCTAssertEqual(sent, .ok)
        XCTAssertEqual(recorder.sends.count, 1)
        XCTAssertEqual(recorder.sends.first?.text, "clear\n")

        // Empty session or oversized payload are refused before consuming rate budget.
        guard case .failure = await services.handle(.terminalSend(session: "   ", text: "hi"), for: granted) else {
            return XCTFail("empty session should fail")
        }
        let oversized = String(repeating: "a", count: TerminalNode.maxSendBytes + 1)
        guard case .failure = await services.handle(.terminalSend(session: "s1", text: oversized), for: granted) else {
            return XCTFail("oversized payload should fail")
        }
        guard case .failure = await services.handle(.terminalClose(session: ""), for: granted) else {
            return XCTFail("empty session on close should fail")
        }
        XCTAssertEqual(HostCall.terminalSend(session: "s1", text: "a").requirement?.capability, .terminal)
        XCTAssertNil(HostCall.terminalClose(session: "s1").requirement)
        XCTAssertNotNil(HostCall.terminalSend(session: "s1", text: "a").budget)
        XCTAssertNil(HostCall.terminalClose(session: "s1").budget)
    }

    func testTerminalCapabilitySummaryPreservesSettingsPrefix() {
        XCTAssertTrue(Capability.terminal.summary.hasPrefix("Opens your terminal"))
        XCTAssertEqual(SettingsPresentation.Access(summary: Capability.terminal.summary), .run)
    }
}

private final class TerminalCallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _sends: [(pluginID: String, session: String, text: String)] = []
    private var _closes: [(pluginID: String, session: String)] = []

    func recordSend(_ pluginID: String, _ session: String, _ text: String) {
        lock.withLock { _sends.append((pluginID, session, text)) }
    }

    func recordClose(_ pluginID: String, _ session: String) {
        lock.withLock { _closes.append((pluginID, session)) }
    }

    var sends: [(pluginID: String, session: String, text: String)] { lock.withLock { _sends } }
    var closes: [(pluginID: String, session: String)] { lock.withLock { _closes } }
}
