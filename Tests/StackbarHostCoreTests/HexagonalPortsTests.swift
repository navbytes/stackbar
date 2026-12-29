import Foundation
import XCTest
import StackbarProtocol
@testable import StackbarHostCore

final class HexagonalPortsTests: XCTestCase {
    private final class RecordingLogger: HostLogger, @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(level: LogLevel, message: String, plugin: String?)] = []

        func write(_ level: LogLevel, _ message: String, plugin: String?, now: Date) {
            lock.withLock { entries.append((level, message, plugin)) }
        }

        var messages: [String] { lock.withLock { entries.map(\.message) } }
    }

    private struct FakeCalendar: CalendarServices {
        let events: [CalendarEvent]
        func calendarEvents(from: Date, to: Date) async throws -> [CalendarEvent] { events }
    }

    private struct FakeClipboard: ClipboardServices {
        let item: ClipboardItem
        func clipboardChangeCount() -> Int { item.changeCount }
        func readClipboard() -> ClipboardItem? { item }
    }

    /// Callers can inject a single narrow OS capability port without implementing
    /// the rest of `SystemServices`, while other ports fall back to unsupported.
    func testHostServicesAcceptsFocusedSystemPorts() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hex-ports-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let event = CalendarEvent(id: "ev-1", title: "Standup", start: now, end: now.addingTimeInterval(1800))
        let clip = ClipboardItem(changeCount: 7, kind: .text, text: "hello")
        let ports = SystemPorts(clipboard: FakeClipboard(item: clip), calendar: FakeCalendar(events: [event]))
        let services = HostServices.local(directory: dir, secrets: MemorySecretStore([:]), platform: HostServices.Platform(ports: ports))

        let manifest = Manifest(id: "dev.test.ports", name: "Ports", capabilities: [.calendar, .clipboard, .reminders])

        let calResult = await services.handle(.calendarEvents(from: now, to: now.addingTimeInterval(3600)), for: manifest)
        guard case .value(let calJSON?) = calResult else { return XCTFail("expected calendar value, got \(calResult)") }
        let decodedEvents = try SystemCodec.decode([CalendarEvent].self, from: calJSON)
        XCTAssertEqual(decodedEvents.map(\.title), ["Standup"])

        let clipResult = await services.handle(.clipboardRead, for: manifest)
        guard case .value(let clipJSON?) = clipResult else { return XCTFail("expected clipboard value, got \(clipResult)") }
        let decodedClip = try SystemCodec.decode(ClipboardItem.self, from: clipJSON)
        XCTAssertEqual(decodedClip.text, "hello")

        let reminderResult = await services.handle(.reminderLists, for: manifest)
        guard case .failure(let message) = reminderResult else { return XCTFail("expected unsupported reminders failure, got \(reminderResult)") }
        XCTAssertTrue(message.contains("Reminders is not available"), message)
    }

    /// Corrupt storage and failed uninstall trash routes diagnostics through the injected `HostLogger`.
    func testCoreStoresRouteDiagnosticsToInjectedHostLogger() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hex-log-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let logger = RecordingLogger()
        let corrupt = dir.appendingPathComponent(PluginBuilder.dataFileName("dev.test.corrupt") + ".json")
        try Data("{not-json".utf8).write(to: corrupt)
        let storage = StorageStore(directory: dir, log: logger)
        let values = await storage.snapshot(for: "dev.test.corrupt")
        XCTAssertTrue(values.isEmpty)
        XCTAssertTrue(logger.messages.contains { $0.contains("were unreadable") }, "got \(logger.messages)")

        let handoverFile = dir.appendingPathComponent("handovers.json")
        try Data("not-json".utf8).write(to: handoverFile)
        _ = PluginHandover(file: handoverFile, log: logger)
        XCTAssertTrue(logger.messages.contains { $0.contains("handovers.json was unreadable") }, "got \(logger.messages)")

        struct TrashFailed: Error {}
        let pluginFile = dir.appendingPathComponent("Sample.swift")
        try Data("// plugin".utf8).write(to: pluginFile)
        let installer = PluginInstaller(pluginsDirectory: dir, publishers: PublisherStore(file: dir.appendingPathComponent("publishers.json")), recordFile: dir.appendingPathComponent("installed.json"))
        let installation = PluginInstallation(installer: installer, ledger: CapabilityLedger(file: dir.appendingPathComponent("approvals.json")), switches: PluginSwitches(), log: logger, trash: { _ in throw TrashFailed() })
        let stuck = await installation.uninstall("dev.test.sample", loaded: [pluginFile])
        XCTAssertEqual(stuck, [pluginFile])
        XCTAssertTrue(logger.messages.contains { $0.contains("could not move Sample.swift") }, "got \(logger.messages)")
    }

    /// `CommandResolver` reads extra folders from an injected `UserDefaults` suite,
    /// and `CommandRunGate` propagates the injected resolver's directories into child `PATH`.
    func testCommandResolverAndRunGateRespectInjectedDefaultsAndDirectories() async throws {
        let suite = "io.navbytes.stackbar.test.resolver.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("/opt/custom/bin:/srv/tools", forKey: CommandResolver.extraFoldersKey)
        let path = CommandResolver.searchPath(defaults: defaults)
        XCTAssertEqual(Array(path.suffix(2)), ["/opt/custom/bin", "/srv/tools"])

        let resolver = CommandResolver.standard(defaults: defaults)
        XCTAssertEqual(resolver.directories, path)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hex-run-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let customDirs = ["/usr/bin", "/bin", "/opt/custom/bin"]
        let gate = CommandRunGate(root: root, resolver: CommandResolver(directories: customDirs))
        let result = try await gate.run(RunRequest(command: "env"), id: 1, grant: .init(pluginID: "dev.test.env")).get()
        let lines = Set(result.text.split(separator: "\n").map(String.init))
        XCTAssertTrue(lines.contains("PATH=/usr/bin:/bin:/opt/custom/bin"), "got \(lines)")
    }

    /// Two independent `PluginStore.resolveSources` calls produce isolated `StoreAuth` instances with no shared global state.
    func testResolveSourcesProducesIsolatedStoreAuth() throws {
        let urlA = try XCTUnwrap(URL(string: "https://a.example.com/index.json"))
        let urlB = try XCTUnwrap(URL(string: "https://b.example.com/index.json"))
        let first = PluginStore.resolveSources(userURLs: ["\(urlA.absoluteString)#auth=TOKEN_A"], secret: { $0 == "TOKEN_A" ? "secret-a" : nil })
        let second = PluginStore.resolveSources(userURLs: ["\(urlB.absoluteString)#auth=TOKEN_B"], secret: { $0 == "TOKEN_B" ? "secret-b" : nil })

        XCTAssertEqual(first.auth.authorization(for: urlA), "Bearer secret-a")
        XCTAssertNil(first.auth.authorization(for: urlB))
        XCTAssertEqual(second.auth.authorization(for: urlB), "Bearer secret-b")
        XCTAssertNil(second.auth.authorization(for: urlA))
    }
}
