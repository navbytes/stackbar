import Foundation
import StackbarProtocol
import Synchronization

/// What the user set for one command. These belong to the user, not the
/// plugin, so they live with the host and survive plugin updates.
public struct CommandPreference: Codable, Equatable, Sendable {
    /// A word typed in the palette that jumps straight to the command: nil
    /// for the command's own default alias, "" for none.
    public var alias: String?
    /// A system-wide shortcut, spelled like a manifest hotkey.
    public var hotkey: String?
    public var enabled: Bool
    public var showInSpotlight: Bool
    /// Whether `stackbar://` links may run it without asking.
    public var linksAllowed: Bool
    /// Whether a root-search command answers what is typed in the
    /// palette's main search; nil for its default (`RootSearchGate.defaultOn`).
    public var inRootSearch: Bool?

    public init(alias: String? = nil, hotkey: String? = nil, enabled: Bool = true, showInSpotlight: Bool = true, linksAllowed: Bool = false, inRootSearch: Bool? = nil) {
        self.alias = alias
        self.hotkey = hotkey
        self.enabled = enabled
        self.showInSpotlight = showInSpotlight
        self.linksAllowed = linksAllowed
        self.inRootSearch = inRootSearch
    }

    private enum CodingKeys: String, CodingKey {
        case alias, hotkey, enabled, showInSpotlight, linksAllowed, mainSearch
        /// Before palette-root-commands: true (the default then) or false.
        case inRootSearch
    }

    // Written by hand so preferences saved before `inRootSearch`, or with
    // the old always-saved switch, still load: an old `true` was only ever
    // the default then, so it loads as unset; an old `false` was a choice.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        alias = try container.decodeIfPresent(String.self, forKey: .alias)
        hotkey = try container.decodeIfPresent(String.self, forKey: .hotkey)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        showInSpotlight = try container.decodeIfPresent(Bool.self, forKey: .showInSpotlight) ?? true
        linksAllowed = try container.decodeIfPresent(Bool.self, forKey: .linksAllowed) ?? false
        if container.contains(.mainSearch) {
            inRootSearch = try container.decodeIfPresent(Bool.self, forKey: .mainSearch)
        } else {
            inRootSearch = try container.decodeIfPresent(Bool.self, forKey: .inRootSearch) == false ? false : nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(alias, forKey: .alias)
        try container.encodeIfPresent(hotkey, forKey: .hotkey)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(showInSpotlight, forKey: .showInSpotlight)
        try container.encode(linksAllowed, forKey: .linksAllowed)
        try container.encodeIfPresent(inRootSearch, forKey: .mainSearch)
    }

    /// The alias in use: the user's, else the command's default; nil for
    /// none.
    public func effectiveAlias(default suggested: String?) -> String? {
        switch alias {
        case .none: return suggested
        case .some(""): return nil
        case .some(let alias): return alias
        }
    }

    public static let `default` = CommandPreference()

    /// Aliases are one word: lowercase letters, digits, or symbols such
    /// as `#` (`# 123` for pull requests).
    public static func normalizedAlias(_ text: String) -> String? {
        let alias = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard (1...24).contains(alias.count), alias.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || aliasSymbols.unicodeScalars.contains($0) }) else { return nil }
        return alias
    }

    /// The symbols an alias may use besides letters and digits.
    public static let aliasSymbols = "-_.#@/>!:?$%&*+=~"
}

/// Command preferences and palette usage, saved in the data directory.
public final class CommandPreferences: Sendable {
    private struct Saved: Codable, Sendable {
        var commands: [CommandKey: CommandPreference] = [:]
        var spotlightEnabled = true
        /// The fallback commands the palette offers, in order; nil for
        /// `PaletteFallbacks.defaults`.
        var fallbacks: [CommandKey]?
    }

    private struct State: Sendable {
        var saved: Saved
        var onChange: (@Sendable () -> Void)?
    }

    private let file: URL?
    private let state: Mutex<State>

    public var onChange: (@Sendable () -> Void)? {
        get { state.withLock { $0.onChange } }
        set { state.withLock { $0.onChange = newValue } }
    }

    public init(file: URL?) {
        self.file = file
        self.state = Mutex(State(saved: JSONFile.read(from: file) ?? Saved()))
    }

    public subscript(_ key: CommandKey) -> CommandPreference {
        state.withLock { $0.saved.commands[key] ?? .default }
    }

