import AppKit
import SwiftUI

@MainActor
final class PerchModel: ObservableObject {
    @Published var sessions: [SessionRecord] = []
    @Published var isExpanded = false
    @Published var now = Date()
    @Published var flashToken = 0
    var flashStatus: SessionStatus = .done

    var onTap: (SessionRecord) -> Void = { _ in }
    var onDragChanged: () -> Void = {}
    var onDragEnded: () -> Void = {}

    @Published var dock: DockEdge = .none

    static let expandedWidth: CGFloat = 344
    static let rowHeight: CGFloat = 46
    static let maxRows = 6
    static let tabWidth: CGFloat = 40

    var primary: SessionRecord? { sessions.first }

    /// The floating pill hugs its content: icon, label, time and badge, with no dead space between.
    var pillSize: CGSize {
        guard let p = primary else { return CGSize(width: 120, height: Pill.height) }
        var w = Pill.leading + Pill.icon + Pill.iconGap
            + TextMetrics.width(p.statusLabel, size: Pill.labelSize, weight: .semibold)
            + Pill.trailing
        if let t = p.timeText(now: now) {
            w += Pill.timeGap + TextMetrics.width(t, size: Pill.timeSize, weight: .medium, monoDigits: true)
        }
        if sessions.count > 1 {
            w += Pill.badgeGap + 2 * Pill.badgePadding
                + TextMetrics.width("+\(sessions.count - 1)", size: Pill.badgeSize, weight: .bold, monoDigits: true)
        }
        return CGSize(width: ceil(w) + 2, height: Pill.height)
    }

    /// The small tab shown when docked to a screen edge (taller when it carries a session count).
    var tabSize: CGSize { CGSize(width: Self.tabWidth, height: sessions.count > 1 ? 50 : 34) }

    var contentSize: CGSize {
        if isExpanded, !sessions.isEmpty {
            let rows = min(sessions.count, Self.maxRows)
            let overflow: CGFloat = sessions.count > Self.maxRows ? 20 : 0
            return CGSize(width: Self.expandedWidth, height: CGFloat(rows) * Self.rowHeight + 10 + overflow)
        }
        return dock == .none ? pillSize : tabSize
    }

    /// Rounded everywhere when floating; flat on the side that touches the screen edge when docked.
    var cornerRadii: RectangleCornerRadii {
        let r: CGFloat = isExpanded ? 18 : (dock == .none ? Pill.height / 2 : min(tabSize.width, tabSize.height) / 2)
        switch dock {
        case .none: return RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r)
        case .left: return RectangleCornerRadii(topLeading: 0, bottomLeading: 0, bottomTrailing: r, topTrailing: r)
        case .right: return RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: 0, topTrailing: 0)
        }
    }

    var contentAlignment: Alignment {
        switch dock {
        case .none: return .top
        case .left: return .topLeading
        case .right: return .topTrailing
        }
    }
}

enum DockEdge: String {
    case none, left, right
}

/// Layout of the floating pill; shared by the view and the width calculation so they always agree.
enum Pill {
    static let height: CGFloat = 32
    static let leading: CGFloat = 11
    static let trailing: CGFloat = 12
    static let icon: CGFloat = 13
    static let iconGap: CGFloat = 6
    static let timeGap: CGFloat = 9
    static let badgeGap: CGFloat = 6
    static let badgePadding: CGFloat = 5
    static let labelSize: CGFloat = 12
    static let timeSize: CGFloat = 11
    static let badgeSize: CGFloat = 10
}

enum TextMetrics {
    static func width(_ s: String, size: CGFloat, weight: NSFont.Weight, monoDigits: Bool = false) -> CGFloat {
        let font = monoDigits
            ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        return ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }
}

enum Palette {
    static let coral = Color(red: 0.851, green: 0.467, blue: 0.341)
    static let amber = Color(red: 1.0, green: 0.741, blue: 0.290)
    static let green = Color(red: 0.333, green: 0.851, blue: 0.545)
    static let dim = Color.white.opacity(0.45)
    static let surface = Color(white: 0.045)

