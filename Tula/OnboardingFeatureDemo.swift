import SwiftUI

/// Interactive animation showing quick-log parsing on the onboarding
/// feature demo page. Simulates typing "450 swiggy lunch" and splitting
/// it into parsed parts that assemble into an expense card.
struct OnboardingFeatureDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var phase: DemoPhase = .idle
    @State private var typedText: String = ""
    @State private var showParsed = false
    @State private var showCard = false
    @State private var demoTask: Task<Void, Never>?

    @ScaledMetric(relativeTo: .body) private var cardIconDiameter: CGFloat = 40
    @ScaledMetric(relativeTo: .body) private var caretHeight: CGFloat = 20

    private let fullText = "450 swiggy lunch"

    private enum DemoPhase {
        case idle, typing, parsing, assembled
    }

    var body: some View {
        Button {
            startDemo()
        } label: {
            VStack(spacing: Spacing.lg) {
                // Typing area
                HStack {
                    Text(typedText)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    if phase == .typing {
                        Rectangle()
                            .fill(Color.tulaBrandFallback)
                            .frame(width: 2, height: caretHeight)
                    }
                    Spacer()
                }
                .padding(.horizontal, Spacing.md)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                        .fill(Color.tulaCardSurface)
                )

                // Parsed parts
                if showParsed {
                    OnboardingWrapLayout(spacing: Spacing.sm) {
                        parsedPill("₹450", icon: "indianrupeesign", color: .green)
                        parsedPill("Swiggy", icon: "building.2", color: .orange)
                        parsedPill("Food", icon: "fork.knife", color: .tulaBrandFallback)
                    }
                    .transition(.asymmetric(
                        insertion: reduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity),
                        removal: .opacity
                    ))
                }

                // Assembled card
                if showCard {
                    HStack(spacing: Spacing.md) {
                        ZStack {
                            Circle()
                                .fill(Color.tulaBrandFallback.opacity(0.15))
                                .frame(width: cardIconDiameter, height: cardIconDiameter)
                            Image(systemName: "fork.knife")
                                .font(.body.weight(.medium))
                                .foregroundStyle(Color.tulaBrandFallback)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Swiggy")
                                .font(.subheadline.weight(.semibold))
                            Text("Food")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("₹450")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(Color.tulaBrandFallback)
                    }
                    .padding(Spacing.md)
                    .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                    .transition(.asymmetric(
                        insertion: reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity),
                        removal: .opacity
                    ))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Spacing.lg)
        // The live typing and intermediate pills are visual flourish;
        // VoiceOver gets one stable description of what the demo shows.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Quick log demo. Typing “450 swiggy lunch” becomes a 450 rupee Food expense at Swiggy.")
        .accessibilityHint("Replays the demo")
        .onAppear { startDemo() }
        .onDisappear { demoTask?.cancel() }
    }

    /// Pill text stays `.primary` for contrast; the role colour lives on
    /// the glyph and the tinted fill.
    private func parsedPill(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
                .foregroundStyle(color)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(color.opacity(0.15), in: Capsule())
    }

    private func startDemo() {
        demoTask?.cancel()

        // Reset
        phase = .idle
        typedText = ""
        showParsed = false
        showCard = false

        // Reduce Motion: skip the typewriter/pill choreography and land on
        // the final state with a plain fade.
        if reduceMotion {
            typedText = fullText
            phase = .assembled
            withAnimation(.easeInOut(duration: 0.15)) { showCard = true }
            return
        }

        demoTask = Task { @MainActor in
            // Start typing after a brief delay
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            phase = .typing

            // Type each character
            for i in fullText.indices {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                typedText = String(fullText[...i])
            }

            // Pause, then parse
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            phase = .parsing
            withAnimation(AppAnimation.bouncy) {
                showParsed = true
            }

            // Assemble into card — the single haptic for the loop lands
            // on the payoff moment.
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            phase = .assembled
            Haptics.success()
            withAnimation(AppAnimation.gentle) {
                showParsed = false
            }
            withAnimation(AppAnimation.bouncy) {
                showCard = true
            }
        }
    }
}

// MARK: - Wrapping layout

/// Minimal left-aligned flow layout: lays children out in rows and wraps
/// to a new row when the proposed width is exhausted. Used by onboarding
/// for pills and budget chips so they reflow at large Dynamic Type sizes
/// instead of overflowing horizontally.
struct OnboardingWrapLayout: Layout {
    var spacing: CGFloat = 8
    var alignment: HorizontalAlignment = .center

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = arrange(subviews: subviews, maxWidth: maxWidth)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(rows.count - 1, 0)) * spacing
        let width = rows.map(\.width).max() ?? 0
        // Fill a finite proposed width (so alignment has room to act), but
        // never report an infinite width back to the parent.
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        return CGSize(width: proposed ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            let leading: CGFloat
            switch alignment {
            case .center:   leading = bounds.minX + (bounds.width - row.width) / 2
            case .trailing: leading = bounds.maxX - row.width
            default:        leading = bounds.minX
            }
            var x = leading
            for item in row.items {
                let size = item.size
                item.subview.place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [(subview: LayoutSubview, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let nextWidth = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if nextWidth > maxWidth, !current.items.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.items.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.items.append((subview, size))
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}
