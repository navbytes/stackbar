#if canImport(SwiftUI)
#if canImport(AppKit)
import AppKit
#endif
import SwiftUI
import StackbarProtocol

/// A list, with the optional filter field `searchable` asks for. Filtering is
/// done here, by the host, so it works the same for every plugin.
///
/// A searchable list is also driven from the keyboard: the filter field takes
/// focus when the surface opens, so typing filters at once; ↑ and ↓ move the
/// selection across rows (the first row is selected to start), Return runs
/// the selected row's first action, and every action shortcut works, on the
/// selected row first (⌘P, ⌘⌫) and then on whichever row declares it.
/// ⌘1–⌘9 run the first action of the first nine rows shown, which follow the
/// filter.
struct ListNodeView: View {
    let searchable: Bool
    let children: [ViewNode]
    let send: SendAction
    @State private var query = ""
    @State private var selectedKey: String?
    @FocusState private var focused: Bool
    @Environment(\.stackbarReadOnly) private var readOnly
    @Environment(\.stackbarWidget) private var isWidget
    @Environment(\.stackbarScrollTo) private var scrollTo
    @Environment(\.stackbarShownCount) private var shownCount
    @Environment(\.stackbarSnapshot) private var snapshot

    var body: some View {
        // Filtered and flattened once for this pass; the filter scores every
        // row, and the list, the selection and the numbers all need it.
        let visible = RowFilter.filter(children, query: query)
        let rows = visible.flatMap(\.rows)
        let selected = Self.selected(in: rows, key: selectedKey)
        VStack(alignment: .leading, spacing: 2) {
            if searchable && snapshot {
                SnapshotField(placeholder: "Filter", text: "").padding(.bottom, 4)
            } else if searchable {
                TextField("Filter", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding(.bottom, 4)
                    .focused($focused)
                    .onSubmit { runSelected() }
                    .onKeyPress(phases: [.down, .repeat]) { press in handle(press) }
                    .onChange(of: query) { _, _ in select(self.rows.first?.key) }
            }
            ForEach(IdentifiedNode.list(visible)) { child in
                NodeView(node: child.node, send: send)
            }
            if visible.isEmpty && !query.isEmpty {
                Text("No matches").foregroundStyle(.secondary)
            }
            if searchable, !readOnly, let preview = selected?.preview {
                PreviewPane(preview: preview)
            }
        }
        .environment(\.stackbarSelectedRow, searchable && !readOnly ? selected?.key : nil)
        .environment(\.stackbarRowNumbers, searchable && !readOnly ? Self.numbers(of: rows) : [:])
        .onAppear { reset() }
        .onChange(of: shownCount) { _, _ in reset() }
    }

    /// What is shown now, for the key handlers, which run outside a pass.
    private var rows: [RowNode] { RowFilter.filter(children, query: query).flatMap(\.rows) }

    /// The first nine rows that do something, numbered from 1.
    private static func numbers(of rows: [RowNode]) -> [String: Int] {
        let actionable = rows.filter { !$0.actions.isEmpty }.prefix(9)
        return Dictionary(actionable.enumerated().map { ($1.key, $0 + 1) }, uniquingKeysWith: { first, _ in first })
    }

    /// The chosen row, or the first one when nothing (still visible) is.
    private static func selected(in rows: [RowNode], key: String?) -> RowNode? {
        rows.first { $0.key == key } ?? rows.first
    }

    private func reset() {
        guard searchable, !readOnly else { return }
        query = ""
        selectedKey = nil
        // Focus after the popover's window is key, or it doesn't take.
        DispatchQueue.main.async { focused = true }
    }

    private func select(_ key: String?) {
        selectedKey = key
        if let key { scrollTo?(key) }
    }

    private func move(_ delta: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.key == Self.selected(in: rows, key: selectedKey)?.key } ?? 0
        select(rows[min(max(current + delta, 0), rows.count - 1)].key)
    }

