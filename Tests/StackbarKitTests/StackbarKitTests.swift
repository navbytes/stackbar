import Foundation
import XCTest
@testable import StackbarKit

/// Collects what a runtime sends, from any thread.
final class Outbox: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [PluginMessage] = []

    var send: PluginRuntime.Send { { message in self.lock.withLock { self.messages.append(message) } } }

    func take() -> [PluginMessage] {
        lock.withLock {
            defer { messages.removeAll() }
            return messages
        }
    }
}

struct Boom: Error {}

@MainActor
final class Counter: StackbarPlugin {
    static let manifest = Manifest(id: "test.counter", name: "Counter", surfaces: [.menuBar, .panel])

    var count = 0
    var refreshes = 0
    var shouldFail = false
    var enabled = false
    var items = ["a", "b"]

    func refresh() async throws {
        if shouldFail { throw Boom() }
        refreshes += 1
    }

    var menuBar: ViewContent {
        Label("\(count)", symbol: "number")
    }

    var panel: ViewContent {
        Text("Count").style(.headline)
        Button("Add") { self.count += 1 }
        Toggle("Enabled", isOn: enabled) { self.enabled = $0 }
        if count > 2 {
            Text("big").role(.warning)
        }
        List(items) { item in
            Row(item, key: "item-\(item)").badge("new").action("Remove") { self.items.removeAll { $0 == item } }
        }
    }
}

@MainActor
final class StackbarKitTests: XCTestCase {
    func testDSLResolvesToTheExpectedTree() {
        let plugin = Counter()
        let context = RenderContext()
        let nodes = plugin.panel.resolve(in: context)
        XCTAssertEqual(nodes.count, 4)
        XCTAssertEqual(nodes[0], .text("Count", style: .headline, role: .primary))
        XCTAssertEqual(nodes[1], .button(title: "Add", symbol: nil, role: .primary, action: "button/Add"))
        XCTAssertEqual(nodes[2], .toggle(title: "Enabled", isOn: false, action: "toggle/Enabled"))
        guard case .list(false, let rows) = nodes[3] else { return XCTFail("expected a list") }
        XCTAssertEqual(rows, [
            .row(RowNode(key: "item-a", title: "a", accessories: [.badge("new", role: .secondary)], actions: [ActionRef(id: "row/item-a/Remove", title: "Remove")])),
            .row(RowNode(key: "item-b", title: "b", accessories: [.badge("new", role: .secondary)], actions: [ActionRef(id: "row/item-b/Remove", title: "Remove")])),
        ])
        XCTAssertEqual(Set(context.handlers.keys), ["button/Add", "toggle/Enabled", "row/item-a/Remove", "row/item-b/Remove"])
    }

    func testDuplicateActionNamesGetSuffixesInsteadOfReplacingHandlers() {
        let context = RenderContext()
        let first = context.register("button/Go") { _ in }
        let second = context.register("button/Go") { _ in }
        XCTAssertEqual(first, "button/Go")
        XCTAssertEqual(second, "button/Go#2")
    }

    func testHelloAnswersReadyThenRendersOnlyOfferedSurfaces() async {
        let outbox = Outbox()
        let runtime = PluginRuntime(plugin: Counter(), send: outbox.send)
        await runtime.handle(.hello(protocolVersion: 1, surfaces: [.menuBar]))
        XCTAssertEqual(outbox.take(), [
            .ready(protocolVersion: StackbarProtocolVersion.current),
            .render(surface: .menuBar, root: .label("0", symbol: "number", role: .primary)),
            .settled,
        ])
    }