    /// The commands' Spotlight switch for all of Stackbar.
    public var spotlightEnabled: Bool {
        get { state.withLock { $0.saved.spotlightEnabled } }
        set {
            let (snapshot, callback) = state.withLock { state -> (Saved, (@Sendable () -> Void)?) in
                state.saved.spotlightEnabled = newValue
                return (state.saved, state.onChange)
            }
            save(snapshot, callback: callback)
        }
    }

    /// The fallback commands the user chose, in order; nil until they
    /// choose (`PaletteFallbacks.defaults` then).
    public var fallbacks: [CommandKey]? {
        get { state.withLock { $0.saved.fallbacks } }
        set {
            let (snapshot, callback) = state.withLock { state -> (Saved, (@Sendable () -> Void)?) in
                state.saved.fallbacks = newValue
                return (state.saved, state.onChange)
            }
            save(snapshot, callback: callback)
        }
    }

    public var all: [CommandKey: CommandPreference] {
        state.withLock { $0.saved.commands }
    }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case badAlias(String)
        case aliasTaken(String, by: CommandKey)
        case badHotkey(String)
        case hotkeyTaken(String, by: String)

        public var description: String {
            switch self {
            case .badAlias(let alias): return "\"\(alias)\" can't be an alias; use one word of letters, digits or symbols like # or -"
            case .aliasTaken(let alias, let key): return "\"\(alias)\" is already the alias of \(key)"
            case .badHotkey(let hotkey): return "\(hotkey) needs cmd, ctrl or option plus one letter, digit, space or f1...f12"
            case .hotkeyTaken(let hotkey, let owner): return "\(hotkey) is already used by \(owner)"
            }
        }
    }

    /// Sets one command's preference after checking the alias and hotkey.
    /// `otherHotkeys` are shortcuts used elsewhere (plugin hotkeys, the
    /// palette's own), by who uses them.
    ///
    /// An alias of nil keeps the command's default alias and "" has none.
    /// `otherAliases` are the default aliases other commands use now, by
    /// alias: a new alias may not take one.
    public func set(_ preference: CommandPreference, for key: CommandKey, otherHotkeys: [String: String] = [:],
                    otherAliases: [String: CommandKey] = [:]) throws {
        var preference = preference
        if let alias = preference.alias, !alias.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let normalized = CommandPreference.normalizedAlias(alias) else { throw Problem.badAlias(alias) }
            if let owner = state.withLock({ $0.saved.commands.first(where: { $0.key != key && $0.value.alias == normalized })?.key }) {
                throw Problem.aliasTaken(normalized, by: owner)
            }
            if let owner = otherAliases[normalized], owner != key {
                throw Problem.aliasTaken(normalized, by: owner)
            }
            preference.alias = normalized
        } else if preference.alias != nil {
            preference.alias = ""
        }
        if let hotkey = preference.hotkey, !hotkey.isEmpty {
            guard let spec = HotKeySpec(hotkey) else { throw Problem.badHotkey(hotkey) }
            for (other, owner) in otherHotkeys where HotKeySpec(other) == spec {
                throw Problem.hotkeyTaken(hotkey, by: owner)
            }
            if let owner = state.withLock({ $0.saved.commands.first(where: { $0.key != key && $0.value.hotkey.flatMap(HotKeySpec.init) == spec })?.key }) {
                throw Problem.hotkeyTaken(hotkey, by: owner.description)
            }
        } else {
            preference.hotkey = nil
        }
        let (snapshot, callback) = state.withLock { state -> (Saved, (@Sendable () -> Void)?) in
            if preference == .default { state.saved.commands[key] = nil } else { state.saved.commands[key] = preference }
            return (state.saved, state.onChange)
        }
        save(snapshot, callback: callback)
    }

    /// The command an alias names, if any.
    public func command(forAlias alias: String) -> CommandKey? {
        let alias = alias.lowercased()
        return state.withLock { $0.saved.commands.first(where: { $0.value.alias == alias })?.key }
    }

    /// Moves the command preferences of plugin `from` to the commands with
    /// the same ids in plugin `to` (those `carries` accepts), unless that
    /// command already has one of its own. The old command keeps nothing,
    /// so a hotkey is never registered twice. Returns the commands that
    /// moved, by their new key.
    @discardableResult
    public func move(pluginID from: String, to: String, carries: (String) -> Bool = { _ in true }) -> [CommandKey] {
        let (moved, snapshot, callback): ([CommandKey], Saved, (@Sendable () -> Void)?) = state.withLock { state in
            var moved: [CommandKey] = []
            for (key, preference) in state.saved.commands where key.pluginID == from && carries(key.commandID) {
                let target = CommandKey(pluginID: to, commandID: key.commandID)
                state.saved.commands[key] = nil
                if state.saved.commands[target] == nil {
                    state.saved.commands[target] = preference
                    moved.append(target)
                }
            }
            return (moved.sorted(), state.saved, state.onChange)
        }
        save(snapshot, callback: callback)
        return moved
    }

    /// Drops the preferences of commands that no longer exist.
    public func retain(only keys: Set<CommandKey>) {
        let (changed, snapshot, callback): (Bool, Saved, (@Sendable () -> Void)?) = state.withLock { state in
            let before = state.saved.commands.count
            state.saved.commands = state.saved.commands.filter { keys.contains($0.key) }
            return (state.saved.commands.count != before, state.saved, state.onChange)
        }
        if changed { save(snapshot, callback: callback) }
    }

    private func save(_ snapshot: Saved, callback: (@Sendable () -> Void)?) {
        if let file {
            try? JSONFile.write(snapshot, to: file, encoder: .readable)
        }
        callback?()
    }
}