    private func runSelected() {
        guard !readOnly, let action = Self.selected(in: rows, key: selectedKey)?.actions.first else { return }
        send(action.id, nil)
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard !readOnly, !TextComposition.isComposing else { return .ignored }
        switch press.key {
        case .downArrow where press.modifiers.isDisjoint(with: [.command, .option, .control]):
            move(1)
            return .handled
        case .upArrow where press.modifiers.isDisjoint(with: [.command, .option, .control]):
            move(-1)
            return .handled
        default:
            break
        }
        // A shortcut on the selected row wins, then any row's (⌘1 is "this row").
        let rows = rows
        let candidates = (Self.selected(in: rows, key: selectedKey).map { [$0] } ?? []) + rows
        for row in candidates {
            if let action = row.actions.first(where: { $0.shortcut.map { KeyShortcut($0)?.matches(press) ?? false } ?? false }) {
                select(row.key)
                send(action.id, nil)
                return .handled
            }
        }
        if press.modifiers.intersection([.command, .shift, .option, .control]) == .command, let digit = press.key.character.wholeNumberValue, (1...9).contains(digit) {
            let actionable = rows.filter { !$0.actions.isEmpty }
            guard actionable.indices.contains(digit - 1), let action = actionable[digit - 1].actions.first else { return .handled }
            select(actionable[digit - 1].key)
            send(action.id, nil)
            return .handled
        }
        return .ignored
    }
}

