#if canImport(SwiftUI)
#if canImport(AppKit)
import AppKit
#endif
import SwiftUI
import StackbarProtocol

/// Applies a `Style` in its fixed order: font and foreground, padding,
/// frame, background, border, clip, shadow, blur, opacity, hover, then the
/// accessibility label and animation. Font and foreground also go into the environment,
/// where `NodeView` uses them in place of text styles and role colors.
struct StyleModifier: ViewModifier {
    let style: Style
    /// What the animation watches: the styled child.
    let animationValue: ViewNode
    /// False in widgets and snapshots, which draw no hover.
    var interactive = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.stackbarSnapshot) private var snapshot
    @Environment(\.stackbarVibrant) private var vibrant

    func body(content: Content) -> some View {
        // In three steps, each type-erased, so the chain stays small enough
        // for the type checker.
        finish(decorate(environment(content)))
    }

    /// Font, foreground, symbol style and numeric transitions.
    private func environment(_ content: Content) -> AnyView {
        AnyView(content
            .transformEnvironment(\.stackbarFont) { if let font = style.font { $0 = font } }
            .transformEnvironment(\.font) { if let font = style.font { $0 = font.font(for: .body) } }
            .transformEnvironment(\.stackbarForeground) { if let paint = style.foreground { $0 = paint } }
            .transformEnvironment(\.stackbarSymbol) { if let symbol = style.symbol { $0 = symbol } }
            .ifLet(style.numericTransition) { view, rolls in view.contentTransition(rolls ? .numericText() : .identity) }
            .ifLet(style.foreground) { $0.foregroundStyle($1.shapeStyle) })
    }

    /// Padding, frame, background, border and clip.
    private func decorate(_ view: AnyView) -> AnyView {
        AnyView(view
            .ifLet(style.padding) { $0.padding(SwiftUI.EdgeInsets(top: $1.top, leading: $1.leading, bottom: $1.bottom, trailing: $1.trailing)) }
            .ifLet(style.frame) { view, frame in
                view
                    .frame(width: frame.width.map { CGFloat($0) }, height: frame.height.map { CGFloat($0) }, alignment: frame.alignment?.alignment ?? .center)
                    .frame(maxWidth: frame.fillWidth == true ? .infinity : nil, maxHeight: frame.fillHeight == true ? .infinity : nil, alignment: frame.alignment?.alignment ?? .center)
            }
            .ifLet(style.background) { view, fill in Self.fill(view, fill, snapshot: snapshot, vibrant: vibrant) }
            .ifLet(style.border) { view, border in view.overlay { border.shape.view(fill: nil, stroke: border.paint.shapeStyle, lineWidth: border.width) } }
            .ifLet(style.clip) { $0.clipShape($1.anyShape) })
    }

    /// A background: Liquid Glass as a glass effect, any other paint drawn
    /// in its shape behind the view. A snapshot draws glass as a light veil
    /// with a rim, since `ImageRenderer` draws no glass effect at all.
    /// A vibrant widget draws every background as a light veil, since
    /// macOS desaturates it and an opaque fill would hide the text on it.
    private static func fill(_ view: some View, _ fill: Fill, snapshot: Bool, vibrant: Bool = false) -> AnyView {
        if vibrant {
            return AnyView(view.background { fill.shape.view(fill: AnyShapeStyle(Color.primary.opacity(0.1)), stroke: nil, lineWidth: 0) })
        }
        if case .material(.glass) = fill.paint {
            if snapshot {
                return AnyView(view.background {
                    fill.shape.view(fill: AnyShapeStyle(Color.white.opacity(0.16)), stroke: AnyShapeStyle(Color.white.opacity(0.28)), lineWidth: 0.5)
                })
            }
            return AnyView(view.glassEffect(.regular, in: fill.shape.anyShape))
        }
        return AnyView(view.background { fill.shape.view(fill: fill.paint.shapeStyle, stroke: nil, lineWidth: 0) })
    }

    /// Shadow, blur, opacity, hover, the accessibility label and animation.
    private func finish(_ view: AnyView) -> AnyView {
        let hoverShape = style.background?.shape ?? style.clip ?? .roundedRectangle(cornerRadius: 8)
        let motion = style.animation ?? (style.numericTransition == true ? .spring : nil)
        return AnyView(view
            .ifLet(style.shadow) { view, shadow in Self.cast(view, shadow, background: style.background) }
            .ifLet(style.blur) { view, radius in view.blur(radius: radius, opaque: false) }
            .ifLet(style.opacity) { view, value in view.opacity(value) }
            .ifLet(style.hover) { view, hover in view.modifier(HoverModifier(hover: hover, shape: hoverShape, enabled: interactive)) }
            .ifLet(style.accessibilityLabel) { $0.accessibilityElement(children: .combine).accessibilityLabel($1) }
            .ifLet(motion) { view, motion in view.animation(reduceMotion ? nil : motion.animation, value: animationValue) })
    }

    /// With a background, its shape casts the shadow, like a box shadow, so
    /// the border and content inside are not drawn twice.
    private static func cast(_ view: some View, _ shadow: Shadow, background: Fill?) -> AnyView {
        let color = shadow.color?.color ?? .black.opacity(0.25)
        if let fill = background {
            return AnyView(view.background {
                fill.shape.anyShape.fill(color).offset(x: shadow.x, y: shadow.y).blur(radius: shadow.radius)
            })
        }
        return AnyView(view.shadow(color: color, radius: shadow.radius, x: shadow.x, y: shadow.y))
    }
}

