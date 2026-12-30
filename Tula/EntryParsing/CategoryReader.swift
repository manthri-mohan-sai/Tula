import Foundation

/// Category for what was bought, then for where. Also answers "is this word something people buy?".
struct CategoryReader {
    let categories: [Category]
    let rules: [MerchantRule]

    func isThing(_ word: String) -> Bool { EntryVocabulary.isItem(word) || CategoryClassifier.classify(word, into: categories) != nil }

    /// Something people buy, by the shipped lists or the person's own categories and rules.
    func knows(_ name: String) -> Bool {
        name.split(separator: " ").contains { EntryVocabulary.isItem(String($0)) } || CategoryClassifier.classify(name, into: categories) != nil || byRule(name) != nil
    }

    func field(items: [String], shop: String?) -> ParsedField<Category?> {
        // A rule the person made for this shop beats every shipped list.
        if let shop, let own = byRule(shop.lowercased(), userOnly: true) { return ParsedField(value: own, confidence: .high) }
        if let c = of(items: items) {
            let shopSays = shop.flatMap(of(shop:))
            return ParsedField(value: c, confidence: shopSays == nil || shopSays === c ? .high : .low)
        }
        if let c = shop.flatMap(of(shop:)) { return ParsedField(value: c, confidence: .medium) }
        return ParsedField(value: nil, confidence: .low)
    }

    private static let phrases: [(phrase: String, category: String)] = ItemTaxonomy.table
        .flatMap { entry in entry.subcategories.flatMap(\.keywords).filter { $0.contains(" ") }.map { ($0, entry.category) } }
        .sorted { $0.0.count > $1.0.count }

    func of(items: [String]) -> Category? {
        guard !items.isEmpty else { return nil }
        let text = items.joined(separator: " ").lowercased()
        let words = Set(text.split(separator: " ").map { ItemTaxonomy.singular(String($0)) })
        // The person's own category names beat every lexicon ("400 groceries", "rent").
        if let named = categories.first(where: { c in
            let name = c.name.lowercased().replacingOccurrences(of: "&", with: "and")
            return text.contains(name) || !name.contains(" ") && words.contains(ItemTaxonomy.singular(name))
        }) { return named }
        // A dish named in full ("fish and chips") says more than the groceries in its name.
        if let dish = Self.phrases.first(where: { text.contains($0.phrase) }),
           let c = categories.first(where: { $0.name == dish.category }) { return c }
        if let c = CategoryClassifier.classify(text, into: categories) { return c }
        if let c = byRule(text) { return c }
        if let placed = ItemTaxonomy.classify(text, billCategory: nil, available: categories.map(\.name)),
           let c = categories.first(where: { $0.name == placed.category }) { return c }
        return CategoryHint.matchCategory(text: text, categories: categories.map { ($0, $0.iconKey) })
    }

    func of(shop: String) -> Category? {
        if let learned = UserLearningEngine.preferredCategory(for: shop), let c = categories.first(where: { $0.name.lowercased() == learned.lowercased() }) { return c }
        return byRule(shop.lowercased()) ?? CategoryClassifier.classify(shop, into: categories)
    }

    /// Whole words only: as a substring, the "ola" rule files granola and chocolate under Transport.
    func byRule(_ text: String, userOnly: Bool = false) -> Category? {
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let joined = " " + words.joined(separator: " ") + " ", solid = words.joined()
        let ordered = rules.filter(\.isUserDefined) + (userOnly ? [] : rules.filter { !$0.isUserDefined }.sorted { $0.pattern.count > $1.pattern.count })
        return ordered.first { r in
            joined.contains(" \(r.pattern) ") || FuzzyMatcher.normalize(r.pattern) == solid
        }?.category
    }
}

/// Word sets derived from the shipped item taxonomy.
enum EntryVocabulary {
    static let items: Set<String> = Set(ItemTaxonomy.table.flatMap { $0.subcategories.flatMap(\.keywords) }.filter { !$0.contains(" ") }
        + ["groceries", "grocery", "food", "lunch", "dinner", "breakfast", "snacks", "rent", "starters", "tiffin", "kachori", "haircut", "dawai", "khana", "nashta", "coke"])
    static let groceries: Set<String> = Set((ItemTaxonomy.table.first { $0.category == "Groceries" }?.subcategories ?? []).flatMap(\.keywords))
    static func isItem(_ word: String) -> Bool {
        let w = word.lowercased()
        return items.contains(w) || items.contains(ItemTaxonomy.singular(w)) || items.contains(w + "s")
    }
    static func isGrocery(_ w: String) -> Bool { groceries.contains(w) || groceries.contains(ItemTaxonomy.singular(w)) }
}
