import Foundation

/// Putting expenses together, and changing what is in one, before anything is saved.
extension ExpenseDraft {
    /// Both as one expense: the amounts are added, everything bought is in one list, and the category is read again from
    /// that list. Where the two disagree about something there can be only one of, this one's stays and is marked for a look.
    func merged(with other: ExpenseDraft, interpreter: ExpenseInterpreter) -> ExpenseDraft {
        var result = self
        result.amount = Self.cents(amount + other.amount)
        result.amountEvidence = nil

        let shops = [merchant, other.merchant].compactMap { $0 }.filter { !$0.isEmpty }
        let sameShop = shops.count < 2 || shops[0].caseInsensitiveCompare(shops[1]) == .orderedSame
        result.merchant = shops.first
        result.confidence.merchant = !sameShop ? .medium : merchant?.isEmpty == false ? confidence.merchant : other.confidence.merchant
        result.items = listed(besideShop: result.merchant) + other.listed(besideShop: result.merchant)

        // An account somebody named beats one that was assumed.
        if account == nil || confidence.account < .high && other.confidence.account == .high, other.account != nil {
            result.account = other.account
            result.confidence.account = other.confidence.account
        } else if confidence.account == .high, other.confidence.account == .high, account?.id != other.account?.id {
            result.confidence.account = .low
        }

        result.note = note ?? other.note
        result.rawInput = rawInput == other.rawInput ? rawInput : [rawInput, other.rawInput].filter { !$0.isEmpty }.joined(separator: ", ")

        // Unanswered questions stay, with their answers now being answers for the whole: every pair of what the two could be.
        let asked = [question, other.question].compactMap { $0 }
        result.question = asked.isEmpty ? nil : asked.count == 2 && asked[0] != asked[1] ? asked.joined(separator: " ") : asked[0]
        result.amountChoices = ([amount] + amountChoices).flatMap { mine in ([other.amount] + other.amountChoices).map { Self.cents(mine + $0) } }
            .reduce(into: []) { if $1 != result.amount, !$0.contains($1) { $0.append($1) } }
        result.confidence.amount = min(confidence.amount, other.confidence.amount)
        result.otherQuestions += other.otherQuestions.filter { !otherQuestions.contains($0) }
        if !Calendar.current.isDate(date, inSameDayAs: other.date) {
            let days = [date, other.date].map { $0.formatted(.dateTime.day().month(.abbreviated)) }
            result.otherQuestions.append(EntryQuestion(kind: .date, text: "\(days[0]), or \(days[1])?"))
        }
        result.question = result.question ?? result.waitingQuestion

        if let picked = [self, other].first(where: \.categoryPicked)?.category {
            result.pick(picked)
        } else {
            result.categoryChoices = []
            result.category = amount >= other.amount ? category ?? other.category : other.category ?? category
            result.readCategory(items: (items + other.items).map(\.name), with: interpreter)
        }
        return result
    }

    /// The items as they were edited. The amount follows them only while they explained it before, as in the full form.
    mutating func replaceItems(_ edited: [ItemDraft], interpreter: ExpenseInterpreter) {
        let before = Self.priced(items), names = items.map(\.name)
        items = edited
        let now = Self.priced(edited)
        let isComplete = !edited.isEmpty && edited.allSatisfy { $0.linePrice != nil }
        // "Items add up to 1300, not 1200" is about these prices, so it is asked again or settled.
        if question != nil, before != amount, amountChoices.contains(before) {
            if now == amount || now == 0 {
                settle(amount: amount)
            } else {
                question = "Items add up to \(EntryParser.plain(now)), not \(EntryParser.plain(amount))"
                amountChoices = [now]
            }
        } else if isComplete, now > 0, now != amount, amount <= 0 || before == amount {
            settle(amount: now)
        }
        if !categoryPicked, names != edited.map(\.name) { readCategory(items: edited.map(\.name), with: interpreter) }
    }

    private mutating func readCategory(items names: [String], with interpreter: ExpenseInterpreter) {
        let read = interpreter.category(items: names, merchant: merchant)
        guard let value = read.field.value else { return }
        category = value
        confidence.category = read.field.confidence
        categoryChoices = read.choices
    }

    /// What this one adds to a list. One thing gets the whole amount as its price; nothing named goes by its shop or category.
    private func listed(besideShop shop: String?) -> [ItemDraft] {
        if items.isEmpty {
            let own = merchant.flatMap { $0.isEmpty || $0 == shop ? nil : $0 }
            return [ItemDraft(name: own ?? category?.name ?? merchant ?? "Item", linePrice: amount)]
        }
        guard items.count == 1 else { return items }
        var only = items[0]
        // While the amount is in doubt, so is the price.
        only.linePrice = question != nil && !amountChoices.isEmpty ? nil : only.linePrice ?? amount
        return [only]
    }

    private static func priced(_ items: [ItemDraft]) -> Double { cents(items.compactMap(\.linePrice).reduce(0, +)) }

    private static func cents(_ value: Double) -> Double { (value * 100).rounded() / 100 }
}
