#if os(macOS)
import AppKit
import SwiftUI
import StackbarHostCore
import StackbarProtocol
import StackbarUI

/// A command whose plugin waits for approval: what it asks for, right in
/// the palette. Return allows it and the command carries on; Esc goes back.
struct PaletteApproval: View {
    @Bindable var session: PaletteSession
    let entry: CommandRegistry.Entry

    var body: some View {
        VStack(spacing: 10) {
            PluginIcon(symbol: session.manifest(of: entry.pluginID)?.symbol, accent: session.accent(of: entry.pluginID), size: 40)
            Text("Allow \(entry.pluginName) to run \(entry.spec.title)?").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(entry.pluginName) asks to:").font(.callout).foregroundStyle(.secondary)
                ForEach(Array(session.pendingApproval.enumerated()), id: \.offset) { _, capability in
                    Label(capability.summary, systemImage: "checkmark.shield").font(.callout)
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
            HStack {
                Button("Review in Settings") { session.reviewInSettings() }
                Button("Allow") { session.approve() }.buttonStyle(.borderedProminent)
            }
            Text("You can take this back on its page in Settings.").font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The root: every command and panel action that matches, best first.
struct RootResults: View {
    @Bindable var session: PaletteSession

    var body: some View {
        // The root is read once for the pass; each read also checks its cache.
        let root = session.root
        let sections = root.sections
        let selected = session.selectedEntry(in: root)?.id
        // ⌘1…⌘9 count the lines as drawn.
        let numbers = session.commandHeld
            ? Dictionary(root.entries.prefix(9).enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first })
            : [:]
        ScrollViewReader { proxy in
            ScrollView {
                // One flat run of lines, each with its own identity: a row's
                // is its section's and its entry's together (see
                // `PaletteRoot.Line`), so an entry that moves from Recent to
                // Results is drawn afresh and takes the highlight.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(root.lines) { line in
                        switch line {
                        case .header(_, let title):
                            SectionHeader(title: title)
                        case .row(_, let entry):
                            PaletteRow(entry: entry, accent: session.accent(of: entry.pluginID), pluginSymbol: session.manifest(of: entry.pluginID)?.symbol,
                                       selected: entry.id == selected, number: numbers[entry.id])
                                .contentShape(Rectangle())
                                .onTapGesture { session.activate(entry) }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
            .onChange(of: selected) { _, newValue in
                if let newValue, let line = session.root.lineID(of: newValue) { proxy.scrollTo(line) }
            }
        }
        .overlay {
            if sections.isEmpty {
                Text(emptyText)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension RootResults {
    private var emptyText: String {
        if let scope = session.scope {
            return session.model.controller(for: scope.pluginID)?.supervisor == nil ? "\(scope.pluginName) isn't running" : "No matches in \(scope.pluginName)"
        }
        return session.model.palette.all.allSatisfy({ $0.pluginID == PaletteIndex.appID }) ? "No plugin has any commands or actions yet." : "No matches"
    }
}

/// A group's title over its rows, as in Raycast's root list.
struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }
}

struct PaletteRow: View {
    let entry: PaletteIndex.Entry
    let accent: Accent?
    let pluginSymbol: String?
    let selected: Bool
    /// Its ⌘ number while ⌘ is held.
    var number: Int?

    var body: some View {
        HStack(spacing: 10) {
            // The entry's symbol on a tile in its plugin's colour, so each
            // plugin is told apart at a glance.
            if entry.appIcon != nil || entry.fileIcon != nil {
                // An app's or file's own icon, as Spotlight and Raycast show it;
                // the tile until it is looked up.
                LookupIcon(appIcon: entry.appIcon, fileIcon: entry.fileIcon) { icon in
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 26, height: 26).padding(-1)
                } placeholder: {
                    SettingsIconTile(symbol: iconName, color: PluginIcon.color(accent), size: 24)
                }
            } else {
                SettingsIconTile(symbol: iconName, color: PluginIcon.color(accent), size: 24)
            }
            Text(entry.title).font(.body.weight(.medium)).lineLimit(1)
            if let subtitle {
                Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let alias = entry.alias {
                Text(alias)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 5))
            }
            if let number {
                Keycap("⌘\(number)")
            } else {
                Text(kindLabel).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(selected ? Color.primary.opacity(0.1) : .clear, in: .rect(cornerRadius: 10))
        .padding(.horizontal, 8)
    }

    /// The entry's own symbol, the plugin's, or one for its kind.
    private var iconName: String {
        for name in [entry.symbol, pluginSymbol].compactMap({ $0 }) where NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
            return name
        }
        return symbol
    }

    /// A command without its own subtitle names its plugin, as Raycast does.
    private var subtitle: String? {
        switch entry.kind {
        case .command, .showPanel: return entry.subtitle ?? entry.pluginName
        case .navigate, .action, .open, .copy, .remembered: return entry.subtitle
        }
    }

    /// Raycast's right-hand label: what the entry is, and whose.
    private var kindLabel: String {
        switch entry.kind {
        case .command: return "Command"
        case .showPanel: return "Panel"
        case .navigate, .action, .open, .copy, .remembered: return entry.pluginName
        }
    }

    private var symbol: String {
        switch entry.kind {
        case .command(let spec): return spec.kind == .view ? "list.bullet.rectangle" : "command"
        case .navigate: return "arrow.right.circle"
        case .showPanel: return "macwindow"
        case .action, .open: return "bolt"
        case .copy: return "equal"
        case .remembered: return "app"
        }
    }
}

/// A view command's search field and argument fields, in the header.
struct ViewHeader: View {
    @Bindable var view: CommandViewModel
    var focus: FocusState<PaletteView.Field?>.Binding
    let onSubmit: () -> Void

    var body: some View {
        TextField(Self.prompt(view.entry.spec.title), text: $view.query)
            .textFieldStyle(.plain)
            .focused(focus, equals: .viewSearch(ObjectIdentifier(view)))
            .onSubmit(onSubmit)
        ArgumentFields(arguments: view.entry.spec.arguments, values: $view.arguments, focus: focus, onSubmit: onSubmit)
    }

    /// "Search Pull Request Files", but "Search Browser Tabs" stays as it is
    /// rather than "Search Search Browser Tabs".
    static func prompt(_ title: String) -> String {
        title.lowercased().hasPrefix("search ") ? title : "Search \(title)"
    }
}

/// A command's arguments as small inline fields, a menu for a fixed choice.
struct ArgumentFields: View {
    let arguments: [ArgumentSpec]
    @Binding var values: [String: String]
    var focus: FocusState<PaletteView.Field?>.Binding
    let onSubmit: () -> Void

    var body: some View {
        ForEach(arguments, id: \.name) { argument in
            if let options = argument.options {
                Picker(argument.placeholder, selection: binding(argument.name)) {
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .font(.callout)
            } else {
                TextField(argument.placeholder + (argument.required && argument.defaultValue == nil ? "" : " (optional)"), text: binding(argument.name))
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .frame(width: 150)
                    .focused(focus, equals: .argument(argument.name))
                    .onSubmit(onSubmit)
            }
        }
    }

    private func binding(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
    }
}

/// A command view's tree: a list of rows driven by the palette's keyboard,
/// or anything else (a detail, a form) drawn as on a panel.
struct CommandViewBody: View {
    @Bindable var session: PaletteSession
    let view: CommandViewModel

    var body: some View {
        if let problem = view.problem {
            ContentUnavailableView(problem, systemImage: "exclamationmark.triangle")
        } else if let root = view.root {
            // Filtered once per answer and text, however often this body runs.
            let state = session.list(of: view)
            if let items = state.items {
                if let columns = state.columns {
                    tiles(items, columns: columns)
                } else if let preview = RowFilter.detail(for: session.selectedRow(of: view), hasPreviews: state.hasPreviews) {
                    // Raycast's list with a detail: the list on the left, the
                    // selected row's full text or image on the right. Once
                    // one row has a preview every row gets the pane, so the
                    // layout holds still as the selection moves.
                    HStack(spacing: 0) {
                        list(items).frame(width: PaletteView.size.width * 0.46)
                        Divider().opacity(0.6)
                        PalettePreview(preview: preview)
                            .environment(\.stackbarImageData, session.imageData(for: view.entry.pluginID))
                    }
                } else {
                    list(items)
                }
            } else if let empty = Self.emptyState(root) {
                // "No tabs open" and the like sit in the middle of the
                // palette, not at the top left of a scroll view.
                NodeView(node: empty) { _, _ in }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    NodeView(node: root) { action, value in session.send(action, value, in: view) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The view's empty state when that is all it shows, through any stack
    /// or styling around it.
    static func emptyState(_ node: ViewNode) -> ViewNode? {
        switch node {
        case .empty: return node
        case .stack(_, _, _, let children) where children.count == 1: return emptyState(children[0])
        case .styled(let child, _): return emptyState(child)
        default: return nil
        }
    }

    /// A grid of rows (an emoji picker), walked with all four arrows.
    private func tiles(_ items: [RowFilter.Item], columns: Int) -> some View {
        let rows = items.compactMap { if case .row(let row) = $0 { return row } else { return nil } }
        let selectedKey = session.selectedRow(of: view)?.key
        let grid = Array(repeating: GridItem(.flexible(), spacing: 6), count: columns)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: grid, alignment: .leading, spacing: 6) {
                    ForEach(rows, id: \.key) { row in
                        PaletteTile(row: row, selected: row.key == selectedKey)
                            .id(row.key)
                            .onTapGesture {
                                if let primary = row.actions.first { session.perform(primary, in: view) }
                            }
                    }
                }
                .padding(12)
            }
            .scrollIndicators(.never)
            .onChange(of: selectedKey) { _, newValue in
                if let newValue { proxy.scrollTo(newValue) }
            }
            .overlay {
                if rows.isEmpty {
                    Text(view.isSearching ? "Searching…" : "No results").foregroundStyle(.secondary)
                }
            }
            // Last time's list, until the plugin answers: dimmed, as it may
            // have changed since.
            .opacity(view.isShowingPlaceholder ? 0.55 : 1)
        }
    }

    private func list(_ items: [RowFilter.Item]) -> some View {
        let rows = items.compactMap { if case .row(let row) = $0 { return row } else { return nil } }
        let selectedKey = session.selectedRow(of: view)?.key
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { item in
                        switch item {
                        case .header(let title):
                            Text(title.uppercased())
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 20)
                                .padding(.top, 8)
                                .padding(.bottom, 2)
                        case .row(let row):
                            RowView(row: row) { action, _ in
                                if let ref = row.actions.first(where: { $0.id == action }) { session.perform(ref, in: view) }
                            }
                            .padding(.horizontal, 6)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .environment(\.stackbarSelectedRow, selectedKey)
            .onChange(of: selectedKey) { _, newValue in
                if let newValue { proxy.scrollTo(newValue) }
            }
            .overlay {
                if rows.isEmpty {
                    Text(view.isSearching ? "Searching…" : "No results").foregroundStyle(.secondary)
                }
            }
            // Last time's list, until the plugin answers: dimmed, as it may
            // have changed since.
            .opacity(view.isShowingPlaceholder ? 0.55 : 1)
        }
    }
}

/// One cell of a grid list. A short title (an emoji) is drawn large with the
/// subtitle under it; anything longer gets its symbol over the title.
struct PaletteTile: View {
    let row: RowNode
    let selected: Bool

    var body: some View {
        VStack(spacing: 4) {
            if row.title.count <= 2 {
                Text(row.title).font(.system(size: 30))
            } else {
                Image(systemName: row.symbol ?? "square.grid.2x2").font(.title2).foregroundStyle(.secondary)
            }
            Text(row.title.count <= 2 ? (row.subtitle ?? "") : row.title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .padding(.horizontal, 2)
        .background(selected ? Color.primary.opacity(0.12) : Color.primary.opacity(0.03), in: .rect(cornerRadius: 12))
        .overlay {
            if selected { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5) }
        }
        .contentShape(Rectangle())
        .help(row.subtitle ?? row.title)
    }
}

/// The selected row's view, full text or image, beside a list.
struct PalettePreview: View {
    let preview: RowPreview
    @Environment(\.stackbarImageData) private var imageData

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Kept images are named by their content, so the id keys the decode.
            if let id = preview.imageID, let image = DecodedImages.image(key: "kept|\(id)", data: { imageData?(id) }) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 220)
                    .clipShape(.rect(cornerRadius: 8))
            }
            if let view = preview.shownView {
                ScrollView { PreviewNodeView(node: view) }
            } else if let text = preview.text, !text.isEmpty {
                ScrollView {
                    Text(text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            Spacer(minLength: 0)
            if let caption = preview.caption {
                Divider()
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// ⌘K: what can be done with the selection, in groups, with its own search
/// field at the bottom as in Raycast.
struct ActionsPanel: View {
    @Bindable var session: PaletteSession
    var focus: FocusState<PaletteView.Field?>.Binding

    var body: some View {
        let actions = session.filteredActions
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                        // A new group: a line, then its title.
                        if action.section != (index > 0 ? actions[index - 1].section : nil) {
                            if index > 0 { Divider().padding(.vertical, 4).padding(.horizontal, 6) }
                            if let section = action.section {
                                Text(section)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.bottom, 2)
                            }
                        }
                        row(action, selected: index == session.actionSelection)
                            .onTapGesture { session.runAction(index) }
                    }
                    if actions.isEmpty {
                        Text("No matching actions")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                }
                .padding(6)
            Divider()
            TextField("Search for actions…", text: $session.actionQuery)
                .textFieldStyle(.plain)
                .focused(focus, equals: .actionSearch)
                .onSubmit { session.submit() }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
        }
        .frame(width: 300)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    private func row(_ action: PaletteSession.Action, selected: Bool) -> some View {
        HStack {
            Text(action.title).foregroundStyle(action.role == .critical ? Color.red : Color.primary)
            Spacer(minLength: 16)
            if let shortcut = action.shortcut {
                Keycap(KeyCombo.glyphs(shortcut))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(selected ? Color.primary.opacity(0.1) : .clear, in: .rect(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}

/// A key in the action bar and ⌘K, drawn as a small keycap.
struct Keycap: View {
    let key: String

    init(_ key: String) {
        self.key = key
    }

    var body: some View {
        Text(key)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 18)
            .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 5))
    }
}

/// Raycast's bottom bar: the plugin in charge (or what went wrong) on the
/// left; Return's action and ⌘K as buttons on the right.
struct ActionBar: View {
    @Bindable var session: PaletteSession

    var body: some View {
        HStack(spacing: 8) {
            if let problem = session.problem {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text(problem).font(.callout).lineLimit(1).help(problem)
            } else if let pluginID = session.currentPluginID, let name = pluginName {
                PluginIcon(symbol: session.manifest(of: pluginID)?.symbol, accent: session.accent(of: pluginID), size: 18)
                Text(name).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("Stackbar").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if let primary = session.primaryTitle {
                BarButton(title: primary, key: "↩", emphasized: true) { session.submit() }
            }
            if let target = session.scopeTarget {
                BarButton(title: PaletteScope.prompt(target), key: "⇥", emphasized: false) { session.enterScope(target) }
            }
            if let secondary = session.secondaryTitle {
                BarButton(title: secondary, key: "⌘↩", emphasized: false) { _ = session.submitSecondary() }
            }
            if !session.actions.isEmpty {
                Divider().frame(height: 16)
                BarButton(title: "Actions", key: "⌘K", emphasized: false) { session.toggleActions() }
            }
        }
    }

    private var pluginName: String? {
        switch session.top {
        case .view(let view): return view.entry.pluginName
        case .arguments(let entry, _): return entry.pluginName
        case .approval(let entry, _, _): return entry.pluginName
        case .none: return session.selectedEntry?.pluginName
        }
    }
}

/// A clickable action-bar item: its title and its key.
struct BarButton: View {
    let title: String
    let key: String
    let emphasized: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.callout.weight(emphasized ? .semibold : .regular))
                    .foregroundStyle(emphasized ? Color.primary : Color.secondary)
                Keycap(key)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(hovering ? Color.primary.opacity(0.08) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A hairline under the search field that sweeps while a plugin works, in
/// place of a spinner.
struct LoadingBar: View {
    let active: Bool
    /// How long it sweeps: a plugin that never answers would otherwise keep
    /// the window redrawing every frame until it is closed.
    static let sweepLimit: Duration = .seconds(20)
    @State private var expired = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.primary.opacity(0.08))
                if active, expired {
                    // Still waiting, no longer moving.
                    Rectangle().fill(Color.accentColor.opacity(0.35))
                } else if active {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                        let width = geometry.size.width
                        let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
                        Rectangle()
                            .fill(LinearGradient(colors: [.clear, .accentColor, .clear], startPoint: .leading, endPoint: .trailing))
                            .frame(width: width * 0.35)
                            .offset(x: -width * 0.35 + (width * 1.35) * phase)
                    }
                }
            }
        }
        .frame(height: active ? 2 : 1)
        .clipped()
        .task(id: active) {
            expired = false
            guard active else { return }
            do { try await Task.sleep(for: Self.sweepLimit) } catch { return }
            expired = true
        }
    }
}
#endif
