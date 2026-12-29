import Foundation

/// Pure questions about a view tree that surfaces ask. They live here, not in
/// the SwiftUI or app code that asks them, so Linux tests cover them.
extension ViewNode {
    /// This node with `transform` applied to each of its `children`: the one
    /// place that rebuilds a container, so a rewrite of the tree only says
    /// what it changes.
    public func mapChildren(_ transform: (ViewNode) -> ViewNode) -> ViewNode {
        switch self {
        case .stack(let axis, let spacing, let alignment, let children):
            return .stack(axis: axis, spacing: spacing, alignment: alignment, children: children.map(transform))
        case .list(let searchable, let children):
            return .list(searchable: searchable, children: children.map(transform))
        case .section(let title, let children):
            return .section(title: title, children: children.map(transform))
        case .styled(let child, let style):
            return .styled(transform(child), style: style)
        case .tappable(let child, let action, let confirm, let shortcut):
            return .tappable(transform(child), action: action, confirm: confirm, shortcut: shortcut)
        case .grid(let columns, let spacing, let children):
            return .grid(columns: columns, spacing: spacing, children: children.map(transform))
        case .text, .label, .row, .badge, .button, .toggle, .progress, .divider, .labeled, .chart, .textField, .picker, .slider, .link, .empty, .form, .shape, .image, .timer, .clock, .spacer, .editor, .terminal:
            return self
        }
    }

    /// How many nodes the tree has, this one included. A row counts as one
    /// node plus its accessories and its preview's view.
    public var nodeCount: Int {
        if case .row(let row) = self {
            return 1 + row.accessories.reduce(0) { $0 + $1.nodeCount } + (row.preview?.view?.nodeCount ?? 0)
        }
        return 1 + children.reduce(0) { $0 + $1.nodeCount }
    }

    /// The tree as a widget draws it: lists keep their first `maxRows`
    /// children and lose their search field. Controls stay; the widget
    /// draws them disabled.
    public func trimmed(maxRows: Int) -> ViewNode {
        if case .list(_, let children) = self {
            return .list(searchable: false, children: children.prefix(maxRows).map { $0.trimmed(maxRows: maxRows) })
        }
        return mapChildren { $0.trimmed(maxRows: maxRows) }
    }

    /// True when nothing in the tree has a menu-bar form, so the status item
    /// shows the plugin's name instead. Controls and lists live in the panel.
    public var isBlankInMenuBar: Bool {
        switch self {
        case .text, .label, .badge, .progress, .labeled, .chart, .empty, .image, .timer, .clock:
            return false
        case .stack, .styled:
            return children.allSatisfy(\.isBlankInMenuBar)
        case .list, .section, .row, .button, .toggle, .divider, .textField, .picker, .slider, .link, .form, .shape, .spacer, .tappable, .grid, .editor, .terminal:
            return true
        }
    }

    /// True for content with no nodes at all: a `menuBar` that returned
    /// nothing. The host then takes the plugin's item out of the menu bar
    /// until it draws something again (protocol 17). A tree with only
    /// panel-only nodes is not nothing; it shows the plugin's name.
    public var isNothing: Bool {
        if case .stack(_, _, _, let children) = self { return children.allSatisfy(\.isNothing) }
        return false
    }

    /// Whether the tree holds an editor: a window then gives it the space
    /// instead of scrolling the whole surface.
    public var containsEditor: Bool {
        if case .editor = self { return true }
        return children.contains(where: \.containsEditor)
    }

    /// Whether the tree holds an embedded terminal: a window then gives it
    /// the full frame instead of scrolling the whole surface.
    public var containsTerminal: Bool {
        if case .terminal = self { return true }
        return children.contains(where: \.containsTerminal)
    }