extension View {
    /// Applies `transform` when `value` is set.
    @ViewBuilder func ifLet<Value, Result: View>(_ value: Value?, @ViewBuilder _ transform: (Self, Value) -> Result) -> some View {
        if let value { transform(self, value) } else { self }
    }
}

/// A timeline schedule that ticks at `interval` (optionally phase-aligned to
/// `anchor`) up to `end`, emits `end` as the final tick, and then terminates so
/// completed timers and progress bars stop waking SwiftUI.
struct BoundedTimelineSchedule: TimelineSchedule, Sendable {
    let end: Date
    let interval: TimeInterval
    var anchor: Date?

    func entries(from startDate: Date, mode: Mode) -> Entries {
        let step = max(interval.isFinite ? interval : 1, mode == .lowFrequency ? 1 : 1.0 / 30)
        return Entries(start: startDate, end: end, interval: step, anchor: anchor)
    }

    struct Entries: Sequence, IteratorProtocol {
        private var nextDate: Date?
        private let end: Date
        private let interval: TimeInterval
        private let anchor: Date?
        private var emittedStart = false

        init(start: Date, end: Date, interval: TimeInterval, anchor: Date?) {
            self.end = end
            self.interval = interval
            self.anchor = anchor
            self.nextDate = start < end ? start : nil
        }

        mutating func next() -> Date? {
            guard let current = nextDate else { return nil }
            if current >= end {
                nextDate = nil
                return end
            }
            let candidate: Date
            if !emittedStart, let anchor {
                emittedStart = true
                if current < anchor {
                    candidate = anchor
                } else {
                    let steps = floor(current.timeIntervalSince(anchor) / interval) + 1
                    candidate = anchor.addingTimeInterval(steps * interval)
                }
            } else {
                emittedStart = true
                candidate = current.addingTimeInterval(interval)
            }
            nextDate = candidate >= end ? end : candidate
            return current
        }
    }
}

/// A fraction from a fixed value, or from the clock through a `TimeRange`,
/// redrawn on a bounded cadence until the range ends.
struct TimedFraction<Content: View>: View {
    let value: Double
    let total: Double
    let timing: TimeRange?
    var minimumInterval: TimeInterval?
    @ViewBuilder let content: (Double) -> Content

    @Environment(\.stackbarSnapshot) private var snapshot
    @Environment(\.stackbarNow) private var now

    var body: some View {
        if let timing, snapshot {
            // One frame (a snapshot, a widget entry): as of the moment shown.
            content(timing.fraction(at: now ?? Date()))
        } else if let timing {
            let interval = Self.interval(for: timing, minimum: minimumInterval)
            TimelineView(BoundedTimelineSchedule(end: timing.end, interval: interval, anchor: timing.start)) { context in
                content(timing.fraction(at: context.date))
            }
        } else {
            content(total > 0 ? min(max(value, 0), total) / total : 0)
        }
    }

    nonisolated static func interval(for timing: TimeRange, minimum: TimeInterval? = nil) -> TimeInterval {
        let duration = timing.end.timeIntervalSince(timing.start)
        let natural: TimeInterval
        if duration <= 15 {
            natural = 1.0 / 15
        } else if duration <= 120 {
            natural = 0.25
        } else {
            natural = 1.0
        }
        return max(natural, minimum ?? 0)
    }
}

/// A circle that fills clockwise from the top, inside its frame.
struct RingView: View {
    var fraction: Double
    var paint: AnyShapeStyle
    var lineWidth: Double
    var track: Color = .secondary.opacity(0.2)

