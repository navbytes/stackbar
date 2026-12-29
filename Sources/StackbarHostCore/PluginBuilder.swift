import Foundation
import StackbarProtocol
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Compiles single-file Swift plugins into helper executables.
///
/// All plugins share one generated SwiftPM workspace in the build cache, one
/// executable target per plugin version, so StackbarKit is compiled once and
/// every later plugin build only compiles the plugin itself (seconds, not
/// tens of seconds). Targets are named after a hash of the source, so an
/// unchanged plugin is never rebuilt, and the least recently built targets are
/// pruned. A failed build returns the compiler's diagnostics mapped back to the
/// plugin's own file: the loop an AI author needs.
///
/// Builds are serialized: within a process by a lock, across processes (the
/// app and `stackbarctl`) by an advisory file lock on the workspace. `build`
/// blocks, so async callers go through `PluginLoader.loadInBackground`,
/// which waits on a dispatch thread rather than the cooperative pool, and
/// whose `BuildTicket` skips a build that was superseded while it waited.
public struct PluginBuilder: Sendable {
    public struct Output: Sendable {
        public var binary: URL
        public var cached: Bool
    }

    public struct Failure: Error, CustomStringConvertible, Sendable {
        public var diagnostics: [BuildDiagnostic]
        public var log: String

        public var description: String {
            diagnostics.isEmpty ? log : diagnostics.map(\.description).joined(separator: "\n")
        }
    }

    /// The Stackbar package (the directory holding Package.swift with StackbarKit).
    public var stackbarPackage: URL
    public var cacheRoot: URL
    public var configuration: String
    /// How many plugin versions the workspace keeps before pruning.
    public var keepTargets = 64
    /// How long one build may take.
    public var timeout: Double = 600
    /// Whether a prebuilt helper may stand in for a build. Off when building
    /// helpers to publish, which must come from the source.
    public var usesPrebuilt = true
    /// Whether this machine can compile; nil asks `hasToolchain`. Tests set it.
    public var toolchain: Bool?

    private static let lock = NSLock()

    public init(stackbarPackage: URL, cacheRoot: URL, configuration: String = "release") {
        self.stackbarPackage = stackbarPackage
        self.cacheRoot = cacheRoot
        self.configuration = configuration
    }

    var workspace: URL { cacheRoot.appendingPathComponent("workspace", isDirectory: true) }

    /// Where downloaded prebuilt helpers go (`PrebuiltHelpers`).
    public var downloadedHelpers: URL { cacheRoot.appendingPathComponent("Prebuilt", isDirectory: true) }

    /// Where prebuilt helpers are looked for: the ones built with the app,
    /// then the downloaded ones.
    public var prebuiltDirectories: [URL] {
        [stackbarPackage.appendingPathComponent("Prebuilt", isDirectory: true), downloadedHelpers]
    }

    /// The digest of the StackbarKit plugins build against here; prebuilt
    /// helpers are matched to it.
    public var stackbarKit: String { Self.frameworkDigest(stackbarPackage) }

    /// Whether this Mac has a prebuilt helper for exactly this source, or
    /// (with `compatible`) one for this host's protocol.
    public func hasPrebuilt(sourceDigest: String, compatible: Bool) -> Bool {
        if PrebuiltHelpers.find(PrebuiltHelpers.exactName(sourceDigest: sourceDigest, stackbarKit: stackbarKit), in: prebuiltDirectories) != nil { return true }
        return compatible && PrebuiltHelpers.find(PrebuiltHelpers.compatibleName(sourceDigest: sourceDigest, protocolVersion: StackbarProtocolVersion.current), in: prebuiltDirectories) != nil
    }

    /// A build skipped because its `BuildTicket` was cancelled while it
    /// waited for the one before it.
    public struct Superseded: Error, CustomStringConvertible, Sendable {
        public var description: String { "a newer build replaced this one" }
    }

    /// Where `build` puts the binary for this source, and its target name.
    func buildProduct(source: URL, code: Data, kit: String) -> (target: String, binary: URL) {
        // The key covers StackbarKit too: after an update of Stackbar, a plugin
        // built against the old StackbarKit must be rebuilt, not reused.
        let key = Self.cacheKey(code + Data("\(configuration)|\(stackbarPackage.path)|\(kit)|\(Self.layoutVersion)".utf8))
        let target = Self.targetName(PluginSource.stem(of: source), key: key)
        return (target, workspace.appendingPathComponent(".build/\(configuration)/\(target)"))
    }