    /// Keyboard shortcuts declared on `button` and `tappable` nodes in this
    /// tree, in order, for window-level dispatch (protocol 33).
    public var shortcuts: [(shortcut: String, action: ActionID)] {
        switch self {
        case .button(_, _, _, let action, _, let shortcut):
            return shortcut.map { [($0, action)] } ?? []
        case .tappable(let content, let action, _, let shortcut):
            return (shortcut.map { [($0, action)] } ?? []) + content.shortcuts
        default:
            return children.flatMap(\.shortcuts)
        }
    }

    /// Whether a form in the tree shows a problem with a field: a submitted
    /// form that comes back this way keeps the palette open.
    public var hasFormErrors: Bool {
        if case .form(let form) = self { return form.fields.contains { $0.error != nil } }
        return children.contains(where: \.hasFormErrors)
    }

    /// Everything in the tree a user can press, in order, each named as it
    /// would be out of context. The palette, `actions` and the agent gateway
    /// read this rather than walking the tree themselves.
    public var affordances: [Affordance] {
        switch self {
        case .row(let row):
            return row.actions.enumerated().map { index, action in
                var affordance = Affordance(
                    title: index == 0 ? row.title : "\(action.title): \(row.title)",
                    subtitle: row.subtitle ?? (index == 0 ? action.title : nil),
                    symbol: row.symbol,
                    kind: action.navigate.map { .navigate($0, action: action.id) } ?? .action(action.id, value: nil)
                )
                affordance.isHiddenFromPalette = row.hiddenFromPalette == true
                affordance.confirm = action.confirm
                return affordance
            }
        case .button(let title, let symbol, _, let action, let confirm, _):
            var affordance = Affordance(title: title, symbol: symbol, kind: .action(action, value: nil))
            affordance.confirm = confirm
            return [affordance]
        case .toggle(let title, let isOn, let action):
            return [Affordance(title: "\(isOn ? "Turn off" : "Turn on") \(title)", symbol: "switch.2", kind: .action(action, value: .bool(!isOn)))]
        case .textField(let placeholder, _, let action):
            return [Affordance(title: placeholder, kind: .input(action))]
        case .picker(let title, _, _, _, let action), .slider(let title, _, _, _, _, let action, _):
            return [Affordance(title: title, kind: .input(action))]
        case .form(let form):
            return [Affordance(title: form.submitTitle, kind: .input(form.action))]
        case .editor(let editor):
            return [Affordance(title: editor.placeholder ?? "Text", kind: .input(editor.action))]
        case .terminal(let terminal):
            var result: [Affordance] = []
            if let onTitle = terminal.onTitle { result.append(Affordance(title: "Terminal title", kind: .input(onTitle))) }
            if let onDirectory = terminal.onDirectory { result.append(Affordance(title: "Terminal directory", kind: .input(onDirectory))) }
            if let onExit = terminal.onExit { result.append(Affordance(title: "Terminal exit", kind: .input(onExit))) }
            if let onBell = terminal.onBell { result.append(Affordance(title: "Terminal bell", kind: .input(onBell))) }
            if let onFocus = terminal.onFocus { result.append(Affordance(title: "Terminal focus", kind: .input(onFocus))) }
            return result
        case .link(let title, let url):
            return [Affordance(title: title, subtitle: url, symbol: "link", kind: .open(url))]
        case .tappable(let content, let action, let confirm, _):
            let inside = content.affordances.map { affordance in
                var affordance = affordance
                affordance.isInsideTappable = true
                return affordance
            }
            var affordance = Affordance(title: content.plainText, kind: .tappable(action))
            affordance.confirm = confirm
            return [affordance] + inside
        case .stack, .list, .section, .styled, .grid:
            return children.flatMap(\.affordances)
        case .text, .label, .badge, .progress, .divider, .labeled, .chart, .empty, .shape, .image, .timer, .clock, .spacer:
            return []
        }
    }
}