    static func color(_ status: SessionStatus, seen: Bool = false) -> Color {
        switch status {
        case .working: return coral
        case .needsInput: return amber
        case .done: return seen ? dim : green
        case .idle: return dim
        }
    }
}

extension SessionRecord {
    var isSeen: Bool { seen ?? false }

    var statusLabel: String {
        switch status {
        case .working: return "Working"
        case .needsInput: return "Needs input"
        case .done: return "Done"
        case .idle: return detail == "Interrupted" ? "Interrupted" : "Idle"
        }
    }

    var subtitle: String {
        if status == .working, detail == "Thinking…" || detail.isEmpty, !prompt.isEmpty {
            return "› " + prompt
        }
        if status == .idle, detail == "Interrupted" {
            return prompt.isEmpty ? "Stopped with Esc" : "› " + prompt
        }
        return detail
    }

    func timeText(now: Date) -> String? {
        let n = now.timeIntervalSince1970
        switch status {
        case .working: return formatDuration(n - (workStartedAt ?? statusSince))
        case .needsInput: return formatDuration(n - statusSince)
        case .done: return lastDuration.map(formatDuration)
        case .idle: return nil
        }
    }
}

func formatDuration(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60):\(String(format: "%02d", s % 60))" }
    return "\(s / 3600)h \(String(format: "%02d", (s % 3600) / 60))m"
}

// MARK: - Root

struct PerchRootView: View {
    @ObservedObject var model: PerchModel
    @State private var flashOpacity = 0.0

    // The window itself springs between sizes/positions (see FrameSpring); this view just fills it,
    // so the shape morphs with the window while the content cross-fades.
    var body: some View {
        let shape = UnevenRoundedRectangle(cornerRadii: model.cornerRadii, style: .continuous)

        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(Palette.surface))
            .overlay(alignment: model.contentAlignment) { content }
            .overlay(
                shape.fill(Palette.color(model.flashStatus).opacity(flashOpacity))
                    .allowsHitTesting(false)
            )
            .overlay(
                shape.strokeBorder(borderColor, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .clipShape(shape)
            .contentShape(shape)
            .onTapGesture { if let p = model.primary { model.onTap(p) } }
            .simultaneousGesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { _ in model.onDragChanged() }
                    .onEnded { _ in model.onDragEnded() }
            )
            .animation(.spring(response: 0.3, dampingFraction: 0.86), value: model.isExpanded)
            .animation(.spring(response: 0.3, dampingFraction: 0.86), value: model.dock)
            .animation(.spring(response: 0.3, dampingFraction: 0.86), value: model.sessions.count)
            .onChange(of: model.flashToken) {
                flashOpacity = 0.32
                withAnimation(.easeOut(duration: 1.1)) { flashOpacity = 0 }
            }
    }

    @ViewBuilder private var content: some View {
        if model.isExpanded {
            ExpandedList(model: model)
                .frame(width: PerchModel.expandedWidth)
                .transition(.opacity)
        } else if let primary = model.primary {
            if model.dock == .none {
                CollapsedRow(session: primary, extra: model.sessions.count - 1, now: model.now)
                    .frame(width: model.pillSize.width)
                    .transition(.opacity)
            } else {
                DockedTab(session: primary, count: model.sessions.count, edge: model.dock, size: model.tabSize)
                    .transition(.opacity)
            }
        }
    }

    private var borderColor: Color {
        guard let p = model.primary else { return .white.opacity(0.08) }
        switch p.status {
        case .needsInput: return Palette.amber.opacity(0.6)
        case .done where !p.isSeen: return Palette.green.opacity(0.4)
        default: return .white.opacity(0.09)
        }
    }
}

// MARK: - Collapsed pill

struct CollapsedRow: View {
    let session: SessionRecord
    let extra: Int
    let now: Date

