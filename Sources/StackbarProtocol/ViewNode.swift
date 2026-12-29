/// The declarative UI a plugin hands the host.
///
/// A plugin never draws. It describes what it wants as a tree of `ViewNode`s and
/// the host renders that tree natively on each surface — the menu bar, the
/// panel, and later windows, widgets and the agent gateway. The vocabulary is
/// deliberately small (under twenty nodes): small enough to keep every surface
/// in parity (see `SurfaceParity` in StackbarHostCore and docs/surface-parity.md),
/// and named after SwiftUI so an AI already knows it.
///
/// Nodes carry *meaning* (a `Role`, a `TextStyle`) by default, so the host
/// picks colors, fonts and spacing for light and dark mode on every surface.
/// Since protocol 11 a plugin can also take over the look: `styled` sets
/// fonts, colors, padding, frames, backgrounds and more; `shape`, `image`,
/// `timer` and `tappable` build custom controls. Protocol 12 adds gradients
/// and glass, remote images, symbol effects, hover and `grid`.
public indirect enum ViewNode: Codable, Equatable, Sendable {
    case text(String, style: TextStyle = .body, role: Role = .primary)
    case label(String, symbol: String, role: Role = .primary)
    /// `alignment` lines children up across the axis (protocol 11); `nil`
    /// keeps leading for vertical stacks and center otherwise.
    case stack(axis: StackAxis, spacing: Double? = nil, alignment: StackAlignment? = nil, children: [ViewNode])
    /// A scrolling list of rows. `searchable` asks the host for a filter field
    /// that narrows rows by title and subtitle.
    case list(searchable: Bool = false, children: [ViewNode])
    case section(title: String?, children: [ViewNode])
    case row(RowNode)
    case badge(String, role: Role = .secondary)
    /// With `confirm` (protocol 25) the host holds the first press and asks
    /// for a second within `ActionConfirmer.window`: see `ActionRef.confirm`.
    /// With `shortcut` (protocol 33) a plugin window dispatches the key combo
    /// (such as `cmd+t`, `cmd+w`, `cmd+1`) to `action`.
    case button(title: String, symbol: String? = nil, role: Role = .primary, action: ActionID, confirm: String? = nil, shortcut: String? = nil)
    case toggle(title: String, isOn: Bool, action: ActionID)
    /// A determinate gauge; `value` is clamped to `0...total` by renderers.
    /// With `timing` (protocol 11) the host computes the value from the clock
    /// and animates it; `style` draws a ring in place of a bar.
    case progress(value: Double, total: Double = 1, label: String? = nil, role: Role = .accent, style: ProgressStyle? = nil, timing: TimeRange? = nil)
    case divider
    /// A label and its value on one line, like SwiftUI's `LabeledContent`.
    case labeled(label: String, value: String, role: Role = .primary)
    /// A chart of a series: a sparkline in the menu bar, a chart in panels.
    /// `options` names the points, gives a unit and a goal line.
    case chart(values: [Double], kind: ChartKind = .line, label: String? = nil, role: Role = .accent, options: ChartOptions? = nil)
    /// A one-line text input. Submitting sends `.text` with the field's contents.
    case textField(placeholder: String, text: String, action: ActionID)
    /// A choice among a few options. Choosing sends `.text` with the option.
    case picker(title: String, options: [String], selection: String?, style: ChoiceStyle? = nil, action: ActionID)
    /// A continuous value. Releasing sends `.number`. With `live` (protocol
    /// 23) the host also sends values while it is dragged, a few dozen a
    /// second at most; older hosts send on release only.
    case slider(title: String, value: Double, min: Double, max: Double, step: Double? = nil, action: ActionID, live: Bool? = nil)
    /// Opens a URL. The host opens it; the plugin never hears about the click.
    case link(title: String, url: String)
    /// What to show when there is nothing to show, like `ContentUnavailableView`.
    case empty(title: String, symbol: String? = nil, message: String? = nil)
    /// Several fields submitted together. Submitting sends `.fields` with
    /// every field's value by name.
    case form(FormNode)
    /// The child drawn with a `Style`: fonts, colors, padding, frame,
    /// background, border, clip, shadow, opacity. Protocol 11.
    case styled(ViewNode, style: Style)
    /// A filled or stroked shape. Protocol 11.
    case shape(ShapeNode)
    /// An image: an SF Symbol sized by the font and colored by the
    /// foreground (protocol 11), or a remote picture that fills its frame
    /// (protocol 12).
    case image(ImageSource)
    /// Live clock text the host counts through `range` on its own: down to
    /// `0:00`, or up from it. Protocol 11.
    case timer(TimeRange, countsDown: Bool = true)
    /// The time of day as text the host keeps current on its own, every
    /// second or every minute as the pattern needs, so a menu-bar clock never
    /// waits for the plugin. Protocol 23.
    case clock(ClockFace)
    /// Flexible space along the enclosing stack's axis. Protocol 11.
    case spacer(minLength: Double? = nil)
    /// Any content as a button: a click sends `action`. Protocol 11.
    /// `confirm` as on `button` (protocol 25); `shortcut` as on `button`
    /// (protocol 33).
    case tappable(ViewNode, action: ActionID, confirm: String? = nil, shortcut: String? = nil)
    /// Children in rows of `columns` equal-width cells, filled left to right:
    /// tiles, launchers, stat blocks. Protocol 12.
    case grid(columns: Int, spacing: Double? = nil, children: [ViewNode])
    /// Several lines of text the user edits in place, like a note. The host
    /// owns the text while the user types and sends all of it as `.text`
    /// after a pause and when the editor loses focus or closes. Protocol 28.
    case editor(EditorNode)
    /// An interactive terminal backed by a real pseudo-terminal owned by the
    /// host. Sessions live by `(plugin, session)` across popover/window close
    /// and tab switches until closed or the plugin stops. Needs `.terminal`.
    /// Protocol 32.
    case terminal(TerminalNode)
}

