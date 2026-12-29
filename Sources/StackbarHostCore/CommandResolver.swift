import Foundation
import StackbarProtocol

/// Finds the program a declared command name means.
///
/// A bare name is looked up on one fixed search path, never the user's PATH:
/// PATH can be changed by a dotfile or point into a folder anyone can write
/// to, and what the user approved must stay the program that runs.
public struct CommandResolver: Sendable {
    /// The system's folders, then where Docker Desktop and OrbStack keep
    /// their `docker` when it isn't linked into /usr/local/bin.
    public static let builtInSearchPath = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
                                           "/Applications/Docker.app/Contents/Resources/bin", NSHomeDirectory() + "/.orbstack/bin"]

    /// Folders the user added in Settings (UserDefaults, one per line), such
    /// as ~/.cargo/bin or a version manager's shims.
    public static let extraFoldersKey = "commandSearchPath"

    /// The added folders that count: absolute (after `~`), each once, and
    /// not one Stackbar already searches.
    public static func extraFolders(_ text: String?) -> [String] {
        var seen = Set(builtInSearchPath)
        return (text ?? "").split(whereSeparator: { $0 == "\n" || $0 == ":" }).compactMap { line in
            var folder = line.trimmingCharacters(in: .whitespaces)
            if folder == "~" || folder.hasPrefix("~/") { folder = NSHomeDirectory() + folder.dropFirst() }
            while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
            guard folder.hasPrefix("/"), !folder.contains("\0"), seen.insert(folder).inserted else { return nil }
            return folder
        }
    }

    /// Where commands are looked for, in order, reading extra folders from
    /// `defaults`. The added folders come last, so they add programs without
    /// changing which one a name already runs (and so what a plugin was
    /// approved to run).
    public static func searchPath(defaults: UserDefaults) -> [String] {
        builtInSearchPath + extraFolders(defaults.string(forKey: extraFoldersKey))
    }

    public static var searchPath: [String] {
        searchPath(defaults: .standard)
    }

    public static func standard(defaults: UserDefaults) -> CommandResolver {
        CommandResolver(directories: searchPath(defaults: defaults))
    }

    public static var standard: CommandResolver { standard(defaults: .standard) }

    /// Programs that run whatever they are given, flagged on the install
    /// sheet as able to run any program.
    public static let interpreters: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "env", "osascript", "xargs", "sudo",
        "python", "python3", "node", "deno", "bun", "ruby", "perl", "php", "swift", "lua", "tclsh", "pwsh",
    ]

    public var directories: [String]
    private let isExecutable: @Sendable (String) -> Bool

    public init(directories: [String] = CommandResolver.searchPath, isExecutable: @escaping @Sendable (String) -> Bool = CommandResolver.isExecutableFile) {
        self.directories = directories
        self.isExecutable = isExecutable
    }

    /// The absolute path `name` runs, or `nil` when there is none. An
    /// absolute name resolves to itself when it is an executable file.
    public func resolve(_ name: String) -> String? {
        guard Self.isValidName(name) else { return nil }
        if name.hasPrefix("/") {
            let path = URL(fileURLWithPath: name).standardizedFileURL.path
            return isExecutable(path) ? path : nil
        }
        for directory in directories {
            let path = directory + "/" + name
            if isExecutable(path) { return path }
        }
        return nil
    }

    /// Every declared name with what it resolves to now.
    public func resolve(all names: [String]) -> [String: String] {
        names.reduce(into: [:]) { result, name in
            if let path = resolve(name) { result[name] = path }
        }
    }

    /// A bare name (no slash) or an absolute path; nothing relative.
    public static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 1024, !name.contains("\0") else { return false }
        if name.hasPrefix("/") { return true }
        return !name.contains("/") && name != "." && name != ".."
    }

    public static func isInterpreter(_ nameOrPath: String) -> Bool {
        let base = (nameOrPath as NSString).lastPathComponent
        if interpreters.contains(base) { return true }
        // python3.12, ruby3.3, node20…
        let stem = String(base.prefix { !$0.isNumber && $0 != "." })
        return ["python", "ruby", "node", "perl", "php", "lua"].contains(stem)
    }

    @Sendable public static func isExecutableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }
}

extension Manifest {
    /// Every command name the manifest's `.run` capabilities declare.
    public var runCommands: [String] {
        capabilities.flatMap { capability -> [String] in
            if case .run(let commands) = capability { return commands }
            return []
        }
    }
}