/// How often and how recently each palette entry was used, decaying with a
/// 14-day half-life, so what you use now ranks first.
public final class PaletteUsage: Sendable {
    private struct Use: Codable, Sendable {
        var score: Double
        var last: Date
    }

    public static let halfLife: Double = 14 * 24 * 3600
    private let writer: DeferredFileWriter?
    private let uses: Mutex<[String: Use]>
    private let now: @Sendable () -> Date

    public init(file: URL?, now: @escaping @Sendable () -> Date = Date.init) {
        writer = file.map(DeferredFileWriter.init)
        self.now = now
        self.uses = Mutex(JSONFile.read(from: file) ?? [:])
    }

    /// Records one use of the entry with this id.
    public func record(_ id: String) {
        let time = now()
        uses.withLock { uses in
            let current = uses[id].map { $0.score * Self.decay(from: $0.last, to: time) } ?? 0
            uses[id] = Use(score: current + 1, last: time)
            if uses.count > 2000 {
                let oldest = uses.sorted { $0.value.last < $1.value.last }.prefix(uses.count - 2000).map(\.key)
                for key in oldest { uses[key] = nil }
            }
        }
        save(wait: false)
    }

    /// Returns once every change so far is written to the file.
    public func flush() { writer?.flush() }

    /// Carries the use of plugin `from`'s commands and root rows over to
    /// plugin `to` (see `PaletteMemory.carried`), adding to what is there.
    public func move(pluginID from: String, to: String, carries: (String) -> Bool = { _ in true }) {
        uses.withLock { uses in
            for (id, use) in uses {
                guard let target = PaletteMemory.carried(id, from: from, to: to, carries: carries) else { continue }
                uses[id] = nil
                if let existing = uses[target] {
                    uses[target] = Use(score: existing.score + use.score, last: max(existing.last, use.last))
                } else {
                    uses[target] = use
                }
            }
        }
        save()
    }

    /// Forgets one entry's use (⌘K's Reset Ranking).
    public func forget(_ id: String) {
        uses.withLock { $0[id] = nil }
        save()
    }

    /// Forgets every use (Settings' Clear Search History).
    public func clear() {
        uses.withLock { $0 = [:] }
        save()
    }

    /// The decayed use count of an entry (0 when never used).
    public func score(_ id: String) -> Double {
        let time = now()
        return uses.withLock { $0[id].map { $0.score * Self.decay(from: $0.last, to: time) } ?? 0 }
    }

    /// How long "Recent" in the palette remembers a use.
    public static let recentWindow: TimeInterval = 7 * 24 * 3600

    /// Used within the last week: what the palette lists under Recent. A
    /// decayed score never reaches zero, so the score can't say this.
    public func isRecent(_ id: String) -> Bool {
        let time = now()
        return uses.withLock { $0[id].map { time.timeIntervalSince($0.last) < Self.recentWindow } ?? false }
    }

    static func decay(from: Date, to: Date) -> Double {
        pow(0.5, max(0, to.timeIntervalSince(from)) / halfLife)
    }

    /// Writes the file off this thread; `wait` holds the caller until it is
    /// written. A use on Return doesn't wait.
    private func save(wait: Bool = true) {
        guard let writer else { return }
        let snapshot = uses.withLock { $0 }
        writer.write { try? JSONEncoder().encode(snapshot) }
        if wait { writer.flush() }
    }
}
