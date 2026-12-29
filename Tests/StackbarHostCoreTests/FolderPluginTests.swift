import Foundation
import XCTest
import StackbarProtocol
@testable import StackbarHostCore

final class FolderPluginTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("stackbar-folder-plugin-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func write(_ relative: String, contents: String, under base: URL) throws {
        let url = base.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    private func makeSampleFolderPlugin(named folderName: String = "MultiApp", id: String = "dev.test.multi") throws -> URL {
        let folder = root.appendingPathComponent(folderName, isDirectory: true)
        try write("Plugin.swift", contents: """
        import Foundation
        import StackbarKit

        @main
        final class MultiApp: StackbarPlugin {
            static let manifest = Manifest(
                id: "\(id)",
                name: "Multi App",
                version: "1.0.0",
                summary: "Folder plugin test.",
                surfaces: [.menuBar, .panel]
            )

            var greeting = "pending"

            func refresh() async throws {
                greeting = try GreetingModel.load()
            }

            var menuBar: ViewContent { Label(greeting, symbol: "folder") }
            var panel: ViewContent {
                Text(greeting)
                Text("paths:" + Stackbar.resourcePaths.joined(separator: ","))
            }
        }
        """, under: folder)
        try write("Models/GreetingModel.swift", contents: """
        import Foundation
        import StackbarKit

        struct GreetingPayload: Decodable {
            let hello: String
        }

        enum GreetingModel {
            static func load() throws -> String {
                let payload = try Stackbar.resourceJSON(GreetingPayload.self, from: "data/greeting.json")
                let note = Stackbar.resourceText("note.txt")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return "\\(payload.hello)-\\(note)"
            }
        }
        """, under: folder)
        try write("Resources/data/greeting.json", contents: #"{"hello":"world"}"#, under: folder)
        try write("Resources/note.txt", contents: "ok\n", under: folder)
        try write("README.md", contents: "# Ignored by digest\n", under: folder)
        return folder
    }

    func testDiscoverFindsSingleFilesAndPluginFoldersOnly() throws {
        try write("Single.swift", contents: "// single", under: root)
        try write("FolderA/Plugin.swift", contents: "// a", under: root)
        try write("FolderLower/plugin.swift", contents: "// lower", under: root)
        try write("NotAPlugin/Notes.txt", contents: "hi", under: root)
        try write(".hidden/Plugin.swift", contents: "// hidden", under: root)

        let discovered = PluginSource.discover(in: root).map(\.lastPathComponent)
        XCTAssertEqual(discovered, ["FolderA", "FolderLower", "Single.swift"])
    }

    func testLoadRejectsMainSwiftInFolder() throws {
        let folder = root.appendingPathComponent("BadMain", isDirectory: true)
        try write("Plugin.swift", contents: "// entry", under: folder)
        try write("main.swift", contents: "// forbidden", under: folder)

        XCTAssertThrowsError(try PluginSource.load(folder)) { error in
            XCTAssertEqual(error as? PluginSource.SourceError, .forbiddenMainSwift(folder.path))
        }
    }

    func testTreeDigestIsDeterministicAndIgnoresNonPluginFiles() throws {
        let folder = try makeSampleFolderPlugin()
        let first = try PluginSource.load(folder)
        XCTAssertTrue(first.isFolder)
        XCTAssertEqual(first.entryFile, "Plugin.swift")
        XCTAssertEqual(Set(first.swiftFiles.keys), ["Plugin.swift", "Models/GreetingModel.swift"])
        XCTAssertEqual(Set(first.resources.keys), ["data/greeting.json", "note.txt"])

        try write("README.md", contents: "# Changed readme\n", under: folder)
        try write("Tests/SampleTests.swift", contents: "// ignored test file", under: folder)
        let afterIgnoredEdit = try PluginSource.load(folder)
        XCTAssertEqual(first.sourceDigest, afterIgnoredEdit.sourceDigest)

        try write("Resources/note.txt", contents: "changed\n", under: folder)
        let afterResourceEdit = try PluginSource.load(folder)
        XCTAssertNotEqual(first.sourceDigest, afterResourceEdit.sourceDigest)
    }

    func testBuildAndRunMultiFileFolderPluginWithEmbeddedResources() async throws {
        let folder = try makeSampleFolderPlugin()
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        let builder = PluginBuilder(stackbarPackage: repoRoot, cacheRoot: cache, configuration: "debug")
        let output = try builder.build(source: folder)
        XCTAssertFalse(output.cached)

        let cached = try builder.build(source: folder)
        XCTAssertTrue(cached.cached)
        XCTAssertEqual(cached.binary, output.binary)

        let loader = PluginLoader(builder: builder, sandbox: false)
        let session = PluginSession(source: folder, loader: loader, services: nil)
        try await session.ensureRunning()
        let panelView = await session.view(.panel)
        let panel = try XCTUnwrap(panelView)
        let rendered = TreeTextRenderer.render(panel)
        await session.stop()

        XCTAssertTrue(rendered.contains("world-ok"), "expected embedded JSON + text resource in rendered panel, got:\n\(rendered)")
        XCTAssertTrue(rendered.contains("paths:data/greeting.json,note.txt"), "expected resourcePaths in rendered panel, got:\n\(rendered)")
    }

    func testCompilerDiagnosticsMapBackToNestedFile() throws {
        let folder = try makeSampleFolderPlugin(named: "BrokenApp", id: "dev.test.broken")
        try write("Models/GreetingModel.swift", contents: """
        import Foundation
        enum GreetingModel {
            static func load() throws -> String {
                let x: Int = "not an int"
                return "\\(x)"
            }
        }
        """, under: folder)

        let cache = root.appendingPathComponent("cache", isDirectory: true)
        let builder = PluginBuilder(stackbarPackage: repoRoot, cacheRoot: cache, configuration: "debug")
        do {
            _ = try builder.build(source: folder)
            XCTFail("expected build to fail")
        } catch let failure as PluginBuilder.Failure {
            let expectedPath = folder.appendingPathComponent("Models/GreetingModel.swift").path
            XCTAssertTrue(failure.diagnostics.contains { $0.file == expectedPath },
                          "expected diagnostic mapped to \(expectedPath), got: \(failure.diagnostics)")
        }
    }

    func testDirectoryWatcherDetectsNestedSwiftAndResourceEdits() throws {
        let plugins = root.appendingPathComponent("Plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
        let watcher = DirectoryWatcher(directory: plugins)
        XCTAssertTrue(watcher.poll().isEmpty)

        let folder = plugins.appendingPathComponent("MyApp", isDirectory: true)
        try write("Plugin.swift", contents: "// v1", under: folder)
        try write("Views/Board.swift", contents: "// board v1", under: folder)
        try write("Resources/data.json", contents: "{}", under: folder)

        let added = watcher.poll()
        XCTAssertEqual(added.added.map(\.lastPathComponent), ["MyApp"])

        try write("Views/Board.swift", contents: "// board v2 with longer content", under: folder)
        let modifiedSwift = watcher.poll()
        XCTAssertEqual(modifiedSwift.modified.map(\.lastPathComponent), ["MyApp"])

        try write("Resources/data.json", contents: #"{"updated":true}"#, under: folder)
        let modifiedResource = watcher.poll()
        XCTAssertEqual(modifiedResource.modified.map(\.lastPathComponent), ["MyApp"])

        try FileManager.default.removeItem(at: folder)
        let removed = watcher.poll()
        XCTAssertEqual(removed.removed.map(\.lastPathComponent), ["MyApp"])
    }

    func testForkFolderCopiesNestedFilesAndResourcesAndRewritesManifest() throws {
        let plugins = root.appendingPathComponent("Plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
        let folder = try makeSampleFolderPlugin(named: "MultiApp", id: "dev.test.multi")

        let copy = try PluginFork.forkFile(folder, in: plugins, name: "Multi App Copy")
        XCTAssertTrue(PluginSource.isDirectory(copy))
        let entry = try String(contentsOf: copy.appendingPathComponent("Plugin.swift"), encoding: .utf8)
        XCTAssertTrue(entry.contains(#"id: "dev.local.multiappcopy""#))
        XCTAssertTrue(entry.contains(#"name: "Multi App Copy""#))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("Models/GreetingModel.swift").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("Resources/data/greeting.json").path))
    }

    func testFormat2BundleRejectsPathTraversalAndTampering() throws {
        let manifest = Manifest(id: "dev.test.traversal", name: "Bad", version: "1.0.0")
        let files = ["Plugin.swift": "// ok", "../escape.swift": "// bad"]
        let bad = PluginBundle(
            format: 2,
            manifest: manifest,
            files: files,
            sourceDigest: PluginSource.treeDigest(swiftFiles: files.mapValues { Data($0.utf8) }, resources: [:]),
            publisher: .init(name: "Test", publicKey: "AAAA"),
            signature: "AAAA"
        )
        XCTAssertThrowsError(try bad.verify())
    }

    #if canImport(CryptoKit)
    func testFormat2BundleSignVerifyAndUpgradeFromSingleFile() throws {
        let key = try Signing.generateKey()
        let plugins = root.appendingPathComponent("Installed", isDirectory: true)
        let publishers = PublisherStore(file: root.appendingPathComponent("publishers.json"))
        let installer = PluginInstaller(
            pluginsDirectory: plugins,
            publishers: publishers,
            recordFile: root.appendingPathComponent("installed.json")
        )

        // 1. Install v1 as single-file format 1 bundle.
        let v1Manifest = Manifest(id: "dev.test.upgraded", name: "Upgraded", version: "1.0.0", summary: "v1")
        let v1Bundle = try Signing.bundle(source: "// v1", manifest: v1Manifest, publisherName: "Pub", privateKey: key.privateKey)
        XCTAssertEqual(v1Bundle.format, 1)
        let v1Path = try installer.install(v1Bundle)
        XCTAssertEqual(v1Path.pathExtension, "swift")
        XCTAssertTrue(FileManager.default.fileExists(atPath: v1Path.path))

        // 2. Upgrade to v2 as folder format 2 bundle with Resources/.
        let folder = try makeSampleFolderPlugin(named: "UpgradedV2", id: "dev.test.upgraded")
        let v2Manifest = Manifest(id: "dev.test.upgraded", name: "Upgraded", version: "2.0.0", summary: "v2")
        let v2Bundle = try Signing.bundle(from: folder, manifest: v2Manifest, publisherName: "Pub", privateKey: key.privateKey)
        XCTAssertEqual(v2Bundle.format, 2)
        let decoded = try PluginBundle.decode(try v2Bundle.encoded())
        try decoded.verify()

        let v2Path = try installer.install(decoded)
        XCTAssertTrue(PluginSource.isDirectory(v2Path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: v1Path.path), "old .swift file should be removed after upgrade to folder")
        XCTAssertEqual(installer.installed.count, 1)
        XCTAssertEqual(installer.installed[0].file, v2Path.path)
        XCTAssertEqual(installer.installed[0].version, "2.0.0")
        XCTAssertTrue(FileManager.default.fileExists(atPath: v2Path.appendingPathComponent("Resources/data/greeting.json").path))

        // Tampering with a resource fails verify().
        var tampered = decoded
        tampered.resources?["note.txt"] = Data("tampered".utf8).base64EncodedString()
        XCTAssertThrowsError(try tampered.verify())
    }
    #endif
}
