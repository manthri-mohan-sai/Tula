import Foundation

/// Tokens → typed elements → best split into expenses → slots.
///
/// The rules that protect money: no figure is dropped without a question, a sum is shown only when every
/// figure in it is certain, and nothing is saved unseen unless the text reads as spending in one clear way.
struct EntryParser {
    let accounts: [Account]
    let categories: [Category]
    let merchantRules: [MerchantRule]
    let defaultAccount: Account?
    var referenceDate = Date()
    var knownMerchants: [String] = []
    /// Shops on expenses saved on this phone, right or wrong.
    var savedShops = UserLearningEngine.savedMerchants
    /// See `CategoryReader.remembered`.
    var rememberedItems: [String: Category] = [:]
    var lexicon = ParserLexicon.standard
    var intents = IntentWords.standard

    /// Above this a lone figure is more often a mis-hearing than a purchase.
    static let unusuallyLarge = 1_000_000.0

    func parse(_ text: String) -> ParsedEntry {
        let active = categories.filter { !$0.isArchived }
        let shops = shopNames
        let tokens = EntryTokenizer(lexicon: lexicon, extraNames: active.map(\.name) + shops, reference: referenceDate).tokenize(text)
        let annotator = EntryAnnotator(lexicon: lexicon, accounts: accounts.filter { !$0.isArchived }, brands: brandIndex(shops), savedShops: Set(savedShops.map { FuzzyMatcher.normalize($0.lowercased()) }),
                                       itemWords: EntryVocabulary.items, reference: referenceDate)
        let annotated = annotator.annotate(tokens)
        let sentence = Sentence(tokens, intents)
        // "lent 2000 to Ravi": the verb explains the entry; it is not something bought.
        let verbs = intents.lending.union(intents.received).union(intents.moved).union(intents.movedBetween)
        let portion = settlePortions(annotated.filter { if case .word(let w) = $0 { return !verbs.contains(w.lowercased()) }; return true })

        let decoded = EntrySegmenter(lexicon: lexicon).decode(portion.elements)
        let category = CategoryReader(categories: active, rules: merchantRules, remembered: rememberedItems)
        let reader = SlotReader(parser: self, category: category, payVerb: tokens.contains { lexicon.payVerbs.contains($0.norm) })
        var (drafts, alternative) = decoded.segments.isEmpty ? ([], []) : reader.read(decoded)
        if drafts.isEmpty, let card = cardForUnclearFigure(tokens, annotated, reader) { drafts = [card] }
        if let q = portion.question, !drafts.isEmpty {
            drafts[0].amount.confidence = .low
            drafts[0].amount.question = q
            drafts[0].amountChoices = portion.choices.filter { $0 != drafts[0].amount.value }
        }

        let (intent, note) = readIntent(sentence, annotated)
        let entry = ParsedEntry(intent: intent, drafts: drafts, alternative: alternative,
                                note: note ?? (drafts.isEmpty ? nil : doubtSpending(sentence, drafts, category)))
        return askingAboutLostFigures(entry, tokens)
    }

    /// The last word before anything can save: a figure nobody accounted for is asked about, never dropped.
    private func askingAboutLostFigures(_ entry: ParsedEntry, _ tokens: [EntryToken]) -> ParsedEntry {
        guard case .save = entry.disposition else { return entry }
        let ledger = FigureLedger(drafts: entry.drafts, units: lexicon.units, accountDigits: Set(accounts.compactMap(\.last4Digits)))
        guard let lost = ledger.unexplained(tokens).first else { return entry }
        var asking = entry
        asking.drafts[0].amount.confidence = .low
        asking.drafts[0].amount.question = EntryQuestion(kind: .unexplained, text: "What is the \(lost) for?")
        return asking
    }

    /// Shops the person has saved, and shops whose name holds a number or an "&": these need protecting before figures are read.
    private var shopNames: [String] {
        let odd = merchantRules.map(\.pattern).filter { $0.contains("&") || $0.contains(where: \.isNumber) && !$0.hasPrefix("ps") }
        let own = (knownMerchants + savedShops.filter(readsAsName)).filter { name in
            let words = name.lowercased().split(separator: " ").map(String.init)
            return name.contains(where: \.isNumber) || words.count > 1 && !words.allSatisfy { EntryVocabulary.isItem($0) }
        }
        return lexicon.numberedShops + odd + own
    }

    /// A shop Tula ships with, or one the person has a rule for or has saved.
    func isKnownShop(_ name: String) -> Bool { brandIndex(shopNames)[FuzzyMatcher.normalize(name.lowercased())] != nil }

