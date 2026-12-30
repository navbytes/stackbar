#if canImport(SwiftUI)
import SwiftUI
import StackbarProtocol

/// Sends a plugin's action back to it: a click, a toggle, a submitted field.
public typealias SendAction = @MainActor (ActionID, EventValue?) -> Void

/// Defunctionalized image lookup injected via SwiftUI `EnvironmentValues`,
/// avoiding closure-typed `@Entry` properties that defeat environment diffing.
public protocol StackbarImageLoader: Sendable {
    func callAsFunction(_ key: String) -> Data?
}

/// Dictionary-backed image loader for headless snapshots and static renders.
public struct DictionaryImageLoader: StackbarImageLoader {
    public let images: [String: Data]
    public init(images: [String: Data]) { self.images = images }
    public func callAsFunction(_ key: String) -> Data? { images[key] }
}

/// Defunctionalized scroll-to-row helper backed by a `ScrollViewProxy`.
public struct StackbarScroller {
    private let proxy: ScrollViewProxy
    private let animatedTop: Bool

    public init(proxy: ScrollViewProxy, animatedTop: Bool = false) {
        self.proxy = proxy
        self.animatedTop = animatedTop
    }

    @MainActor public func callAsFunction(_ id: String) {
        if animatedTop {
            withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(id, anchor: .top) }
        } else {
            proxy.scrollTo(id)
        }
    }
}

extension EnvironmentValues {
    /// Loads an image the host keeps (a clipboard image) for row previews.
    @Entry public var stackbarImageData: (any StackbarImageLoader)? = nil
    /// Widgets draw controls but can't act on them.
    @Entry public var stackbarReadOnly: Bool = false
    /// The row a keyboard-driven list has selected, drawn highlighted.
    @Entry public var stackbarSelectedRow: String? = nil
    /// ⌘1–⌘9 positions of the first rows in a keyboard-driven list.
    @Entry var stackbarRowNumbers: [String: Int] = [:]
    /// Scrolls the enclosing panel to a row key. Set by the host's scroll
    /// view so keyboard selection stays visible.
    @Entry public var stackbarScrollTo: StackbarScroller? = nil
    /// Changes every time the host shows the surface again (the popover
    /// reopens), so lists reset their filter and take focus.
    @Entry public var stackbarShownCount: Int = 0
    /// A `styled` font, used by text in place of its text style's font.
    @Entry var stackbarFont: FontSpec? = nil
    /// A `styled` foreground, used in place of role colors.
    @Entry var stackbarForeground: Paint? = nil
    /// A `styled` symbol style, used by SF Symbol images inside.
    @Entry var stackbarSymbol: SymbolStyle? = nil
    /// The bytes of a remote image (`ImageSource.url`) the host has fetched
    /// for this plugin, or `nil` while it hasn't. Set by the app and by
    /// `Snapshot`.
    @Entry public var stackbarRemoteImage: (any StackbarImageLoader)? = nil
    /// Drawing for `Snapshot`: AppKit-backed controls (text fields, pickers)
    /// don't render off screen, so they draw as SwiftUI look-alikes.
    @Entry public var stackbarSnapshot: Bool = false
    /// Drawing inside a desktop widget surface or widget preview.
    @Entry public var stackbarWidget: Bool = false
    /// A desktop widget drawn in the vibrant (desaturated) mode macOS uses
    /// while the desktop is behind windows: backgrounds turn to light
    /// veils, since opaque fills would wash out to grey slabs.
    @Entry public var stackbarVibrant: Bool = false
    /// An editor fills the space it is given (a plugin window) instead of
    /// keeping its panel height.
    @Entry public var stackbarEditorFills: Bool = false
    /// An embedded terminal fills the space it is given (a plugin window)
    /// instead of keeping its panel height.
    @Entry public var stackbarTerminalFills: Bool = false
    /// Renders an embedded `TerminalNode` in the signed macOS app (backed by
    /// SwiftTerm). Nil in snapshots, widgets and headless builds, which draw
    /// `SnapshotTerminal` instead.
    @Entry public var stackbarTerminal: TerminalRenderer? = nil
    /// Draws sections as System Settings–style grouped boxes, with switches
    /// and pickers trailing each row. Set by the Settings window for a
    /// plugin's `settings` surface.
    @Entry public var stackbarGroupedSections: Bool = false
    /// Makes a read-only surface's buttons, toggles, tappables and rows act
    /// after all. Set by the widget extension, where a press has to run an
    /// App Intent rather than a closure (protocol 17); nil elsewhere.
    @Entry public var stackbarWidgetButton: WidgetActionButton? = nil
    /// The moment a snapshot or widget shows. A widget draws its timeline
    /// entries ahead of time, so clocks and timed progress read this, not
    /// the time the view happens to be drawn. Nil: now.
    @Entry public var stackbarNow: Date? = nil
}

