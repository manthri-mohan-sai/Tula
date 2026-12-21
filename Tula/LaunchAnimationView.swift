import SwiftUI
import UIKit

/// **Equilibrium** — Tula's launch animation.
///
/// Two white dots enact the meaning of तुला (scales / balance): they
/// emerge from a single point, drift apart, oscillate like a physical
/// balance beam finding equilibrium, settle level. A subtle तुला
/// wordmark fades in below. Then — the closing gesture — the dots
/// converge back to center forming a single circle, which grows
/// outward as a circular portal, **revealing the home view through
/// it**. The portal expands beyond the screen and the user is in
/// the app.
///
/// **Why no glyph, no calligraphy, no headline.** Tula means
/// equilibrium. The animation should *be* equilibrium, not narrate
/// it via text. Two dots finding balance is the literal mechanism
/// the word names — the same way Apple's Camera aperture animation
/// references a lens. Brand idea expressed as motion, not typography.
///
/// **Why the circular reveal at the end.** It closes the visual
/// loop the animation opened: started as a single point (the seed
/// of equilibrium), ends as a single point (the same dot, becoming
/// a portal). The home view emerges *from within* the equilibrium —
/// not behind it, not below it, but *through* it. The brand idea
/// (balance) literally contains the product (the app).
///
/// **Timeline (~2.95s):**
///   • 0.00 – 0.18s — single dot fades in at center
///   • 0.22 – 0.62s — dot splits, drifts apart; beam draws between
///   • 0.68 – 1.46s — three damped oscillations finding balance
///   • 1.46 – 1.68s — तुला wordmark fades in below
///   • 1.68 – 1.92s — dwell
///   • 1.92 – 2.14s — convergence: dots return to center
///   • 2.14 – 2.26s — dot compresses (elastic tension)
///   • 2.26 – 2.46s — spring release with velocity
///   • 2.46s        — portal opens with spring physics, dot fades
///   • 2.46 – 2.90s — portal grows: home view revealed
///   • 2.95s        — onComplete fires; overlay removed
///
/// **Haptics:** a light tap as the dot splits and a soft impact as the
/// portal opens, so the motion is felt as well as seen. Both follow the
/// Haptics setting.
///
/// **Hold:** while `isHeld` (Tula is locked on a cold start and Face ID
/// is being asked for) the splash shows only the single dot. The timeline
/// runs once the hold lifts, so the animation plays after unlock instead
/// of finishing unseen behind the Face ID sheet.
///
/// **Start on a drawn frame:** the timeline's clock starts only after the
/// splash's first frames are on screen. Each step is scheduled by delay
/// from the start, so starting while launch work still holds the main
/// thread would drop the opening (the single dot and the split).
///
/// **Tap anywhere** to skip to home immediately. The whole overlay is one
/// accessibility button ("Skip intro"); when VoiceOver is running the
/// animation is bypassed entirely so the user is never left waiting on
/// unlabeled dots.
struct LaunchAnimationView: View {

    var isHeld: Bool = false
    let onComplete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Dot state

    @State private var dotOpacity: Double = 0
    @State private var leftDotX: CGFloat = 0
    @State private var rightDotX: CGFloat = 0
    @State private var leftDotY: CGFloat = 0
    @State private var rightDotY: CGFloat = 0

    // MARK: - Beam state

    @State private var beamWidth: CGFloat = 0
    @State private var beamOpacity: Double = 0

    // MARK: - Wordmark state

    @State private var wordmarkOpacity: Double = 0
    @State private var wordmarkOffset: CGFloat = 4

    // MARK: - Portal reveal state

    /// Radius of the circular portal that grows out of the merged
    /// dot, "punching" a hole in the amber to reveal the home view
    /// behind it. Starts at 0 (no portal) and grows to ~1500 (much
    /// larger than any iPhone screen, ensuring full coverage).
    @State private var portalRadius: CGFloat = 0

    /// Scale of the dot group. Stays 1.0 through the balance
    /// animation, compresses after convergence to build spring
    /// tension, then bounces back before the portal opens.
    @State private var dotScale: CGFloat = 1.0

    @State private var hasStarted = false

    /// Guards `onComplete` so it fires exactly once — the scheduled
    /// hand-off and a user skip can otherwise both reach it.
    @State private var hasCompleted = false

    /// The scheduled hand-off. Cancelled when the user skips so the
    /// original timeline cannot fire a second completion.
    @State private var timelineTask: Task<Void, Never>?

