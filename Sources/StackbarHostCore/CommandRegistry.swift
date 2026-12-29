import Foundation
import StackbarProtocol
import Synchronization

/// Names one command across all plugins: `dev.navbytes.pr-cockpit/search`.
public struct CommandKey: Hashable, Codable, Sendable, CustomStringConvertible, Comparable {
    public var pluginID: String
    public var commandID: String

    public init(pluginID: String, commandID: String) {
        self.pluginID = pluginID
        self.commandID = commandID
    }

    /// Parses `plugin-id/command-id`.
    public init?(_ text: String) {
        guard let slash = text.lastIndex(of: "/") else { return nil }
        let plugin = String(text[..<slash])
        let command = String(text[text.index(after: slash)...])
        guard !plugin.isEmpty, CommandSpec.isValidID(command) else { return nil }
        self.init(pluginID: plugin, commandID: command)
    }

    public var description: String { "\(pluginID)/\(commandID)" }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let key = CommandKey(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a command key: \(text)"))
        }
        self = key
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    public static func < (lhs: CommandKey, rhs: CommandKey) -> Bool { lhs.description < rhs.description }
}

/// Every installed plugin's last-known commands, saved to disk so they can
/// be searched, indexed, given aliases and hotkeys, and started while their
/// plugin is restarting or not yet running.
///
/// Thread-safe; `onChange` runs after every change that altered something.
public final class CommandRegistry: Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var pluginID: String
        public var pluginName: String
        public var spec: CommandSpec

        public var key: CommandKey { CommandKey(pluginID: pluginID, commandID: spec.id) }

        public init(pluginID: String, pluginName: String, spec: CommandSpec) {
            self.pluginID = pluginID
            self.pluginName = pluginName
            self.spec = spec
        }
    }

    private struct Plugin: Codable, Sendable {
        var name: String
        var commands: [CommandSpec]
    }

    private struct State: Sendable {
        var plugins: [String: Plugin] = [:]
        var order: [String] = []
        var onChange: (@Sendable () -> Void)?
    }

    private let file: URL?
    private let state: Mutex<State>

    public var onChange: (@Sendable () -> Void)? {
        get { state.withLock { $0.onChange } }
        set { state.withLock { $0.onChange = newValue } }
    }

    /// `file` nil keeps everything in memory (for tests and `stackbarctl`).
    public init(file: URL?) {
        self.file = file
        var initial = State()
        if let saved: [String: Plugin] = JSONFile.read(from: file) {
            initial.plugins = saved
            initial.order = saved.keys.sorted()
        }
        self.state = Mutex(initial)
    }

    /// The valid commands among `specs` and a line for each one dropped.
    public static func validate(_ specs: [CommandSpec]) -> (valid: [CommandSpec], problems: [String]) {
        var valid: [CommandSpec] = []
        var problems: [String] = []
        var seen = Set<String>()
        for spec in specs {
            let issues = spec.problems
            if !issues.isEmpty {
                problems += issues
            } else if !seen.insert(spec.id).inserted {
                problems.append("two commands use the id \(spec.id); the second is ignored")
            } else if valid.count >= CommandSpec.maxCommands {
                problems.append("more than \(CommandSpec.maxCommands) commands; the rest are ignored")
                break
            } else {
                valid.append(spec)
            }
        }
        return (valid, problems)
    }

    /// Replaces one plugin's commands. Returns the problems with dropped ones.
    @discardableResult
    public func update(pluginID: String, pluginName: String, specs: [CommandSpec]) -> [String] {
        let (valid, problems) = Self.validate(specs)
        let (changed, snapshot, callback): (Bool, [String: Plugin], (@Sendable () -> Void)?) = state.withLock { state in
            let next = Plugin(name: pluginName, commands: valid)
            if let current = state.plugins[pluginID], current.name == next.name, current.commands == next.commands {
                return (false, [:], nil)
            }
            if state.plugins[pluginID] == nil { state.order.append(pluginID) }
            state.plugins[pluginID] = next
            return (true, state.plugins, state.onChange)
        }
        if changed {
            if let file { try? JSONFile.write(snapshot, to: file, encoder: .readable) }
            callback?()
        }
        return problems
    }

    /// Keeps the plugins in the order the app lists them.
    public func setOrder(_ pluginIDs: [String]) {
        state.withLock { state in state.order = pluginIDs + state.order.filter { !pluginIDs.contains($0) } }
    }

    /// Forgets a plugin (it was uninstalled).
    public func remove(pluginID: String) {
        let (removed, snapshot, callback): (Bool, [String: Plugin], (@Sendable () -> Void)?) = state.withLock { state in
            state.order.removeAll { $0 == pluginID }
            let didRemove = state.plugins.removeValue(forKey: pluginID) != nil
            return (didRemove, didRemove ? state.plugins : [:], state.onChange)
        }
        if removed {
            if let file { try? JSONFile.write(snapshot, to: file, encoder: .readable) }
            callback?()
        }
    }

    /// Forgets every plugin not in `pluginIDs` (left over from an uninstall
    /// while the app was not running).
    public func retain(only pluginIDs: Set<String>) {
        let (removed, snapshot, callback): (Bool, [String: Plugin], (@Sendable () -> Void)?) = state.withLock { state in
            let gone = state.plugins.keys.filter { !pluginIDs.contains($0) }
            for id in gone { state.plugins[id] = nil }
            state.order.removeAll { !pluginIDs.contains($0) }
            return (!gone.isEmpty, !gone.isEmpty ? state.plugins : [:], state.onChange)
        }
        if removed {
            if let file { try? JSONFile.write(snapshot, to: file, encoder: .readable) }
            callback?()
        }
    }

    public var entries: [Entry] {
        state.withLock { state in
            state.order.flatMap { id -> [Entry] in
                guard let plugin = state.plugins[id] else { return [] }
                return plugin.commands.map { Entry(pluginID: id, pluginName: plugin.name, spec: $0) }
            }
        }
    }

    public func entry(_ key: CommandKey) -> Entry? {
        state.withLock { state in
            guard let plugin = state.plugins[key.pluginID], let spec = plugin.commands.first(where: { $0.id == key.commandID }) else { return nil }
            return Entry(pluginID: key.pluginID, pluginName: plugin.name, spec: spec)
        }
    }

    public func commands(for pluginID: String) -> [CommandSpec] {
        state.withLock { $0.plugins[pluginID]?.commands ?? [] }
    }
}

extension CommandKey: CodingKeyRepresentable {
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public var codingKey: CodingKey { Key(stringValue: description) }

    public init?<T: CodingKey>(codingKey: T) {
        self.init(codingKey.stringValue)
    }
}
