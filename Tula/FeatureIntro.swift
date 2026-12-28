import SwiftUI

/// Empty state shared by feature screens (Recurring, Renewals, Deliveries, People, Money back…): a symbol tile, a short title, one line on
/// what the screen is for, "Learn more…" (Tula's help page, opened in the app), one filled button and a hint.
struct FeatureHero: View {
    let icon: String
    let tint: Color
    let title: String
    let line: String
    let helpURL: URL
    var actionTitle: String? = nil
    var hint: String? = nil
    var action: (() -> Void)? = nil

    @ScaledMetric(relativeTo: .title) private var tile: CGFloat = 64

    var body: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: icon)
                .font(.system(size: tile * 0.44, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: tile, height: tile)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: tile * 0.25, style: .continuous))
                .accessibilityHidden(true)
            VStack(spacing: Spacing.xs) {
                Text(title)
                    .font(.tula(.title2, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(line)
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Link("Learn more…", destination: helpURL)
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(minHeight: 44)
            }
            if let actionTitle, let action {
            Button {
                Haptics.tap()
                action()
            } label: {
                Text(actionTitle)
                    .font(.tula(.body, weight: .semibold))
                    .foregroundStyle(Color.onBrand)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Capsule().fill(Color.tulaBrandFallback))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            }
            if let hint {
                Text(hint)
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.xxl)
        .opensLegalPagesInApp()
    }
}

/// The "?" a populated feature screen keeps in its toolbar, opening the same help page in the app.
struct FeatureHelpButton: View {
    let url: URL

    var body: some View {
        Link(destination: url) {
            Image(systemName: "questionmark.circle")
        }
        .accessibilityLabel("Learn more")
        .opensLegalPagesInApp()
    }
}