    // Spacing here must match PerchModel.pillSize, which sizes the window to fit this row.
    var body: some View {
        HStack(spacing: 0) {
            StatusIndicator(status: session.status, seen: session.isSeen, size: Pill.icon)
            Text(session.statusLabel)
                .font(.system(size: Pill.labelSize, weight: .semibold))
                .foregroundStyle(Palette.color(session.status, seen: session.isSeen))
                .fixedSize()
                .padding(.leading, Pill.iconGap)
            Spacer(minLength: 0)
            if let t = session.timeText(now: now) {
                Text(t)
                    .font(.system(size: Pill.timeSize, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45))
                    .fixedSize()
                    .padding(.leading, Pill.timeGap)
            }
            if extra > 0 {
                Text("+\(extra)")
                    .font(.system(size: Pill.badgeSize, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, Pill.badgePadding)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(.white.opacity(0.14)))
                    .fixedSize()
                    .padding(.leading, Pill.badgeGap)
            }
        }
        .padding(.leading, Pill.leading)
        .padding(.trailing, Pill.trailing)
        .frame(height: Pill.height)
    }
}

// MARK: - Docked tab

/// Just the status light (plus a session count), poking out from the screen edge.
struct DockedTab: View {
    let session: SessionRecord
    let count: Int
    let edge: DockEdge
    let size: CGSize

    var body: some View {
        VStack(spacing: 4) {
            StatusIndicator(status: session.status, seen: session.isSeen, size: 15)
            if count > 1 {
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .frame(width: size.width, height: size.height)
        .offset(x: edge == .left ? 1.5 : -1.5) // sit a touch toward the rounded side
    }
}

// MARK: - Expanded list

struct ExpandedList: View {
    @ObservedObject var model: PerchModel

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.sessions.prefix(PerchModel.maxRows))) { session in
                SessionRow(session: session, now: model.now)
                    .onTapGesture { model.onTap(session) }
            }
            if model.sessions.count > PerchModel.maxRows {
                Text("+\(model.sessions.count - PerchModel.maxRows) more")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(height: 20)
            }
        }
        .padding(.vertical, 5)
    }
}

struct SessionRow: View {
    let session: SessionRecord
    let now: Date
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                StatusIndicator(status: session.status, seen: session.isSeen, size: 12)
                Text(session.project)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(session.statusLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.color(session.status, seen: session.isSeen))
                    .fixedSize()
                Spacer(minLength: 4)
                if let t = session.timeText(now: now) {
                    Text(t)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.45))
                        .fixedSize()
                }
            }
            Text(session.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, 19)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: PerchModel.rowHeight, maxHeight: PerchModel.rowHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(.white.opacity(hovering ? 0.07 : 0))
                .padding(.horizontal, 5)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

// MARK: - Indicators

struct StatusIndicator: View {
    let status: SessionStatus
    let seen: Bool
    var size: CGFloat = 13

    var body: some View {
        Group {
            switch status {
            case .working:
                Spinner(color: Palette.coral, lineWidth: max(1.4, size * 0.13))
            case .needsInput:
                Pulse(color: Palette.amber)
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Palette.color(.done, seen: seen))
            case .idle:
                Circle().fill(Color.white.opacity(0.3)).padding(size * 0.3)
            }
        }
        .frame(width: size, height: size)
    }
}

@MainActor
enum Indicators {
    /// `snapshot` sets this: ImageRenderer can't draw Core Animation layers, so draw a still frame.
    static var renderStatically = false
}

/// A rotating, breathing eight-point asterisk.
struct Spinner: View {
    let color: Color
    let lineWidth: CGFloat

    var body: some View {
        if Indicators.renderStatically {
            Starburst()
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(12))
                .scaleEffect(0.92)
        } else {
            LayerIndicator(kind: .spinner(lineWidth: lineWidth), color: NSColor(color))
        }
    }
}

struct Starburst: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        for i in 0..<8 {
            let a = Double(i) * .pi / 4
            let inner = r * (i.isMultiple(of: 2) ? 0.15 : 0.3)
            let outer = r * (i.isMultiple(of: 2) ? 1.0 : 0.78)
            p.move(to: CGPoint(x: c.x + cos(a) * inner, y: c.y + sin(a) * inner))
            p.addLine(to: CGPoint(x: c.x + cos(a) * outer, y: c.y + sin(a) * outer))
        }
        return p
    }
}