    func testEventsRunHandlersAndOnlyChangedSurfacesAreResent() async throws {
        let outbox = Outbox()
        let plugin = Counter()
        let runtime = PluginRuntime(plugin: plugin, send: outbox.send)
        await runtime.handle(.hello(protocolVersion: 1, surfaces: [.menuBar, .panel]))
        _ = outbox.take()

        await runtime.handle(.trigger(reason: .interval))

        await runtime.waitForRefreshes()
        XCTAssertEqual(plugin.refreshes, 1)
        XCTAssertEqual(outbox.take(), [.settled], "an unchanged render is not sent again")

        await runtime.handle(.event(action: "button/Add", value: nil))
        XCTAssertEqual(plugin.count, 1)
        let sent = outbox.take()
        XCTAssertEqual(sent.count, 2, "the panel did not change, so only the menu bar is resent")
        XCTAssertEqual(sent.first, .render(surface: .menuBar, root: .label("1", symbol: "number", role: .primary)))

        await runtime.handle(.event(action: "toggle/Enabled", value: .bool(true)))
        XCTAssertTrue(plugin.enabled)
        await runtime.handle(.event(action: "row/item-a/Remove", value: nil))
        XCTAssertEqual(plugin.items, ["b"])
    }

    func testRedrawSendsWhatAPluginsOwnTaskChanged() async {
        let outbox = Outbox()
        let plugin = Counter()
        let runtime = PluginRuntime(plugin: plugin, send: outbox.send)
        plugin.count = 5
        Stackbar.redraw()
        XCTAssertEqual(outbox.take(), [], "nothing is drawn before hello")
        await runtime.handle(.hello(protocolVersion: 1, surfaces: [.menuBar]))
        _ = outbox.take()

        plugin.count = 6
        Stackbar.redraw()
        XCTAssertEqual(outbox.take(), [.render(surface: .menuBar, root: .label("6", symbol: "number", role: .primary))])
        Stackbar.redraw()
        XCTAssertEqual(outbox.take(), [], "an unchanged surface is not sent again")
    }

        func testFailuresAreLoggedNotFatal() async {
        let outbox = Outbox()
        let plugin = Counter()
        let runtime = PluginRuntime(plugin: plugin, send: outbox.send)
        await runtime.handle(.hello(protocolVersion: 1, surfaces: [.menuBar]))
        _ = outbox.take()

        plugin.shouldFail = true
        let afterTrigger = await runtime.handle(.trigger(reason: .manual))
        await runtime.waitForRefreshes()
        XCTAssertTrue(afterTrigger)
        guard case .log(.error, let message) = outbox.take().first else { return XCTFail("expected an error log") }
        XCTAssertTrue(message.contains("refresh failed"))

        let afterEvent = await runtime.handle(.event(action: "button/Missing", value: nil))
        XCTAssertTrue(afterEvent)
        XCTAssertEqual(outbox.take(), [.log(level: .warning, message: "no handler for action button/Missing"), .settled])
    }

    func testVisibilityResendsTheSurfaceAndShutdownStops() async {
        let outbox = Outbox()
        let runtime = PluginRuntime(plugin: Counter(), send: outbox.send)
        await runtime.handle(.hello(protocolVersion: 1, surfaces: [.menuBar]))
        _ = outbox.take()
        await runtime.handle(.visibility(surface: .menuBar, visible: true))
        XCTAssertEqual(outbox.take().count, 2)
        let keepGoing = await runtime.handle(.shutdown)
        XCTAssertFalse(keepGoing)
    }

