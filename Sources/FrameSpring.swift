import AppKit
import QuartzCore

/// Animates a window's frame with a spring, additively.
///
/// The window always tracks `target` immediately; an animated change only adds an offset
/// (old frame − new frame) that springs back to zero. So while you drag, the window follows
/// the cursor with no lag, and a dock/undock/expand morph plays on top of that motion and
/// can be retargeted mid-flight without jumps. Each edge springs independently, so an edge
/// that doesn't move (e.g. the one pinned to the screen side) stays perfectly still.
@MainActor
final class FrameSpring {
    private unowned let window: NSWindow
    private var target: [CGFloat]                    // minX, minY, maxX, maxY
    private var offset = [CGFloat](repeating: 0, count: 4)
    private var velocity = [CGFloat](repeating: 0, count: 4)
    private var timer: Timer?
    private var lastTick: CFTimeInterval = 0

    var stiffness: CGFloat = 320
    var dampingRatio: CGFloat = 0.78
    var onSettle: (() -> Void)?

    init(window: NSWindow) {
        self.window = window
        target = Self.edges(window.frame)
    }

    var targetFrame: NSRect { Self.rect(target) }

    func set(_ frame: NSRect, animated: Bool) {
        let new = Self.edges(frame)
        if animated {
            for i in 0..<4 { offset[i] += target[i] - new[i] }
        }
        target = new
        if timer == nil, offset.contains(where: { abs($0) > 0.25 }) { start() }
        apply()
    }

    private func start() {
        lastTick = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func step() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(now - lastTick, 1.0 / 30.0))
        lastTick = now

        let damping = 2 * dampingRatio * stiffness.squareRoot()
        let substeps = 4
        let h = dt / CGFloat(substeps)
        for _ in 0..<substeps {
            for i in 0..<4 {
                let accel = -stiffness * offset[i] - damping * velocity[i]
                velocity[i] += accel * h
                offset[i] += velocity[i] * h
            }
        }

        let settled = (0..<4).allSatisfy { abs(offset[$0]) < 0.25 && abs(velocity[$0]) < 3 }
        if settled {
            offset = [0, 0, 0, 0]
            velocity = [0, 0, 0, 0]
            timer?.invalidate()
            timer = nil
        }
        apply()
        if settled { onSettle?() }
    }

    private func apply() {
        let scale = window.backingScaleFactor
        func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        let minX = px(target[0] + offset[0]), minY = px(target[1] + offset[1])
        let maxX = px(target[2] + offset[2]), maxY = px(target[3] + offset[3])
        let frame = NSRect(x: minX, y: minY, width: max(8, maxX - minX), height: max(8, maxY - minY))
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    private static func edges(_ r: NSRect) -> [CGFloat] { [r.minX, r.minY, r.maxX, r.maxY] }
    private static func rect(_ e: [CGFloat]) -> NSRect { NSRect(x: e[0], y: e[1], width: e[2] - e[0], height: e[3] - e[1]) }
}
