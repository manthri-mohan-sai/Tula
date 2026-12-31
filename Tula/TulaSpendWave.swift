import SwiftUI

// MARK: - Tula Spend Wave
//
// Shared by the app (Home hero card) and the widget extension (Today
// widget), so this file must only use SwiftUI and colours both targets have.

/// Tula's 7-day spend graph: a smooth wave threaded with one
/// bead per day, oldest on the left, today on the right.
///
/// - Spending days are filled beads riding the curve.
/// - Quiet days are hollow beads resting on the baseline, so a zero reads as
///   "nothing spent", not as a missing bar.
/// - Today is a larger bead with a soft halo.
///
/// Heights use a square-root scale so one big payment (rent, an EMI) doesn't
/// flatten every other day into the baseline. The curve uses horizontal
/// tangents at each point, so it never dips below zero or overshoots a peak.
struct TulaSpendWave: View {
    let days: [(day: Date, total: Double)]
    let tint: Color
    /// Height of the curve area; weekday labels sit below it.
    var waveHeight: CGFloat = 50
    /// Draw-in and halo animation. Off in widgets, which render a single
    /// static snapshot — an un-run `onAppear` animation would leave the
    /// line trimmed to nothing.
    var animated: Bool = true
    /// Surface behind the graph; hollow beads and today's ring are filled
    /// with it so the baseline doesn't show through them.
    var surface: Color = Color(uiColor: .secondarySystemGroupedBackground)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.decorativeMotionPaused) private var motionPaused
    @State private var drawn = false
    @State private var haloPulse = false

    @ScaledMetric(relativeTo: .caption2) private var labelHeight: CGFloat = 14
    /// Room for the largest bead/halo so it isn't clipped at the edges.
    /// Widgets pass a smaller value to keep a usable curve in less height.
    var inset: CGFloat = 8
    /// Beads sized and shaded by the day's spend, with today ringed. Off in
    /// the app, whose hero keeps the small uniform beads.
    var sizedBeads = false
    /// Draws a dashed line at this amount (e.g. the week's daily average).
    var referenceTotal: Double? = nil
    /// Smaller weekday letters, for the widget, so the wave gets the height.
    var compactLabels = false

    private var isDrawn: Bool { drawn || !animated }

    private var levels: [CGFloat] {
        let roots = days.map { sqrt(max($0.total, 0)) }
        let peak = roots.max() ?? 0
        guard peak > 0 else { return roots.map { _ in 0 } }
        return roots.map { CGFloat($0 / peak) }
    }

    /// The reference amount on the same square-root scale as the beads.
    private var referenceLevel: CGFloat? {
        guard let referenceTotal, referenceTotal > 0 else { return nil }
        let peak = days.map { sqrt(max($0.total, 0)) }.max() ?? 0
        guard peak > 0 else { return nil }
        return min(CGFloat(sqrt(referenceTotal) / peak), 1)
    }

    var body: some View {
        let levels = self.levels
        VStack(spacing: 2) {
            GeometryReader { geo in
                let points = Self.points(levels, in: geo.size, inset: inset)
                ZStack {
                    // Baseline the quiet-day beads rest on.
                    Path { p in
                        let y = geo.size.height - inset
                        p.move(to: CGPoint(x: inset, y: y))
                        p.addLine(to: CGPoint(x: geo.size.width - inset, y: y))
                    }
                    .stroke(
                        tint.opacity(0.18),
                        style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 4])
                    )

                    if let level = referenceLevel {
                        Path { p in
                            let y = geo.size.height - inset - level * max(geo.size.height - inset * 2, 0)
                            p.move(to: CGPoint(x: 0, y: y))
                            p.addLine(to: CGPoint(x: geo.size.width, y: y))
                        }
                        .stroke(Color.secondary.opacity(0.7),
                                style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 3]))
                    }

                    WaveShape(levels: levels, inset: inset, closed: true)
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.30), tint.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .opacity(isDrawn ? 1 : 0)

                    WaveShape(levels: levels, inset: inset, closed: false)
                        .trim(from: 0, to: isDrawn ? 1 : 0)
                        .stroke(
                            LinearGradient(
                                colors: [tint.opacity(0.55), tint],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                        )

                    ForEach(points.indices, id: \.self) { i in
                        Group {
                            if sizedBeads {
                                sizedBead(level: levels[i], isToday: i == points.count - 1)
                            } else {
                                bead(isToday: i == points.count - 1, isQuiet: levels[i] == 0)
                            }
                        }
                        .position(points[i])
                    }
                }
            }
            .frame(height: waveHeight)

            // Weekday initials anchor the wave as "this week", each centred
            // under its bead; today's in tint.
            GeometryReader { geo in
                let xs = Self.points(levels, in: geo.size, inset: inset).map(\.x)
                ForEach(days.indices, id: \.self) { i in
                    let isToday = i == days.count - 1
                    Text(days[i].day, format: .dateTime.weekday(.narrow))
                        .font(compactLabels
                              ? .system(size: 9, weight: isToday ? .bold : .medium)
                              : .caption2.weight(isToday ? .bold : .medium))
                        .foregroundStyle(isToday ? AnyShapeStyle(tint) : AnyShapeStyle(.tertiary))
                        .fixedSize()
                        .position(x: xs[i], y: geo.size.height / 2)
                }
            }
            .frame(height: compactLabels ? labelHeight * 0.75 : labelHeight)
        }
        .onAppear {
            if drawn, animated, !reduceMotion {
                withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                    haloPulse = true
                }
                return
            }
            guard animated, !drawn else { return }
            if reduceMotion {
                drawn = true
            } else {
                withAnimation(.easeOut(duration: 0.9)) { drawn = true }
                withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                    haloPulse = true
                }
            }
        }
        // A repeat-forever animation keeps rendering while Home is off
        // screen in the tab view; stop it there and resume on return.
        .onDisappear { haloPulse = false }
        // The halo sits inside a composited glass hero, so every pulse frame re-renders the whole hero.
        // Hold it still while the user scrolls and let the frame budget go to scrolling.
        .onChange(of: motionPaused) { _, paused in
            guard isDrawn, animated, !reduceMotion else { return }
            if paused {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { haloPulse = false }
            } else {
                withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                    haloPulse = true
                }
            }
        }
    }

    @ViewBuilder
    private func bead(isToday: Bool, isQuiet: Bool) -> some View {
        if isToday {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.22))
                    .frame(width: 16, height: 16)
                    // Gentle breath, not a blink — the bead is a "you are
                    // here" marker, not an alert.
                    .scaleEffect(haloPulse ? 1.1 : 0.95)
                Circle()
                    .fill(tint)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(surface, lineWidth: 1.5))
            }
        } else if isQuiet {
            Circle()
                .strokeBorder(tint.opacity(0.45), lineWidth: 1.25)
                .frame(width: 6, height: 6)
                .background(Circle().fill(surface))
        } else {
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)
                .opacity(isDrawn ? 1 : 0)
        }
    }

    /// Bead whose size and depth follow the day's spend; today gets a ring.
    @ViewBuilder
    private func sizedBead(level: CGFloat, isToday: Bool) -> some View {
        let side = level > 0 ? 4 + 3 * level : 4
        let core = Group {
            if level > 0 {
                Circle()
                    .fill(tint.opacity(0.45 + 0.55 * level))
                    .overlay(Circle().strokeBorder(surface, lineWidth: 0.75))
            } else {
                Circle()
                    .strokeBorder(tint.opacity(0.45), lineWidth: 1)
                    .background(Circle().fill(surface))
            }
        }
        .frame(width: side, height: side)

        if isToday {
            core
                .padding(1.5)
                .background(Circle().fill(surface))
                .overlay(Circle().strokeBorder(tint, lineWidth: 1.25))
        } else {
            core
        }
    }

    /// A smooth line through the points, never above or below any two neighbours.
    static func curve(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for (a, b) in zip(points, points.dropFirst()) {
            // Horizontal tangents at both ends, so it can't overshoot a point.
            let midX = (a.x + b.x) / 2
            path.addCurve(to: b, control1: CGPoint(x: midX, y: a.y), control2: CGPoint(x: midX, y: b.y))
        }
        return path
    }

    fileprivate static func points(_ levels: [CGFloat], in size: CGSize, inset: CGFloat) -> [CGPoint] {
        guard !levels.isEmpty else { return [] }
        let usableW = max(size.width - inset * 2, 0)
        let usableH = max(size.height - inset * 2, 0)
        let step = levels.count > 1 ? usableW / CGFloat(levels.count - 1) : 0
        return levels.enumerated().map { i, level in
            CGPoint(
                x: inset + CGFloat(i) * step,
                y: size.height - inset - level * usableH
            )
        }
    }
}