    @State private var hasRunTimeline = false
    @State private var hapticsTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // ─── Layer 1: amber with circular portal ────────────
                //
                // The amber background fills the screen. A Circle of
                // increasing radius is overlaid with .destinationOut
                // blend mode, which "erases" the amber where the
                // circle is. `.compositingGroup()` confines the blend
                // to just this group — so it eats the amber but does
                // NOT eat the dots, beam, or wordmark rendered above.
                //
                // What appears in the hole: whatever is behind THIS
                // entire view in TulaApp's parent ZStack — i.e., the
                // home view. So as portalRadius grows, more of the
                // home view is revealed through the expanding circle.
                Color.tulaLaunchBackground
                    .ignoresSafeArea()
                    .overlay {
                        Circle()
                            .fill(.white)
                            .frame(
                                width: portalRadius * 2,
                                height: portalRadius * 2
                            )
                            .position(
                                x: geo.size.width / 2,
                                y: geo.size.height * 0.46
                            )
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                    .ignoresSafeArea()

                // ─── Layer 2: dots + connecting beam ────────────────
                //
                // Positioned at the same anchor (46% from top) as the
                // portal so when the dots converge back to center
                // they sit exactly where the portal opens — visual
                // continuity is preserved (the dot doesn't "jump"
                // before becoming a portal).
                ZStack {
                    Rectangle()
                        .fill(.white.opacity(0.55))
                        .frame(width: beamWidth, height: 1.5)
                        .rotationEffect(beamRotation)
                        .opacity(beamOpacity)

                    Circle()
                        .fill(.white)
                        .frame(width: 22, height: 22)
                        .offset(x: leftDotX, y: leftDotY)
                        .opacity(dotOpacity)

                    Circle()
                        .fill(.white)
                        .frame(width: 22, height: 22)
                        .offset(x: rightDotX, y: rightDotY)
                        .opacity(dotOpacity)
                }
                .scaleEffect(dotScale)
                .position(x: geo.size.width / 2, y: geo.size.height * 0.46)

                // ─── Layer 3: तुला wordmark + tagline at ~85% ────────
                // Wordmark on top, tagline beneath. Both fade together
                // via the same wordmarkOpacity/offset state so they
                // arrive as one unit, not two staggered elements. Text
                // styles (not fixed sizes) so they follow Dynamic Type;
                // full white on the darkened launch brand is ≥ 4.5:1.
                VStack(spacing: Spacing.xs + 2) {
                    Text("तुला")
                        .font(.tula(.body, weight: .medium))
                        .foregroundStyle(.white)
                    Text("Balance your spend")
                        .font(.tula(.caption))
                        .tracking(2)
                        .textCase(.uppercase)
                        .foregroundStyle(.white.opacity(0.85))
                }
                .opacity(wordmarkOpacity)
                .offset(y: wordmarkOffset)
                .position(x: geo.size.width / 2, y: geo.size.height * 0.83)
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { skip() }
        // One VoiceOver element for the whole splash: labelled, a button,
        // and activatable — replaces the previously invisible tap-to-skip.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Skip intro")
        .accessibilityHint("Tula is starting. Double tap to go straight to your expenses.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { skip() }
        .onAppear {
            guard !hasStarted else { return }
            hasStarted = true
            if UIAccessibility.isVoiceOverRunning {
                // Nothing here is informative to a screen-reader user;
                // hand off immediately rather than making them wait.
                portalRadius = 1500
                finish()
            } else if isHeld {
                withAnimation(.easeOut(duration: 0.18)) { dotOpacity = 1.0 }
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

    /// Beam tilt computed from the dots' vertical offsets. Beam pivots
    /// around its center, so an asymmetry in y-positions shows up as
    /// a rotation that reads as "tilt."
    private var beamRotation: Angle {
        // 160 = horizontal span between dot centers (from -80 to +80).
        .radians(atan2(Double(rightDotY - leftDotY), 160))
    }

    /// Single exit point. Idempotent: the scheduled hand-off and a skip
    /// can both call this, only the first one reaches `onComplete`.
    private func finish() {
        guard !hasCompleted else { return }
        hasCompleted = true
        hapticsTask?.cancel()
        timelineTask?.cancel()
        timelineTask = nil
        onComplete()
    }

    /// Schedules `finish()` after `seconds`, replacing any earlier schedule.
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

    /// Fires the haptics at their points in the timeline. Separate from
    /// `timelineTask` so a skip cancels both without racing the hand-off.
    private func scheduleHaptics() {
        hapticsTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.22))
            guard !Task.isCancelled else { return }
            Haptics.tap()
            try? await Task.sleep(for: .seconds(2.46 - 0.22))
            guard !Task.isCancelled else { return }
            Haptics.soft()
        }
    }

    private func runTimeline() {
        // Reduce Motion: skip the balance animation entirely.
        // Show the wordmark briefly, then open the portal with a
        // simple crossfade. Total duration ~1.2s.
        if reduceMotion {
            dotOpacity = 0
            wordmarkOpacity = 1
            wordmarkOffset = 0
            withAnimation(.easeInOut(duration: 0.35).delay(0.8)) {
                wordmarkOpacity = 0
                portalRadius = 1500
            }
            scheduleFinish(after: 1.2)
            return
        }

        scheduleHaptics()

        // 0.00 – 0.18s — single dot fades in
        withAnimation(.easeOut(duration: 0.18)) {
            dotOpacity = 1.0
        }

        // 0.22 – 0.62s — split + beam draw
        // Smooth deceleration curve; beam shares it exactly.
        let splitCurve = Animation.timingCurve(0.25, 0.1, 0.25, 1.0, duration: 0.40).delay(0.22)
        withAnimation(splitCurve) {
            leftDotX = -80
            rightDotX = 80
            beamWidth = 160
            beamOpacity = 1.0
        }

        // 0.68 – 1.46s — three damped oscillations
        // Softer easing (easeInOut feel) so tilt flows naturally.
        let swings: [(delay: Double, leftY: CGFloat, rightY: CGFloat, dur: Double)] = [
            (0.68, -22,  22, 0.28),
            (0.96,  12, -12, 0.24),
            (1.20,  -5,   5, 0.16),
            (1.36,   0,   0, 0.10),
        ]
        for swing in swings {
            withAnimation(.timingCurve(0.42, 0.0, 0.58, 1.0, duration: swing.dur).delay(swing.delay)) {
                leftDotY = swing.leftY
                rightDotY = swing.rightY
            }
        }

        // 1.46 – 1.68s — तुला wordmark appears
        withAnimation(.easeOut(duration: 0.22).delay(1.46)) {
            wordmarkOpacity = 1.0
            wordmarkOffset = 0
        }

        // 1.92 – 2.14s — CONVERGENCE.
        // Same smooth curve as split, reversed.
        withAnimation(.timingCurve(0.25, 0.0, 0.25, 1.0, duration: 0.22).delay(1.92)) {
            leftDotX = 0
            rightDotX = 0
            beamWidth = 0
            beamOpacity = 0
            wordmarkOpacity = 0
        }

        // 2.14 – 2.26s — COMPRESS.
        withAnimation(.easeIn(duration: 0.12).delay(2.14)) {
            dotScale = 0.4
        }

        // 2.26s — SPRING RELEASE.
        withAnimation(.interpolatingSpring(mass: 1, stiffness: 200, damping: 10, initialVelocity: 10).delay(2.26)) {
            dotScale = 1.5
        }

        // 2.46s — PORTAL OPENS with spring physics.
        withAnimation(.easeIn(duration: 0.20).delay(2.46)) {
            dotOpacity = 0
        }
        withAnimation(.spring(response: 1.0, dampingFraction: 0.82).delay(2.46)) {
            portalRadius = 1500
        }

        // 2.95s — Hand off. By now the portal radius comfortably exceeds
        // the half-diagonal of any iPhone or iPad screen, so the home
        // view is fully revealed; the spring's long tail is invisible.
        scheduleFinish(after: 2.95)
    }

    /// Skip flow — instantly opens the portal to full size. Total
    /// duration ~0.5s. The dot fades quickly as the portal grows.
    private func skip() {
        guard !hasCompleted, !isHeld else { return }
        hapticsTask?.cancel()
        Haptics.tap()
        withAnimation(.easeOut(duration: 0.12)) {
            dotOpacity = 0
            wordmarkOpacity = 0
            leftDotX = 0
            rightDotX = 0
            leftDotY = 0
            rightDotY = 0
            beamWidth = 0
            dotScale = 1.0
        }
        withAnimation(.easeInOut(duration: 0.45)) {
            portalRadius = 1500
        }
        scheduleFinish(after: 0.50)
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
