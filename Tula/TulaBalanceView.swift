import SwiftUI

/// Reusable two-dot-and-beam balance animation — the visual soul of
/// तुला (scales/balance). Used across the app:
///
/// - **Empty states**: breathing animation, scales in perfect balance
/// - **Budget balance**: tilt reflects spent vs remaining
///
/// SwiftUI shapes for crisp rendering. Respects Reduce Motion (live, via
/// the environment). Hidden from VoiceOver when purely decorative; exposed
/// as a single labelled element when it carries side labels or a tilt.
struct TulaBalanceView: View {
    /// -1.0 (fully left-heavy) to +1.0 (fully right-heavy). 0 = balanced.
    var tilt: Double = 0
    /// When true, the entire balance breathes (gentle scale pulse).
    var breathing: Bool = false
    /// Size scaling factor. Default produces ~140pt wide balance.
    var scale: CGFloat = 1.0
    /// Show the तुला label below the beam.
    var showLabel: Bool = false
    /// Optional labels for the two sides (e.g. "Spent" / "Left").
    var leftLabel: String? = nil
    var rightLabel: String? = nil
    /// Tint color for the dots (defaults to brand color).
    var tintColor: Color = .tulaBrandFallback

    @State private var breathePhase: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Layout Constants

    private let dotRadius: CGFloat = 9
    private let beamHalfLength: CGFloat = 60
    private let beamThickness: CGFloat = 2.5

    /// The view is informative (not decorative) when it has side labels or
    /// is tilted to show a spent/remaining ratio.
    private var isInformational: Bool {
        leftLabel != nil || rightLabel != nil || abs(tilt) > 0.001
    }

    private var shouldBreathe: Bool { breathing && !reduceMotion }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 4) {
            balanceGraphic
            if showLabel {
                Text("तुला")
                    .font(.tula(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .scaleEffect(scale * (breathePhase ? 1.04 : 1.0))
        .animation(
            shouldBreathe
                ? .easeInOut(duration: 3).repeatForever(autoreverses: true)
                : .default,
            value: breathePhase
        )
        .onAppear { breathePhase = shouldBreathe }
        // Stop the repeat-forever loop when scrolled off-screen or when
        // Reduce Motion flips on while visible.
        .onDisappear { breathePhase = false }
        .onChange(of: shouldBreathe) { _, newValue in
            breathePhase = newValue
        }
        .accessibilityHidden(!isInformational)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityValue(accessibilityValueText)
    }

    private var accessibilityLabelText: String {
        switch (leftLabel, rightLabel) {
        case let (l?, r?): return "Balance of \(l) and \(r)"
        default: return "Balance"
        }
    }

    private var accessibilityValueText: String {
        let clamped = min(max(tilt, -1), 1)
        if abs(clamped) < 0.05 { return "Balanced" }
        let side = clamped < 0 ? (leftLabel ?? "left") : (rightLabel ?? "right")
        let strength = abs(clamped) > 0.66 ? "heavily" : (abs(clamped) > 0.33 ? "moderately" : "slightly")
        return "Tilted \(strength) toward \(side)"
    }

    private var balanceGraphic: some View {
        let clampedTilt = min(max(tilt, -1), 1)
        let angle = Angle.degrees(clampedTilt * 12) // max 12° tilt

        return VStack(spacing: 0) {
            // Beam + dots
            ZStack {
                // Beam line
                Capsule()
                    .fill(tintColor.opacity(0.3))
                    .frame(width: beamHalfLength * 2, height: beamThickness)

                // Left dot + label
                VStack(spacing: 3) {
                    Circle()
                        .fill(tintColor.opacity(clampedTilt < 0 ? 0.85 : 0.35))
                        .frame(width: dotRadius * 2, height: dotRadius * 2)
                    if let leftLabel {
                        Text(leftLabel)
                            .font(.tula(.caption2, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .offset(x: -beamHalfLength)

                // Right dot + label
                VStack(spacing: 3) {
                    Circle()
                        .fill(tintColor.opacity(clampedTilt > 0 ? 0.85 : 0.35))
                        .frame(width: dotRadius * 2, height: dotRadius * 2)
                    if let rightLabel {
                        Text(rightLabel)
                            .font(.tula(.caption2, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .offset(x: beamHalfLength)
            }
            .rotationEffect(angle)
            .animation(reduceMotion ? nil : AppAnimation.gentle, value: tilt)

            // Fulcrum triangle
            Triangle()
                .fill(tintColor.opacity(0.3))
                .frame(width: 16, height: 9)
        }
    }
}

/// Simple triangle shape for the fulcrum.
private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

#Preview("Balanced") {
    TulaBalanceView(tilt: 0, breathing: true, showLabel: true)
}

#Preview("Budget: 70% spent") {
    TulaBalanceView(
        tilt: -0.4,
        leftLabel: "Spent",
        rightLabel: "Left"
    )
}

#Preview("Budget: Over budget") {
    TulaBalanceView(
        tilt: -1.0,
        leftLabel: "Spent",
        rightLabel: "Left",
        tintColor: .red
    )
}
