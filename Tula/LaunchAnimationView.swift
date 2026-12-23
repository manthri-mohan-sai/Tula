import SwiftUI
import UIKit

/// **Equilibrium** — Tula's launch animation.
///
/// Two dots enact what Tula means (scales, balance): they emerge from one
/// point, drift apart on a beam, swing like a balance finding its level and
/// settle. The beam lets go and each dot glides to the heart of its block,
/// the saffron dot up to the upper block and the red dot down to the lower,
/// and the block opens out of the dot as it travels: a circular reveal
/// centred on the moving dot, growing until it covers the block. The fold
/// draws in from the bottom up and the wordmark settles beneath. To leave, the
/// wordmark fades and the fold withdraws upwards, then the two blocks draw back
/// a touch and rush towards the viewer, zooming past the screen edges and all
/// but gone by the time they fill most of it, while the ground fades to home.
///
/// **Timeline (~2.9s):**
///   • 0.00 – 0.15s — single dot fades in at centre
///   • 0.19 – 0.53s — dot splits, drifts apart; beam draws between
///   • 0.55 – 1.30s — beam tips, then a damped spring swings it back to level
///   • 1.27 – 1.57s — beam fades; dots glide to their blocks' centres
///   • 1.35 – 1.81s — each block opens out of its moving dot
///   • 1.62 – 1.97s — fold draws in from the bottom up
///   • 1.80 – 2.05s — wordmark and tagline rise in
///   • 2.05 – 2.41s — dwell on the finished mark
///   • 2.41 – 2.63s — wordmark fades out; fold withdraws upwards
///   • 2.55 – 2.65s — blocks draw back slightly
///   • 2.65 – 2.98s — blocks zoom past the screen edges, fading as they fill it;
///                    ground fades out
///   • 2.99s        — onComplete fires; overlay removed
///
/// The splash follows the appearance: warm paper in light mode, ink in dark.
///
/// **Haptics:** a light tap as the dot splits, another as the blocks lock,
/// and a soft impact as the mark zooms away. All follow the Haptics setting.
///
/// **Hold:** while `isHeld` (Tula is locked on a cold start and Face ID is
/// being asked for) only the single dot shows. The timeline runs once the
/// hold lifts, so it plays after unlock instead of unseen behind Face ID.
///
/// **Start on a drawn frame:** the clock starts only after the splash's
/// first frames are on screen, so launch work holding the main thread can't
/// swallow the opening.
///
/// **Tap anywhere** to skip. The overlay is one accessibility button
/// ("Skip intro"); with VoiceOver running the animation is bypassed.
struct LaunchAnimationView: View {

    var isHeld: Bool = false
    let onComplete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Dots and beam

    @State private var dotOpacity: Double = 0
    /// The dots pop in from half size.
    @State private var dotScale: CGFloat = 0.5
    @State private var leftDotX: CGFloat = 0
    @State private var rightDotX: CGFloat = 0
    @State private var leftDotY: CGFloat = 0
    @State private var rightDotY: CGFloat = 0
    @State private var beamWidth: CGFloat = 0
    @State private var beamOpacity: Double = 0

    // MARK: - Mark

    /// Radius of the circle each block is revealed through, centred on the
    /// block's dot. 0 hides the block; `revealFull` shows all of it.
    @State private var upperReveal: CGFloat = 0
    @State private var lowerReveal: CGFloat = 0
    @State private var foldOpacity: Double = 0
    /// The visible band of the fold, as fractions of its height from the top. Drawing in moves the
    /// top edge up from the bottom; withdrawing moves the bottom edge up after it.
    @State private var foldTop: CGFloat = 1
    @State private var foldBottom: CGFloat = 1
    @State private var markScale: CGFloat = 1
    @State private var markOpacity: Double = 1

    // MARK: - Wordmark and portal

    @State private var wordmarkOpacity: Double = 0
    @State private var wordmarkOffset: CGFloat = 6
    /// Radius of the circle that punches through the splash to reveal the
    /// home view. ~1500 covers any iPhone or iPad screen.
    @State private var portalRadius: CGFloat = 0
    @State private var groundOpacity: Double = 1

    @State private var hasStarted = false
    @State private var hasCompleted = false
    @State private var hasRunTimeline = false
    @State private var timelineTask: Task<Void, Never>?
    @State private var hapticsTask: Task<Void, Never>?

    // MARK: - Geometry

