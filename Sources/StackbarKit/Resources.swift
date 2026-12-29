import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Read-only files bundled in a folder plugin's `Resources/` directory.
///
/// When compiled by `PluginBuilder` (the Stackbar app, `stackbarctl`, and
/// prebuilt store helpers), resources are embedded directly inside the helper
/// executable so the plugin remains a single sandboxed binary with zero
/// filesystem access. When built directly with SwiftPM (`swift build` /
/// `swift test`), resources fall back to `STACKBAR_PLUGIN_RESOURCES` or an
/// adjacent SwiftPM `.bundle/Resources` folder.
public enum PluginResources {
    public enum ResourceError: Error, CustomStringConvertible, Equatable, Sendable {
        case notFound(String)

        public var description: String {
            switch self {
            case .notFound(let path): return "resource not found: \(path)"
            }
        }
    }

    private typealias Fetcher = @convention(c) (UnsafeMutablePointer<Int>) -> UnsafePointer<UInt8>?

    private static let all: [String: Data] = loadAll()

    /// Raw bytes of a file inside the plugin's `Resources/` folder, e.g.
    /// `"emojis.json"` or `"icons/badge.svg"`.
    public static func data(_ path: String) -> Data? {
        all[normalize(path)]
    }

    /// UTF-8 text of a file inside the plugin's `Resources/` folder.
    public static func text(_ path: String, encoding: String.Encoding = .utf8) -> String? {
        data(path).flatMap { String(data: $0, encoding: encoding) }
    }

    /// Decodes a JSON file inside the plugin's `Resources/` folder.
    public static func json<T: Decodable>(_ type: T.Type, from path: String, decoder: JSONDecoder = JSONDecoder()) throws -> T {
        let normalized = normalize(path)
        guard let bytes = all[normalized] else { throw ResourceError.notFound(normalized) }
        return try decoder.decode(type, from: bytes)
    }

    /// Sorted relative paths of all bundled resources.
    public static var paths: [String] {
        all.keys.sorted()
    }

    static func normalize(_ path: String) -> String {
        var result = path.replacingOccurrences(of: "\\", with: "/")
        while result.hasPrefix("./") { result.removeFirst(2) }
        while result.hasPrefix("/") { result.removeFirst() }
        if result.hasPrefix("Resources/") { result.removeFirst("Resources/".count) }
        return result
    }

    private static func loadAll() -> [String: Data] {
        if let embedded = loadEmbedded() { return embedded }
        if let directory = fallbackDirectory() { return loadDirectory(directory) }
        return [:]
    }

    private static func loadEmbedded() -> [String: Data]? {
        #if canImport(Darwin)
        let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        #else
        let handle: UnsafeMutableRawPointer? = nil // RTLD_DEFAULT
        #endif
        guard let symbol = dlsym(handle, "stackbar_plugin_resources") else { return nil }
        let fetch = unsafeBitCast(symbol, to: Fetcher.self)
        var length = 0
        guard let pointer = fetch(&length), length > 0 else { return [:] }
        let payload = Data(bytes: pointer, count: length)
        guard let encoded = try? JSONDecoder().decode([String: String].self, from: payload) else { return [:] }
        var decoded: [String: Data] = [:]
        decoded.reserveCapacity(encoded.count)
        for (path, value) in encoded {
            if let bytes = Data(base64Encoded: value) {
                decoded[normalize(path)] = bytes
            }
        }
        return decoded
    }

    static func bundleDirectory(for executable: URL) -> URL? {
        let dir = executable.deletingLastPathComponent()
        let name = executable.lastPathComponent
        let suffixes = ["_\(name).bundle", "_\(name).resources"]
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let matched = items.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first { item in suffixes.contains { item.lastPathComponent.hasSuffix($0) } }
        guard let bundle = matched else { return nil }
        for candidate in ["Contents/Resources/Resources", "Contents/Resources", "Resources", ""] {
            let url = candidate.isEmpty ? bundle : bundle.appendingPathComponent(candidate, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    private static func fallbackDirectory() -> URL? {
        if let env = ProcessInfo.processInfo.environment["STACKBAR_PLUGIN_RESOURCES"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath(),
           let bundle = bundleDirectory(for: executable) {
            return bundle
        }
        return nil
    }

    private static func loadDirectory(_ root: URL) -> [String: Data] {
        let base = root.standardizedFileURL
        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [:] }
        var result: [String: Data] = [:]
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        for case let file as URL in enumerator {
            let standardized = file.standardizedFileURL
            guard (try? standardized.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  standardized.path.hasPrefix(prefix),
                  let data = try? Data(contentsOf: standardized) else { continue }
            let relative = String(standardized.path.dropFirst(prefix.count))
            result[normalize(relative)] = data
        }
        return result
    }
}

extension Stackbar {
    /// Raw bytes of a file bundled in this plugin's `Resources/` directory,
    /// e.g. `Stackbar.resource("emojis.json")` or `Stackbar.resource("icons/badge.svg")`.
    public static func resource(_ path: String) -> Data? {
        PluginResources.data(path)
    }

    /// UTF-8 text of a file bundled in this plugin's `Resources/` directory.
    public static func resourceText(_ path: String, encoding: String.Encoding = .utf8) -> String? {
        PluginResources.text(path, encoding: encoding)
    }

    /// Decodes a JSON file bundled in this plugin's `Resources/` directory.
    public static func resourceJSON<T: Decodable>(_ type: T.Type, from path: String, decoder: JSONDecoder = JSONDecoder()) throws -> T {
        try PluginResources.json(type, from: path, decoder: decoder)
    }

    /// Relative paths of all files bundled in this plugin's `Resources/` directory.
    public static var resourcePaths: [String] {
        PluginResources.paths
    }
}