    func buildProduct(source: URL, snapshot: PluginSource.Snapshot, kit: String) -> (target: String, binary: URL) {
        let keyMaterial = snapshot.isFolder
            ? Data(snapshot.sourceDigest.utf8)
            : (snapshot.swiftFiles[snapshot.entryFile] ?? Data())
        return buildProduct(source: source, code: keyMaterial, kit: kit)
    }

    /// Whether `build` would find this source already compiled here.
    public func hasCachedBuild(source: URL, code: Data) -> Bool {
        FileManager.default.isExecutableFile(atPath: buildProduct(source: source, code: code, kit: stackbarKit).binary.path)
    }

    public func hasCachedBuild(source: URL, snapshot: PluginSource.Snapshot) -> Bool {
        FileManager.default.isExecutableFile(atPath: buildProduct(source: source, snapshot: snapshot, kit: stackbarKit).binary.path)
    }

    public func build(source: URL, ticket: BuildTicket? = nil) throws -> Output {
        let snapshot = try PluginSource.load(source)
        let kit = Self.frameworkDigest(stackbarPackage)
        let (target, binary) = buildProduct(source: source, snapshot: snapshot, kit: kit)
        let sourcesDir = workspace.appendingPathComponent("Sources/\(target)", isDirectory: true)

        if FileManager.default.isExecutableFile(atPath: binary.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: sourcesDir.path)
            return Output(binary: binary, cached: true)
        }

        // A helper the store or the app built from exactly this source and
        // StackbarKit: the same program, without a slow first build.
        let sourceDigest = snapshot.sourceDigest
        if usesPrebuilt, let prebuilt = PrebuiltHelpers.find(PrebuiltHelpers.exactName(sourceDigest: sourceDigest, stackbarKit: kit), in: prebuiltDirectories) {
            return Output(binary: prebuilt, cached: true)
        }
        // No compiler: never run the swift shim, which on a Mac without the
        // Command Line Tools pops up the system's install dialog. A helper
        // built for another StackbarKit that speaks this host's protocol is
        // the next best thing.
        guard toolchain ?? Self.hasToolchain else {
            if usesPrebuilt, let compatible = PrebuiltHelpers.find(PrebuiltHelpers.compatibleName(sourceDigest: sourceDigest, protocolVersion: StackbarProtocolVersion.current), in: prebuiltDirectories) {
                return Output(binary: compatible, cached: true)
            }
            throw Failure(diagnostics: [], log: Self.noToolchainMessage)
        }

        if ticket?.isCancelled == true { throw Superseded() }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        if ticket?.isCancelled == true { throw Superseded() }
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Sources", isDirectory: true), withIntermediateDirectories: true)
        let fileLock = try FileLock(workspace.appendingPathComponent(".stackbar-build.lock"))
        defer { fileLock.unlock() }
        if ticket?.isCancelled == true { throw Superseded() }
        // Another process may have built it while we waited for the lock.
        if FileManager.default.isExecutableFile(atPath: binary.path) {
            return Output(binary: binary, cached: true)
        }