    func testNewVocabularyResolvesAndRoutesValues() async {
        final class Inputs: StackbarPlugin {
            static let manifest = Manifest(id: "test.inputs", name: "Inputs", surfaces: [.panel])
            var query = ""
            var choice: String? = "a"
            var volume = 0.5
            var panel: ViewContent {
                LabeledContent("Build", value: "green").role(.success)
                Chart("Load", values: [1, 3, .infinity], kind: .bar)
                TextField("Search", text: query) { self.query = $0 }
                Picker("Mode", options: ["a", "b"], selection: choice) { self.choice = $0 }
                Slider("Volume", value: volume, in: 0...1) { self.volume = $0 }
                Link("Docs", url: "https://example.com")
                ContentUnavailableView("Nothing", symbol: "tray", message: "All clear")
            }
            required init() {}
        }
        let outbox = Outbox()
        let plugin = Inputs()
        let runtime = PluginRuntime(plugin: plugin, send: outbox.send)
        await runtime.handle(.hello(protocolVersion: 2, surfaces: [.panel]))
        guard case .render(.panel, .stack(.vertical, _, _, let nodes)) = outbox.take()[1] else { return XCTFail("expected a panel stack") }
        XCTAssertEqual(nodes[0], .labeled(label: "Build", value: "green", role: .success))
        XCTAssertEqual(nodes[1], .chart(values: [1, 3, 0], kind: .bar, label: "Load", role: .accent), "non-finite values become 0")
        XCTAssertEqual(nodes[5], .link(title: "Docs", url: "https://example.com"))
        XCTAssertEqual(ViewNode.stack(axis: .vertical, children: nodes).actions, ["field/Search", "picker/Mode", "slider/Volume"])

        await runtime.handle(.event(action: "field/Search", value: .text("stackbar")))
        await runtime.handle(.event(action: "picker/Mode", value: .text("b")))
        await runtime.handle(.event(action: "picker/Mode", value: .text("not an option")))
        await runtime.handle(.event(action: "slider/Volume", value: .number(7)))
        XCTAssertEqual(plugin.query, "stackbar")
        XCTAssertEqual(plugin.choice, "b")
        XCTAssertEqual(plugin.volume, 1, "slider values are clamped to the range")
    }

    func testStoredValuesComeFromHelloAndWritesGoToTheHost() async {
        final class Saver: StackbarPlugin {
            static let manifest = Manifest(id: "test.saver", name: "Saver", surfaces: [.menuBar])
            @Stored("count") var count = 0
            var menuBar: ViewContent { Button("Bump") { self.count += 1 } }
            required init() {}
        }
        let outbox = Outbox()
        HostClient.shared.configure(send: outbox.send)
        let runtime = PluginRuntime(plugin: Saver(), send: outbox.send)
        await runtime.handle(.hello(protocolVersion: 2, surfaces: [.menuBar], storage: ["count": "41"]))
        _ = outbox.take()
        await runtime.handle(.event(action: "button/Bump", value: nil))
        let sent = outbox.take()
        guard case .request(let id, .storageSet("count", "42")) = sent.first else { return XCTFail("expected a storage write, got \(sent)") }
        XCTAssertEqual(Stackbar.storage.value("count", as: Int.self), 42)
        XCTAssertTrue(HostClient.shared.resolve(id: id, result: .ok))
    }

    @MainActor
    func testStoredReadsReuseTheDecodedValueUntilTheKeyChanges() {
        let storage = PluginStorage()
        storage.isScratch = true
        storage.load(["list": "[1,2,3]"])
        XCTAssertEqual(storage.value("list", as: [Int].self), [1, 2, 3])
        XCTAssertEqual(storage.value("list", as: [Int].self), [1, 2, 3])
        // Another type at the same key decodes on its own.
        XCTAssertEqual(storage.value("list", as: [Double].self), [1, 2, 3])
        XCTAssertNil(storage.value("list", as: String.self))
        storage.set("list", [4])
        XCTAssertEqual(storage.value("list", as: [Int].self), [4])
        storage.remove("list")
        XCTAssertNil(storage.value("list", as: [Int].self))
        storage.load(["list": "[5]"])
        XCTAssertEqual(storage.value("list", as: [Int].self), [5])
    }