/// Wraps a widget's control in a button that sends `action` (with `value`)
/// to the plugin through the app. `plain` is for content that draws its own
/// look (a row, a tappable).
public struct WidgetActionButton: Sendable {
    public let make: @MainActor @Sendable (_ action: ActionID, _ value: EventValue?, _ plain: Bool, _ label: AnyView) -> AnyView

    public init(make: @escaping @MainActor @Sendable (_ action: ActionID, _ value: EventValue?, _ plain: Bool, _ label: AnyView) -> AnyView) {
        self.make = make
    }
}

/// Bridges `StackbarUI` to the host app's live terminal view without linking
/// SwiftTerm into `StackbarUI`, the widget extension or `Package.swift`.
public struct TerminalRenderer: Sendable {
    public let make: @MainActor @Sendable (_ terminal: TerminalNode, _ send: @escaping SendAction) -> AnyView

    public init(make: @escaping @MainActor @Sendable (_ terminal: TerminalNode, _ send: @escaping SendAction) -> AnyView) {
        self.make = make
    }
}

/// Draws one `ViewNode` for the panel and window surfaces. Every case of the
/// vocabulary is handled here; the switch has no `default`, so a new node type
/// will not compile until the panel knows how to draw it (and
/// `SurfaceParity` says what every other surface does with it).
public struct NodeView: View {
    let node: ViewNode
    let send: SendAction
    @Environment(\.stackbarReadOnly) private var readOnly
    @Environment(\.stackbarSnapshot) private var snapshot
    @Environment(\.stackbarWidget) private var isWidget
    @Environment(\.stackbarFont) private var font
    @Environment(\.stackbarForeground) private var foreground
    @Environment(\.stackbarSymbol) private var symbolStyle
    @Environment(\.stackbarGroupedSections) private var grouped
    @Environment(\.stackbarWidgetButton) private var widgetButton
    @Environment(\.stackbarEditorFills) private var editorFills
    @Environment(\.stackbarTerminalFills) private var terminalFills
    @Environment(\.stackbarTerminal) private var terminalRenderer
    @Environment(\.stackbarNow) private var now

    public init(node: ViewNode, send: @escaping SendAction) {
        self.node = node
        self.send = send
    }