/// Something a user can press in a view tree, and what pressing it does.
public struct Affordance: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A button, a toggle or a row action: pressing sends the action with
        /// `value`, so it can be pressed from anywhere.
        case action(ActionID, value: EventValue?)
        /// Custom content as a button. Its title is the words it shows, which
        /// may be none (an icon), and then nothing can name it.
        case tappable(ActionID)
        /// A text field, picker, slider or form: it sends what the user enters,
        /// so it can't be pressed without its control.
        case input(ActionID)
        /// A link: the host opens the URL and the plugin never hears of it.
        case open(String)
        /// A row action that opens one of the plugin's commands instead of
        /// sending `action`.
        case navigate(CommandTarget, action: ActionID)
    }

    public var title: String
    public var subtitle: String?
    public var symbol: String?
    public var kind: Kind
    /// Inside a tappable's content. The palette lists only the tappable,
    /// whose content is its label; the plugin still accepts the action.
    public var isInsideTappable = false
    /// From a row the plugin keeps out of the palette's results
    /// (`RowNode.hiddenFromPalette`). Agents and `actions` still see it.
    public var isHiddenFromPalette = false
    /// The action asks for a second press first (`ActionRef.confirm`):
    /// what it does, as the end of "Press again within 10 s to …".
    public var confirm: String?

    public init(title: String, subtitle: String? = nil, symbol: String? = nil, kind: Kind) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.kind = kind
    }

    /// The id the plugin knows this by; `nil` for a link.
    public var action: ActionID? {
        switch kind {
        case .action(let action, _), .tappable(let action), .input(let action), .navigate(_, let action):
            return action
        case .open:
            return nil
        }
    }
}