/// An embedded interactive terminal (`ViewNode.terminal`).
public struct TerminalNode: Codable, Equatable, Sendable {
    /// Stable session key (like `EditorNode.document`). Rendering a different
    /// session attaches or spawns a separate PTY; switching back re-attaches
    /// the live session without restarting it.
    public var session: String
    /// Program and arguments to run, never passed through `sh -c`. `nil`
    /// launches the user's login shell (`$SHELL` or `/bin/zsh`).
    public var command: [String]?
    /// Starting directory (`~` expanded by the host). `nil` starts in `$HOME`.
    public var workingDirectory: String?
    /// Extra environment variables merged onto the terminal's environment.
    public var environment: [String: String]?
    /// Monospace font size in points (default 13, clamped to 9...28).
    public var fontSize: Double?
    /// Optional color palette and chrome; `nil` follows the system appearance.
    public var theme: TerminalTheme?
    /// Height in the panel (clamped to at least `minVisibleHeight`); in a
    /// window it fills the window.
    public var minHeight: Double?
    /// Take keyboard focus when shown or when switching to this session.
    public var focus: Bool?
    /// Receives `.text(title)` when the terminal title changes (OSC 0/2).
    public var onTitle: ActionID?
    /// Receives `.text(path)` when the working directory changes (OSC 7).
    public var onDirectory: ActionID?
    /// Receives `.number(exitCode)` when the process exits (`-1` on signal).
    public var onExit: ActionID?
    /// Receives `nil` when the terminal rings the bell (BEL).
    public var onBell: ActionID?
    /// Receives `nil` when this terminal view takes keyboard focus (protocol 33).
    public var onFocus: ActionID?

    public init(
        session: String,
        command: [String]? = nil,
        workingDirectory: String? = nil,
        environment: [String: String]? = nil,
        fontSize: Double? = nil,
        theme: TerminalTheme? = nil,
        minHeight: Double? = nil,
        focus: Bool? = nil,
        onTitle: ActionID? = nil,
        onDirectory: ActionID? = nil,
        onExit: ActionID? = nil,
        onBell: ActionID? = nil,
        onFocus: ActionID? = nil
    ) {
        self.session = session
        self.command = command
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.fontSize = fontSize
        self.theme = theme
        self.minHeight = minHeight
        self.focus = focus
        self.onTitle = onTitle
        self.onDirectory = onDirectory
        self.onExit = onExit
        self.onBell = onBell
        self.onFocus = onFocus
    }

    /// Default panel height when the plugin gives none.
    public static let defaultHeight: Double = 260
    /// Minimum visible height enforced by the host so a terminal cannot hide.
    public static let minVisibleHeight: Double = 120
    /// Default font size in points.
    public static let defaultFontSize: Double = 13
    /// Maximum UTF-8 bytes accepted by `terminalSend`.
    public static let maxSendBytes = 16_384
}