    public var body: some View {
        switch node {
        case .text(let string, let style, let role):
            Text(string).font(textFont(style)).foregroundStyle(tint(role)).selectable(!snapshot)
        case .label(let title, let symbol, let role):
            Label(title, systemImage: symbol).foregroundStyle(tint(role))
        case .stack(.vertical, let spacing, let alignment, let children):
            VStack(alignment: alignment?.horizontal ?? .leading, spacing: spacing.map { CGFloat($0) }) { NodeList(children: children, send: send) }
        case .stack(.horizontal, let spacing, let alignment, let children):
            HStack(alignment: alignment?.vertical ?? .center, spacing: spacing.map { CGFloat($0) }) { NodeList(children: children, send: send) }
        case .stack(.depth, _, let alignment, let children):
            ZStack(alignment: alignment.map { Alignment(horizontal: $0.horizontal, vertical: $0.vertical) } ?? .center) { NodeList(children: children, send: send) }
        case .list(let searchable, let children):
            ListNodeView(searchable: searchable, children: children, send: send)
        case .section(let title, let children) where grouped:
            SettingsGroup(title) {
                NodeList(children: children, send: send)
            }
            .padding(.bottom, 14)
        case .section(let title, let children):
            // Sections of rows read as list groups; sections of charts,
            // gauges and values sit on a card.
            let isCard = !children.contains { if case .row = $0 { return true } else { return false } }
            VStack(alignment: .leading, spacing: isCard ? 8 : 4) {
                if let title {
                    Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                NodeList(children: children, send: send)
            }
            .padding(isCard ? 10 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isCard ? Color.primary.opacity(0.045) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .padding(.top, 2)
        case .row(let row):
            RowView(row: row, send: send)
        case .badge(let text, let role):
            BadgeView(text: text, role: role)
        case .button(let title, let symbol, _, let action, _, _) where readOnly && widgetButton != nil:
            widgetButton?.make(action, nil, false, AnyView(Group {
                if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
            }))
        case .toggle(let title, let isOn, let action) where readOnly && widgetButton != nil:
            widgetButton?.make(action, .bool(!isOn), true, AnyView(
                SnapshotToggle(title: title, isOn: isOn, trailing: true).allowsHitTesting(false)
            ))
        case .button(let title, let symbol, let role, let action, _, _):
            let button = Button(role: role == .critical ? .destructive : nil) {
                send(action, nil)
            } label: {
                if let symbol {
                    Label(title, systemImage: symbol)
                } else {
                    Text(title)
                }
            }
            .tint(role.color)
            if snapshot && isWidget {
                button.allowsHitTesting(false)
            } else {
                button.disabled(readOnly)
            }
        case .toggle(let title, let isOn, _) where snapshot:
            SnapshotToggle(title: title, isOn: isOn, trailing: grouped)
        case .toggle(let title, let isOn, let action) where grouped:
            Toggle(title, isOn: Binding(get: { isOn }, set: { send(action, .bool($0)) }))
                .toggleStyle(TrailingSwitchStyle())
                .disabled(readOnly)
        case .toggle(let title, let isOn, let action):
            Toggle(title, isOn: Binding(get: { isOn }, set: { send(action, .bool($0)) }))
                .disabled(readOnly)
        case .progress(let value, let total, let label, let role, let style, let timing):
            TimedFraction(value: value, total: total, timing: timing) { fraction in
                VStack(alignment: .leading, spacing: 4) {
                    if let label { Text(label).font(.caption) }
                    if case .ring(let lineWidth) = style {
                        RingView(fraction: fraction, paint: tint(role), lineWidth: lineWidth ?? 4, track: track(0.2))
                    } else {
                        BarView(fraction: fraction, paint: tint(role), track: track(0.25))
                    }
                }
                .accessibilityElement(children: .combine)
            }
        case .divider:
            Divider()
        case .labeled(let label, let value, let role):
            LabeledContent(label) { Text(value).foregroundStyle(tint(role)).selectable(!snapshot) }
        case .chart(let values, let kind, let label, let role, let options):
            ChartNodeView(values: values, kind: kind, label: label, role: role, options: options ?? ChartOptions(), tint: foreground?.flatColor)
        case .textField(let placeholder, let text, let action):
            if snapshot {
                SnapshotField(placeholder: placeholder, text: text)
            } else {
                FieldNodeView(placeholder: placeholder, text: text, action: action, send: send)
                    .disabled(readOnly)
            }
        case .picker(let title, let options, let selection, let style, _) where snapshot:
            SnapshotPicker(title: title, options: options, selection: selection, segmented: style == .segmented)
        case .picker(let title, let options, let selection, let style, let action):
            let picker = Picker(title, selection: Binding(get: { selection ?? "" }, set: { send(action, .text($0)) })) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
            Group {
                if style == .segmented {
                    picker.pickerStyle(.segmented).labelsHidden()
                } else if grouped {
                    HStack {
                        Text(title)
                        Spacer(minLength: 12)
                        picker.labelsHidden().fixedSize()
                    }
                } else {
                    picker
                }
            }
            .disabled(readOnly)
        case .slider(let title, let value, let low, let high, _, _, _) where snapshot:
            SnapshotSlider(title: title, fraction: high > low ? (value - low) / (high - low) : 0, tint: foreground?.flatColor ?? .accentColor)
        case .slider(let title, let value, let low, let high, let step, let action, let live):
            SliderNodeView(title: title, value: value, range: low...max(high, low), step: step, action: action, live: live == true, send: send)
                .tint(foreground?.flatColor)
                .disabled(readOnly)
        case .link(let title, _) where snapshot && widgetButton == nil:
            Text(title).foregroundStyle(foreground?.flatColor ?? .accentColor)
        case .link(let title, let url):
            if let destination = URL(string: url) {
                Link(title, destination: destination)
            } else {
                Text(title)
            }
        case .empty(let title, let symbol, let message):
            ContentUnavailableView {
                Label(title, systemImage: symbol ?? "tray")
            } description: {
                if let message { Text(message) }
            }
        case .form(let form) where snapshot:
            SnapshotForm(form: form)
        case .form(let form):
            FormNodeView(form: form, send: send)
                .disabled(readOnly)
        case .styled(let child, let style):
            NodeView(node: child, send: send).modifier(StyleModifier(style: style, animationValue: child, interactive: !readOnly && !snapshot))
        case .shape(let shape):
            shape.kind.view(fill: (shape.fill ?? (shape.stroke == nil ? foreground ?? .role(.primary) : nil))?.shapeStyle, stroke: shape.stroke?.shapeStyle, lineWidth: shape.lineWidth ?? 1)
        case .image(.symbol(let symbol)):
            SymbolView(name: symbol, style: symbolStyle)
        case .image(.url(let url, let placeholder)):
            RemoteImageView(url: url, placeholder: placeholder)
        case .grid(let columns, let spacing, let children):
            GridNodeView(columns: columns, spacing: spacing, children: children, send: send)
        case .timer(let range, let countsDown):
            Text(timerInterval: range.start...range.end, countsDown: countsDown)
                .font(textFont(.body))
                .foregroundStyle(tint(.primary))
        case .clock(let face) where snapshot:
            Text(face.string(at: now ?? Date()))
                .font(textFont(.body).monospacedDigit())
                .foregroundStyle(tint(.primary))
        case .clock(let face):
            ClockText(face: face)
                .font(textFont(.body).monospacedDigit())
                .foregroundStyle(tint(.primary))
        case .editor(let editor) where snapshot || readOnly:
            SnapshotEditor(editor: editor)
                .frame(maxWidth: .infinity, minHeight: editorFills ? nil : editor.minHeight ?? EditorNode.defaultHeight, alignment: .topLeading)
        case .editor(let editor):
            #if canImport(AppKit)
            EditorNodeView(editor: editor, send: send)
                .frame(maxWidth: .infinity, maxHeight: editorFills ? .infinity : nil)
                .frame(height: editorFills ? nil : editor.minHeight ?? EditorNode.defaultHeight)
            #else
            SnapshotEditor(editor: editor)
            #endif
        case .terminal(let terminal) where snapshot || readOnly || terminalRenderer == nil:
            SnapshotTerminal(terminal: terminal)
                .frame(maxWidth: .infinity, maxHeight: terminalFills ? .infinity : nil)
                .frame(height: terminalFills ? nil : max(TerminalNode.minVisibleHeight, terminal.minHeight ?? TerminalNode.defaultHeight))
        case .terminal(let terminal):
            if let terminalRenderer {
                terminalRenderer.make(terminal, send)
                    .frame(maxWidth: .infinity, maxHeight: terminalFills ? .infinity : nil)
                    .frame(height: terminalFills ? nil : max(TerminalNode.minVisibleHeight, terminal.minHeight ?? TerminalNode.defaultHeight))
            }
        case .spacer(let minLength):
            Spacer(minLength: minLength.map { CGFloat($0) })
        case .tappable(let content, let action, _, _) where readOnly && widgetButton != nil:
            widgetButton?.make(action, nil, true, AnyView(NodeView(node: content, send: send).contentShape(Rectangle())))
        case .tappable(let content, let action, _, _):
            Button { send(action, nil) } label: {
                NodeView(node: content, send: send).contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .allowsHitTesting(!readOnly)
        }
    }

    /// A styled font over the text style's, keeping what the style leaves unset.
    private func textFont(_ style: TextStyle) -> Font { (font ?? FontSpec()).font(for: style) }

    /// A styled foreground when one is set, else the role's color.
    private func tint(_ role: Role) -> AnyShapeStyle { foreground?.shapeStyle ?? AnyShapeStyle(role.color) }

    /// A progress track: a faint copy of the foreground, so a bar styled
    /// white on a photo keeps a visible track and a gradient ring sits on
    /// its own hue. A gradient's track is its last stop, a little fainter.
    private func track(_ opacity: Double) -> Color {
        switch foreground {
        case .color(let color):
            return color.color.opacity(opacity)
        case .linearGradient(let colors, _), .radialGradient(let colors, _, _, _), .angularGradient(let colors, _):
            return (colors.last?.color ?? .secondary).opacity(opacity * 0.75)
        default:
            return .secondary.opacity(opacity)
        }
    }
}

/// A child node with the identity SwiftUI keeps its state under.
struct IdentifiedNode: Identifiable {
    let id: String
    let node: ViewNode

    /// The children, each with an id from what it says about itself, not from
    /// where it stands. A row is its key, a section its title, a field or a
    /// slider its action: they hold state (a draft, a position) that must
    /// stay with them when a sibling above comes or goes, as a conditional
    /// field does. A node that says nothing like that, and holds no state of
    /// its own to lose, is its place. A repeat gets `#2`, `#3`.
    static func list(_ children: [ViewNode]) -> [IdentifiedNode] {
        var seen: [String: Int] = [:]
        return children.enumerated().map { index, child in
            guard var base = name(of: child) else { return IdentifiedNode(id: "at|\(index)", node: child) }
            let count = seen[base, default: 0] + 1
            seen[base] = count
            if count > 1 { base += "#\(count)" }
            return IdentifiedNode(id: base, node: child)
        }
    }

    private static func name(of node: ViewNode) -> String? {
        switch node {
        case .row(let row): return "row|\(row.key)"
        case .section(let title, _): return "section|\(title ?? "")"
        case .textField(_, _, let action): return "field|\(action.rawValue)"
        case .slider(_, _, _, _, _, let action, _): return "slider|\(action.rawValue)"
        case .editor(let editor): return "editor|\(editor.action.rawValue)"
        case .terminal(let terminal): return "terminal|\(terminal.session)"
        case .styled(let child, _): return name(of: child).map { "styled|" + $0 }
        default: return nil
        }
    }
}

/// Children of a stack or section, in order.
struct NodeList: View {
    let children: [ViewNode]
    let send: SendAction

    var body: some View {
        ForEach(IdentifiedNode.list(children)) { child in
            NodeView(node: child.node, send: send)
        }
    }
}

/// A one-line field that keeps its own draft and sends it on return.
struct FieldNodeView: View {
    let placeholder: String
    let text: String
    let action: ActionID
    let send: SendAction
    @State private var draft = ""

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.roundedBorder)
            .onSubmit {
                send(action, .text(draft))
                // Back to what the plugin last said: empty for an add field,
                // so the next entry starts fresh. A plugin that keeps the
                // text sends it back and onChange restores it.
                draft = text
            }
            .onAppear { draft = text }
            .onChange(of: text) { _, newValue in draft = newValue }
    }
}

/// A `clock` node: the time in its pattern, redrawn on the second or on the
/// minute by SwiftUI's timeline, never by the plugin.
struct ClockText: View {
    let face: ClockFace

