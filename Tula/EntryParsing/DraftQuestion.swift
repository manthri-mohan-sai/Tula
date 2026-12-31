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
            // The answers sit beside a short question and under a long one.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.sm) {
                    QuestionLabel(text: question)
                    answers.fixedSize()
                }
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    QuestionLabel(text: question)
                    if amounts.count > 1 { WrapLayout(spacing: Spacing.sm, alignment: .leading) { answers } }
                }
            }
        }
    }

    @ViewBuilder private var answers: some View {
        if amounts.count > 1 {
            ForEach(amounts, id: \.self) { amount in
                TulaChoiceChip(title: Currency.format(amount, code: currencyCode), selected: false) { draft.settle(amount: amount) }
            }
        }
    }
}

/// The words point to more than one category: each is one tap away. Saving without answering keeps the first.
struct CategoryQuestion: View {
    let choices: [Category]
    let onPick: (Category) -> Void

    var body: some View {
        if choices.count > 1 {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                QuestionLabel(text: "Which category?")
                WrapLayout(spacing: Spacing.sm, alignment: .leading) {
                    ForEach(choices, id: \.id) { category in
                        TulaChoiceChip(title: category.name, selected: false) { onPick(category) }
                    }
                }
            }
        }
    }
}

/// Orange only on the icon: orange text is too faint on a light card.
private struct QuestionLabel: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
            Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            Text(text).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.tula(.subheadline, weight: .medium))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Swaps to the other whole reading: two expenses instead of one, or the reverse.
struct SwitchReadingButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(count == 1 ? "Make it one expense" : "Make it \(count) expenses", action: action)
            .buttonStyle(.tulaLink)
            .padding(.vertical, 7)      // 44 pt to tap
            .contentShape(Rectangle())
    }
}
