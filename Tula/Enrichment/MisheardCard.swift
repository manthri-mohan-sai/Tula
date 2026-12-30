import SwiftUI
import SwiftData

/// "Did you mean Paneer?" for a saved expense. The entry stays as it was heard until one of the two is tapped.
struct MisheardCard: View {
    @Environment(\.modelContext) private var context
    private var queue: EnrichmentQueue { .shared }

    var body: some View {
        if let offer = queue.offers.first {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Did you mean \(offer.meant.capitalized)?")
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("Saved as \(offer.heard) · \(Currency.format(offer.amount, code: offer.currencyCode))")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Spacing.sm) { answers(offer) }
                    VStack(alignment: .leading, spacing: Spacing.sm) { answers(offer) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.lg)
            .background(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous).fill(Color.tulaCardSurface))
            .id(offer.id)
        }
    }

    @ViewBuilder
    private func answers(_ offer: EnrichmentQueue.Offer) -> some View {
        button("Change to \(offer.meant.capitalized)", tint: Color.tulaBrandFallback) {
            Haptics.success()
            queue.accept(offer, in: context)
        }
        button("Keep \(offer.heard)", tint: .secondary) {
            Haptics.selection()
            queue.decline(offer, in: context)
        }
    }

    private func button(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Capsule().fill(tint.opacity(0.15)))
        }
        .buttonStyle(PressableScaleStyle())
    }
}