/// The selected row's view, full text or image, under a searchable list.
struct PreviewPane: View {
    let preview: RowPreview
    @Environment(\.stackbarImageData) private var imageData
    @Environment(\.stackbarSnapshot) private var snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            #if canImport(AppKit)
            // Kept images are named by their content, so the id keys the decode.
            if let id = preview.imageID, let image = DecodedImages.image(key: "kept|\(id)", data: { imageData?(id) }) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            #endif
            if let view = preview.shownView {
                Group {
                    if snapshot {
                        PreviewNodeView(node: view)
                    } else {
                        ScrollView { PreviewNodeView(node: view) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: 220, alignment: .topLeading)
            } else if let text = preview.text, !text.isEmpty {
                // ImageRenderer draws a scroll view empty, so a snapshot shows
                // the first lines instead.
                Group {
                    if snapshot {
                        Text(text).lineLimit(8)
                    } else {
                        ScrollView {
                            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, maxHeight: 140, alignment: .topLeading)
                .padding(6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
            if let caption = preview.caption {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }
}

/// A row preview's view (protocol 29), drawn display-only: nothing in it
/// takes focus from the search field or sends anything, and controls show
/// disabled as on a widget. The row's actions and ⌘K are how to act.
public struct PreviewNodeView: View {
    let node: ViewNode

    public init(node: ViewNode) {
        self.node = node
    }

    public var body: some View {
        NodeView(node: node) { _, _ in }
            .environment(\.stackbarReadOnly, true)
            .environment(\.stackbarWidgetButton, nil)
            .environment(\.stackbarSelectedRow, nil)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// A row action's shortcut (`cmd+return`, `cmd+1`, `cmd+shift+k`) matched
/// against a key press. `KeyCombo` reads the spec.
public struct KeyShortcut: Equatable {
    public var key: KeyEquivalent
    public var modifiers: EventModifiers

    public init?(_ spec: String) {
        guard let combo = KeyCombo(spec) else { return nil }
        var modifiers: EventModifiers = []
        for modifier in combo.modifiers {
            switch modifier {
            case .command: modifiers.insert(.command)
            case .shift: modifiers.insert(.shift)
            case .option: modifiers.insert(.option)
            case .control: modifiers.insert(.control)
            }
        }
        switch combo.key {
        case .character(let character): key = KeyEquivalent(character)
        case .return: key = .return
        case .delete: key = .delete
        case .forwardDelete: key = .deleteForward
        case .escape: key = .escape
        case .space: key = .space
        case .tab: key = .tab
        case .up: key = .upArrow
        case .down: key = .downArrow
        case .left: key = .leftArrow
        case .right: key = .rightArrow
        // SwiftUI has no key equivalent for F-keys; a row can't use one.
        case .function: return nil
        }
        self.modifiers = modifiers
    }

    public static func == (lhs: KeyShortcut, rhs: KeyShortcut) -> Bool {
        lhs.key.character == rhs.key.character && lhs.modifiers == rhs.modifiers
    }

    public func matches(_ press: KeyPress) -> Bool {
        let relevant: EventModifiers = [.command, .shift, .option, .control]
        guard press.modifiers.intersection(relevant) == modifiers else { return false }
        if press.key.character == key.character { return true }
        // With ⌘ held, `characters` can be the shifted or unmodified glyph;
        // compare letters and digits case-insensitively.
        return String(press.key.character).lowercased() == String(key.character).lowercased()
    }
}

public struct RowView: View {
    let row: RowNode
    let send: SendAction

    public init(row: RowNode, send: @escaping SendAction) {
        self.row = row
        self.send = send
    }

    @State private var hovering = false
    @Environment(\.stackbarReadOnly) private var readOnly
    @Environment(\.stackbarWidget) private var isWidget
    @Environment(\.stackbarSelectedRow) private var selectedRow
    @Environment(\.stackbarRowNumbers) private var rowNumbers
    @Environment(\.stackbarWidgetButton) private var widgetButton

    private var highlight: Color {
        if selectedRow == row.key { return Color.accentColor.opacity(0.22) }
        return hovering && !row.actions.isEmpty && !readOnly ? Color.primary.opacity(0.08) : .clear
    }

    public var body: some View {
        if readOnly, let widgetButton, let primary = row.actions.first, primary.navigate == nil {
            widgetButton.make(primary.id, nil, true, AnyView(content))
        } else {
            content
        }
    }

    private var content: some View {
        HStack(spacing: 8) {
            if row.appIcon != nil || row.fileIcon != nil {
                LookupIcon(appIcon: row.appIcon, fileIcon: row.fileIcon) { icon in
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                } placeholder: {
                    if let symbol = row.symbol {
                        Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
                    } else {
                        Color.clear.frame(width: 18, height: 18)
                    }
                }
            } else if let symbol = row.symbol {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).lineLimit(isWidget ? 1 : 2)
                if let subtitle = row.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            ForEach(Array(row.accessories.enumerated()), id: \.offset) { _, accessory in
                accessoryView(accessory)
            }
            if let number = rowNumbers[row.key] {
                Text("⌘\(number)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, isWidget ? 3 : 6)
        .padding(.horizontal, isWidget ? 0 : 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(highlight))
        .id(row.key)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            guard !readOnly, let primary = row.actions.first else { return }
            send(primary.id, nil)
        }
        .contextMenu {
            if !readOnly {
                ForEach(row.actions, id: \.id) { action in
                    if let shortcut = action.shortcut.flatMap(KeyShortcut.init) {
                        Button(action.title, role: action.role == .critical ? .destructive : nil) { send(action.id, nil) }
                            .keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
                    } else {
                        Button(action.title, role: action.role == .critical ? .destructive : nil) { send(action.id, nil) }
                    }
                }
            }
        }
        .help(row.actions.first?.title ?? "")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(row.actions.isEmpty ? [] : .isButton)
    }

    @ViewBuilder private func accessoryView(_ node: ViewNode) -> some View {
        switch node {
        case .progress(let value, let total, _, let role, _, let timing):
            TimedFraction(value: value, total: total, timing: timing) { fraction in
                BarView(fraction: fraction, paint: AnyShapeStyle(role.color))
            }
            .frame(width: 64)
        case .chart(let values, _, _, let role, _):
            Sparkline(values: values).stroke(role.color, lineWidth: 1.5).frame(width: 48, height: 16)
        default:
            NodeView(node: node, send: send)
        }
    }
}

public struct BadgeView: View {
    let text: String
    let role: Role

    public init(text: String, role: Role) {
        self.text = text
        self.role = role
    }

    public var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(role.color)
            .background(Capsule().fill(role.color.opacity(0.15)))
    }
}
#endif
