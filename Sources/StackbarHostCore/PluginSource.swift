import Foundation

/// A plugin's source on disk: either a single `.swift` file (`Foo.swift`) or a
/// folder containing `Plugin.swift` (or `plugin.swift`), optional sibling/nested
/// `.swift` files, and an optional `Resources/` directory.
public enum PluginSource {
    /// Canonical entry filename for a folder plugin.
    public static let entryFileName = "Plugin.swift"
    /// Directory name inside a folder plugin whose files are embedded as resources.
    public static let resourcesDirectoryName = "Resources"

    /// Limits that keep signed source bundles fast and safe to distribute.
    public static let maxFiles = 128
    public static let maxResourceFileBytes = 1_048_576 // 1 MiB
    public static let maxTotalResourceBytes = 4_194_304 // 4 MiB

    public struct Snapshot: Equatable, Sendable {
        public var isFolder: Bool
        /// Entry filename (e.g. `"Plugin.swift"` or `"Clock.swift"`).
        public var entryFile: String
        /// Swift sources keyed by normalized relative path.
        public var swiftFiles: [String: Data]
        /// Resource files keyed by normalized relative path inside `Resources/`.
        public var resources: [String: Data]
        /// Canonical SHA-256 digest (file SHA-256 for single-file plugins;
        /// canonical `stackbartree/1` digest for folder plugins).
        public var sourceDigest: String

        public init(isFolder: Bool, entryFile: String, swiftFiles: [String: Data], resources: [String: Data], sourceDigest: String) {
            self.isFolder = isFolder
            self.entryFile = entryFile
            self.swiftFiles = swiftFiles
            self.resources = resources
            self.sourceDigest = sourceDigest
        }
    }

    public enum SourceError: Error, CustomStringConvertible, Equatable, Sendable {
        case notAPluginSource(String)
        case missingEntryFile(String)
        case forbiddenMainSwift(String)
        case invalidPath(String)
        case tooManyFiles(Int)
        case resourceTooLarge(String, Int)
        case totalResourcesTooLarge(Int)
        case unreadableUTF8(String)

        public var description: String {
            switch self {
            case .notAPluginSource(let path):
                return "\(path) is neither a .swift file nor a plugin folder containing \(entryFileName)"
            case .missingEntryFile(let path):
                return "\(path) has no \(entryFileName) entry file"
            case .forbiddenMainSwift(let path):
                return "\(path) contains main.swift; rename it to \(entryFileName) because Swift forbids combining main.swift with @main"
            case .invalidPath(let path):
                return "invalid relative path inside plugin: \(path)"
            case .tooManyFiles(let count):
                return "plugin has \(count) files (limit \(maxFiles))"
            case .resourceTooLarge(let path, let size):
                return "resource \(path) is \(size) bytes (limit \(maxResourceFileBytes))"
            case .totalResourcesTooLarge(let size):
                return "plugin resources total \(size) bytes (limit \(maxTotalResourceBytes))"
            case .unreadableUTF8(let path):
                return "\(path) is not valid UTF-8"
            }
        }
    }

    /// Whether `name` is an accepted entry filename (`Plugin.swift` or `plugin.swift`).
    public static func isEntryFileName(_ name: String) -> Bool {
        name == "Plugin.swift" || name == "plugin.swift"
    }

    /// Whether `url` points to a directory on disk.
    public static func isDirectory(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }

    /// The entry file (`Plugin.swift`, or `plugin.swift` if lowercase) at the
    /// top level of `directory`, preserving its real on-disk filename.
    public static func entryFile(in directory: URL) -> URL? {
        guard isDirectory(directory),
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: [.skipsHiddenFiles]
              ) else { return nil }
        let matches = entries.filter {
            isEntryFileName($0.lastPathComponent)
                && ((try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true)
        }
        return matches.first { $0.lastPathComponent == entryFileName } ?? matches.first
    }

    /// Whether `url` is a loadable plugin source (`.swift` regular file or a
    /// folder containing `Plugin.swift` / `plugin.swift`).
    public static func isPluginSource(_ url: URL) -> Bool {
        if isDirectory(url) { return entryFile(in: url) != nil }
        return url.pathExtension == "swift"
    }

