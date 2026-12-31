import Foundation

/// Category for what was bought, then for where. Also answers "is this word something people buy?".
struct CategoryReader {
    let categories: [Category]
    let rules: [MerchantRule]
    /// Item → the category the person once picked for it, keyed by `rememberedKey`.
    var remembered: [String: Category] = [:]

    /// "Butter Chicken" and "butter chickens" are the same item.
    static func rememberedKey(_ name: String) -> String { ItemTaxonomy.words(name).map(ItemTaxonomy.singular).joined(separator: " ") }

    func isThing(_ word: String) -> Bool { EntryVocabulary.isItem(word) || CategoryClassifier.classify(word, into: categories) != nil }

    /// Something people buy, by the shipped lists or the person's own categories and rules.
    func knows(_ name: String) -> Bool {
        name.split(separator: " ").contains { EntryVocabulary.isItem(String($0)) } || CategoryClassifier.classify(name, into: categories) != nil || byRule(name) != nil
    }

    /// The category, and the others it could be. More than one choice means the words disagree, so the card offers them.
    func read(items: [String], shop: String?) -> (field: ParsedField<Category?>, choices: [Category]) {
        let sure = field(items: items, shop: shop)
        guard let picked = sure.value, sure.confidence < .high || shop == nil else { return (sure, []) }
        var choices = [picked]
        func offer(_ c: Category?) { if let c, !choices.contains(where: { $0 === c }) { choices.append(c) } }
        if let shop {
            if sure.confidence == .low { offer(of(shop: shop)) }
        } else {
            items.forEach { offer(remembered[Self.rememberedKey($0)] ?? of(items: [$0])) }
            if items.count == 1, picked.name == "Groceries", remembered[Self.rememberedKey(items[0])] == nil, EntryVocabulary.mayBeDish(items[0]) {
                offer(categories.first { $0.name == "Food" })
            }
        }
        guard choices.count > 1 else { return (sure, []) }
        return (ParsedField(value: picked, confidence: .low), Array(choices.prefix(3)))
    }

    func field(items: [String], shop: String?) -> ParsedField<Category?> {
        // A rule the person made for this shop beats every shipped list.
        if let shop, let own = byRule(shop.lowercased(), userOnly: true) { return ParsedField(value: own, confidence: .high) }
        let known = items.map { remembered[Self.rememberedKey($0)] }
        if let first = known.first, let c = first, known.allSatisfy({ $0 === c }) { return ParsedField(value: c, confidence: .high) }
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
        // One vote per item. No votes, or a draw, and the words are weighed together as before.
        let votes = Dictionary(grouping: items.compactMap(EntryVocabulary.category(ofCompound:)), by: \.self).mapValues(\.count)
        if let most = votes.max(by: { $0.value < $1.value }), votes.values.filter({ $0 == most.value }).count == 1,
           most.value * 2 > items.count, let c = categories.first(where: { $0.name == most.key }) { return c }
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
        + ["groceries", "grocery", "food", "lunch", "dinner", "breakfast", "snacks", "rent", "starters", "tiffin", "kachori", "haircut", "dawai", "khana", "nashta", "coke",
           "doodh", "sabzi", "paalu", "paal", "perugu", "thayir", "kuragayalu", "kooragayalu", "kaikari", "neellu", "thanni", "biyyam", "arisi", "gudlu", "muttai", "sarukulu",
           "bhojanam", "sapadu", "saapadu", "mandulu", "marundhu"])
    static let groceries: Set<String> = Set((ItemTaxonomy.table.first { $0.category == "Groceries" }?.subcategories ?? []).flatMap(\.keywords))
    static func isItem(_ word: String) -> Bool {
        let w = word.lowercased()
        return items.contains(w) || items.contains(ItemTaxonomy.singular(w)) || items.contains(w + "s")
    }

    /// Said with a medicine, these are what it is for: "sugar tablets" are not Groceries.
    static let ailments: Set<String> = ["bp", "sugar", "diabetes", "diabetic", "thyroid", "pressure", "blood", "heart", "fever", "cold", "cough", "gas", "acidity",
                                        "asthma", "allergy", "cholesterol", "headache", "pain", "skin", "eye", "ear"]
    static let medical: Set<String> = ["medicine", "tablet", "capsule", "syrup", "drop", "ointment", "injection", "test", "checkup", "strip", "scan"]
    static func isMedical(_ word: String) -> Bool { medical.contains(ItemTaxonomy.singular(word.lowercased())) }

    /// "egg tray", "ac service": these say how it came or what was done, not what it is.
    private static let vagueHeads: Set<String> = ["tray", "bottle", "container", "glass", "jar", "plate", "basket", "bucket", "mug",
                                                  "service", "repair", "servicing", "show", "event", "entry", "ticket", "room", "class", "game", "mobile", "charging",
                                                  "test", "scan", "top", "combo", "drop", "strip"]
    /// Every one-word thing that belongs to a single category.
    private static let heads: [String: String] = {
        var found: [String: Set<String>] = [:]
        for entry in ItemTaxonomy.table { for word in entry.subcategories.flatMap(\.keywords) where !word.contains(" ") { found[ItemTaxonomy.singular(word), default: []].insert(entry.category) } }
        return found.compactMapValues { $0.count == 1 ? $0.first : nil }.filter { !vagueHeads.contains($0.key) }
    }()

    /// The last word of a compound says what it is, the ones before it which kind: a rice cooker is a cooker.
    static func category(ofCompound name: String) -> String? {
        let words = ItemTaxonomy.words(name).map(ItemTaxonomy.singular)
        guard words.count > 1, let head = words.last else { return nil }
        if isMedical(head), words.dropLast().contains(where: ailments.contains) { return "Health" }
        // A rice bag is rice. A school bag is a bag.
        if head == "bag", words.dropLast().contains(where: isGrocery) { return nil }
        // "Ginger tea" is a cup of it. A pack is "tea powder".
        if ["tea", "coffee", "juice"].contains(head) { return "Food" }
        return heads[head]
    }

    private static let phrases = Set(ItemTaxonomy.table.flatMap { $0.subcategories.flatMap(\.keywords) }.filter { $0.contains(" ") })
    private static let dishHeads = Set((ItemTaxonomy.table.first { $0.category == "Food" }?.subcategories ?? []).flatMap(\.keywords).map(ItemTaxonomy.singular)).intersection(groceries)
    /// "butter chicken" could be a dish or the ingredients. "Toor dal" is listed, so it is known.
    static func mayBeDish(_ name: String) -> Bool {
        let words = ItemTaxonomy.words(name)
        guard words.count > 1, !phrases.contains(words.joined(separator: " ")), let head = words.last else { return false }
        return dishHeads.contains(ItemTaxonomy.singular(head))
    }

    static func isGrocery(_ w: String) -> Bool { groceries.contains(w) || groceries.contains(ItemTaxonomy.singular(w)) }
}
