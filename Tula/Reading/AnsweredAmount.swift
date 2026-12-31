import Foundation

/// The answer to "How much was it?", typed or dictated: "1240", "500/-", "twenty two rupees", "yesterday, 300".
/// Saved without being shown, so anything but one clear amount is asked again.
struct AnsweredAmount: Equatable {
    var amount: Double
    /// The day, when one was said.
    var day: Date?

    init?(_ text: String, now: Date = .now) {
        if let plain = ImportTable.amount(text) {
            guard AmountLimits.isAcceptable(plain) else { return nil }
            amount = plain
            return
        }
        let reading = ExpenseInterpreter(accounts: [], categories: [], merchantRules: [], defaultAccount: nil, referenceDate: now, savedShops: []).read(text)
        guard reading.drafts.count == 1, reading.question == nil, let draft = reading.drafts.first,
              draft.question == nil, draft.amountChoices.isEmpty, draft.confidence.amount == .high,
              // A name or a thing beside it is more than an amount, and could be a misheard number: "twenty to rupees".
              draft.items.isEmpty, draft.merchant == nil, AmountLimits.isAcceptable(draft.amount) else { return nil }
        amount = draft.amount
        day = Calendar.current.isDate(draft.date, inSameDayAs: now) ? nil : min(draft.date, now)
    }
}