/// A solid dot with a ring radiating out of it.
struct Pulse: View {
    let color: Color

    var body: some View {
        if Indicators.renderStatically {
            ZStack {
                Circle().stroke(color, lineWidth: 1.5).scaleEffect(0.75).opacity(0.5)
                Circle().fill(color).scaleEffect(0.52)
            }
        } else {
            LayerIndicator(kind: .pulse, color: NSColor(color))
        }
    }
}

/// Hosts the spinner/pulse as Core Animation layers. The window server runs the animation,
/// so the app itself doesn't wake up or redraw every frame, and a hidden window costs nothing.
struct LayerIndicator: NSViewRepresentable {
    enum Kind: Equatable {
        case spinner(lineWidth: CGFloat)
        case pulse
    }

    let kind: Kind
    let color: NSColor

    func makeNSView(context: Context) -> IndicatorView { IndicatorView(kind: kind, color: color) }

    func updateNSView(_ view: IndicatorView, context: Context) {
        view.kind = kind
        view.color = color
    }
}

final class IndicatorView: NSView {
    var kind: LayerIndicator.Kind { didSet { if kind != oldValue { rebuild() } } }
    var color: NSColor { didSet { if color != oldValue { rebuild() } } }

    private let breathe = CALayer()      // spinner: scales in and out
    private let shape = CAShapeLayer()   // spinner: the asterisk · pulse: the expanding ring
    private let dot = CAShapeLayer()     // pulse: the solid centre

    init(kind: LayerIndicator.Kind, color: NSColor) {
        self.kind = kind
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(breathe)
        breathe.addSublayer(shape)
        breathe.addSublayer(dot)
    }

    required init?(coder: NSCoder) { fatalError() }

    // Clicks, hover and drags belong to the SwiftUI view underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        rebuild()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rebuild()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuild()
    }

    private func rebuild() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let scale = window?.backingScaleFactor ?? 2
        for l in [breathe, shape, dot] {
            l.contentsScale = scale
            l.frame = bounds
        }
        let cg = color.cgColor

        switch kind {
        case .spinner(let lineWidth):
            shape.path = Starburst().path(in: bounds).cgPath
            shape.fillColor = nil
            shape.strokeColor = cg
            shape.lineWidth = lineWidth
            shape.lineCap = .round
            shape.opacity = 1
            dot.path = nil
            if shape.animation(forKey: "spin") == nil {
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                spin.toValue = -2 * Double.pi              // clockwise
                spin.duration = 2 * .pi / 2.4
                spin.repeatCount = .infinity
                shape.add(spin, forKey: "spin")
            }
            if breathe.animation(forKey: "breathe") == nil {
                let b = CABasicAnimation(keyPath: "transform.scale")
                b.fromValue = 0.84
                b.toValue = 1.0
                b.duration = .pi / 4.2
                b.autoreverses = true
                b.repeatCount = .infinity
                b.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                breathe.add(b, forKey: "breathe")
            }
            shape.removeAnimation(forKey: "ring")

        case .pulse:
            shape.path = CGPath(ellipseIn: bounds, transform: nil)
            shape.fillColor = nil
            shape.strokeColor = cg
            shape.lineWidth = 1.5
            let r = bounds.width * 0.26
            dot.path = CGPath(ellipseIn: CGRect(x: bounds.midX - r, y: bounds.midY - r, width: 2 * r, height: 2 * r),
                              transform: nil)
            dot.fillColor = cg
            if shape.animation(forKey: "ring") == nil {
                let grow = CABasicAnimation(keyPath: "transform.scale")
                grow.fromValue = 0.45
                grow.toValue = 1.05
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                fade.toValue = 0
                let ring = CAAnimationGroup()
                ring.animations = [grow, fade]
                ring.duration = 1.4
                ring.repeatCount = .infinity
                shape.add(ring, forKey: "ring")
            }
            shape.removeAnimation(forKey: "spin")
            breathe.removeAnimation(forKey: "breathe")
        }
    }
}