/// The host's list filter, shared by panels and the palette.
public enum RowFilter {
    /// The children whose rows match `query`. Sections are filtered inside
    /// and dropped when empty. Plain rows come back best match first.
    public static func filter(_ children: [ViewNode], query: String) -> [ViewNode] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return children }
        return scored(children, query: query).map(\.node)
    }

    static func scored(_ children: [ViewNode], query: String) -> [(node: ViewNode, score: Int)] {
        let matches = children.compactMap { child -> (node: ViewNode, score: Int)? in
            if case .section(let title, let inner) = child {
                let kept = scored(inner, query: query)
                guard let best = kept.map(\.score).max() else { return nil }
                return (.section(title: title, children: kept.map(\.node)), best)
            }
            // A grid of rows (an emoji picker) is filtered inside, like a
            // section, best match first.
            if case .grid(let columns, let spacing, let inner) = child, inner.allSatisfy({ if case .row = $0 { return true } else { return false } }) {
                let kept = scored(inner, query: query)
                guard let best = kept.map(\.score).max() else { return nil }
                return (.grid(columns: columns, spacing: spacing, children: kept.map(\.node)), best)
            }
            let best = child.rows.compactMap(score(query)).max()
            return best.map { (child, $0) }
        }
        let allRows = matches.allSatisfy { if case .row = $0.node { return true } else { return false } }
        guard allRows else { return matches }
        return matches.enumerated()
            .sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }
            .map(\.element)
    }

    static func score(_ query: String) -> (RowNode) -> Int? {
        { row in
            let title = TextMatch.score(query, in: row.title)
            let subtitle = row.subtitle.flatMap { TextMatch.score(query, in: $0) }.map { $0 - 50 }
            let preview = row.preview?.text.flatMap { $0.lowercased().contains(query.lowercased()) ? 300 : nil }
            // Hidden words rank below what the row shows, as a subtitle does.
            let keyword = row.keywords?.compactMap { TextMatch.score(query, in: $0) }.max().map { $0 - 60 }
            return [title, subtitle, preview, keyword].compactMap { $0 }.max()
        }
    }

    /// One line of a filtered list as the palette walks it with the keyboard.
    public enum Item: Identifiable, Equatable, Sendable {
        case header(String)
        case row(RowNode)

        public var id: String {
            switch self {
            case .header(let title): return "header|\(title)"
            case .row(let row): return row.key
            }
        }
    }

    /// The rows of a list after the filter (a searchable list only), with
    /// section titles as headers; `nil` when `root` isn't a list of rows and
    /// sections of rows, which the palette then draws as a panel.
    public static func items(in root: ViewNode, query: String) -> [Item]? {
        guard case .list(let searchable, let children) = root else { return nil }
        let shown = searchable ? filter(children, query: query) : children
        var items: [Item] = []
        for child in shown {
            switch child {
            case .row(let row):
                items.append(.row(row))
            case .section(let title, let inner):
                if let title { items.append(.header(title)) }
                for node in inner {
                    if case .row(let row) = node {
                        items.append(.row(row))
                    } else if let rows = gridRows(node) {
                        items += rows.map(Item.row)
                    } else {
                        return nil
                    }
                }
            case .grid:
                guard let rows = gridRows(child) else { return nil }
                items += rows.map(Item.row)
            case .text, .label, .stack, .list, .badge, .button, .toggle, .progress, .divider, .labeled, .chart, .textField, .picker, .slider, .link, .empty, .form, .styled, .shape, .image, .timer, .clock, .spacer, .tappable, .editor, .terminal:
                return nil
            }
        }
        return unique(items)
    }

    /// Rows key themselves by their title unless told otherwise, so two
    /// "Untitled" rows share a key; the keyboard, which walks keys, then
    /// stuck on the first. The second becomes "Untitled#2", and so on.
    static func unique(_ items: [Item]) -> [Item] {
        var seen: [String: Int] = [:]
        return items.map { item in
            guard case .row(var row) = item else { return item }
            let count = seen[row.key, default: 0] + 1
            seen[row.key] = count
            guard count > 1 else { return item }
            var key = "\(row.key)#\(count)"
            while seen[key] != nil { key += "+" }
            seen[key] = 1
            row.key = key
            return .row(row)
        }
    }

    /// How many columns the palette tiles a list's rows in: the first grid
    /// of rows in the list (or in one of its sections); `nil` for a plain
    /// list, drawn a row per line.
    public static func columns(in root: ViewNode) -> Int? {
        guard case .list(_, let children) = root else { return nil }
        for child in children {
            if gridRows(child) != nil, case .grid(let columns, _, _) = child { return max(1, columns) }
            if case .section(_, let inner) = child {
                for node in inner where gridRows(node) != nil {
                    if case .grid(let columns, _, _) = node { return max(1, columns) }
                }
            }
        }
        return nil
    }

    /// What the palette shows beside a list for the selected row, or `nil`
    /// to draw the list alone. Once any row of the list has a preview, every
    /// row gets the detail pane: a row without one shows its own title and
    /// subtitle, and an empty result keeps an empty pane. Deciding per row
    /// made the list jump between half and full width as the selection
    /// moved, as it did in Clipboard History where only long copies had a
    /// preview. The whole list decides, not the filtered rows, so typing
    /// doesn't flip the layout either.
    public static func detail(for selected: RowNode?, in root: ViewNode) -> RowPreview? {
        if let preview = selected?.preview { return preview }
        return detail(for: selected, hasPreviews: hasPreviews(root))
    }

    /// `detail` when whether the list has previews is already known
    /// (`hasPreviews(_:)`, which walks the whole list).
    public static func detail(for selected: RowNode?, hasPreviews: Bool) -> RowPreview? {
        if let preview = selected?.preview { return preview }
        guard hasPreviews else { return nil }
        guard let selected else { return RowPreview() }
        return RowPreview(text: selected.title, caption: selected.subtitle)
    }

    /// Whether any row of a list has a preview.
    public static func hasPreviews(_ root: ViewNode) -> Bool {
        (items(in: root, query: "") ?? []).contains { item in
            if case .row(let row) = item { return row.preview != nil }
            return false
        }
    }

    /// The rows of a grid made only of rows.
    static func gridRows(_ node: ViewNode) -> [RowNode]? {
        guard case .grid(_, _, let children) = node else { return nil }
        var rows: [RowNode] = []
        for child in children {
            guard case .row(let row) = child else { return nil }
            rows.append(row)
        }
        return rows
    }
}