/// The wave's line (open) or filled area (closed down to the baseline).
private struct WaveShape: Shape {
    var levels: [CGFloat]
    var inset: CGFloat
    var closed: Bool

    func path(in rect: CGRect) -> Path {
        let pts = TulaSpendWave.points(levels, in: rect.size, inset: inset)
        guard let first = pts.first else { return Path() }
        var path = TulaSpendWave.curve(through: pts)
        if closed, let last = pts.last {
            let baseY = rect.height - inset
            path.addLine(to: CGPoint(x: last.x, y: baseY))
            path.addLine(to: CGPoint(x: first.x, y: baseY))
            path.closeSubpath()
        }
        return path
    }
}

// MARK: - Pausing decorative motion while scrolling

extension EnvironmentValues {
    /// True while the enclosing scroll view is moving. Looping decorative animations read it and hold still,
    /// so their frames don't compete with scrolling.
    @Entry var decorativeMotionPaused: Bool = false
}

private struct PausesDecorativeMotionWhileScrolling: ViewModifier {
    // State lives here, not in the screen, so a scroll phase change only touches views that read the flag.
    @State private var isScrolling = false

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in
                if isScrolling != phase.isScrolling { isScrolling = phase.isScrolling }
            }
            .environment(\.decorativeMotionPaused, isScrolling)
    }
}

extension View {
    /// Apply to a `ScrollView` to pause looping decorative animations inside it while it scrolls.
    func pausesDecorativeMotionWhileScrolling() -> some View {
        modifier(PausesDecorativeMotionWhileScrolling())
    }
}
