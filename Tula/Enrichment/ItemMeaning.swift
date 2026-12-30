import Foundation

/// The offline half of the engine: what is known for certain about an item, never a guess from part of its name.
/// "Sugar" is known. "Sugar medicines" is not in any list, so it is unknown, not half sugar.
struct ItemMeaning {
    let categories: [Category]
    let rules: [MerchantRule]
    /// Item → the category the person picked, keyed by `CategoryReader.rememberedKey`.
    let remembered: [String: Category]

    enum Verdict {
        case settled(Category)
        /// All known, but they belong to different categories and none covers most of the bill.
        case mixed([Category])
        /// These need AI or the person.
        case unknown
    }

    func verdict(items: [ItemDraft], shop: String?) -> Verdict {
        if let shop, let own = shopRule(shop, userOnly: true) { return .settled(own) }
        guard !items.isEmpty else { return shop.flatMap(category(ofShop:)).map(Verdict.settled) ?? .unknown }
        let known = items.map { category(of: $0.name) }
        guard !known.contains(where: { $0 == nil }) else { return .unknown }

        let found = known.compactMap { $0 }
        let priced = items.allSatisfy { $0.linePrice != nil }
        var totals: [(category: Category, weight: Double)] = []
        for (item, category) in zip(items, found) {
            let weight = priced ? item.linePrice! : 1
            if let i = totals.firstIndex(where: { $0.category === category }) { totals[i].weight += weight } else { totals.append((category, weight)) }
        }
        let top = totals.map(\.weight).max() ?? 0, leaders = totals.filter { $0.weight == top }
        return leaders.count == 1 ? .settled(leaders[0].category) : .mixed(totals.map(\.category))
    }

    /// The person's own answer, then the whole name in a shipped list.
    func category(of item: String) -> Category? {
        let key = CategoryReader.rememberedKey(item)
        guard !key.isEmpty else { return nil }
        if let own = remembered[key] { return own }
        if let named = categories.first(where: { CategoryReader.rememberedKey($0.name) == key }) { return named }
        if !key.contains(" "), let c = CategoryClassifier.classify(key, into: categories) { return c }
        guard let names = Self.listed[key], names.count == 1 else { return nil }
        return categories.first { $0.name == names.first }
    }

    func category(ofShop shop: String) -> Category? {
        if let learned = UserLearningEngine.preferredCategory(for: shop), let c = categories.first(where: { $0.name.lowercased() == learned.lowercased() }) { return c }
        return shopRule(shop, userOnly: false)
    }

    private func shopRule(_ shop: String, userOnly: Bool) -> Category? {
        CategoryReader(categories: categories, rules: rules).byRule(shop.lowercased(), userOnly: userOnly)
    }

    private static let listed: [String: Set<String>] = {
        var found: [String: Set<String>] = [:]
        for entry in ItemTaxonomy.table { for name in entry.subcategories.flatMap(\.keywords) { found[CategoryReader.rememberedKey(name), default: []].insert(entry.category) } }
        return found
    }()
}
