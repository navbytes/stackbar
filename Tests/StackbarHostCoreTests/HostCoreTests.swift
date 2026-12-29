import Foundation
import XCTest
@testable import StackbarHostCore
import StackbarProtocol

final class BackoffPolicyTests: XCTestCase {
    func testDelaysGrowThenGiveUp() {
        let policy = BackoffPolicy(initialDelay: 1, multiplier: 2, maxDelay: 5, maxConsecutiveFailures: 4)
        XCTAssertNil(policy.delay(afterFailures: 0))
        XCTAssertEqual(policy.delay(afterFailures: 1), 1)
        XCTAssertEqual(policy.delay(afterFailures: 2), 2)
        XCTAssertEqual(policy.delay(afterFailures: 3), 4)
        XCTAssertEqual(policy.delay(afterFailures: 4), 5, "capped at maxDelay")
        XCTAssertNil(policy.delay(afterFailures: 5), "gives up after maxConsecutiveFailures")
    }
}

final class SandboxEntitlementsTests: XCTestCase {
    func testCapabilitiesMapToEntitlements() throws {
        let quiet = Manifest(id: "a.quiet", name: "Quiet")
        XCTAssertEqual(SandboxEntitlements.entitlements(for: quiet), ["com.apple.security.app-sandbox": true])
        XCTAssertEqual(SandboxEntitlements.summary(for: quiet), ["No network, files, commands, secrets, clipboard, power or calendar."])

        let busy = Manifest(id: "a.busy", name: "Busy", capabilities: [.network("api.github.com"), .files(paths: ["~/Notes"]), .secret(name: "TOKEN")])
        XCTAssertEqual(SandboxEntitlements.entitlements(for: busy), [
            "com.apple.security.app-sandbox": true,
            "com.apple.security.network.client": true,
        ])
        let plist = try SandboxEntitlements.propertyList(for: busy)
        let decoded = try XCTUnwrap(try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
        XCTAssertEqual(decoded["com.apple.security.app-sandbox"] as? Bool, true)
        XCTAssertEqual(decoded["com.apple.security.temporary-exception.files.home-relative-path.read-write"] as? [String], ["/Notes/"])

        let files = Manifest(id: "a.files", name: "Files", capabilities: [.files(paths: ["~/Notes", "~/todo.txt", "/opt/data/", "relative"])])
        let exceptions = SandboxEntitlements.fileExceptions(for: files) { $0.hasSuffix(".txt") }
        XCTAssertEqual(exceptions.homeRelative, ["/Notes/", "/todo.txt"])
        XCTAssertEqual(exceptions.absolute, ["/opt/data/"])
        XCTAssertEqual(SandboxEntitlements.summary(for: busy).first, "Connects to api.github.com")
    }
}

final class TreeTextRendererTests: XCTestCase {
    func testRendersControlsWithTheirActionIDs() {
        let tree = ViewNode.stack(axis: .vertical, children: [
            .text("Clock", style: .title),
            .progress(value: 0.5, label: "Day"),
            .toggle(title: "24h", isOn: true, action: "toggle/24h"),
            .list(searchable: true, children: [
                .row(RowNode(key: "1", title: "Fix bug", subtitle: "vee #1", accessories: [.badge("Ready", role: .success)], actions: [ActionRef(id: "row/1/Open", title: "Open", shortcut: "cmd+return")])),
            ]),
            .button(title: "Clear", role: .critical, action: "button/Clear"),
        ])
        XCTAssertEqual(TreeTextRenderer.render(tree), """
        # Clock
        Day [#####.....] 50%
        [x] 24h  {toggle/24h}
        List (searchable)
          * Fix bug - vee #1  [Ready] (success)  <Open (cmd+return)  {row/1/Open}>
        (Clear) (critical)  {button/Clear}
        """)
    }
}

final class PluginBuilderTests: XCTestCase {
    func testParsesCompilerDiagnostics() {
        let log = """
        Building for production...
        /tmp/x/Sources/Plugin/Plugin.swift:12:9: error: cannot find 'foo' in scope
        /tmp/x/Sources/Plugin/Plugin.swift:12:9: error: cannot find 'foo' in scope
        /tmp/x/Sources/Plugin/Plugin.swift:3:1: warning: unused variable 'x'
        error: fatalError
        """
        let diagnostics = PluginBuilder.parseDiagnostics(log)
        XCTAssertEqual(diagnostics, [
            BuildDiagnostic(file: "/tmp/x/Sources/Plugin/Plugin.swift", line: 12, column: 9, severity: .error, message: "cannot find 'foo' in scope"),
            BuildDiagnostic(file: "/tmp/x/Sources/Plugin/Plugin.swift", line: 3, column: 1, severity: .warning, message: "unused variable 'x'"),
        ])
    }

