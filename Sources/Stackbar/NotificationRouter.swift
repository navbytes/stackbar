#if os(macOS)
import AppKit
@preconcurrency import UserNotifications
import StackbarHostCore
import StackbarProtocol

/// Posts plugin notifications with their buttons and handles the clicks: a
/// button opens its URL or runs the plugin's own command, the notification
/// itself opens the plugin's panel.
/// Buttons work after the plugin has moved on, because the host holds the
/// URLs, not the plugin.
@MainActor
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    var onCommand: (String, String, [String: String]) -> Void = { _, _, _ in }
    var onURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var onShowPanel: (String) -> Void = { _ in }
    private var categories: [String: UNNotificationCategory] = [:]
    /// Category ids, oldest first. A plugin can put changing text in its
    /// button titles, and each set is a category, so only the newest are kept.
    private var categoryOrder: [String] = []
    private static let maxCategories = 64

    func post(_ note: HostNotification) {
        let content = UNMutableNotificationContent()
        content.title = note.title
        content.subtitle = note.pluginName
        if let body = note.body { content.body = body }
        var info: [String: Any] = ["pluginID": note.pluginID]
        if !note.actions.isEmpty {
            let id = "stackbar.actions." + note.actions.map(\.title).joined(separator: "|")
            if categories[id] == nil {
                let actions = note.actions.enumerated().map { index, action in
                    UNNotificationAction(identifier: "action-\(index)", title: action.title, options: [.foreground])
                }
                categories[id] = UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [])
                categoryOrder.append(id)
                while categoryOrder.count > Self.maxCategories { categories[categoryOrder.removeFirst()] = nil }
                UNUserNotificationCenter.current().setNotificationCategories(Set(categories.values))
            }
            content.categoryIdentifier = id
            info["urls"] = note.actions.map(\.url)
            info["commands"] = note.actions.map { $0.command ?? "" }
            info["arguments"] = note.actions.map { $0.arguments ?? [:] }
        }
        content.userInfo = info
        let center = UNUserNotificationCenter.current()
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let pluginID = info["pluginID"] as? String
        let urls = info["urls"] as? [String] ?? []
        let commands = info["commands"] as? [String] ?? []
        let arguments = info["arguments"] as? [[String: String]] ?? []
        await MainActor.run { self.handle(action: action, pluginID: pluginID, urls: urls, commands: commands, arguments: arguments) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    private func handle(action: String, pluginID: String?, urls: [String], commands: [String], arguments: [[String: String]]) {
        if action.hasPrefix("action-"), let index = Int(action.dropFirst("action-".count)), commands.indices.contains(index), !commands[index].isEmpty, let pluginID {
            onCommand(pluginID, commands[index], arguments.indices.contains(index) ? arguments[index] : [:])
        } else if action.hasPrefix("action-"), let index = Int(action.dropFirst("action-".count)), urls.indices.contains(index) {
            guard let url = URL(string: urls[index]), let scheme = url.scheme?.lowercased(), HostServices.openableSchemes.contains(scheme) else { return }
            onURL(url)
        } else if action == UNNotificationDefaultActionIdentifier, let pluginID {
            onShowPanel(pluginID)
        }
    }
}
#endif
