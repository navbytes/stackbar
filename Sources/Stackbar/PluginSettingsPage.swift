#if os(macOS)
import AppKit
import SwiftUI
import StackbarHostCore
import StackbarProtocol
import StackbarUI

/// Everything about one plugin on one page, ordered by the questions a user
/// comes with: is it working (the activity line), what does it need from me
/// (approval, a secret it asked for, a build problem), its own settings,
/// then the rest: secrets it may use, folders, shortcuts and, folded away,
/// permissions and the details for debugging.
struct PluginPage: View {
    let controller: PluginController
    let model: AppModel

    @State private var confirmingUninstall = false
    @State private var showingDiagnostics = false
    @State private var showingPermissions = false
    /// Narrows a long settings surface to the sections that mention it.
    @State private var filter = ""
    /// Titles of the plugin's sections the user folded, remembered per plugin.
    @State private var collapsed: Set<String> = []
    /// The folders the user chose for the plugin, read when the page shows.
    @State private var folders: [String] = []

    private var manifest: Manifest? { controller.manifest }

    private var status: SettingsPresentation.Status {
        SettingsPresentation.status(controller.state, isEnabled: controller.isEnabled, waitingForApproval: controller.isWaitingForApproval, missingSecrets: controller.missingSecrets)
    }

    var body: some View {
        SettingsPage {
            SettingsPageHeader(title: controller.name, subtitle: manifest?.summary, status: status, detail: manifest.map { "Version \($0.version)" }) {
                PluginIcon(manifest: manifest, size: 56)
            } trailing: {
                Toggle("Turned on", isOn: Binding(get: { controller.isEnabled }, set: { controller.isEnabled = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .help(controller.isEnabled ? "Turn \(controller.name) off. Its settings and data stay." : "Turn \(controller.name) on")
            }
            if let replacement = model.replacement(for: controller) {
                SettingsGroup {
                    SettingsRow(symbol: "arrow.triangle.merge", color: .blue, title: "\(replacement) replaces \(controller.name)",
                                caption: "Everything \(controller.name) did is in \(replacement) now, and its shortcuts and aliases moved there. You can uninstall it.") {
                        Button("Uninstall…") { confirmingUninstall = true }
                    }
                }
            } else if !controller.isEnabled {
                SettingsGroup {
                    SettingsRow(symbol: "power", color: .gray, title: "\(controller.name) is turned off", caption: "It doesn't run, and isn't in the menu bar, the palette or widgets, until you turn it on.")
                }
            }
            activityLine
            if controller.isWaitingForApproval { approval }
            if let problem = controller.problem {
                SettingsGroup {
                    SettingsRow(symbol: "exclamationmark.triangle.fill", color: .red, title: "\(controller.name) didn't build or start", caption: problem) {
                        Button("Rebuild") { controller.reload() }
                    }
                }
            }
            neededSecrets
            pluginSettings
            otherSecrets
            chosenFolders
            shortcuts
            permissions
            diagnostics
            actions
        }
        .onAppear {
            folders = AppModel.folderGrants.folders(for: controller.pluginID)
            collapsed = PluginSettingsFolds.load(controller.pluginID)
        }
        .onChange(of: controller.pluginID) { _, id in
            folders = AppModel.folderGrants.folders(for: id)
            collapsed = PluginSettingsFolds.load(id)
            filter = ""
        }
        .onReceive(NotificationCenter.default.publisher(for: AppModel.folderGrantsChanged)) { _ in
            folders = AppModel.folderGrants.folders(for: controller.pluginID)
        }
        .modifier(UninstallDialog(isPresented: $confirmingUninstall, name: controller.name, canTurnOff: controller.isEnabled) { deleteData in
            Task { await model.uninstall(controller, deleteData: deleteData) }
        } turnOff: {
            controller.isEnabled = false
        })
    }

    private var approval: some View {
        SettingsGroup {
            SettingsRow(symbol: "hand.raised.fill", color: .orange, title: "\(controller.name) is waiting for your approval",
                        caption: "It asks for " + ListFormatter.localizedString(byJoining: controller.pendingApproval.map(\.summary)) + ".") {
                Button("Allow") { controller.approve() }.buttonStyle(.borderedProminent)
            }
        }
    }

    /// Under the header: what the plugin is doing now. "Applying your
    /// change…" while a control on this page is being handled, the latest
    /// error with Try Again, or when it last showed something new.
    @ViewBuilder private var activityLine: some View {
        if controller.isEnabled, controller.problem == nil {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let line = controller.activity.line(now: context.date, isRunning: controller.state == .running) {
                    SettingsGroup {
                        SettingsRow(symbol: Self.symbol(line.kind), color: Self.color(line.kind), title: line.text, caption: line.detail) {
                            switch line.kind {
                            case .applying, .slow:
                                ProgressView().controlSize(.small)
                            case .problem where controller.activity.problem != nil:
                                Button("Try Again") {
                                    controller.dismissProblem()
                                    controller.refresh()
                                }
                                Button("Dismiss") { controller.dismissProblem() }
                            case .problem:
                                Button("Restart") { controller.restart() }
                            case .updated, .waiting:
                                Button("Refresh Now") { controller.refresh() }
                            }
                        }
                        .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private static func symbol(_ kind: PluginActivity.Line.Kind) -> String {
        switch kind {
        case .applying, .slow: return "arrow.triangle.2.circlepath"
        case .problem: return "exclamationmark.triangle.fill"
        case .updated: return "checkmark.circle.fill"
        case .waiting: return "hourglass"
        }
    }

    private static func color(_ kind: PluginActivity.Line.Kind) -> Color {
        switch kind {
        case .applying, .slow: return .blue
        case .problem: return .orange
        case .updated: return .green
        case .waiting: return .gray
        }
    }

    /// The plugin's own `settings` surface, drawn as grouped sections so it
    /// reads as part of the page. A long one (five or more sections) gets
    /// links to each section, a filter and sections that fold.
    @ViewBuilder private var pluginSettings: some View {
        if controller.isEnabled, manifest?.surfaces.contains(.settings) == true {
            if let node = controller.settings {
                let outline = PluginSettingsOutline(node)
                Group {
                    if outline.isLong {
                        longSettings(outline)
                    } else {
                        NodeView(node: node, send: controller.send)
                    }
                }
                .environment(\.stackbarRemoteImage, controller.remoteImages)
                .environment(\.stackbarGroupedSections, true)
            } else if controller.state == .running {
                SettingsGroup("Settings") {
                    Text("\(controller.name) has no settings yet.").foregroundStyle(.secondary)
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private func longSettings(_ outline: PluginSettingsOutline) -> some View {
        let parts = outline.filtered(filter)
        SettingsOutlineBar(outline: outline, filter: $filter, allCollapsed: outline.titled.allSatisfy { collapsed.contains($0.title ?? "") }) { part in
            setFolded(part.title, false)
        } toggleAll: { fold in
            collapsed = fold ? Set(outline.titled.compactMap(\.title)) : []
            PluginSettingsFolds.save(collapsed, for: controller.pluginID)
        }
        if parts.isEmpty {
            Text("No settings mention “\(filter)”.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
        ForEach(parts, id: \.index) { part in
            if let title = part.title, case .section(_, let children) = part.node {
                let folded = filter.isEmpty && collapsed.contains(title)
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { setFolded(title, !folded) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.bold))
                                .rotationEffect(.degrees(folded ? 0 : 90))
                            Text(title).font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(folded ? "Show \(title)" : "Fold \(title) away")
                    if !folded {
                        NodeView(node: .section(title: nil, children: children), send: controller.send)
                    }
                }
                .padding(.bottom, folded ? 6 : 0)
                .id(PluginSettingsOutline.anchor(part.index))
            } else {
                NodeView(node: part.node, send: controller.send)
                    .id(PluginSettingsOutline.anchor(part.index))
            }
        }
    }

    private func setFolded(_ title: String?, _ fold: Bool) {
        guard let title else { return }
        if fold { collapsed.insert(title) } else { collapsed.remove(title) }
        PluginSettingsFolds.save(collapsed, for: controller.pluginID)
    }

    @ViewBuilder private var shortcuts: some View {
        let _ = model.commands.revision
        let entries = model.commands.registry.entries.filter { $0.pluginID == controller.pluginID }
        let hasMenuBar = manifest?.surfaces.contains(.menuBar) == true
        if controller.isEnabled, manifest != nil {
            SettingsGroup("Menu Bar and Shortcuts", footer: shortcutsFooter(hasMenuBar: hasMenuBar, hasCommands: !entries.isEmpty)) {
                if hasMenuBar {
                    Toggle("Show in menu bar", isOn: Binding(get: { !controller.hiddenFromMenuBar }, set: { controller.hiddenFromMenuBar = !$0 }))
                        .toggleStyle(TrailingSwitchStyle())
                }
                if let hotkey = manifest?.hotkey {
                    let command = manifest?.hotkeyCommand.flatMap { id in entries.first { $0.spec.id == id } }
                    SettingsRow(title: command.map { "Open \($0.spec.title)" } ?? "Open its panel", caption: "Set by the plugin") {
                        KeyCaps(text: KeyCombo.glyphs(hotkey))
                    }
                }
                SettingsRow(title: "Find it in the palette", caption: "Press \(KeyCombo.glyphs(PaletteController.chosenHotKey)) and type \(controller.name).")
                ForEach(entries, id: \.key) { entry in
                    CommandSettingsRow(center: model.commands, entry: entry, highlighted: entry.key == model.settingsCommand)
                }
                ForEach(model.commands.problems[controller.pluginID] ?? [], id: \.self) { problem in
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private func shortcutsFooter(hasMenuBar: Bool, hasCommands: Bool) -> String? {
        var parts: [String] = []
        if !hasMenuBar { parts.append("\(controller.name) has no menu bar item.") }
        if hasMenuBar && controller.hiddenFromMenuBar { parts.append("Hidden from the menu bar: open its panel from the palette.") }
        if hasMenuBar && !controller.hiddenFromMenuBar && controller.menuBarIdle {
            parts.append("Out of the menu bar until it has something to show: open its panel from the palette.")
        }
        if hasCommands { parts.append("An alias jumps to a command when you type it in the palette. A hotkey runs it from anywhere.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    @ViewBuilder private var permissions: some View {
        let granted = manifest.map { model.ledger.review($0).granted } ?? []
        let rows = SettingsPresentation.permissions(granted: granted, pending: controller.pendingApproval)
        let hasSecrets = !(manifest?.secretNames.isEmpty ?? true)
        if !rows.isEmpty || !hasSecrets {
            SettingsGroup(footer: showingPermissions ? "\(controller.name) runs in its own sandbox and can use only what is listed here." : nil) {
                DisclosureGroup(isExpanded: $showingPermissions) {
                    VStack(alignment: .leading, spacing: 10) {
                        permissionRows(rows)
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Permissions")
                    Text(rows.isEmpty ? "Nothing beyond the basics" : "\(rows.count) allowed or asked for in its sandbox").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func permissionRows(_ rows: [SettingsPresentation.PermissionRow]) -> some View {
        if rows.isEmpty {
            SettingsRow(symbol: "checkmark.shield.fill", color: .green, title: "Nothing beyond the basics", caption: "No network, files, commands, clipboard or calendar.")
        }
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            SettingsRow(symbol: row.access.symbol, color: row.access.color, title: row.title, caption: row.detail) {
                if row.isPending {
                    StatusTag(text: "Asks", color: .orange)
                } else {
                    StatusTag(text: "Allowed", color: .green)
                }
            }
        }
    }

    /// Folders picked with `Stackbar.chooseFolder`: the plugin's commands
    /// may run in them until removed here.
    @ViewBuilder private var chosenFolders: some View {
        let pluginID = controller.pluginID
        if !folders.isEmpty {
            SettingsGroup("Folders you chose", footer: "\(controller.name) can run its commands in these folders. Removing one stops that at once.") {
                ForEach(folders, id: \.self) { folder in
                    SettingsRow(symbol: "folder.fill", color: SettingsPresentation.Access.files.color,
                                title: (folder as NSString).lastPathComponent,
                                caption: (folder as NSString).abbreviatingWithTildeInPath) {
                        Button("Remove") {
                            try? AppModel.folderGrants.remove(folder, for: pluginID)
                            folders = AppModel.folderGrants.folders(for: pluginID)
                        }
                    }
                }
            }
        }
    }

    private var secretGroups: (needed: [String], other: [String]) {
        SettingsPresentation.secretGroups(declared: manifest?.secretNames ?? [], missing: controller.missingSecrets)
    }

    private func secretRow(_ name: String, isNeeded: Bool) -> some View {
        SecretRow(controller: controller, name: name, sharedWith: model.controllers
            .filter { $0 !== controller && $0.manifest?.secretNames.contains(name) == true }
            .map(\.name), isNeeded: isNeeded)
    }

    /// Secrets the plugin asked for and found empty: near the top, because
    /// it can't do its job until they are set.
    @ViewBuilder private var neededSecrets: some View {
        let needed = secretGroups.needed
        if controller.isEnabled, !needed.isEmpty {
            SettingsGroup("Needs you", footer: "\(controller.name) asked for \(needed.count == 1 ? "this" : "these") and couldn't find \(needed.count == 1 ? "it" : "them"). Kept in your Keychain.") {
                ForEach(needed, id: \.self) { secretRow($0, isNeeded: true) }
            }
        }
    }

    /// The other declared secrets. A manifest names every secret the plugin
    /// could use, so an empty one here is not a problem.
    @ViewBuilder private var otherSecrets: some View {
        let other = secretGroups.other
        if !other.isEmpty {
            SettingsGroup(secretGroups.needed.isEmpty ? "Secrets" : "Other secrets", footer: "Kept in your Keychain and shared by name, so changing or clearing one does it for every plugin that uses it. Set only the ones your setup uses.") {
                ForEach(other, id: \.self) { secretRow($0, isNeeded: false) }
            }
        }
    }

    private var diagnostics: some View {
        SettingsGroup {
            DisclosureGroup("Diagnostics", isExpanded: $showingDiagnostics) {
                VStack(alignment: .leading, spacing: 10) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                        if let manifest {
                            GridRow { Text("Id").foregroundStyle(.secondary); Text(manifest.id) }
                            GridRow { Text("Version").foregroundStyle(.secondary); Text(manifest.version) }
                        }
                        GridRow { Text(PluginSource.isDirectory(controller.source) ? "Folder" : "File").foregroundStyle(.secondary); Text(controller.source.path).truncationMode(.middle) }
                    }
                    .font(.callout)
                    .textSelection(.enabled)
                    let network = controller.networkReport()
                    if !network.isEmpty {
                        Text("Network").font(.subheadline.weight(.semibold))
                        ForEach(network, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                    }
                    if manifest?.runCommands.isEmpty == false {
                        let runs = model.services.runs.recentRuns(pluginID: controller.pluginID).prefix(10)
                        Text("Commands run").font(.subheadline.weight(.semibold))
                        if runs.isEmpty { Text("Nothing yet.").font(.caption).foregroundStyle(.secondary) }
                        ForEach(Array(runs.enumerated()), id: \.offset) { _, run in
                            Text(Self.describe(run)).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    if !controller.tools.isEmpty {
                        Text("Agent tools").font(.subheadline.weight(.semibold))
                        ForEach(controller.tools, id: \.name) { tool in
                            Text("\(tool.name): \(tool.description)").font(.caption).textSelection(.enabled)
                        }
                    }
                    HStack {
                        Text("Log").font(.subheadline.weight(.semibold))
                        Spacer()
                        if !controller.logs.isEmpty {
                            Button("Copy Log") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(controller.logs.joined(separator: "\n"), forType: .string)
                            }
                            .controlSize(.small)
                        }
                    }
                    if controller.logs.isEmpty {
                        Text("Nothing logged since it started.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(controller.logs.suffix(50).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced()).foregroundStyle(line.hasPrefix("[error]") ? Color.orange : Color.primary)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            }
        }
    }

    private var actions: some View {
        HStack {
            Button("Rebuild") { controller.reload() }
            Button("Edit with \(model.pluginEditor.name)…") { model.editPlugin(controller.source) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([controller.source]) }
            Spacer()
            Button("Uninstall…", role: .destructive) { confirmingUninstall = true }
        }
    }

    /// "12:04 /opt/homebrew/bin/brew · exit 0 · 1.2s · 14 KB"
    static func describe(_ run: CommandRunGate.Record) -> String {
        let how = run.timedOut ? "timed out" : (run.cancelled ? "stopped" : "exit \(run.status)")
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(run.stdoutBytes + run.stderrBytes), countStyle: .file)
        return [run.at.formatted(date: .omitted, time: .shortened) + " " + run.path, how, String(format: "%.1fs", run.duration), bytes].joined(separator: " · ")
    }
}

/// One declared secret on a plugin's page: whether it is saved, and Change
/// or Clear. The value itself is never shown.
struct SecretRow: View {
    let controller: PluginController
    let name: String
    let sharedWith: [String]
    /// Every plugin that uses it, on the Privacy & Secrets page.
    var usedBy: [String]?
    /// The plugin asked for it and it isn't set.
    var isNeeded = false

    @State private var isSaved = false
    @State private var editing = false
    @State private var value = ""
    @State private var confirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                SettingsIconTile(symbol: SettingsPresentation.Access.secret.symbol, color: SettingsPresentation.Access.secret.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.body.monospaced())
                    let state = SettingsPresentation.secretState(isSaved: isSaved, isNeeded: isNeeded)
                    Text(state.text).font(.caption).foregroundStyle(state.isWarning ? Color.orange : Color.secondary)
                    if let usedBy {
                        Text("Used by " + ListFormatter.localizedString(byJoining: usedBy)).font(.caption).foregroundStyle(.secondary)
                    } else if !sharedWith.isEmpty {
                        Text("Also used by " + ListFormatter.localizedString(byJoining: sharedWith)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !editing {
                    Button(isSaved ? "Change…" : "Set…") { editing = true }
                    if isSaved {
                        Button("Clear…", role: .destructive) { confirmingClear = true }
                    }
                }
            }
            if editing {
                HStack {
                    SecureField(isSaved ? "New value" : "Value", text: $value)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(save)
                    Button("Cancel") { value = ""; editing = false }
                    Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .task { isSaved = await controller.hasSecretOffMain(name) }
        .confirmationDialog("Clear \(name)?", isPresented: $confirmingClear) {
            Button("Clear", role: .destructive) {
                controller.clearSecret(name)
                isSaved = controller.hasSecret(name)
            }
        } message: {
            Text(sharedWith.isEmpty
                ? "\(controller.name) will ask for it again the next time it needs it."
                : "\(controller.name) and the other plugins that use it will ask for it again the next time they need it.")
        }
    }

    private func save() {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        controller.saveSecret(name, value: value)
        value = ""
        editing = false
        isSaved = controller.hasSecret(name)
    }
}

/// Asks before uninstalling: keep the plugin's data, delete it too, or just
/// turn the plugin off.
struct UninstallDialog: ViewModifier {
    @Binding var isPresented: Bool
    let name: String
    let canTurnOff: Bool
    let uninstall: (_ deleteData: Bool) -> Void
    let turnOff: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("Uninstall \(name)?", isPresented: $isPresented, titleVisibility: .visible) {
            if canTurnOff { Button("Turn Off Instead") { turnOff() } }
            Button("Move to Trash", role: .destructive) { uninstall(false) }
            Button("Move to Trash and Delete Its Data", role: .destructive) { uninstall(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its file goes to the Trash. Its saved data stays unless you delete it, so installing it again picks up where it left off. Secrets you entered are shared by name with other plugins, so they stay either way.")
        }
    }
}

extension View {
    func storeUninstallDialog(isPresented: Binding<Bool>, entry: PluginIndex.Entry, store: StoreModel) -> some View {
        modifier(UninstallDialog(isPresented: isPresented, name: entry.name, canTurnOff: store.isOn(entry) == true) { deleteData in
            Task { await store.uninstall(entry, deleteData: deleteData) }
        } turnOff: {
            store.setOn(entry, false)
        })
    }
}
#endif
