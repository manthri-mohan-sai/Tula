import Foundation
import SwiftData

extension ItemRules {
    /// A category picked on a typed or voice card, kept for the next time. Only when it says something about the item:
    /// with several items it is about the mix, and with a shop `UserLearningEngine` learns it for the shop.
    static func learn(from draft: ExpenseDraft, in context: ModelContext) {
        // Sorted by hand in the items sheet.
        for item in draft.items where item.isPlaced {
            remember(item.name, category: item.categoryID ?? draft.category?.id, subcategory: item.subcategory, in: context)
        }
        guard draft.categoryPicked, let category = draft.category, draft.items.count == 1, draft.merchant?.isEmpty != false else { return }
        let name = draft.items[0].name, id = StableID.itemRule(ItemTaxonomy.key(name))
        var descriptor = FetchDescriptor<ItemRule>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        // Already there, perhaps with a subcategory chosen on a receipt.
        if (try? context.fetch(descriptor).first)?.categoryID == category.id { return }
        let sorted = ItemTaxonomy.classify(name, billCategory: category.name, available: [])
        let subcategory = sorted.map(\.subcategory).flatMap { category.subcategoryNames.contains($0) ? $0 : nil }
        remember(name, category: category.id, subcategory: subcategory, in: context)
    }
}