    func testHostCallsResolveOutOfBandAndToolsAreListed() async {
        final class Caller: StackbarPlugin {
            static let manifest = Manifest(id: "test.caller", name: "Caller", surfaces: [.menuBar])
            var secret: String?
            var menuBar: ViewContent { Text(secret ?? "none") }
            var tools: [AgentTool] {
                AgentTool("greet", description: "Says hi", parameters: [ToolParameter("name")]) { arguments in "hi \(arguments.string("name") ?? "")" }
            }
            func refresh() async throws { secret = try await Stackbar.secret("S") }
            required init() {}
        }
        let outbox = Outbox()
        HostClient.shared.configure(send: outbox.send)
        let runtime = PluginRuntime(plugin: Caller(), send: outbox.send)
        await runtime.handle(.hello(protocolVersion: 2, surfaces: [.menuBar]))
        XCTAssertEqual(outbox.take().filter { if case .tools = $0 { return true } else { return false } }, [.tools([ToolSpec(name: "greet", description: "Says hi", parameters: [ToolParameter("name")])])])

        // The refresh awaits the host; the answer arrives from another thread.
        let refresh = Task { await runtime.handle(.trigger(reason: .manual)) }
        var request: Int?
        for _ in 0..<200 where request == nil {
            try? await Task.sleep(for: .milliseconds(5))
            for case .request(let id, .secret("S")) in outbox.take() { request = id }
        }
        guard let request else { return XCTFail("no secret request") }
        HostClient.shared.resolve(id: request, result: .value("shh"))
        _ = await refresh.value
        await runtime.waitForRefreshes()
        XCTAssertTrue(outbox.take().contains(.render(surface: .menuBar, root: .text("shh", style: .body, role: .primary))))

        await runtime.handle(.callTool(id: 9, name: "greet", arguments: ["name": .text("Naveen")]))
        XCTAssertTrue(outbox.take().contains(.toolResult(id: 9, text: "hi Naveen", isError: false)))
    }
}

final class MailboxTests: XCTestCase {
    func testRepeatedTriggersAndVisibilityFoldWhileClicksQueue() async {
        let mailbox = Mailbox()
        mailbox.push(.trigger(reason: .manual))
        mailbox.push(.event(action: "button/A", value: nil))
        mailbox.push(.trigger(reason: .manual))
        mailbox.push(.trigger(reason: .wake))
        mailbox.push(.visibility(surface: .panel, visible: false))
        mailbox.push(.visibility(surface: .panel, visible: true))
        mailbox.push(.event(action: "button/A", value: nil))
        XCTAssertEqual(mailbox.count, 5)

        var got: [(HostMessage, Int)] = []
        mailbox.finish()
        while let entry = await mailbox.next() { got.append((entry.message, entry.absorbed)) }
        XCTAssertEqual(got.map(\.0), [
            .event(action: "button/A", value: nil),
            .trigger(reason: .manual),
            .trigger(reason: .wake),
            .visibility(surface: .panel, visible: true),
            .event(action: "button/A", value: nil),
        ], "clicks keep their order and count; a folded trigger runs after the click queued before it; the newest visibility wins")
        XCTAssertEqual(got.map(\.1), [0, 1, 0, 1, 0], "each folded message is still owed a settled")
        XCTAssertEqual(got.map(\.1).reduce(0, +) + got.count, 7)
    }

    @MainActor
    func testSameTitledHandlersGetSuffixesInOrder() {
        let context = RenderContext()
        let ids = (0..<5).map { _ in context.register("button/", { _ in }) }
        XCTAssertEqual(ids, ["button/", "button/#2", "button/#3", "button/#4", "button/#5"].map { ActionID($0) })
        // An id taken directly is still skipped.
        _ = context.register("x#2", { _ in })
        XCTAssertEqual([context.register("x", { _ in }), context.register("x", { _ in })], [ActionID("x"), ActionID("x#3")])
    }

    func testAWaitingReaderGetsTheNextMessageAndNilAtTheEnd() async {
        let mailbox = Mailbox()
        async let first = mailbox.next()
        try? await Task.sleep(for: .milliseconds(50))
        mailbox.push(.shutdown)
        let entry = await first
        XCTAssertEqual(entry?.message, .shutdown)
        mailbox.finish()
        let end = await mailbox.next()
        XCTAssertNil(end)
    }
}

@MainActor
final class Pruner: StackbarPlugin {
    static let manifest = Manifest(id: "test.pruner", name: "Pruner", surfaces: [.panel])
    var pruned = 0
    var stopped: [String] = []