    /// Remembered shops of one word. They are never protected from the reader, only recognised where a shop's name fits.
    private var rememberedWords: [String] {
        savedShops.map { $0.lowercased() }.filter { w in
            w.count > 3 && w.allSatisfy(\.isLetter) && !EntryVocabulary.isItem(w) && lexicon.units[w] == nil
                && [lexicon.fillers, lexicon.payWith, lexicon.places, lexicon.people, lexicon.meals, lexicon.purposes, lexicon.shopNouns, lexicon.buyingVerbs,
                    lexicon.billCharges, lexicon.reductions, lexicon.totalWords, lexicon.ambiguousBrands].allSatisfy { !$0.contains(w) }
        }
    }

    /// Every shop on a saved expense is remembered, also one that was read wrong: "organic cream buying ice cream"
    /// is a sentence, and protecting it would repeat the mistake for good.
    func readsAsName(_ saved: String) -> Bool {
        !saved.lowercased().split(separator: " ").dropFirst().contains { lexicon.buyingVerbs.contains(String($0)) }
    }

    private func brandIndex(_ shops: [String]) -> [String: String] {
        var index: [String: String] = [:]
        for name in ReceiptMeta.knownMerchantCategories.keys.sorted() + knownMerchants + shops + rememberedWords {
            let shown = name.capitalized.trimmingCharacters(in: .whitespaces)
            index[FuzzyMatcher.normalize(name.lowercased())] = shown
            index[FuzzyMatcher.normalize(name.lowercased().replacingOccurrences(of: "&", with: "and"))] = shown
        }
        index["home"] = nil      // "@home" the shop, but "auto 70 home" is a destination
        return index
    }

    /// Every figure was set aside as something else ("room 1200"). Show the likeliest one instead of nothing.
    private func cardForUnclearFigure(_ tokens: [EntryToken], _ elements: [EntryElement], _ reader: SlotReader) -> EntryDraft? {
        let asked = elements.compactMap { e -> EntryQuestion? in if case .question(let q) = e { return q }; return nil }.first
        guard let asked, let n = tokens.compactMap(\.number).filter({ !$0.isSmallWord }).max(by: { $0.value < $1.value }) else { return nil }
        let rest = elements.filter { if case .question = $0 { return false }; return true }
        let segment = EntrySegmenter.Segment(elements: rest + [.number(NumberValue(value: n.value, hasCurrency: n.hasCurrency, doubt: asked.text))], price: rest.count)
        return reader.read(EntrySegmenter.Decoded(segments: [segment], question: nil)).drafts.first
    }

    // MARK: Part of a figure

    /// "780 including 70 packing", "5000 out of 20000", "1600 my half is 800": two figures about one payment.
    /// Keeps the likelier one, offers the other, and always asks.
    private func settlePortions(_ input: [EntryElement]) -> (elements: [EntryElement], question: EntryQuestion?, choices: [Double]) {
        var e = input, question: EntryQuestion?, choices: [Double] = []
        func value(_ i: Int) -> Double? { if case .number(let n) = e[i] { return n.value }; return nil }
        func nextFigure(_ i: Int, within reach: Int) -> Int? { (i + 1..<min(e.count, i + 1 + reach)).first { value($0) != nil } }
        /// "1600 my half is 800": shows the share, offers both.
        func keepShare(before i: Int) {
            guard let at = nextFigure(i - 1, within: 2), let whole = (0..<i).last(where: { value($0) != nil }) else { return }
            choices += [value(whole)!, value(at)!]
            e[whole] = e[at]; e.remove(at: at)
        }
        /// Of two figures, takes out the one nearest `i` when it is the smaller. Returns what is left to pay.
        func cut(near i: Int) -> Double? {
            let figures = e.indices.filter { value($0) != nil }
            guard figures.count == 2, let off = figures.min(by: { abs($0 - i) < abs($1 - i) }), let price = figures.first(where: { $0 != off }),
                  value(off)! < value(price)! else { return nil }
            let left = value(price)! - value(off)!
            for at in [i, off].sorted(by: >) { e.remove(at: at) }
            e.removeAll { if case .word(let w) = $0 { return ["after", "before", "with"].contains(w.lowercased()) }; return false }
            return left
        }
        var i = 0
        while i < e.count {
            switch e[i] {
            case .word(let w) where intents.includes.contains(w.lowercased()):
                guard let at = nextFigure(i, within: 2), let part = value(at), e[..<i].contains(where: { if case .number = $0 { return true }; return false }) else { break }
                var end = at + 1
                while end < e.count, case .word = e[end] { end += 1 }
                question = EntryQuestion(kind: .partOfTotal, text: "Is \(Self.plain(part)) already inside the total?"); choices.append(part)
                e.removeSubrange(i..<end); continue
            case .word("out"), .word("Out"):
                guard i > 0, let at = nextFigure(i, within: 2), let whole = value(at) else { break }
                question = EntryQuestion(kind: .partOfTotal, text: "This payment, or the full \(Self.plain(whole))?"); choices.append(whole)
                e.removeSubrange(i...at); continue
            case .word(let w) where intents.portions.contains(w.lowercased()):
                question = EntryQuestion(kind: .share, text: "Full amount, or your share?")
                e.remove(at: i); keepShare(before: i); continue
            case .question(let q) where q.kind == .share:
                question = q; keepShare(before: i + 1)
            case .question(let q) where q.kind == .reduction:
                if let left = cut(near: i) { question = q; choices.append(left); continue }
            default: break
            }
            i += 1
        }
        return (e, question, choices)
    }