    /// Top-level single-file `.swift` plugins and folder plugins in `directory`,
    /// sorted by filename. Hidden entries are ignored.
    public static func discover(in directory: URL) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return entries.filter { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isDirectory == true { return entryFile(in: url) != nil }
            return values?.isRegularFile == true && url.pathExtension == "swift"
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Display name stem for a plugin source (`Foo.swift` -> `Foo`, `Foo/` -> `Foo`).
    public static func stem(of url: URL) -> String {
        isDirectory(url) ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
    }

    /// Validates a normalized POSIX relative path inside a folder plugin or bundle.
    public static func validateRelativePath(_ path: String) throws {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.contains("\\"),
              !path.contains("\0"),
              !path.contains("\n"),
              !path.contains("\r"),
              !path.contains("\t") else {
            throw SourceError.invalidPath(path)
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments {
            guard !segment.isEmpty, segment != ".", segment != "..", !segment.hasPrefix(".") else {
                throw SourceError.invalidPath(path)
            }
        }
    }

    /// Canonical tree digest for a folder plugin's Swift files and resources.
    public static func treeDigest(swiftFiles: [String: Data], resources: [String: Data]) -> String {
        var canonical = Data("stackbartree/1\n".utf8)
        for path in swiftFiles.keys.sorted() {
            let hash = SHA256.hex(swiftFiles[path] ?? Data())
            canonical.append(Data("swift\t\(path)\t\(hash)\n".utf8))
        }
        for path in resources.keys.sorted() {
            let hash = SHA256.hex(resources[path] ?? Data())
            canonical.append(Data("resource\t\(path)\t\(hash)\n".utf8))
        }
        return SHA256.hex(canonical)
    }

    /// Reads a single-file or folder plugin into a validated, deterministic `Snapshot`.
    public static func load(_ url: URL) throws -> Snapshot {
        if isDirectory(url) {
            return try loadFolder(url)
        }
        guard url.pathExtension == "swift" else {
            throw SourceError.notAPluginSource(url.path)
        }
        let data = try Data(contentsOf: url)
        return Snapshot(
            isFolder: false,
            entryFile: url.lastPathComponent,
            swiftFiles: [url.lastPathComponent: data],
            resources: [:],
            sourceDigest: SHA256.hex(data)
        )
    }

    /// Fast stat-only fingerprint for live-reload watching without reading file bytes.
    public static func fingerprint(of url: URL) -> String? {
        if !isDirectory(url) {
            guard url.pathExtension == "swift",
                  let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
            return "\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)-\(values.fileSize ?? 0)"
        }
        guard entryFile(in: url) != nil else { return nil }
        let base = url.standardizedFileURL
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var lines: [String] = []
        for case let item as URL in enumerator {
            let standardized = item.standardizedFileURL
            guard standardized.path.hasPrefix(prefix) else { continue }
            let relative = String(standardized.path.dropFirst(prefix.count))
            let values = try? standardized.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
            if values?.isDirectory == true {
                if relative == "Tests" { enumerator.skipDescendants() }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            let inResources = relative.hasPrefix(resourcesDirectoryName + "/")
            if inResources || standardized.pathExtension == "swift" {
                lines.append("\(relative):\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0):\(values?.fileSize ?? 0)")
            }
        }
        return lines.sorted().joined(separator: "\n")
    }

    private static func loadFolder(_ directory: URL) throws -> Snapshot {
        guard let entry = entryFile(in: directory) else {
            throw SourceError.missingEntryFile(directory.path)
        }
        let base = directory.resolvingSymlinksInPath().standardizedFileURL
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"

        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw SourceError.notAPluginSource(directory.path)
        }

        var swiftFiles: [String: Data] = [:]
        var resources: [String: Data] = [:]
        var totalResourceBytes = 0

        for case let item as URL in enumerator {
            let standardized = item.standardizedFileURL
            guard standardized.path.hasPrefix(prefix) else { continue }
            let relative = String(standardized.path.dropFirst(prefix.count))
            let values = try standardized.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            if values.isDirectory == true {
                if relative == "Tests" { enumerator.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true else { continue }
            // Refuse symlinks that resolve outside the plugin folder.
            if values.isSymbolicLink == true {
                let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path.hasPrefix(prefix) else {
                    throw SourceError.invalidPath(relative)
                }
            }

            if relative.hasPrefix(resourcesDirectoryName + "/") {
                let resourcePath = String(relative.dropFirst(resourcesDirectoryName.count + 1))
                try validateRelativePath(resourcePath)
                let data = try Data(contentsOf: standardized)
                if data.count > maxResourceFileBytes {
                    throw SourceError.resourceTooLarge(resourcePath, data.count)
                }
                totalResourceBytes += data.count
                if totalResourceBytes > maxTotalResourceBytes {
                    throw SourceError.totalResourcesTooLarge(totalResourceBytes)
                }
                resources[resourcePath] = data
            } else if standardized.pathExtension == "swift" {
                try validateRelativePath(relative)
                if relative == "main.swift" {
                    throw SourceError.forbiddenMainSwift(directory.path)
                }
                let data = try Data(contentsOf: standardized)
                guard String(data: data, encoding: .utf8) != nil else {
                    throw SourceError.unreadableUTF8(relative)
                }
                swiftFiles[relative] = data
            }
        }

        let totalCount = swiftFiles.count + resources.count
        if totalCount > maxFiles {
            throw SourceError.tooManyFiles(totalCount)
        }
        guard swiftFiles[entry.lastPathComponent] != nil else {
            throw SourceError.missingEntryFile(directory.path)
        }

        return Snapshot(
            isFolder: true,
            entryFile: entry.lastPathComponent,
            swiftFiles: swiftFiles,
            resources: resources,
            sourceDigest: treeDigest(swiftFiles: swiftFiles, resources: resources)
        )
    }
}