    private static let markWidth: CGFloat = 132
    private static let markHeight: CGFloat = markWidth / TulaMark.aspectRatio
    private static let dotSize: CGFloat = 22
    private static let spread: CGFloat = 70
    /// Where each block's centre sits in the mark, as a fraction of its frame.
    private static let upperCentre = UnitPoint(x: 0.49, y: 0.30)
    private static let lowerCentre = UnitPoint(x: 0.55, y: 0.71)
    /// Radius that uncovers a whole block from its centre.
    private static let revealFull: CGFloat = 84
    /// Where the fold starts and ends vertically in the mark's frame.
    private static let foldSpan: ClosedRange<CGFloat> = 0.07...0.95
    private let anchorY: CGFloat = 0.44

    /// A block's centre as an offset from the mark's centre.
    private static func offset(of centre: UnitPoint) -> CGSize {
        CGSize(width: (centre.x - 0.5) * markWidth, height: (centre.y - 0.5) * markHeight)
    }

    /// Dot colours sampled from each block's gradient at its centre, so the
    /// reveal reads as the dot opening out rather than a swap.
    private static let saffron = Color(hex: "FF9A1F")
    private static let ember = Color(hex: "F44A15")

    private var isLight: Bool { colorScheme == .light }
    private var ground: [Color] {
        isLight ? [Color(hex: "FFF9F1"), Color(hex: "F4E1CC")] : [Color(hex: "2C1F1A"), Color(hex: "0F0B0B")]
    }
    private var ink: Color { isLight ? Color(hex: "1C1A17") : Color(hex: "F8ECDD") }
    private var inkSoft: Color { isLight ? Color(hex: "6B5E55") : Color(hex: "F1E6D8").opacity(0.75) }
    private var markShadow: Color { isLight ? Color(hex: "7A3A12").opacity(0.25) : .black.opacity(0.45) }

