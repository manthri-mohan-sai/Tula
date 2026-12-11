import SwiftUI
import SwiftData

/// Quick account creation cards for onboarding.
/// Three pre-filled account types — tap to create instantly.
struct OnboardingAccountSetup: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("primaryCurrencyCode") private var currencyCode: String = "INR"

    @State private var createdKinds: Set<AccountKind> = []

    @ScaledMetric(relativeTo: .title3) private var iconDiameter: CGFloat = 44

    var hasCreatedAccount: Bool {
        !createdKinds.isEmpty
    }

    private let accountOptions: [(kind: AccountKind, name: String, subtitle: String, icon: String, color: String)] = [
        (.bank, "Bank Account", "Your bank account", "building.columns", "#4A90E2"),
        (.cash, "Cash", "Cash in hand", "banknote", "#34C759"),
        (.creditCard, "Credit Card", "Credit card", "creditcard", "#FF6B6B"),
    ]

    var body: some View {
        VStack(spacing: Spacing.md) {
            ForEach(accountOptions, id: \.kind) { option in
                let isCreated = createdKinds.contains(option.kind)

                Button {
                    guard !isCreated else { return }
                    createAccount(option)
                } label: {
                    HStack(spacing: Spacing.md) {
                        ZStack {
                            Circle()
                                .fill(Color(hex: option.color).opacity(0.15))
                                .frame(width: iconDiameter, height: iconDiameter)
                            Image(systemName: option.icon)
                                .font(.title3.weight(.medium))
                                .foregroundStyle(Color(hex: option.color))
                        }
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(option.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if isCreated {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.green)
                                .transition(.scale.combined(with: .opacity))
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(Spacing.md)
                    .frame(minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                            .fill(Color.tulaCardSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                            .strokeBorder(
                                isCreated ? Color.green.opacity(0.4) : Color.clear,
                                lineWidth: 1.5
                            )
                    )
                }
                .buttonStyle(.plain)
                .scaleEffect(isCreated && !reduceMotion ? 0.98 : 1.0)
                .animation(reduceMotion ? nil : AppAnimation.bouncy, value: isCreated)
                .accessibilityLabel(option.name)
                .accessibilityValue(isCreated ? "Created" : "Not created")
                .accessibilityHint(isCreated ? "" : "Creates this account")
            }

            Text("Add more in Settings later")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, Spacing.xs)
        }
        .padding(.horizontal, Spacing.lg)
    }

    private func createAccount(_ option: (kind: AccountKind, name: String, subtitle: String, icon: String, color: String)) {
        let account = Account(
            name: option.name,
            kind: option.kind,
            currencyCode: currencyCode,
            iconKey: option.icon,
            colorHex: option.color,
            sortOrder: createdKinds.count
        )
        context.insert(account)
        context.safeSave()

        Haptics.success()
        _ = withAnimation(AppAnimation.adaptive(AppAnimation.bouncy)) {
            createdKinds.insert(option.kind)
        }
    }
}