/// Color scheme for an embedded terminal (`#RRGGBB` hex colors).
public struct TerminalTheme: Codable, Equatable, Sendable {
    public var background: String?
    public var foreground: String?
    public var cursor: String?
    public var selection: String?
    /// 16 ANSI colors (0–7 normal, 8–15 bright), each `#RRGGBB`.
    public var palette: [String]?

    public init(
        background: String? = nil,
        foreground: String? = nil,
        cursor: String? = nil,
        selection: String? = nil,
        palette: [String]? = nil
    ) {
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.selection = selection
        self.palette = palette
    }
}

/// A multiline editor (`ViewNode.editor`).
public struct EditorNode: Codable, Equatable, Sendable {
    /// What the plugin last saved.
    public var text: String
    /// What is being edited, like a note's id. A render with a different
    /// document replaces the text (and the undo history); the same document
    /// keeps what the user is typing.
    public var document: String
    public var placeholder: String?
    /// Style Markdown as it is typed and add its editing keys (⌘B, ⌘I,
    /// Return continues a list, ⌘Return ticks a task).
    public var markdown: Bool?
    /// The editor's height in the panel; in a window it fills the window.
    public var minHeight: Double?
    /// Take keyboard focus when shown.
    public var focus: Bool?
    /// Receives `.text` with the whole text.
    public var action: ActionID

    public init(text: String, document: String, placeholder: String? = nil, markdown: Bool? = nil, minHeight: Double? = nil, focus: Bool? = nil, action: ActionID) {
        self.text = text
        self.document = document
        self.placeholder = placeholder
        self.markdown = markdown
        self.minHeight = minHeight
        self.focus = focus
        self.action = action
    }

    /// The panel height when the plugin gives none.
    public static let defaultHeight: Double = 160
}

/// A form: fields, a submit button and the action it sends.
public struct FormNode: Codable, Equatable, Sendable {
    public var fields: [FormField]
    public var submitTitle: String
    public var action: ActionID

    public init(fields: [FormField], submitTitle: String = "Save", action: ActionID) {
        self.fields = fields
        self.submitTitle = submitTitle
        self.action = action
    }
}

/// One field of a form.
public struct FormField: Codable, Equatable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        /// One line of text.
        case text(placeholder: String?)
        /// Several lines of text, like a snippet's body.
        case multiline(placeholder: String?)
        /// An installed app, picked by the host; the value is its bundle id.
        case application
        /// One of a few options.
        case picker(options: [String])
        case toggle
    }

    /// The key of the field's value in the submitted `.fields`.
    public var name: String
    public var label: String
    public var kind: Kind
    /// The value the field starts with: `.text` for text, app and picker
    /// fields, `.bool` for a toggle.
    public var value: EventValue?
    /// A problem the plugin found on the last submit, shown under the field.
    public var error: String?

    public init(name: String, label: String, kind: Kind, value: EventValue? = nil, error: String? = nil) {
        self.name = name
        self.label = label
        self.kind = kind
        self.value = value
        self.error = error
    }
}

public enum ChartKind: String, Codable, Sendable, CaseIterable {
    case line, bar
    /// A line with the area under it filled.
    case area
    /// Shares of a whole, one slice per value, named by `ChartOptions.labels`.
    case donut
    /// One square per day, oldest first, in week columns like a contribution
    /// graph; darker is more. `labels` name the days ("2026-10-31") and the
    /// last value is today. Stackbar 0.11.0 and later.
    case heatmap
}

/// What a chart's points mean, so the host can label them.
public struct ChartOptions: Codable, Equatable, Sendable {
    /// One per value: x-axis labels ("Mon"), or slice names for a donut.
    public var labels: [String]?
    /// Appended to values on the axis and in the summary ("h", "%").
    public var unit: String?
    /// A dashed rule at this value, like a daily target.
    public var goal: Double?
    /// Index of the point to emphasize, like today in a week.
    public var highlight: Int?
    /// Just the marks, with no axes or summary, filling the frame it is
    /// given, and a dot on the latest value: a sparkline. Line, area and bar
    /// charts. Protocol 12.
    public var compact: Bool?

    public init(labels: [String]? = nil, unit: String? = nil, goal: Double? = nil, highlight: Int? = nil, compact: Bool? = nil) {
        self.labels = labels
        self.unit = unit
        self.goal = goal
        self.highlight = highlight
        self.compact = compact
    }
}

