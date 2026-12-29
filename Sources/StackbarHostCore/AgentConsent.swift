import Foundation
import StackbarProtocol
import Synchronization

/// Which plugin tools agents may use, as the user set them in Settings →
/// Agents. Saved in the data directory, so it survives plugin updates.
///
/// A tool is allowed unless the user turned it off, or the plugin marked it
/// `optIn` and the user hasn't turned it on. `stackbar_read` (a plugin's
/// panel as text) follows the same rule under the name `panel`, and is
/// opt-in for a plugin with any opt-in tool: a panel shows the same data.
public final class AgentConsent: Sendable {
    /// The pseudo-tool that stands for reading a plugin's panel.
    public static let panel = "panel"

    private struct State: Sendable {
        /// The user's choices by plugin id, then tool name.
        var saved: [String: [String: Bool]]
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
        self.state = Mutex(State(saved: JSONFile.read(from: file) ?? [:]))
    }

    /// Whether agents may call `tool` of a plugin whose tools are `specs`.
    public func allows(pluginID: String, tool: String, specs: [ToolSpec]) -> Bool {
        if let choice = state.withLock({ $0.saved[pluginID]?[tool] }) { return choice }
        return !Self.isOptIn(tool, specs: specs)
    }

    /// What applies when the user hasn't chosen.
    public static func isOptIn(_ tool: String, specs: [ToolSpec]) -> Bool {
        if tool == panel { return specs.contains(where: \.optIn) }
        return specs.first { $0.name == tool }?.optIn ?? false
    }

    /// Records the user's choice; one that matches the default is forgotten,
    /// so a later change to the plugin's default still applies.
    public func set(_ allowed: Bool, pluginID: String, tool: String, specs: [ToolSpec]) {
        let (snapshot, callback) = state.withLock { state -> ([String: [String: Bool]], (@Sendable () -> Void)?) in
            var tools = state.saved[pluginID] ?? [:]
            tools[tool] = allowed == !Self.isOptIn(tool, specs: specs) ? nil : allowed
            state.saved[pluginID] = tools.isEmpty ? nil : tools
            return (state.saved, state.onChange)
        }
        if let file { try? JSONFile.write(snapshot, to: file) }
        callback?()
    }
}
