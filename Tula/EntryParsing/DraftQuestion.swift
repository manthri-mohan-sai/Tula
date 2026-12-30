import SwiftUI

/// The parser's doubt about a draft, with the other amounts it could be one tap away.
struct DraftQuestion: View {
    @Binding var draft: ExpenseDraft
    let currencyCode: String

    private var amounts: [Double] {
        draft.amountChoices.reduce(into: [draft.amount]) { if !$0.contains($1) { $0.append($1) } }
    }

    var body: some View {
        if let question = draft.question {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Label(question, systemImage: "questionmark.circle.fill")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if amounts.count > 1 {
                    HStack(spacing: Spacing.sm) {
                        ForEach(amounts, id: \.self) { amount in
                            Button {
                                Haptics.selection()
                                draft.settle(amount: amount)
                            } label: {
                                Text(Currency.format(amount, code: currencyCode))
                                    .font(.tula(.subheadline, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.orange)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .background(Capsule().fill(Color.orange.opacity(0.15)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The words point to more than one category: each is one tap away. Saving without answering keeps the first.
struct CategoryQuestion: View {
    let choices: [Category]
    let onPick: (Category) -> Void

    var body: some View {
        if choices.count > 1 {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Label("Which category?", systemImage: "questionmark.circle.fill")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(Color.orange)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Spacing.sm) {
                        ForEach(choices, id: \.id) { category in
                            Button {
                                Haptics.selection()
                                onPick(category)
                            } label: {
                                Label(category.name, systemImage: category.iconKey)
                                    .font(.tula(.subheadline, weight: .semibold))
                                    .foregroundStyle(Color.orange)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .background(Capsule().fill(Color.orange.opacity(0.15)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Swaps to the other whole reading: two expenses instead of one, or the reverse.
struct SwitchReadingButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(count == 1 ? "Make it one expense" : "Make it \(count) expenses", systemImage: "arrow.triangle.branch")
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