    // MARK: Intent

    private struct Sentence {
        let plainWords: [String], text: String, spent: Bool, currency: Bool
        private(set) var words: Set<String>
        init(_ tokens: [EntryToken], _ intents: IntentWords) {
            plainWords = tokens.filter(\.isWord).map(\.norm)
            words = Set(tokens.map(\.norm))
            text = " " + tokens.map(\.norm).joined(separator: " ") + " "
            // "Spend 1200 for dinner" is "spent" as the phone often hears it. "Should I spend 1200" isn't.
            spent = !words.isDisjoint(with: intents.spent) || plainWords.first == "spend"
            // "…, 200 is for the drinks" goes on with a list; it doesn't state a fact.
            let figures = tokens.indices.filter { tokens[$0].number != nil }
            let listing = figures.dropFirst().filter { $0 + 2 < tokens.count && ["is", "was"].contains(tokens[$0 + 1].norm) && tokens[$0 + 2].norm == "for" }
            if listing.count == tokens.filter({ $0.norm == "is" || $0.norm == "was" }).count { words.subtract(["is", "was"]) }
            currency = tokens.contains { $0.number?.hasCurrency == true }
        }
        func says(_ phrases: [String]) -> Bool { phrases.contains { text.contains(" \($0) ") } }
        func has(_ set: Set<String>) -> Bool { !words.isDisjoint(with: set) }
    }

    /// Never discards: a figure with another meaning comes back as a card that says what it looks like.
    private func readIntent(_ s: Sentence, _ elements: [EntryElement]) -> (ParsedEntry.Intent, String?) {
        let named = elements.filter { if case .account = $0 { return true }; return false }.count
        if s.says(intents.statusPhrases) { return (.nothing, "This looks like a balance, not a spend.") }
        if s.has(intents.moved) || s.has(intents.movedBetween) && (named >= 2 || s.has(intents.ownPots)) { return (.transfer, "This looks like money moved between your own accounts.") }
        let gotBack = s.words.contains("back") && s.has(["got", "gave", "returned", "received"]) && !s.says(["days back", "day back", "weeks back", "week back"])
        if s.has(intents.lending) || s.says(intents.lendingPhrases) || gotBack { return (.lending, "This looks like lending or borrowing.") }
        if s.has(intents.received) || s.says(intents.receivedPhrases) {
            // "received parcel paid 250": something was bought too.
            let boughtToo = s.has(["paid", "spent", "bought"])
            return (boughtToo ? .expense : .moneyIn, boughtToo ? "Money spent, or money received?" : "This looks like money coming in.")
        }
        if s.says(intents.notYetPhrases) || s.words.contains("tomorrow") { return (.expense, "Not paid yet? Log it anyway?") }
        return (.expense, nil)
    }

    /// Saving unseen needs a reason to believe it was spending. A bare "thing amount" is how people log, so it
    /// passes. A plan, a state, money coming in, or a past verb that isn't a way of spending does not.
    private func doubtSpending(_ s: Sentence, _ drafts: [EntryDraft], _ category: CategoryReader) -> String? {
        let ask = "Is this something you spent?"
        if s.has(["meeting", "remind", "reminder", "appointment"]) { return ask }
        for d in drafts where d.amount.value < 10 && !s.currency {
            if !d.items.flatMap({ $0.name.split(separator: " ") }).contains(where: { category.isThing(String($0)) }) { return ask }     // "table for 4"
        }
        if s.spent { return nil }
        if s.has(intents.notSpending) || s.has(intents.income) && !s.has(intents.payees) { return ask }
        // A brand can end in -ed (Jawed Habib).
        let byBrand = drafts.contains { $0.merchant.value != nil && $0.merchant.confidence == .medium }
        for (word, next) in zip(s.plainWords, s.plainWords.dropFirst() + [""]) where !byBrand && word.count > 4 && word.hasSuffix("ed") {
            if !category.isThing(word), !category.isThing(next) { return ask }          // "earned 500", but not "fried rice"
        }
        let unknown = drafts.filter { $0.category.value == nil && $0.merchant.value == nil }
        return !s.currency && unknown.contains { $0.items.flatMap { $0.name.split(separator: " ") }.count > 4 } ? ask : nil
    }

    nonisolated static func plain(_ v: Double) -> String { v == v.rounded() ? String(Int(min(v, 1e15))) : String(format: "%.2f", v) }
}