    var body: some View {
        let formatter = face.formatter()
        if face.showsSeconds {
            TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded(.down)), by: 1)) { context in
                Text(formatter.string(from: context.date))
            }
        } else {
            TimelineView(.everyMinute) { context in
                Text(formatter.string(from: context.date))
            }
        }
    }
}

/// A slider that sends its value when the user lets go, not on every pixel.
/// A live one also sends while it is dragged, at most every 30 ms, and holds
/// the thumb where the pointer is while the plugin's answers catch up.
struct SliderNodeView: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let action: ActionID
    var live = false
    let send: SendAction
    @State private var current = 0.0
    @State private var dragging = false
    @State private var lastSent: (value: Double, at: Date)?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Group {
                if let step, step > 0 {
                    Slider(value: $current, in: range, step: step, onEditingChanged: commit)
                } else {
                    Slider(value: $current, in: range, onEditingChanged: commit)
                }
            }
        }
        .onAppear { current = value }
        .onChange(of: value) { _, newValue in if !dragging { current = newValue } }
        .onChange(of: current) { _, newValue in
            guard live, dragging else { return }
            let now = Date()
            if let last = lastSent, last.value == newValue || now.timeIntervalSince(last.at) < 0.03 { return }
            lastSent = (newValue, now)
            send(action, .number(newValue))
        }
    }

    private func commit(_ editing: Bool) {
        dragging = editing
        if !editing {
            lastSent = nil
            send(action, .number(current))
        }
    }
}