    var panel: ViewContent {
        Button("Prune", role: .critical, confirm: "remove \(3 - pruned) containers") { self.pruned += 1 }
        Row("web", key: "web")
            .action("Open") {}
            .action("Stop", role: .critical, confirm: "stop web") { self.stopped.append("web") }
        ActionButton("Reset", key: "reset", confirm: .none) {}
    }
}

/// Protocol 25: `confirm:` on actions, and the kit asking on older hosts.
@MainActor
final class ConfirmKitTests: XCTestCase {
    override func setUp() async throws {
        KitConfirmer.shared.reset()
        Stackbar.hostProtocol = nil
    }

    func testConfirmGoesOnTheWire() async {
        let nodes = Pruner().panel.resolve(in: RenderContext())
        XCTAssertEqual(nodes[0], .button(title: "Prune", role: .critical, action: "button/Prune", confirm: "remove 3 containers"))
        guard case .row(let row) = nodes[1] else { return XCTFail("a row") }
        XCTAssertEqual(row.actions.map(\.confirm), [nil, "stop web"])
        guard case .tappable(_, _, let confirm, _) = nodes[2] else { return XCTFail("a tappable") }
        XCTAssertNil(confirm, "`.none` says no on purpose")
        XCTAssertEqual(Confirm("  "), .none)
        XCTAssertEqual(Confirm(String(repeating: "x", count: 200)).text?.count, Confirm.maxLength)
    }

    func testANewHostAsksSoTheKitSendsEveryPressThrough() async {
        let plugin = Pruner()
        let runtime = PluginRuntime(plugin: plugin, send: Outbox().send)
        await runtime.handle(.hello(protocolVersion: StackbarProtocolVersion.current, surfaces: [.panel]))
        await runtime.handle(.event(action: "button/Prune", value: nil))
        XCTAssertEqual(plugin.pruned, 1, "the host already held the first press")
    }

    func testAnOldHostDoesntAskSoTheKitHoldsTheFirstPress() async {
        let plugin = Pruner()
        let runtime = PluginRuntime(plugin: plugin, send: Outbox().send)
        await runtime.handle(.hello(protocolVersion: 24, surfaces: [.panel]))
        await runtime.handle(.event(action: "row/web/Stop", value: nil))
        XCTAssertEqual(plugin.stopped, [], "held")
        await runtime.handle(.event(action: "button/Prune", value: nil))
        await runtime.handle(.event(action: "row/web/Stop", value: nil))
        XCTAssertEqual(plugin.stopped, [], "another press in between starts over")
        await runtime.handle(.event(action: "row/web/Stop", value: nil))
        XCTAssertEqual(plugin.stopped, ["web"])
        XCTAssertEqual(plugin.pruned, 0)
        await runtime.handle(.hello(protocolVersion: StackbarProtocolVersion.current, surfaces: [.panel]))
    }

    func testAConfirmableIdThatNeededASuffixIsLoggedOnce() async {
        let outbox = Outbox()
        let runtime = PluginRuntime(plugin: Twins(), send: outbox.send)
        await runtime.handle(.hello(protocolVersion: StackbarProtocolVersion.current, surfaces: [.panel]))
        await runtime.handle(.trigger(reason: .manual))
        await runtime.waitForRefreshes()
        let warnings = outbox.take().filter { if case .log(.warning, _) = $0 { return true } else { return false } }
        XCTAssertEqual(warnings.count, 1)
    }
}

@MainActor
final class Twins: StackbarPlugin {
    static let manifest = Manifest(id: "test.twins", name: "Twins", surfaces: [.panel])
    var tick = 0
    func refresh() async throws { tick += 1 }
    var panel: ViewContent {
        Text("\(tick)")
        Row("a", key: "same").action("Delete", confirm: "delete a") {}
        Row("b", key: "same").action("Delete", confirm: "delete b") {}
    }
}
