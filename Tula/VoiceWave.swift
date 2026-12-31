import SwiftUI

/// Home's week wave as a voice meter: seven beads on springs that rise with the voice and pull on their neighbours.
struct VoiceWave: View {
    let motion: VoiceWaveMotion
    /// 0 to 1.
    let level: CGFloat
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || !isActive)) { timeline in
            let points = motion.advance(to: timeline.date, level: isActive ? level : 0, isStill: reduceMotion)
            Canvas { context, size in
                draw(points.map { VoiceWaveMotion.place($0, in: size) }, in: &context, size: size)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { motion.frame = $0 }
        .accessibilityElement()
        .accessibilityLabel(isActive ? "Listening" : "Not listening")
    }

    private func draw(_ points: [CGPoint], in context: inout GraphicsContext, size: CGSize) {
        guard let first = points.first, let last = points.last else { return }
        let tint = isActive ? Color.tulaBrandFallback : Color(.tertiaryLabel)
        let floor = size.height - VoiceWaveMotion.inset
        var base = Path()
        base.move(to: CGPoint(x: first.x, y: floor))
        base.addLine(to: CGPoint(x: last.x, y: floor))
        context.stroke(base, with: .color(tint.opacity(0.3)), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 4]))

        let line = TulaSpendWave.curve(through: points)
        var area = line
        area.addLine(to: CGPoint(x: last.x, y: floor))
        area.addLine(to: CGPoint(x: first.x, y: floor))
        area.closeSubpath()
        context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.3), tint.opacity(0)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: floor)))
        context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        for point in points {
            context.fill(Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)), with: .color(tint))
        }
    }
}

/// Where the beads are. A class, because it moves on every frame and nothing else should redraw for it.
final class VoiceWaveMotion {
    static let inset: CGFloat = 8
    private static let count = 7
    private static let stiffness: CGFloat = 170, damping: CGFloat = 15, neighbourPull: CGFloat = 28
    /// A little movement in silence, so it is clear the screen is listening.
    private static let idle: CGFloat = 0.12

    /// On the screen, so the expenses can start from the beads.
    var frame = CGRect.zero

    private var heights = [CGFloat](repeating: 0, count: VoiceWaveMotion.count)
    private var speeds = [CGFloat](repeating: 0, count: VoiceWaveMotion.count)
    private var last: Date?

    /// Each bead's place across and its height, both 0 to 1.
    func advance(to now: Date, level: CGFloat, isStill: Bool) -> [CGPoint] {
        if isStill {
            heights = heights.indices.map { 0.4 * Self.crest($0) }
            return points
        }
        // Long gaps, such as coming back to the app, would throw the springs.
        let step = CGFloat(min(max(now.timeIntervalSince(last ?? now), 0), 1.0 / 30))
        last = now
        let time = now.timeIntervalSinceReferenceDate, before = heights
        for i in heights.indices {
            let sway = 0.45 + 0.55 * abs(sin(time * (2.3 + Double(i) * 0.37) + Double(i) * 1.7))
            let goal = max(level, Self.idle) * Self.crest(i) * CGFloat(sway)
            let pull = i > 0 && i < Self.count - 1 ? (before[i - 1] + before[i + 1] - 2 * before[i]) * Self.neighbourPull : 0
            speeds[i] += ((goal - heights[i]) * Self.stiffness - speeds[i] * Self.damping + pull) * step
            heights[i] = min(max(heights[i] + speeds[i] * step, 0), 1)
        }
        return points
    }

    /// One bead for each of `count` expenses, spread along the wave.
    func startPoints(count: Int) -> [CGPoint] {
        guard count > 0, !frame.isEmpty else { return [] }
        return (0..<count).map { i in
            let bead = min(i * Self.count / count + Self.count / (2 * count), Self.count - 1)
            let point = Self.place(points[bead], in: frame.size)
            return CGPoint(x: frame.minX + point.x, y: frame.minY + point.y)
        }
    }

    static func place(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: inset + point.x * (size.width - inset * 2), y: size.height - inset - point.y * (size.height - inset * 2))
    }

    private var points: [CGPoint] {
        heights.enumerated().map { CGPoint(x: CGFloat($0.offset) / CGFloat(Self.count - 1), y: $0.element) }
    }

    /// Tallest in the middle.
    private static func crest(_ i: Int) -> CGFloat { CGFloat(sin((Double(i) + 0.6) / 7.2 * .pi)) }
}
