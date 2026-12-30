import Foundation

/// A spoken entry that was probably misheard, and the checks a corrected sentence must pass before it replaces one.
/// Whoever wrote the correction (a remembered fix, or AI) can change words only: any other figure, amount, day or
/// account, and it is thrown away.
extension ExpenseInterpreter {
    /// Longer than this is not one spoken entry. The server refuses it too.
    static let longestRepair = 300

    /// Things on the cards that nobody sells and no rule knows: "6 aches", "2 mango lazy".
    func unknownItems(in reading: ExpenseReading) -> [String] {
        let known = CategoryReader(categories: categories.filter { !$0.isArchived }, rules: merchantRules, remembered: rememberedItems)
        return reading.drafts.flatMap(\.items).map { $0.name.lowercased() }.filter { !known.knows($0) && known.remembered[CategoryReader.rememberedKey($0)] == nil }
    }

    /// The reading of `text` if it can stand in for `original`, else nil.
    func repaired(_ text: String, for heard: String, _ original: ExpenseReading) -> ExpenseReading? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= Self.longestRepair, text.lowercased() != heard.lowercased(),
              figures(in: text) == figures(in: heard), keepsMostWords(text, of: heard) else { return nil }

        var new = read(text)
        guard new.drafts.count == original.drafts.count, new.alternative.count == original.alternative.count,
              new.question == nil || original.question != nil,
              unknownItems(in: new).count < unknownItems(in: original).count else { return nil }
        let same = zip(new.drafts, original.drafts).allSatisfy { a, b in
            a.amount == b.amount && a.date == b.date && a.account?.id == b.account?.id
        }
        guard same else { return nil }
        // The entry keeps what was really heard.
        for i in new.drafts.indices { new.drafts[i].rawInput = heard }
        for i in new.alternative.indices { new.alternative[i].rawInput = heard }
        return new
    }

    /// Every figure said, also one stuck inside a word ("6aches"), in any order.
    private func figures(in text: String) -> [Double] {
        EntryTokenizer(lexicon: .standard, reference: referenceDate).tokenize(text).flatMap { token -> [Double] in
            if let n = token.number { return [n.value] }
            return token.text.split { !$0.isNumber }.compactMap { Double($0) }
        }.sorted()
    }

    /// A correction swaps a word or two. More than that is a new sentence.
    private func keepsMostWords(_ text: String, of heard: String) -> Bool {
        let old = EntryRepairMemory.words(heard), new = EntryRepairMemory.words(text)
        let kept = old.filter(Set(new).contains).count
        return kept * 2 >= old.count && abs(new.count - old.count) <= 2
    }
}

/// Fixes the person has saved, and odd words that turned out to be right, so neither is paid for twice.
/// Stays on this phone.
struct EntryRepairMemory {
    var defaults: UserDefaults = .standard

    private static let fixesKey = "entryRepair.fixes", fineKey = "entryRepair.fine"
    private static let limit = 200

    /// "6x" is two words: the figure and what follows it.
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: #"(\d)(\p{L})"#, with: "$1 $2", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber && $0 != "." }.map(String.init)
    }

    /// Remembers the one stretch of words that differs: "aches" → "eggs".
    func learn(heard: String, fixed: String) {
        var old = Self.words(heard)[...], new = Self.words(fixed)[...]
        while let a = old.first, a == new.first { old.removeFirst(); new.removeFirst() }
        while let a = old.last, a == new.last { old.removeLast(); new.removeLast() }
        // A figure or a short word is too common to swap everywhere.
        let from = old.joined(separator: " "), to = new.joined(separator: " ")
        guard (1...2).contains(old.count), (1...3).contains(new.count), from.count > 2, !(from + to).contains(where: \.isNumber) else { return }
        var fixes = defaults.dictionary(forKey: Self.fixesKey) as? [String: String] ?? [:]
        if fixes.count >= Self.limit, fixes[from] == nil, let old = fixes.keys.sorted().first { fixes[old] = nil }
        fixes[from] = to
        defaults.set(fixes, forKey: Self.fixesKey)
    }

    /// The sentence with every remembered fix applied, or nil when none fits.
    func fix(_ heard: String) -> String? {
        let fixes = defaults.dictionary(forKey: Self.fixesKey) as? [String: String] ?? [:]
        guard !fixes.isEmpty else { return nil }
        let said = " " + Self.words(heard).joined(separator: " ") + " "
        let fixed = fixes.reduce(said) { $0.replacingOccurrences(of: " \($1.key) ", with: " \($1.value) ") }
        return fixed == said ? nil : fixed.trimmingCharacters(in: .whitespaces)
    }

    func isFine(_ item: String) -> Bool { (defaults.stringArray(forKey: Self.fineKey) ?? []).contains(item) }

    /// These were heard right after all: don't ask about them again.
    func markFine(_ items: [String]) {
        let all = (defaults.stringArray(forKey: Self.fineKey) ?? []).filter { !items.contains($0) } + items
        defaults.set(Array(all.suffix(Self.limit)), forKey: Self.fineKey)
    }
}