extension Role {
    public var color: Color {
        switch self {
        case .primary: return .primary
        case .secondary: return .secondary
        case .accent: return .accentColor
        case .success: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

extension TextStyle {
    public var font: Font { FontSpec().font(for: self) }

    var textStyle: Font.TextStyle {
        switch self {
        case .title: return .title2
        case .headline: return .headline
        case .body, .monospaced: return .body
        case .caption: return .caption
        }
    }

    var weight: Font.Weight? { self == .title ? .semibold : nil }
    var design: Font.Design { self == .monospaced ? .monospaced : .default }
}
/// A determinate bar drawn with shapes rather than `ProgressView`, whose
/// AppKit-backed style renders as a placeholder in `ImageRenderer` snapshots.
struct BarView: View {
    var fraction: Double
    var paint: AnyShapeStyle
    var track: Color = .secondary.opacity(0.25)

    var body: some View {
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(paint).frame(width: proxy.size.width * clamped)
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityValue(Text("\(Int((clamped * 100).rounded())) percent"))
    }
}

extension View {
    /// Text selection, which a widget can't draw: WidgetKit shows a text
    /// with `textSelection` as a yellow box with a no-entry sign.
    @ViewBuilder
    func selectable(_ enabled: Bool) -> some View {
        if enabled { textSelection(.enabled) } else { self }
    }
}
#endif
