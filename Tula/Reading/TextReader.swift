import Foundation

/// What a piece of text says was spent, whichever reader read it.
struct TextReading {
    let kind: TextKind
    /// Every expense found. One with a `question` is never saved unseen, and never as part of "Save all".
    var drafts: [ExpenseDraft] = []
    /// The other whole reading, when it could be one expense or several.
    var alternative: [ExpenseDraft] = []
    /// Why there is nothing to save, or what to know first.
    var notice: String? = nil
}

/// The way in for text that may come from anywhere. It is sorted once, and one reader takes it from there: a bank
/// message, an order and someone's own words use the same figures to mean different things, so readers never see each
/// other's text, and one that fails is not followed by another.
struct TextReader {
    let interpreter: ExpenseInterpreter

    func read(_ message: String) -> TextReading {
        let text = withoutLinks(message)
        return read(text, as: TextKind(text))
    }

    /// For Siri, the Watch and the Lock Screen, where someone logs in their own words and nobody sees a card. Not
    /// sorted, because the surface already says whose words they are. A shortcut can still pass on a shop's message,
    /// so text that also looks like one is only certain when both readings come to the same amount.
    func readOwnWords(_ message: String) -> TextReading {
        let text = withoutLinks(message)
        var reading = words(text)
        guard !reading.drafts.isEmpty, reading.drafts.allSatisfy({ $0.question == nil }) else { return reading }
        let kind = TextKind(text)
        guard kind != .words else { return reading }
        func total(_ drafts: [ExpenseDraft]) -> Double { drafts.reduce(0) { $0 + $1.amount } }
        let other = read(text, as: kind).drafts
        if abs(total(other) - total(reading.drafts)) > 0.005 {
            reading.drafts[0].question = "This looks like a message from a shop or bank. Is that what you paid?"
        } else if kind == .payment {
            reading.drafts[0].question = other.first?.question
        }
        return reading
    }