        try? FileManager.default.removeItem(at: sourcesDir)
        try FileManager.default.createDirectory(at: sourcesDir, withIntermediateDirectories: true)
        if snapshot.isFolder {
            for (relativePath, data) in snapshot.swiftFiles {
                let dest = sourcesDir.appendingPathComponent(relativePath)
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: dest)
            }
            if !snapshot.resources.isEmpty {
                let generated = try Self.embeddedResourcesSwift(snapshot.resources)
                try Data(generated.utf8).write(to: sourcesDir.appendingPathComponent("_StackbarResources.generated.swift"))
            }
        } else {
            let copied = sourcesDir.appendingPathComponent("Plugin.swift")
            try (snapshot.swiftFiles[snapshot.entryFile] ?? Data()).write(to: copied)
        }
        let targets = try pruneAndList(keeping: target)
        let infoPlist = workspace.appendingPathComponent("Info.plist")
        try Data(Self.placeholderInfoPlist.utf8).write(to: infoPlist, options: .atomic)
        try Self.manifest(stackbarPackage: stackbarPackage, targets: targets, infoPlist: infoPlist).write(to: workspace.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)

        let (status, log) = try Self.run(Self.swift + ["build", "-c", configuration, "--package-path", workspace.path, "--product", target], timeout: timeout)
        guard status == 0, FileManager.default.isExecutableFile(atPath: binary.path) else {
            let targetMarker = "Sources/\(target)/"
            let diagnostics = Self.parseDiagnostics(log).compactMap { diagnostic -> BuildDiagnostic? in
                var mapped = diagnostic
                if let range = diagnostic.file.range(of: targetMarker) {
                    let relative = String(diagnostic.file[range.upperBound...])
                    if snapshot.isFolder {
                        if relative != "_StackbarResources.generated.swift" {
                            mapped.file = source.appendingPathComponent(relative).path
                        }
                    } else if relative == "Plugin.swift" {
                        mapped.file = source.path
                    }
                } else if diagnostic.file.contains("/Sources/") {
                    return nil // another plugin's target; not this build's problem
                }
                return mapped
            }
            throw Failure(diagnostics: diagnostics, log: Self.trimmed(log))
        }
        return Output(binary: binary, cached: false)
    }

    /// Generates a Swift file that embeds `resources` directly inside the helper
    /// executable and exports `stackbar_plugin_resources` for `PluginResources`.
    static func embeddedResourcesSwift(_ resources: [String: Data]) throws -> String {
        var encoded: [String: String] = [:]
        encoded.reserveCapacity(resources.count)
        for (path, data) in resources {
            encoded[path] = data.base64EncodedString()
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payloadBase64 = try encoder.encode(encoded).base64EncodedString()
        return """
        import Foundation

        private let _stackbarResourcesAddress: (UInt, Int) = {
            let data = Data(base64Encoded: "\(payloadBase64)") ?? Data()
            let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(data.count, 1))
            _ = data.copyBytes(to: buffer)
            return (UInt(bitPattern: buffer.baseAddress!), data.count)
        }()

        @_cdecl("stackbar_plugin_resources")
        public func _stackbarPluginResources(_ length: UnsafeMutablePointer<Int>) -> UnsafePointer<UInt8>? {
            length.pointee = _stackbarResourcesAddress.1
            return UnsafePointer<UInt8>(bitPattern: _stackbarResourcesAddress.0)
        }
        """
    }

    /// Removes the least recently used plugin targets beyond `keepTargets`
    /// and returns the targets that remain.
    private func pruneAndList(keeping current: String) throws -> [String] {
        let sources = workspace.appendingPathComponent("Sources", isDirectory: true)
        let entries = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: [.contentModificationDateKey])
        let dated = entries.map { url -> (String, Date) in
            (url.lastPathComponent, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        var keep: [String] = []
        for (name, _) in dated {
            if name == current || keep.count < keepTargets - 1 {
                keep.append(name)
            } else {
                try? FileManager.default.removeItem(at: sources.appendingPathComponent(name))
                try? FileManager.default.removeItem(at: workspace.appendingPathComponent(".build/\(configuration)/\(name)"))
            }
        }
        if !keep.contains(current) { keep.append(current) }
        return keep.sorted()
    }

    static func manifest(stackbarPackage: URL, targets: [String], infoPlist: URL? = nil) -> String {
        let escape = { (path: String) in path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let path = escape(stackbarPackage.path)
        // On macOS each helper carries an Info.plist in __TEXT,__info_plist:
        // the App Sandbox refuses to start a bare executable whose signature
        // has no bundle identifier. `sign` writes the plugin's id into it.
        // On Linux `--export-dynamic` exposes `@_cdecl("stackbar_plugin_resources")`
        // to `dlsym` inside `PluginResources`.
        var linkerItems: [String] = []
        if let plist = infoPlist {
            linkerItems.append(".unsafeFlags([\"-Xlinker\", \"-sectcreate\", \"-Xlinker\", \"__TEXT\", \"-Xlinker\", \"__info_plist\", \"-Xlinker\", \"\(escape(plist.path))\"], .when(platforms: [.macOS]))")
        }
        linkerItems.append(".unsafeFlags([\"-Xlinker\", \"--export-dynamic\"], .when(platforms: [.linux]))")
        let linker = ", linkerSettings: [\(linkerItems.joined(separator: ", "))]"
        // SwiftPM names a path dependency after its folder, whatever the
        // package calls itself.
        let identity = stackbarPackage.standardizedFileURL.lastPathComponent.lowercased()
        let lines = targets.map { target in
            "        .executableTarget(name: \"\(target)\", dependencies: [.product(name: \"StackbarKit\", package: \"\(identity)\")], path: \"Sources/\(target)\"\(linker)),"
        }
        return """
        // swift-tools-version: 6.2
        // Generated by Stackbar: one target per plugin version. Edit the plugins'
        // own .swift files, not this one.
        import PackageDescription

        let package = Package(
            name: "StackbarPlugins",
            platforms: [.macOS("26.0")],
            dependencies: [.package(path: "\(path)")],
            targets: [
        \(lines.joined(separator: "\n"))
            ]
        )

        """
    }

    /// Bumped when what a build produces changes, so cached helpers rebuild
    /// (2: the embedded Info.plist).
    static let layoutVersion = 2

    /// The Info.plist linked into every helper. Its bundle identifier is a
    /// placeholder followed by a comment, so `sign` can write the real id
    /// into the binary without changing the section's size.
    static let placeholderID = "io.navbytes.stackbar.plugin-id-placeholder"
    static let placeholderSlot = placeholderID + "</string><!--" + String(repeating: "x", count: 200) + "-->"
    static var placeholderInfoPlist: String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleInfoDictionaryVersion</key>
            <string>6.0</string>
            <key>CFBundleIdentifier</key>
            <string>\(placeholderSlot)
        </dict>
        </plist>

        """
    }

    /// Writes `id` over the placeholder bundle identifier in a helper's bytes.
    static func stampBundleID(_ id: String, into binary: Data) throws -> Data {
        guard id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }) else { throw Failure(diagnostics: [], log: "plugin id \(id) can't be a bundle identifier") }
        let slot = Data(placeholderSlot.utf8)
        let head = id + "</string><!--"
        let padding = slot.count - head.utf8.count - 3
        guard padding >= 0 else { throw Failure(diagnostics: [], log: "plugin id \(id) is too long to sandbox") }
        let replacement = Data((head + String(repeating: "x", count: padding) + "-->").utf8)
        guard let range = binary.range(of: slot), binary[range.upperBound...].range(of: slot) == nil else {
            throw Failure(diagnostics: [], log: "the helper has no Info.plist to stamp; rebuild it")
        }
        var stamped = binary
        stamped.replaceSubrange(range, with: replacement)
        return stamped
    }

    /// A valid, readable module name: `Clock_1a2b3c…`.
    static func targetName(_ name: String, key: String) -> String {
        let letters = name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }
        var base = String(String.UnicodeScalarView(letters)).prefix(40)
        if base.isEmpty || base.first!.isNumber { base = "Plugin" + base }
        return "\(base)_\(key)"
    }

    /// The Swift driver: `STACKBAR_SWIFT`, else `swift` from the PATH (on macOS
    /// /usr/bin/swift is Xcode's shim, there even for apps opened from Finder).
    static var swift: [String] {
        if let custom = ProcessInfo.processInfo.environment["STACKBAR_SWIFT"], !custom.isEmpty { return [custom] }
        return ["swift"]
    }

    /// Whether this machine can build plugins. On macOS, `STACKBAR_SWIFT` or
    /// an active developer directory (Xcode or the Command Line Tools), asked
    /// of `xcode-select`, which unlike the swift shim never shows a dialog.
    public static var hasToolchain: Bool {
        if let custom = ProcessInfo.processInfo.environment["STACKBAR_SWIFT"], !custom.isEmpty { return true }
        #if os(macOS)
        guard let (status, output) = try? run(["/usr/bin/xcode-select", "-p"], timeout: 10), status == 0 else { return false }
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return !path.isEmpty && FileManager.default.fileExists(atPath: path)
        #else
        return true
        #endif
    }

    static let noToolchainMessage = "Stackbar can't build this plugin: this Mac has no Swift, and there is no prebuilt copy of this source. Plugins from the store come prebuilt; to build your own or a changed one, install the Command Line Tools with: xcode-select --install"

    /// Whether a Swift toolchain is installed, in words when it isn't.
    public static func toolchainProblem() -> String? {
        #if os(macOS)
        guard hasToolchain else {
            return "not installed. Store plugins run prebuilt; to write your own, install Xcode or the Command Line Tools with: xcode-select --install"
        }
        #endif
        guard let (status, output) = try? run(swift + ["--version"], timeout: 30), status == 0 else {
            #if os(macOS)
            return "Stackbar builds plugins with Swift. Install Xcode, or the Command Line Tools with: xcode-select --install"
            #else
            return "Stackbar builds plugins with Swift 6.2 or later; install it from swift.org and put swift on the PATH (or set STACKBAR_SWIFT)."
            #endif
        }
        return output.contains("Swift version 6") ? nil : "Stackbar needs Swift 6.2 or later; found: \(output.split(separator: "\n").first ?? "")"
    }

    /// Keeps the end of a long build log, where the errors are.
    static func trimmed(_ log: String, limit: Int = 8000) -> String {
        log.count <= limit ? log : "…\n" + String(log.suffix(limit))
    }

    /// Compiler output lines of the form `file:line:col: error: message`.
    public static func parseDiagnostics(_ log: String) -> [BuildDiagnostic] {
        var seen = Set<String>()
        var result: [BuildDiagnostic] = []
        for line in log.split(whereSeparator: \.isNewline) {
            for severity in BuildDiagnostic.Severity.allCases {
                let marker = ": \(severity.rawValue): "
                guard let range = line.range(of: marker) else { continue }
                let location = line[..<range.lowerBound].split(separator: ":")
                guard location.count >= 3, let lineNumber = Int(location[location.count - 2]), let column = Int(location[location.count - 1]) else { continue }
                let file = location.dropLast(2).joined(separator: ":")
                let diagnostic = BuildDiagnostic(file: file, line: lineNumber, column: column, severity: severity, message: String(line[range.upperBound...]))
                if seen.insert(diagnostic.description).inserted { result.append(diagnostic) }
            }
        }
        return result
    }

    /// SHA-256, first 128 bits in hex. A cached binary is run for any source
    /// with the same key, so the key has to be collision-resistant: with a
    /// weak hash, a signed bundle could be crafted to match the key of a
    /// different, already built plugin and run that one instead.
    static func cacheKey(_ data: Data) -> String {
        String(SHA256.hex(data).prefix(32))
    }

    /// A digest of the StackbarKit and StackbarProtocol sources plugins compile
    /// against (the package's `Sources/StackbarKit` and `Sources/StackbarProtocol`).
    /// The digest is kept per package while its files' names, sizes and
    /// dates stay the same, so asking again (per plugin, per refresh) stats
    /// the sources instead of hashing all of them.
    static func frameworkDigest(_ stackbarPackage: URL) -> String {
        var files: [URL] = []
        var fingerprint = stackbarPackage.path
        for module in ["StackbarKit", "StackbarProtocol"] {
            let folder = stackbarPackage.appendingPathComponent("Sources/\(module)", isDirectory: true)
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            let found = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)?.compactMap { $0 as? URL } ?? [])
                .filter { $0.pathExtension == "swift" }
                .sorted { $0.path < $1.path }
            for file in found {
                let values = try? file.resourceValues(forKeys: Set(keys))
                fingerprint += "|\(file.path)|\(values?.fileSize ?? -1)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
            }
            files += found
        }
        if let cached = digestCache.get(stackbarPackage.path), cached.fingerprint == fingerprint {
            return cached.digest
        }
        var data = Data()
        for file in files {
            data.append(Data(file.lastPathComponent.utf8))
            data.append((try? Data(contentsOf: file)) ?? Data())
        }
        let digest = SHA256.hex(data)
        digestCache.set(stackbarPackage.path, (fingerprint, digest))
        return digest
    }

    private static let digestCache = DigestCache()

    private final class DigestCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (fingerprint: String, digest: String)] = [:]
        func get(_ key: String) -> (fingerprint: String, digest: String)? { lock.withLock { entries[key] } }
        func set(_ key: String, _ value: (fingerprint: String, digest: String)) { lock.withLock { entries[key] = value } }
    }

    public static func sanitizedName(_ name: String) -> String {
        let allowed = name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? Character($0) : "-" }
        let result = String(allowed)
        return result.isEmpty ? "plugin" : result
    }

    /// A file name for per-plugin data (storage, widget snapshots) that is
    /// unique per id. `sanitizedName` maps `dev.a-b.c` and `dev-a.b.c` to the
    /// same name, which would let two plugins share one storage file; here
    /// letters, digits, `-` and `.` stay and every other byte becomes `_XX`.
    public static func dataFileName(_ pluginID: String) -> String {
        var result = ""
        for (index, byte) in pluginID.utf8.enumerated() {
            let scalar = Unicode.Scalar(byte)
            let plain = byte < 0x80 && (CharacterSet.alphanumerics.contains(scalar) || byte == UInt8(ascii: "-") || (byte == UInt8(ascii: ".") && index > 0))
            result += plain ? String(Character(scalar)) : String(format: "_%02X", byte)
        }
        return result.isEmpty ? "_" : result
    }

    static func run(_ arguments: [String], timeout: Double = 600) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        let path = environment["PATH"] ?? ""
        if !path.split(separator: ":").contains("/usr/bin") { environment["PATH"] = path.isEmpty ? "/usr/bin:/bin" : path + ":/usr/bin:/bin" }
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let collected = OutputCollector()
        let reader = Thread {
            collected.data = output.fileHandleForReading.readDataToEndOfFile()
            collected.done.signal()
        }
        reader.start()
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + 5)
            _ = collected.done.wait(timeout: .now() + 5)
            return (-1, String(decoding: collected.data, as: UTF8.self) + "\nbuild timed out after \(Int(timeout))s")
        }
        _ = collected.done.wait(timeout: .now() + 30)
        return (process.terminationStatus, String(decoding: collected.data, as: UTF8.self))
    }

    #if os(macOS)
    /// Signs a copy of the helper ad hoc with App Sandbox entitlements
    /// generated from its manifest, and returns the copy to launch.
    ///
    /// `SandboxTests` checks on a Mac that a helper signed this way can't read
    /// the user's files or open connections beyond its manifest. The app
    /// signs every plugin unless `STACKBAR_SANDBOX=0`.
    ///
    /// The copy lives in `Sandboxed/` in the build cache, one per plugin id,
    /// and is replaced by a rename rather than re-signed in place: macOS
    /// caches a binary's signature, and rewriting a signed file that is
    /// running (a reload) can get the next launch killed. An unchanged binary
    /// with unchanged entitlements is not signed again.
    public func sign(binary: URL, manifest: Manifest) throws -> URL {
        let folder = cacheRoot.appendingPathComponent("Sandboxed", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = Self.dataFileName(manifest.id)
        let signed = folder.appendingPathComponent(name)
        let stampFile = folder.appendingPathComponent(name + ".stamp")
        let entitlements = try SandboxEntitlements.propertyList(for: manifest)
        let attributes = try FileManager.default.attributesOfItem(atPath: binary.path)
        let stamp = Data("\(binary.path)|\((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\((attributes[.size] as? NSNumber)?.intValue ?? 0)|\(SHA256.hex(entitlements))".utf8)
        if FileManager.default.isExecutableFile(atPath: signed.path), (try? Data(contentsOf: stampFile)) == stamp {
            return signed
        }
        let temporary = folder.appendingPathComponent("\(name).\(UUID().uuidString)")
        let entitlementsFile = folder.appendingPathComponent("\(name).entitlements")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Self.stampBundleID(manifest.id, into: Data(contentsOf: binary)).write(to: temporary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temporary.path)
        try entitlements.write(to: entitlementsFile)
        let (status, log) = try Self.run(["codesign", "--force", "--sign", "-", "--identifier", manifest.id, "--entitlements", entitlementsFile.path, temporary.path])
        if status != 0 { throw Failure(diagnostics: [], log: log) }
        guard rename(temporary.path, signed.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        try stamp.write(to: stampFile)
        return signed
    }
    #endif
}

/// A build's output, written by the reader thread and read after it
/// finished or timed out; the lock keeps a timed-out read from racing the
/// write.
final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = Data()
    let done = DispatchSemaphore(value: 0)

    var data: Data {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// An exclusive advisory lock on a file, held until `unlock()`.
final class FileLock {
    private let fd: Int32

    init(_ url: URL) throws {
        fd = open(url.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        flock(fd, LOCK_EX)
    }

    func unlock() {
        flock(fd, LOCK_UN)
        close(fd)
    }
}

public struct BuildDiagnostic: Equatable, Sendable, CustomStringConvertible {
    public enum Severity: String, Sendable, CaseIterable {
        case error, warning
    }

    public var file: String
    public var line: Int
    public var column: Int
    public var severity: Severity
    public var message: String

    public var description: String { "\(file):\(line):\(column): \(severity.rawValue): \(message)" }
}