    var body: some View {
        GeometryReader { geo in
            let centre = CGPoint(x: geo.size.width / 2, y: geo.size.height * anchorY)
            ZStack {
                // Splash ground with the portal cut out of it. The blend is
                // confined to this group, so it erases the ground but not the
                // dots, mark or wordmark above.
                LinearGradient(colors: ground, startPoint: .top, endPoint: .bottom)
                    .overlay {
                        Circle()
                            .fill(.white)
                            .frame(width: portalRadius * 2, height: portalRadius * 2)
                            .position(centre)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                    .opacity(groundOpacity)
                    .ignoresSafeArea()

                // The mark, each block opening out of its dot.
                ZStack {
                    ZStack {
                        TulaMarkPiece(part: .fold)
                        TulaMarkSoftFold()
                    }
                    .opacity(foldOpacity)
                    .mask { foldBand }
                    TulaMarkPiece(part: .lower)
                        .mask { reveal(lowerReveal, x: rightDotX, y: rightDotY) }
                    TulaMarkPiece(part: .upper)
                        .mask { reveal(upperReveal, x: leftDotX, y: leftDotY) }
                }
                .frame(width: Self.markWidth, height: Self.markHeight)
                .opacity(markOpacity)
                .shadow(color: markShadow, radius: 14, y: 8)
                .modifier(ZoomPastFade(scale: markScale, markWidth: Self.markWidth, screenWidth: geo.size.width))
                .position(centre)

                // Beam and dots.
                ZStack {
                    Rectangle()
                        .fill(ink.opacity(isLight ? 0.3 : 0.5))
                        .frame(width: beamWidth, height: 1.5)
                        .rotationEffect(beamRotation)
                        .opacity(beamOpacity)
                    Circle()
                        .fill(Self.saffron)
                        .frame(width: Self.dotSize, height: Self.dotSize)
                        .scaleEffect(dotScale)
                        .offset(x: leftDotX, y: leftDotY)
                    Circle()
                        .fill(Self.ember)
                        .frame(width: Self.dotSize, height: Self.dotSize)
                        .scaleEffect(dotScale)
                        .offset(x: rightDotX, y: rightDotY)
                }
                .opacity(dotOpacity * markOpacity)
                .position(centre)

                VStack(spacing: Spacing.xs + 2) {
                    Text("Tula")
                        .font(.tula(.title, weight: .bold))
                        .foregroundStyle(ink)
                    Text("Money, in balance.")
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(inkSoft)
                }
                .opacity(wordmarkOpacity)
                .offset(y: wordmarkOffset)
                .position(x: centre.x, y: centre.y + 120)
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { skip() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Skip intro")
        .accessibilityHint("Tula is starting. Double tap to go straight to your expenses.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { skip() }
        .onAppear {
            guard !hasStarted else { return }
            hasStarted = true
            if UIAccessibility.isVoiceOverRunning {
                portalRadius = 1500
                finish()
            } else if isHeld {
                withAnimation(.easeOut(duration: 0.18)) { dotOpacity = 1 }
                withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) { dotScale = 1 }
            } else {
                startOnDrawnFrame()
            }
        }
        .onChange(of: isHeld) { _, held in
            guard !held, hasStarted, !hasCompleted else { return }
            startOnDrawnFrame()
        }
        .onDisappear {
            timelineTask?.cancel()
            hapticsTask?.cancel()
        }
    }

    /// Circle the block is revealed through, centred on its dot (`x`, `y`
    /// are the dot's offset from the mark's centre), so the block grows out
    /// of the dot while it is still moving.
    private func reveal(_ radius: CGFloat, x: CGFloat, y: CGFloat) -> some View {
        Circle()
            .frame(width: radius * 2, height: radius * 2)
            .position(x: Self.markWidth / 2 + x, y: Self.markHeight / 2 + y)
    }

    /// The part of the fold showing, between `foldTop` and `foldBottom` across its span.
    private var foldBand: some View {
        let span = Self.foldSpan.upperBound - Self.foldSpan.lowerBound
        let top = (Self.foldSpan.lowerBound + span * foldTop) * Self.markHeight
        let bottom = (Self.foldSpan.lowerBound + span * foldBottom) * Self.markHeight
        // The ends of the span are stretched to the frame so nothing is clipped when fully shown.
        let y0 = foldTop <= 0 ? 0 : top
        let y1 = foldBottom >= 1 ? Self.markHeight : bottom
        return Rectangle()
            .frame(width: Self.markWidth, height: max(0, y1 - y0))
            .position(x: Self.markWidth / 2, y: (y0 + y1) / 2)
    }

    /// Beam tilt from the dots' vertical offsets; the beam pivots on its centre.
    private var beamRotation: Angle {
        .radians(atan2(Double(rightDotY - leftDotY), Double(Self.spread * 2)))
    }

    /// Single exit point; only the first caller reaches `onComplete`.
    private func finish() {
        guard !hasCompleted else { return }
        hasCompleted = true
        hapticsTask?.cancel()
        timelineTask?.cancel()
        timelineTask = nil
        onComplete()
    }

    private func scheduleFinish(after seconds: Double) {
        timelineTask?.cancel()
        timelineTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            finish()
        }
    }

    private func startOnDrawnFrame() {
        guard !hasRunTimeline else { return }
        hasRunTimeline = true
        Task { @MainActor in
            await FrameClock.waitForFrames(2, timeout: .milliseconds(500))
            guard !hasCompleted else { return }
            runTimeline()
        }
    }

    private func scheduleHaptics() {
        hapticsTask = Task { @MainActor in
            let beats: [(at: Double, fire: @MainActor () -> Void)] = [
                (0.19, { Haptics.tap() }),
                (1.55, { Haptics.tap() }),
                (2.65, { Haptics.soft() }),
            ]
            var elapsed = 0.0
            for beat in beats {
                try? await Task.sleep(for: .seconds(beat.at - elapsed))
                guard !Task.isCancelled else { return }
                beat.fire()
                elapsed = beat.at
            }
        }
    }

    private func showAssembledMark() {
        dotOpacity = 0
        upperReveal = Self.revealFull
        lowerReveal = Self.revealFull
        foldOpacity = 1
        foldTop = 0
    }

    private func runTimeline() {
        if reduceMotion {
            showAssembledMark()
            wordmarkOpacity = 1
            wordmarkOffset = 0
            withAnimation(.easeInOut(duration: 0.30).delay(0.77)) {
                markOpacity = 0
                wordmarkOpacity = 0
                portalRadius = 1500
            }
            scheduleFinish(after: 1.10)
            return
        }

        scheduleHaptics()

        // 0.00 – 0.15s — single dot
        withAnimation(.easeOut(duration: 0.15)) { dotOpacity = 1 }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) { dotScale = 1 }

        // 0.19s — split and beam (spring)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.85).delay(0.19)) {
            leftDotX = -Self.spread
            rightDotX = Self.spread
            beamWidth = Self.spread * 2
            beamOpacity = 1
        }

        // 0.55s — a real balance: tip the beam, then let a lightly damped spring bring
        // it back to level, so the swings and their decay come from physics.
        withAnimation(.spring(response: 0.22, dampingFraction: 1).delay(0.55)) {
            leftDotY = -20
            rightDotY = 20
        }
        withAnimation(.interpolatingSpring(stiffness: 220, damping: 13).delay(0.72)) {
            leftDotY = 0
            rightDotY = 0
        }

        // 1.27s — the beam lets go; each dot glides to its block's centre.
        withAnimation(.easeOut(duration: 0.17).delay(1.27)) { beamOpacity = 0 }
        let upperDot = Self.offset(of: Self.upperCentre)
        let lowerDot = Self.offset(of: Self.lowerCentre)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82).delay(1.27)) {
            leftDotX = upperDot.width
            leftDotY = upperDot.height
            rightDotX = lowerDot.width
            rightDotY = lowerDot.height
        }

