import SwiftUI

/// Home surface for an open gap.
///
/// Rendered as a standalone section rather than a `HomeContext` case or an
/// `Insight`. Both alternatives were rejected deliberately:
/// `HomeView.otherContexts` renders only `insights.first`, so an
/// `Insight`-modelled catch-up card would suppress every other insight; and a
/// new `HomeContext` case would be folded into the collapsible context stack,
/// where it would be hidden behind the top card. Styling still matches
/// `contextRowBody` so the card reads as part of the same family.
struct CatchUpCard: View {

    let state: CatchUpState
    let streak: Int
    let action: () -> Void
    let onDismiss: () -> Void

    private let accent: Color = .orange

    /// Width reserved on the trailing edge for the dismiss control. The
    /// dismiss button is a sibling of the main button, not nested inside its
    /// label — a `Button` inside another `Button`'s label does not reliably
    /// receive taps. 44pt is the HIG minimum touch target.
    private let dismissSlot: CGFloat = 44

    @ScaledMetric(relativeTo: .subheadline) private var iconDiscSize: CGFloat = 38

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(action: action) {
                cardBody
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))

            dismissButton
                .padding(.trailing, Spacing.xs)
        }
        .shadow(color: Color(.label).opacity(0.06), radius: 4, y: 2)
    }

    private var cardBody: some View {
        HStack(spacing: Spacing.md) {
            iconDisc

            VStack(alignment: .leading, spacing: 2) {
                Text(state.headline)
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(subtitle)
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: Spacing.sm)

            Image(systemName: "chevron.right")
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.leading, Spacing.md)
        .padding(.trailing, dismissSlot + Spacing.xs)
        .padding(.vertical, Spacing.md)
        .frame(minHeight: 64, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(state.headline)
        .accessibilityValue(subtitle)
        .accessibilityHint("Double tap to catch up on missed days")
    }

    private var dismissButton: some View {
        Button {
            Haptics.tap()
            onDismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.tula(.caption2, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: dismissSlot, height: dismissSlot)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss catch-up")
    }

    private var iconDisc: some View {
        ZStack {
            Circle()
                .fill(accent.opacity(0.15))
                .frame(width: iconDiscSize, height: iconDiscSize)
            Image(systemName: "clock.arrow.circlepath")
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(accent)
        }
        .accessibilityHidden(true)
    }

    /// Neutral and specific. No loss framing — guilt drives avoidance, which
    /// is the churn this whole feature exists to reverse.
    private var subtitle: String {
        let base = state.detail()
        // Mention the streak only when there is one worth protecting, and
        // frame it as recoverable rather than as already lost.
        if streak >= 3, state.unloggedCount > 0 {
            return base.isEmpty
                ? String(localized: "Fill them in to keep your \(streak)-day streak.")
                : String(localized: "\(base) · keeps your \(streak)-day streak")
        }
        return base.isEmpty ? String(localized: "Tap to catch up.") : base
    }
}