/// One entry in a list: the workhorse of most plugin panels.
public struct RowNode: Codable, Equatable, Sendable {
    /// Stable identity across renders. Action ids are derived from it, so an
    /// event that arrives after a re-render still reaches the right row.
    public var key: String
    public var title: String
    public var subtitle: String?
    public var symbol: String?
    /// An app's bundle id: the host draws that app's icon in place of the
    /// symbol, and the symbol where it can't (the app isn't installed).
    public var appIcon: String?
    /// A file or folder's path: the host draws its Finder icon in place of
    /// the symbol. Protocol 16.
    public var fileIcon: String?
    /// Small trailing graphics: badges and progress gauges.
    public var accessories: [ViewNode]
    /// The first action is the row's primary action (a click); the rest are
    /// secondary (a context menu).
    public var actions: [ActionRef]
    /// What the host shows for the selected row in a searchable list: the
    /// full text, an image the host keeps, or both.
    public var preview: RowPreview?
    /// Kept out of the command palette's own results: the row still draws
    /// and acts in its panel, but the palette doesn't list its actions.
    /// For data rows (clipboard history) that would flood the palette.
    /// Protocol 22.
    public var hiddenFromPalette: Bool?
    /// Words a searchable list matches but doesn't show: a tab's full
    /// address, a file's path, an alias. Protocol 30.
    public var keywords: [String]?

    public init(key: String, title: String, subtitle: String? = nil, symbol: String? = nil, appIcon: String? = nil, fileIcon: String? = nil,
                accessories: [ViewNode] = [], actions: [ActionRef] = [], preview: RowPreview? = nil, hiddenFromPalette: Bool? = nil,
                keywords: [String]? = nil) {
        self.key = key
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.appIcon = appIcon
        self.fileIcon = fileIcon
        self.accessories = accessories
        self.actions = actions
        self.preview = preview
        self.hiddenFromPalette = hiddenFromPalette
        self.keywords = keywords
    }
}

/// A row's preview. `text` is cut to 10,000 characters by the plugin kit;
/// `imageID` is a `ClipboardItem.imageID` the host still keeps.
public struct RowPreview: Codable, Equatable, Sendable {
    public var text: String?
    public var imageID: String?
    /// Lines under the preview, like "1,204 characters · copied 3 times".
    public var caption: String?
    /// A view drawn in place of the text (protocol 29): a check list, a
    /// release chain, a swatch. Hosts draw it display-only, so nothing in it
    /// takes the keyboard from the search field, and drop one larger than
    /// `maxViewNodes`. `text` stays what search matches and what older hosts
    /// show.
    public var view: ViewNode?

    /// The most nodes a preview's view may have. Every row carries its
    /// preview in every render, so the budget keeps lists cheap to send.
    public static let maxViewNodes = 150
    /// The protocol whose hosts draw `view`.
    public static let firstViewProtocol = 29

    public init(text: String? = nil, imageID: String? = nil, caption: String? = nil, view: ViewNode? = nil) {
        self.text = text
        self.imageID = imageID
        self.caption = caption
        self.view = view
    }

    /// The view to draw: `nil` when there is none or it is over budget.
    public var shownView: ViewNode? {
        guard let view, view.nodeCount <= Self.maxViewNodes else { return nil }
        return view
    }
}

/// A user-facing action attached to a row.
public struct ActionRef: Codable, Equatable, Sendable {
    public var id: ActionID
    public var title: String
    /// A key-equivalent spelled like Vee's `key=`: `cmd+return`, `cmd+shift+k`.
    public var shortcut: String?
    public var role: Role
    /// When set, the host opens this command itself instead of sending the
    /// action: the palette pushes it as a new view.
    public var navigate: CommandTarget?
    /// What the action does, as the end of "Press again within 10 s to …":
    /// `"stop web (pid 412)"`. When set, the host holds the first press,
    /// says so and redraws the control as armed; only a second press within
    /// the window sends the action (`ActionConfirmer`). Protocol 25; older
    /// hosts ignore it, so the plugin kit confirms on their behalf.
    public var confirm: String?

    public init(id: ActionID, title: String, shortcut: String? = nil, role: Role = .primary, navigate: CommandTarget? = nil, confirm: String? = nil) {
        self.id = id
        self.title = title
        self.shortcut = shortcut
        self.role = role
        self.navigate = navigate
        self.confirm = confirm
    }
}

/// Names a closure inside the plugin process. The host sends it back in an
/// `event` message; it means nothing to the host itself.
public struct ActionID: Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }
}

/// What a piece of content *means*; the host maps it to a color per surface.
public enum Role: String, Codable, Sendable, CaseIterable {
    case primary, secondary, accent, success, warning, critical
}

public enum TextStyle: String, Codable, Sendable, CaseIterable {
    case title, headline, body, caption, monospaced
}