        // 1.35s — mid-glide, each block starts opening out of its moving dot.
        let open = Animation.spring(response: 0.45, dampingFraction: 0.9)
        withAnimation(open.delay(1.35)) { upperReveal = Self.revealFull }
        withAnimation(open.delay(1.39)) { lowerReveal = Self.revealFull }
        withAnimation(.easeOut(duration: 0.13).delay(1.50)) { dotOpacity = 0 }
        // 1.62s — as the blocks settle, the fold draws in behind them from the bottom up.
        foldOpacity = 1
        withAnimation(.timingCurve(0.3, 0, 0.2, 1, duration: 0.35).delay(1.62)) { foldTop = 0 }

        // 1.80s — wordmark rises in.
        withAnimation(.easeOut(duration: 0.25).delay(1.80)) { wordmarkOpacity = 1 }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85).delay(1.80)) { wordmarkOffset = 0 }

        // 2.41s — the wordmark leaves first, and the fold withdraws upwards, so only the
        // blocks are left to go.
        withAnimation(.easeIn(duration: 0.18).delay(2.41)) {
            wordmarkOpacity = 0
            wordmarkOffset = 4
        }
        withAnimation(.timingCurve(0.6, 0, 0.8, 0.6, duration: 0.22).delay(2.41)) { foldBottom = 0 }

        // 2.55s — the blocks draw back a touch...
        withAnimation(.spring(response: 0.18, dampingFraction: 1).delay(2.55)) { markScale = 0.9 }

        // 2.65s — ...then rush at the viewer, speeding up until they're past the screen edges.
        // ZoomPastFade fades them by size, mostly gone by the time they fill 80% of the width;
        // the ground fades with them to reveal home.
        withAnimation(.timingCurve(0.6, 0, 0.9, 0.5, duration: 0.33).delay(2.65)) { markScale = 18 }
        withAnimation(.easeOut(duration: 0.2).delay(2.75)) { groundOpacity = 0 }
        scheduleFinish(after: 2.99)
    }

    private func skip() {
        guard !hasCompleted, !isHeld else { return }
        hapticsTask?.cancel()
        Haptics.tap()
        withAnimation(.easeOut(duration: 0.12)) {
            dotOpacity = 0
            markOpacity = 0
            wordmarkOpacity = 0
        }
        withAnimation(.spring(response: 0.5, dampingFraction: 1)) {
            portalRadius = 1500
        }
        scheduleFinish(after: 0.50)
    }
}

/// Scales the mark and fades it by how much of the screen it covers, so the fade tracks the zoom
/// frame by frame: 90% gone at 80% of the width, gone at the full width. At its resting size or
/// smaller (the draw-back) it stays opaque.
private struct ZoomPastFade: ViewModifier, Animatable {
    var scale: CGFloat
    let markWidth: CGFloat
    let screenWidth: CGFloat

    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .opacity(opacity)
    }

    private var opacity: Double {
        guard scale > 1, markWidth > 0, screenWidth > 0 else { return 1 }
        let fill = scale * markWidth / screenWidth
        let resting = markWidth / screenWidth
        if fill <= 0.8 {
            let t = (fill - resting) / max(0.8 - resting, 0.01)
            return 1 - 0.9 * Double(min(max(t, 0), 1))
        }
        return 0.1 * Double(max(0, 1 - (fill - 0.8) / 0.2))
    }
}

#Preview {
    LaunchAnimationView(onComplete: {})
}

/// Awaits display refreshes, so work can start once a frame has actually
/// been drawn rather than when the view was merely created. Gives up after
/// `timeout` so a display link that never fires can't stall the caller.
@MainActor
enum FrameClock {
    static func waitForFrames(_ count: Int, timeout: Duration) async {
        await withCheckedContinuation { continuation in
            let waiter = FrameWaiter(frames: count, continuation: continuation)
            let link = CADisplayLink(target: waiter, selector: #selector(FrameWaiter.tick(_:)))
            waiter.link = link
            link.add(to: .main, forMode: .common)
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                waiter.finish()
            }
        }
    }
}

/// The display link retains its target, so the waiter lives until it
/// invalidates the link. Resumes its continuation exactly once.
private final class FrameWaiter: NSObject {
    weak var link: CADisplayLink?
    private var remaining: Int
    private var continuation: CheckedContinuation<Void, Never>?

    init(frames: Int, continuation: CheckedContinuation<Void, Never>) {
        self.remaining = max(1, frames)
        self.continuation = continuation
    }

    @objc func tick(_ link: CADisplayLink) {
        remaining -= 1
        if remaining <= 0 { finish() }
    }

    func finish() {
        link?.invalidate()
        continuation?.resume()
        continuation = nil
    }
}