    var body: some View {
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        ZStack {
            Circle().strokeBorder(track, lineWidth: lineWidth)
            // At zero the round cap alone would draw a stray dot.
            if clamped > 0 {
                Circle()
                    .inset(by: lineWidth / 2)
                    .trim(from: 0, to: clamped)
                    .stroke(paint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .accessibilityElement()
        .accessibilityValue(Text("\(Int((clamped * 100).rounded())) percent"))
    }
}

/// Shrinks a little while pressed: the feedback a custom-drawn button needs.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension Paint {
    /// One color for things that take a color, not a style (chart marks):
    /// a gradient gives its first stop.
    var flatColor: Color {
        switch self {
        case .role(let role): return role.color
        case .color(let color): return color.color
        case .linearGradient(let colors, _), .radialGradient(let colors, _, _, _), .angularGradient(let colors, _):
            return colors.first?.color ?? .accentColor
        case .material: return .secondary
        }
    }

    var shapeStyle: AnyShapeStyle {
        switch self {
        case .role(let role):
            return AnyShapeStyle(role.color)
        case .color(let color):
            return AnyShapeStyle(color.color)
        case .linearGradient(let colors, let angle):
            let radians = angle * .pi / 180
            let dx = cos(radians) / 2, dy = sin(radians) / 2
            return AnyShapeStyle(LinearGradient(colors: colors.map(\.color), startPoint: UnitPoint(x: 0.5 - dx, y: 0.5 - dy), endPoint: UnitPoint(x: 0.5 + dx, y: 0.5 + dy)))
        case .radialGradient(let colors, let x, let y, let radius):
            return AnyShapeStyle(RadialGradient(colors: colors.map(\.color), center: UnitPoint(x: x, y: y), startRadius: 0, endRadius: max(radius, 1)))
        case .angularGradient(let colors, let angle):
            // Back to the first color at the end, so a full ring has no seam.
            let stops = colors.map(\.color)
            return AnyShapeStyle(AngularGradient(colors: stops, center: .center, startAngle: .degrees(angle), endAngle: .degrees(angle + 360)))
        case .material(let material):
            return material.shapeStyle
        }
    }
}

extension MaterialKind {
    /// The system material; glass draws as one where it can't be a glass
    /// effect (a shape's fill, a border).
    var shapeStyle: AnyShapeStyle {
        switch self {
        case .ultraThin: return AnyShapeStyle(.ultraThinMaterial)
        case .thin: return AnyShapeStyle(.thinMaterial)
        case .regular, .glass: return AnyShapeStyle(.regularMaterial)
        case .thick: return AnyShapeStyle(.thickMaterial)
        }
    }
}

extension HexColor {
    /// The color, switching to the dark variant with the appearance.
    var color: Color {
        #if canImport(AppKit)
        let light = light, dark = dark
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return Self.nsColor(isDark ? (dark ?? light) : light)
        })
        #else
        return Self.swiftUIColor(light)
        #endif
    }

    #if canImport(AppKit)
    private static func nsColor(_ hex: String) -> NSColor {
        guard let rgb = components(hex) else { return .clear }
        return NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: rgb.alpha)
    }
    #else
    private static func swiftUIColor(_ hex: String) -> Color {
        guard let rgb = components(hex) else { return .clear }
        return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: rgb.alpha)
    }
    #endif
}

extension FontSpec {
    /// The font, keeping what this spec leaves unset from `style`.
    func font(for style: TextStyle) -> Font {
        let design = design?.font ?? style.design
        let weight = weight?.font ?? style.weight
        var font = size.map { Font.system(size: $0, weight: weight ?? .regular, design: design) }
            ?? Font.system(style.textStyle, design: design, weight: weight)
        if monospacedDigit == true { font = font.monospacedDigit() }
        return font
    }
}

extension FontSpec.Weight {
    var font: Font.Weight {
        switch self {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        }
    }
}

extension FontSpec.Design {
    var font: Font.Design {
        switch self {
        case .default: return .default
        case .rounded: return .rounded
        case .monospaced: return .monospaced
        case .serif: return .serif
        }
    }
}

extension ShapeKind {
    var anyShape: AnyShape {
        switch self {
        case .rectangle: return AnyShape(Rectangle())
        case .roundedRectangle(let radius): return AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        case .capsule: return AnyShape(Capsule())
        case .circle: return AnyShape(Circle())
        }
    }

    /// The shape filled and stroked, the stroke inside its frame.
    @ViewBuilder func view(fill: AnyShapeStyle?, stroke: AnyShapeStyle?, lineWidth: Double) -> some View {
        switch self {
        case .rectangle: Self.draw(Rectangle(), fill, stroke, lineWidth)
        case .roundedRectangle(let radius): Self.draw(RoundedRectangle(cornerRadius: radius, style: .continuous), fill, stroke, lineWidth)
        case .capsule: Self.draw(Capsule(), fill, stroke, lineWidth)
        case .circle: Self.draw(Circle(), fill, stroke, lineWidth)
        }
    }

    private static func draw(_ shape: some InsettableShape, _ fill: AnyShapeStyle?, _ stroke: AnyShapeStyle?, _ lineWidth: Double) -> some View {
        ZStack {
            if let fill { shape.fill(fill) }
            if let stroke { shape.strokeBorder(stroke, lineWidth: lineWidth) }
        }
    }
}

extension FrameAlignment {
    var alignment: Alignment {
        switch self {
        case .topLeading: return .topLeading
        case .top: return .top
        case .topTrailing: return .topTrailing
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        case .bottomLeading: return .bottomLeading
        case .bottom: return .bottom
        case .bottomTrailing: return .bottomTrailing
        }
    }
}

extension StackAlignment {
    var horizontal: HorizontalAlignment {
        switch self {
        case .start: return .leading
        case .center: return .center
        case .end: return .trailing
        }
    }

    var vertical: VerticalAlignment {
        switch self {
        case .start: return .top
        case .center: return .center
        case .end: return .bottom
        }
    }
}

extension Motion {
    var animation: Animation {
        switch self {
        case .default: return .default
        case .spring: return .spring
        case .easeInOut(let duration): return .easeInOut(duration: duration)
        }
    }
}
#endif