    func testCacheKeysAndNames() throws {
        XCTAssertEqual(PluginBuilder.cacheKey(Data("a".utf8)), PluginBuilder.cacheKey(Data("a".utf8)))
        XCTAssertNotEqual(PluginBuilder.cacheKey(Data("a".utf8)), PluginBuilder.cacheKey(Data("b".utf8)))
        XCTAssertEqual(PluginBuilder.sanitizedName("my plugin.v2"), "my-plugin-v2")
        let manifest = PluginBuilder.manifest(stackbarPackage: URL(fileURLWithPath: "/src/Stackbar"), targets: ["Clock_ab"])
        XCTAssertTrue(manifest.contains(#".package(path: "/src/Stackbar")"#))
        XCTAssertTrue(manifest.contains(#".executableTarget(name: "Clock_ab", dependencies: [.product(name: "StackbarKit", package: "stackbar")], path: "Sources/Clock_ab", linkerSettings: [.unsafeFlags(["-Xlinker", "--export-dynamic"], .when(platforms: [.linux]))])"#), manifest)
        let linked = PluginBuilder.manifest(stackbarPackage: URL(fileURLWithPath: "/src/Stackbar"), targets: ["Clock_ab"], infoPlist: URL(fileURLWithPath: "/w/Info.plist"))
        XCTAssertTrue(linked.contains(#"path: "Sources/Clock_ab", linkerSettings: [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", "/w/Info.plist"], .when(platforms: [.macOS])), .unsafeFlags(["-Xlinker", "--export-dynamic"], .when(platforms: [.linux]))]),"#), linked)

        // The id is written over the placeholder without changing the size.
        let binary = Data("head".utf8) + Data(PluginBuilder.placeholderInfoPlist.utf8) + Data("tail".utf8)
        let stamped = try PluginBuilder.stampBundleID("io.navbytes.stackbar.clock", into: binary)
        XCTAssertEqual(stamped.count, binary.count)
        let plist = String(decoding: stamped.dropFirst(4).dropLast(4), as: UTF8.self)
        let parsed = try PropertyListSerialization.propertyList(from: Data(plist.utf8), format: nil) as? [String: String]
        XCTAssertEqual(parsed?["CFBundleIdentifier"], "io.navbytes.stackbar.clock")
        XCTAssertThrowsError(try PluginBuilder.stampBundleID("io.navbytes.stackbar.clock", into: Data("no plist".utf8)))
        XCTAssertEqual(PluginBuilder.targetName("my plugin", key: "1f"), "myplugin_1f")
        XCTAssertEqual(PluginBuilder.targetName("3d", key: "1f"), "Plugin3d_1f")
    }

    /// Compiles real plugins with SwiftPM. Slow (it builds StackbarKit), so it
    /// runs only when STACKBAR_BUILD_TESTS=1.
    func testBuildsAPluginAndMapsErrorsBackToItsSource() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["STACKBAR_BUILD_TESTS"] == "1", "set STACKBAR_BUILD_TESTS=1 to compile plugins")
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("stackbar-build-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let builder = PluginBuilder(stackbarPackage: package, cacheRoot: work.appendingPathComponent("cache"), configuration: "debug")

        let good = work.appendingPathComponent("Hello.swift")
        try """
        import StackbarKit
        @main final class Hello: StackbarPlugin {
            static let manifest = Manifest(id: "test.hello", name: "Hello")
            var menuBar: ViewContent { Text("hello") }
        }
        """.write(to: good, atomically: true, encoding: .utf8)
        let first = try builder.build(source: good)
        XCTAssertFalse(first.cached)
        XCTAssertEqual(try PluginProcess.readManifest(executable: first.binary).id, "test.hello")
        XCTAssertTrue(try builder.build(source: good).cached)

        // A second plugin reuses the workspace's compiled StackbarKit.
        let other = work.appendingPathComponent("Other.swift")
        try String(contentsOf: good, encoding: .utf8).replacingOccurrences(of: "test.hello", with: "test.other").write(to: other, atomically: true, encoding: .utf8)
        let started = Date()
        let second = try builder.build(source: other)
        XCTAssertEqual(try PluginProcess.readManifest(executable: second.binary).id, "test.other")
        XCTAssertLessThan(Date().timeIntervalSince(started), 60)

        let bad = work.appendingPathComponent("Broken.swift")
        try """
        import StackbarKit
        @main final class Broken: StackbarPlugin {
            static let manifest = Manifest(id: "test.broken", name: "Broken")
            var menuBar: ViewContent { Text(missingValue) }
        }
        """.write(to: bad, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try builder.build(source: bad)) { error in
            let diagnostics = (error as? PluginBuilder.Failure)?.diagnostics ?? []
            XCTAssertTrue(diagnostics.contains { $0.file == bad.path && $0.line == 4 && $0.severity == .error }, "\(diagnostics)")
        }
    }
}

/// Drives the real example and fixture plugins as child processes.
final class PluginSupervisorTests: XCTestCase {
    static var productsDirectory: URL {
        #if os(macOS)
        if let bundle = Bundle.allBundles.first(where: { $0.bundlePath.hasSuffix(".xctest") }) {
            return bundle.bundleURL.deletingLastPathComponent()
        }
        #endif
        return URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    }

    static func helper(_ name: String) -> URL { productsDirectory.appendingPathComponent(name) }

    func testReadsTheManifestFromTheHelper() throws {
        let manifest = try PluginProcess.readManifest(executable: Self.helper("ClockPlugin"))
        XCTAssertEqual(manifest.id, "io.navbytes.stackbar.example.clock")
        XCTAssertEqual(manifest.refreshInterval, 1)
    }

    func testRendersBothSurfacesAndHandlesEvents() async throws {
        let log = Log()
        let supervisor = try PluginSupervisor.make(executable: Self.helper("FixturePlugin"), onUpdate: log.add)
        await supervisor.start()
        let startup = supervisor.startupMessageCount
        let started = await waitUntil { await supervisor.settledCount >= startup }
        XCTAssertTrue(started)
        let running = await supervisor.state
        XCTAssertEqual(running, .running)
        var views = await supervisor.views
        XCTAssertEqual(views[.menuBar], .text("count 0", style: .body, role: .primary))
        XCTAssertNotNil(views[.panel])

        await supervisor.event("button/Increment")
        await supervisor.event("button/Print")
        let handled = await waitUntil { await supervisor.settledCount >= startup + 2 }
        XCTAssertTrue(handled)
        views = await supervisor.views
        XCTAssertEqual(views[.menuBar], .text("count 11", style: .body, role: .primary), "a stray print must not corrupt the protocol")
        let sawPrint = await waitUntil(5) { log.all.contains("stray output from plugin code") }
        XCTAssertTrue(sawPrint, "plugin stdout is redirected to the log: \(log.all)")

        await supervisor.stop()
        let stopped = await supervisor.state
        XCTAssertEqual(stopped, .stopped)
    }

    func testTriggersFasterThanRefreshFoldTogetherAndStillSettle() async throws {
        let supervisor = try PluginSupervisor.make(executable: Self.helper("FixturePlugin"))
        await supervisor.start()
        _ = await waitUntil { await supervisor.settledCount >= supervisor.startupMessageCount }
        func refreshes() async -> Int {
            let text = await supervisor.views[.panel].map { TreeTextRenderer.render($0) } ?? ""
            return Int(text.components(separatedBy: "refreshes ").last?.prefix { $0.isNumber } ?? "") ?? -1
        }
        let start = await supervisor.settledCount
        await supervisor.event("button/Slow refreshes")
        _ = await waitUntil { await supervisor.settledCount > start }
        let before = await refreshes()
        let settled = await supervisor.settledCount

        // Forty refreshes asked for while each takes 300 ms: unfolded, they
        // would take 12 s and hold the click behind them.
        for _ in 0..<40 {
            await supervisor.send(.trigger(reason: .manual))
            await supervisor.send(.visibility(surface: .panel, visible: false))
            await supervisor.send(.visibility(surface: .panel, visible: true))
        }
        await supervisor.event("button/Increment")
        let caughtUp = await waitUntil(6) { await supervisor.settledCount >= settled + 121 }
        XCTAssertTrue(caughtUp, "every message sent is settled, folded or not")
        let ran = await refreshes() - before
        XCTAssertGreaterThan(ran, 0)
        XCTAssertLessThan(ran, 10, "queued triggers fold into one")
        let menu = await supervisor.views[.menuBar]
        XCTAssertEqual(menu, .text("count 1", style: .body, role: .primary))
        await supervisor.stop()
    }

    func testListsPreviewsAndLaunchesIntoOne() async throws {
        let fixture = Self.helper("FixturePlugin")
        XCTAssertEqual(try PluginProcess.readPreviews(executable: fixture), [PreviewSpec(name: "hero", title: "Counted to 42")])
        XCTAssertEqual(try PluginProcess.readPreviews(executable: Self.helper("ClockPlugin")), [], "no previews is an empty list")

        var environment = ProcessInfo.processInfo.environment
        environment[stackbarPreviewEnvironmentKey] = "hero"
        let supervisor = PluginSupervisor(executable: fixture, manifest: try PluginProcess.readManifest(executable: fixture), environment: environment)
        await supervisor.start()
        let started = await waitUntil { await supervisor.settledCount >= supervisor.startupMessageCount }
        XCTAssertTrue(started)
        let views = await supervisor.views
        XCTAssertEqual(views[.menuBar], .text("count 42", style: .body, role: .primary), "the launch trigger leaves the preview's state alone")
        await supervisor.stop()
    }

    func testRestartsACrashedPluginAndKeepsTheLastTree() async throws {
        let fast = BackoffPolicy(initialDelay: 0.05, multiplier: 1, maxDelay: 0.05, maxConsecutiveFailures: 3)
        let supervisor = try PluginSupervisor.make(executable: Self.helper("FixturePlugin"), policy: fast)
        await supervisor.start()
        let startup = supervisor.startupMessageCount
        _ = await waitUntil { await supervisor.settledCount >= startup }

        await supervisor.event("button/Increment")
        _ = await waitUntil { await supervisor.views[.menuBar] == .text("count 1", style: .body, role: .primary) }
        await supervisor.event("button/Crash")
        let restarted = await waitUntil { await supervisor.restarts == 1 }
        XCTAssertTrue(restarted)
        let back = await waitUntil {
            let state = await supervisor.state
            let settled = await supervisor.settledCount
            return state == .running && settled >= startup
        }
        XCTAssertTrue(back)
        let views = await supervisor.views
        XCTAssertEqual(views[.menuBar], .text("count 0", style: .body, role: .primary), "a restarted plugin starts from fresh state and re-renders")
        await supervisor.stop()
    }

    func testGivesUpAfterTooManyCrashes() async throws {
        let fast = BackoffPolicy(initialDelay: 0.05, multiplier: 1, maxDelay: 0.05, maxConsecutiveFailures: 2)
        let supervisor = try PluginSupervisor.make(executable: Self.helper("FixturePlugin"), policy: fast)
        await supervisor.start()
        for _ in 0..<3 {
            _ = await waitUntil { await supervisor.state == .running }
            await supervisor.event("button/Crash")
            _ = await waitUntil(5) {
                switch await supervisor.state {
                case .restarting, .failed: return true
                default: return false
                }
            }
        }
        let failed = await waitUntil {
            if case .failed = await supervisor.state { return true }
            return false
        }
        XCTAssertTrue(failed)
        await supervisor.stop()
    }

    func testHostServicesStorageSecretsHTTPToolsAndTopics() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try LoopbackServer { _ in .text("pong") }
        defer { server.stop() }
        let services = HostServices.local(directory: directory, secrets: MemorySecretStore(["FIXTURE_SECRET": "s3cret"]))
        let fast = BackoffPolicy(initialDelay: 0.05, multiplier: 1, maxDelay: 0.05, maxConsecutiveFailures: 3)
        let supervisor = try PluginSupervisor.make(executable: Self.helper("FixturePlugin"), policy: fast, services: services)
        await supervisor.start()
        _ = await waitUntil { await supervisor.settledCount >= supervisor.startupMessageCount }
        func panelText() async -> String { await supervisor.views[.panel].map { TreeTextRenderer.render($0) } ?? "" }
        func waitForPanel(_ text: String) async -> Bool { await waitUntil(10) { await panelText().contains(text) } }

        await supervisor.event("button/Save")
        let saved = await waitForPanel("saved 1")
        XCTAssertTrue(saved)
        let stored = await services.storage.snapshot(for: "io.navbytes.stackbar.test.fixture")
        XCTAssertEqual(stored["saved"], "1")

        await supervisor.event("button/Secret")
        let secret = await waitForPanel("status secret s3cret")
        let secretText = await panelText()
        XCTAssertTrue(secret, secretText)
        await supervisor.event("button/Undeclared secret")
        let refused = await waitForPanel("status refused")
        XCTAssertTrue(refused)

        await supervisor.event("field/URL", value: .text("\(server.baseURL)/ping"))
        let fetched = await waitForPanel("status http 200 pong")
        let fetchedText = await panelText()
        XCTAssertTrue(fetched, fetchedText)

        let tools = await supervisor.tools.map(\.name)
        XCTAssertEqual(tools, ["count", "add"])
        let added = await supervisor.callTool("add", arguments: ["amount": .number(5)])
        XCTAssertEqual(added.text, "now 5")
        XCTAssertFalse(added.isError)
        let missing = await supervisor.callTool("add")
        XCTAssertTrue(missing.isError, "required arguments are checked")
        let unknown = await supervisor.callTool("nope")
        XCTAssertTrue(unknown.isError)
        let waiting = await supervisor.openCallTimeouts
        XCTAssertEqual(waiting, 0, "answered calls cancel their timeouts")

        try await services.bus.publish("fixture.inbox", payload: "hello", from: "dev.test.sender")
        let topic = await waitForPanel("status topic fixture.inbox hello from dev.test.sender")
        let topicText = await panelText()
        XCTAssertTrue(topic, topicText)

        // Saved values survive a crash; ordinary state does not.
        await supervisor.event("button/Crash")
        _ = await waitUntil { await supervisor.restarts == 1 }
        let survived = await waitForPanel("saved 1")
        XCTAssertTrue(survived)
        await supervisor.stop()
        let listeners = await services.bus.listeners(of: "fixture.inbox")
        XCTAssertEqual(listeners, [], "a stopped plugin stops listening")
    }

    func testAPluginsChildrenDieWithIt() async throws {
        let fast = BackoffPolicy(initialDelay: 0.05, multiplier: 1, maxDelay: 0.05, maxConsecutiveFailures: 3)
        let supervisor = try PluginSupervisor.make(executable: Self.helper("FixturePlugin"), policy: fast)
        await supervisor.start()
        _ = await waitUntil { await supervisor.settledCount >= supervisor.startupMessageCount }
        func panelText() async -> String { await supervisor.views[.panel].map { TreeTextRenderer.render($0) } ?? "" }

        func spawnChild() async throws -> Int32 {
            await supervisor.event("button/Spawn")
            let spawned = await waitUntil(10) { await panelText().contains("status child ") }
            XCTAssertTrue(spawned)
            let text = await panelText()
            let digits = text.components(separatedBy: "status child ").last?.prefix { $0.isNumber } ?? ""
            let pid = try XCTUnwrap(Int32(digits))
            XCTAssertTrue(Self.isAlive(pid))
            return pid
        }

        // A crash: the child is found through the periodic snapshot.
        let first = try await spawnChild()
        let tracked = await waitUntil(15) { await supervisor.trackedDescendants.contains(first) }
        XCTAssertTrue(tracked, "the descendant snapshot never saw the child")
        await supervisor.event("button/Crash")
        let firstGone = await waitUntil(10) { !Self.isAlive(first) }
        XCTAssertTrue(firstGone, "a crashed plugin's child outlived it")

        // A stop: the tree is walked before the helper is asked to exit.
        _ = await waitUntil { await supervisor.restarts == 1 }
        _ = await waitUntil(10) { !(await panelText().contains("status child")) }
        let second = try await spawnChild()
        await supervisor.stop()
        let secondGone = await waitUntil(10) { !Self.isAlive(second) }
        XCTAssertTrue(secondGone, "a stopped plugin's child outlived it")
    }

    /// True if `pid` exists and is not a zombie waiting for a reaper.
    static func isAlive(_ pid: Int32) -> Bool {
        guard kill(pid, 0) == 0 else { return false }
        #if os(Linux)
        if let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
           let close = stat.lastIndex(of: ")") {
            return !stat[close...].hasPrefix(") Z")
        }
        #endif
        return true
    }

    func testSoakFailsALeakThatComesBackDown() {
        let mb = 1_048_576
        // The 24-hour PR Cockpit run: steady growth for most of it, then the
        // OS compressed the process and the end looked like the start.
        let climbing = (0..<700).map { 13 * mb + $0 * mb * 4 / 5 }
        let leaked = Soak.Report(samples: climbing + Array(repeating: 12 * mb, count: 300), restarts: 0, ticks: 1000, allowedGrowth: 0.15)
        XCTAssertTrue(leaked.isFlat, "start and end alone look fine")
        XCTAssertFalse(leaked.passed, "\(leaked)")
        XCTAssertTrue(leaked.description.contains("climbed mid-run"))

        let noisy = (0..<1000).map { 20 * mb + ($0 % 7) * mb / 10 }
        let flat = Soak.Report(samples: noisy, restarts: 0, ticks: 1000, allowedGrowth: 0.15)
        XCTAssertTrue(flat.passed, "\(flat)")
    }

    func testSoakSamplesMemoryAndSkipsDestructiveButtons() async throws {
        let panel = ViewNode.section(title: nil, children: [
            .button(title: "Save", action: "button/Save"),
            .button(title: "Crash", action: "button/Crash"),
            .button(title: "Clear laps", action: "button/Clear laps"),
            .button(title: "Upgrade All", action: "button/Upgrade All"),
            .button(title: "Stop container", action: "button/Stop container"),
            .button(title: "Approve", action: "button/Approve"),
            .toggle(title: "On", isOn: true, action: "toggle/On"),
        ])
        XCTAssertEqual(Soak.safeActions(in: panel), ["button/Save"])

        let supervisor = try PluginSupervisor.make(executable: Self.helper("ClockPlugin"))
        let report = await Soak(duration: 2, interval: 0.1, pressEvents: true).run(supervisor)
        XCTAssertGreaterThan(report.samples.count, 5, "\(report)")
        XCTAssertEqual(report.restarts, 0)
        XCTAssertTrue(report.passed, "\(report)")
    }

    func testSoakWaitsForARefreshThatMayRemoveTheButton() async throws {
        let log = Log()
        // The soak presses "Slow refreshes" on its first tick, so every
        // refresh after it outlasts the tick.
        let supervisor = try PluginSupervisor.make(executable: Self.helper("FixturePlugin"), onUpdate: log.add)
        let report = await Soak(duration: 3, interval: 0.05, pressEvents: true).run(supervisor)
        XCTAssertEqual(report.restarts, 0)
        let stale = log.all.filter { $0.contains("no handler") }
        XCTAssertEqual(stale, [], "a press must see the panel the queued refresh left")
    }
}