public enum StackAxis: String, Codable, Sendable {
    case vertical, horizontal
    /// Children layered front to back, like SwiftUI's `ZStack`. Protocol 11.
    case depth
}

/// Where a plugin can appear.
///
/// The command palette and the agent gateway are not surfaces a plugin draws
/// for: they reuse the panel's rows and the plugin's tools.
public enum Surface: String, Codable, Sendable, CaseIterable {
    /// The status item: compact, one line.
    case menuBar
    /// The popover under the status item.
    case panel
    /// A resizable window, for plugins that need room.
    case window
    /// A desktop or Notification Center widget, refreshed by the host. Its
    /// buttons, toggles and rows act through the app (protocol 17).
    case widget
    /// The plugin's page in Stackbar's Settings window: preferences people set
    /// once, kept out of the panel so it stays about doing things. The host
    /// draws it as a grouped form and puts a gear in the panel's footer.
    case settings
}

extension ViewNode {
    /// The nodes this one contains, in order: a container's children, or the
    /// child of a `styled` or `tappable` node. A row's accessories are part
    /// of the row, not children.
    public var children: [ViewNode] {
        switch self {
        case .stack(_, _, _, let children), .list(_, let children), .section(_, let children), .grid(_, _, let children):
            return children
        case .styled(let child, _), .tappable(let child, _, _, _):
            return [child]
        case .text, .label, .row, .badge, .button, .toggle, .progress, .divider, .labeled, .chart, .textField, .picker, .slider, .link, .empty, .form, .shape, .image, .timer, .clock, .spacer, .editor, .terminal:
            return []
        }
    }

    /// Rows anywhere below this node, in order. Hosts use it for list filtering;
    /// tests use it to find things without spelling out the whole tree.
    public var rows: [RowNode] {
        if case .row(let row) = self { return [row] }
        return children.flatMap(\.rows)
    }

    /// The remote image URLs this tree names, in order, without repeats.
    /// The host fetches these before drawing (`RemoteImageLimits`).
    public var imageURLs: [String] {
        var seen = Set<String>()
        var found: [String] = []
        func walk(_ node: ViewNode) {
            if case .image(.url(let url, _)) = node, seen.insert(url).inserted { found.append(url) }
            if case .row(let row) = node { row.accessories.forEach(walk) }
            node.children.forEach(walk)
        }
        walk(self)
        return found
    }

    /// Every action id this tree can send, in order: its `affordances`
    /// without links. The agent gateway checks events against it.
    public var actions: [ActionID] {
        affordances.compactMap(\.action)
    }

    /// The actions in this tree that ask for a second press, with what each
    /// does (`ActionRef.confirm`). The first one wins when an id repeats.
    public var confirmations: [ActionID: String] {
        var found: [ActionID: String] = [:]
        for affordance in affordances {
            guard let action = affordance.action, let confirm = affordance.confirm, found[action] == nil else { continue }
            found[action] = confirm
        }
        return found
    }

    /// The words this tree shows, joined by spaces: what names a `tappable`
    /// in the palette and the agent text. An accessibility label stands in
    /// for its child.
    public var plainText: String {
        switch self {
        case .text(let string, _, _), .badge(let string, _):
            return string
        case .label(let title, _, _), .button(let title, _, _, _, _, _):
            return title
        case .styled(_, let style) where style.accessibilityLabel != nil:
            return style.accessibilityLabel ?? ""
        default:
            return children.map(\.plainText).filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    /// How many nodes the tree has and how deep it goes, counting row
    /// accessories. The host refuses renders past `RenderLimits`.
    public var size: (count: Int, depth: Int) {
        let inner = (children + accessories).map(\.size)
        return (1 + inner.reduce(0) { $0 + $1.count }, 1 + (inner.map(\.depth).max() ?? 0))
    }

    private var accessories: [ViewNode] {
        if case .row(let row) = self { return row.accessories }
        return []
    }
}

/// The largest tree a plugin may render, so a runaway render can't stall the
/// host's UI.
public enum RenderLimits {
    public static let maxNodes = 5_000
    public static let maxDepth = 64

    /// Why `node` is over the limits, or `nil` when it is within them.
    public static func violation(_ node: ViewNode) -> String? {
        let size = node.size
        if size.count > maxNodes { return "the view has \(size.count) nodes; at most \(maxNodes) are allowed" }
        if size.depth > maxDepth { return "the view is \(size.depth) levels deep; at most \(maxDepth) are allowed" }
        return nil
    }
}
