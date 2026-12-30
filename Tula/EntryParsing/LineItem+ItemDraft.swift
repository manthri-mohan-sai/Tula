import Foundation

extension ItemDraft {
    /// Weights and volumes read as part of the name, as receipts print them ("Onion 2 kg"). `LineItem.quantity` is a
    /// whole number, and half a kilo is not.
    var isMeasured: Bool {
        guard let quantity else { return false }
        return ["kg", "g", "mg", "l", "ml"].contains(unit ?? "") || quantity != quantity.rounded() || quantity < 1
    }

    var title: String {
        guard let quantity, isMeasured else { return name.capitalized }
        return [name.capitalized, EntryParser.plain(quantity), unit].compactMap { $0 }.joined(separator: " ")
    }

    var count: Int { isMeasured ? 1 : Int(min(quantity ?? 1, 10_000)) }
}

extension LineItem {
    convenience init(_ item: ItemDraft) {
        self.init(name: item.title, price: item.linePrice, quantity: item.count)
    }
}
