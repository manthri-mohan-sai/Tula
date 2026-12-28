import SwiftUI
import SwiftData

/// Re-anchors an account's balance to what the user's bank/card shows now.
/// Records a `BalanceAdjustment` via `BalanceReconciler`. Works for any
/// account kind; credit cards are the headline case.
struct UpdateBalanceView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode

    @Bindable var account: Account
    @State private var targetValue: Double
    @FocusState private var fieldFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var amountFontSize: CGFloat = 44

    init(account: Account) {
        self.account = account
        _targetValue = State(initialValue: account.standing?.amount ?? 0)
    }

    private var isCredit: Bool { account.kind == .creditCard }

    private var prompt: String {
        isCredit ? "How much is left to pay on this card?" : "How much is in it now?"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Spacing.xl) {
                    if let standing = account.standing {
                        Text(standing.sentence(code: currencyCode))
                            .font(.tula(.subheadline, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, Spacing.lg)
                    }

                    VStack(spacing: Spacing.sm) {
                        Text(prompt)
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        FormattedAmountField(
                            value: $targetValue,
                            currencyCode: currencyCode,
                            placeholder: "0",
                            font: .system(size: amountFontSize, weight: .bold, design: .rounded),
                            alignment: .center
                        )
                        .focused($fieldFocused)
                        .frame(maxWidth: .infinity)
                    }

                    Text("This doesn't change your spending.")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, Spacing.xl)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(isCredit ? "Left to Pay" : "Update Balance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .fontWeight(.semibold)
                }
            }
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                fieldFocused = true
            }
        }
    }

    private func save() {
        BalanceReconciler.reconcile(
            account: account,
            to: targetValue,
            source: .manual,
            confirming: true,
            in: context
        )
        context.safeSave(); WidgetRefresh.refresh(using: context)
        Haptics.success()
        dismiss()
    }
}