    /// The figures in a link are nobody's amount.
    private func withoutLinks(_ message: String) -> String {
        message.replacingOccurrences(of: #"(?:https?://|www\.)\S+"#, with: "", options: .regularExpression)
    }

    private func read(_ text: String, as kind: TextKind) -> TextReading {
        switch kind {
        case .notSpending: return TextReading(kind: kind, notice: "This doesn't look like a payment.")
        case .payment: return payment(text)
        case .document: return document(text)
        case .words: return words(text)
        }
    }

    // MARK: Readers

    private func payment(_ text: String) -> TextReading {
        guard let found = BankMessageParser.parse(text) else {
            return TextReading(kind: .payment, notice: "Couldn't read the amount in this message. Enter it below.")
        }
        if found.direction == .credit { return TextReading(kind: .payment, notice: "This looks like money coming in, not a spend.") }
        var draft = draft(text, amount: found.amount, shop: found.merchant, date: found.date, last4: found.accountLast4)
        draft.amountEvidence = AmountEvidence(role: .bankReport, excerpt: excerpt(of: found.amount, in: text))
        if TextEvidence(text).isCardBill { draft.question = "This looks like a card bill payment, not a spend." }
        else if found.direction == .unknown { draft.question = "Was this a payment?" }
        // A ticket or bill can end in "debited" too, and then its total line has to say the same.
        let labelled = DocumentAmount(text)
        if [.paid, .total].contains(labelled.evidence?.role), let total = labelled.value, total != draft.amount {
            draft.amountChoices = [total, draft.amount]
            draft.question = "Which amount did you pay?"
            draft.amount = 0
            draft.amountEvidence = nil
            draft.confidence.amount = .low
        }
        return TextReading(kind: .payment, drafts: [draft])
    }

    private func document(_ text: String) -> TextReading {
        let amount = DocumentAmount(text), lines = text.components(separatedBy: .newlines)
        let day = ReceiptDateParser.fromLines(lines, now: interpreter.referenceDate)
            .map { ReceiptDateParser.expenseDate(for: $0, now: interpreter.referenceDate) }
        var draft = draft(text, amount: amount.value ?? 0, shop: ShopName(in: text, rules: interpreter.merchantRules).name,
                          date: day, last4: nil)
        draft.amountEvidence = amount.evidence
        draft.question = amount.question ?? (amount.evidence?.role != .paid && TextEvidence(text).isUnpaid ? "Not paid yet? Log it anyway?" : nil)
        draft.amountChoices = amount.choices
        if amount.value == nil { draft.confidence.amount = .low }
        return TextReading(kind: .document, drafts: [draft])
    }

    private func words(_ text: String) -> TextReading {
        let reading = interpreter.read(text)
        func marked(_ drafts: [ExpenseDraft]) -> [ExpenseDraft] {
            drafts.map { var d = $0; d.amountEvidence = AmountEvidence(role: .spoken, excerpt: excerpt(of: d.amount, in: text)); return d }
        }
        var drafts = marked(reading.drafts)
        // Amounts can be said in words, so only the reader can tell that there is none.
        if drafts.isEmpty, !text.contains(where: \.isNumber) { return TextReading(kind: .notSpending, notice: "Couldn't find an amount in this.") }
        if !drafts.isEmpty { drafts[0].question = drafts[0].question ?? reading.question }
        return TextReading(kind: .words, drafts: drafts, alternative: marked(reading.alternative),
                           notice: drafts.isEmpty ? "Couldn't find an amount. Enter it below." : nil)
    }

    /// For a message that was turned down but the person says is a spend: what it holds, to be checked. Nothing in it
    /// is certain, so even a lone figure waits for a yes.
    func readAnyway(_ message: String) -> ExpenseDraft {
        let text = withoutLinks(message)
        var seen = Set<Double>()
        let figures = MoneyFigure.all(in: text)
            .filter { $0.role != .reference && ($0.isMarked || $0.role != .unlabelled) && AmountLimits.isAcceptable($0.value) && seen.insert($0.value).inserted }
        var draft = draft(text, amount: figures.count == 1 ? figures[0].value : 0, shop: ShopName(in: text, rules: interpreter.merchantRules).name,
                          date: nil, last4: nil)
        draft.confidence.amount = .low
        draft.amountChoices = figures.count > 1 ? Array(figures.map(\.value).prefix(4)) : []
        draft.question = figures.count == 1 ? "Is this what you paid?" : figures.isEmpty ? "How much was it?" : "Which amount did you pay?"
        return draft
    }

    // MARK: Pieces

    private func draft(_ text: String, amount: Double, shop: String?, date: Date?, last4: String?) -> ExpenseDraft {
        let active = interpreter.categories.filter { !$0.isArchived }
        let category = CategoryReader(categories: active, rules: interpreter.merchantRules, remembered: interpreter.rememberedItems).read(items: [], shop: shop)
        let named = AccountMatcher.match(accounts: interpreter.accounts, last4: last4, hint: text)
        // A day still to come is a delivery, a journey or a due date.
        let day = date.flatMap { $0 <= interpreter.referenceDate ? $0 : nil } ?? interpreter.referenceDate
        return ExpenseDraft(
            amount: amount, date: day, merchant: shop, note: nil, items: [],
            category: category.field.value, account: named.account ?? interpreter.defaultAccount, rawInput: text,
            confidence: ParseConfidence(amount: .high, merchant: shop == nil ? .low : .medium, category: category.field.confidence,
                                        account: named.isConfident ? .high : .medium),
            categoryChoices: category.choices)
    }

    /// The figure as it was written, with the few words around it.
    private func excerpt(of amount: Double, in text: String) -> String {
        MoneyFigure.all(in: text).first { $0.value == amount }?.excerpt ?? ""
    }
}

extension TextEvidence {
    /// Says itself that no money has moved.
    var isUnpaid: Bool { matches(#"\bno payment (?:has been )?(?:received|made)\b|\b(?:not|un) ?(?:yet )?paid\b|\b(?:is |falls )?due (?:on|by|in|next|tomorrow|this)\b|\brenew (?:now|by|before)\b"#) }

    /// Paying off a card moves money that was already counted when it was spent.
    var isCardBill: Bool { matches(#"\b(?:towards|for) (?:your )?(?:[\w]+ ){0,3}credit card\b|\bcard (?:bill|payment)\b"#) }
}

/// The shop in an order or bill: a name Tula or the person knows, else the heading. Never a guess from a sentence.
struct ShopName {
    let name: String?

    init(in text: String, rules: [MerchantRule]) {
        let lower = text.lowercased()
        // The shipped rules also file words like "auto" and "tuition"; only a brand, or the person's own rule, is a shop.
        let brands = ReceiptMeta.knownMerchantCategories.keys.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !ParserLexicon.standard.ambiguousBrands.contains($0) }
        let names = Set(brands + rules.filter(\.isUserDefined).map(\.pattern)).filter { $0.count >= 3 }
        let found = names.compactMap { name -> (range: Range<String.Index>, length: Int)? in
            lower.range(of: "(?<![\\p{L}\\d])" + NSRegularExpression.escapedPattern(for: name) + "(?![\\p{L}\\d])", options: .regularExpression)
                .map { ($0, name.count) }
        }
        if let first = found.min(by: { ($0.range.lowerBound, -$0.length) < ($1.range.lowerBound, -$1.length) }) {
            name = String(lower[first.range]).capitalized
            return
        }
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let heading = lines.prefix(3).first { line in
            (2...5).contains(line.split(separator: " ").count) && !line.contains(where: \.isNumber) && !line.contains(":")
        }
        name = lines.count >= 3 ? heading?.capitalized : nil
    }
}
