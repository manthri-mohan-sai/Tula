import Foundation

/// What an account's search box finds: merchants, notes, categories, items, people and accounts
/// by name, an entry by its amount ("35", "₹1,250"), or a day ("12 dec"). Same as Android's
/// `AccountSearch`.
struct AccountSearch {
    private let needle: String
    private let figure: String
    private let amount: Double?

    init(_ query: String) {
        needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var figure = needle
        for prefix in ["₹", "rs"] where figure.hasPrefix(prefix) { figure.removeFirst(prefix.count) }
        self.figure = figure.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        amount = Double(self.figure).flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
    }

    func matches(_ item: TimelineItem, terms: TermCache) -> Bool {
        needle.isEmpty || isAmount(Self.shownAmount(item)) || isDay(item.date)
            || terms.terms(for: item).contains { FuzzyMatcher.searchContains($0, query: needle) }
    }

    /// Whole rupees find any paise: 35 finds 35.50, but 35.50 finds only itself.
    func isAmount(_ shown: Double) -> Bool {
        guard let amount else { return false }
        if abs(shown - amount) < 0.005 { return true }
        return !figure.contains(".") && (shown + 0.001).rounded(.down) == amount
    }

    /// Only with a letter in it, so a number never matches every date it appears in.
    func isDay(_ date: Date) -> Bool {
        guard needle.count >= 3, needle.contains(where: \.isLetter) else { return false }
        return Self.days.contains { $0.string(from: date).lowercased().contains(needle) }
    }

    /// An update row shows the balance it set, not the size of the correction.
    private static func shownAmount(_ item: TimelineItem) -> Double {
        if case .adjustment(let adjustment) = item { return adjustment.resultingBalance }
        return item.amount
    }

    private static let days: [DateFormatter] = ["d MMM yyyy", "d MMMM yyyy"].map { format in
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return formatter
    }

    /// Each entry's words, worked out the first time it's searched: sorting items into
    /// subcategories is too slow to repeat on every key.
    final class TermCache {
        private var known: [UUID: [String]] = [:]

        func clear() { known = [:] }

        func terms(for item: TimelineItem) -> [String] {
            if let terms = known[item.id] { return terms }
            let terms = AccountSearch.words(item).compactMap { $0?.lowercased() }.filter { !$0.isEmpty }
            known[item.id] = terms
            return terms
        }
    }

    private static func words(_ item: TimelineItem) -> [String?] {
        switch item {
        case .expense(let expense):
            var words: [String?] = [expense.merchant, expense.note, expense.category?.name]
            for line in expense.items {
                words.append(line.name)
                words.append(subcategory(of: line, in: expense))
            }
            return words
        case .transferIn(let transfer):
            return [TransferRow.label(transfer, .incoming), transfer.note, transfer.fromAccount?.name, transfer.toAccount?.name]
        case .transferOut(let transfer):
            return [TransferRow.label(transfer, .outgoing), transfer.note, transfer.fromAccount?.name, transfer.toAccount?.name]
        case .adjustment(let adjustment):
            return [adjustment.note]
        case .debt(let entry):
            return [entry.title(showsPerson: true), entry.debt?.person, entry.note]
        }
    }

    /// An item without a saved subcategory is searched under the one Stats counts it in.
    private static func subcategory(of line: LineItem, in expense: Expense) -> String? {
        if let saved = line.subcategory { return saved }
        guard line.categoryID == nil else { return nil }
        return ItemTaxonomy.classify(line.name, billCategory: expense.category?.name, available: [])?.subcategory
    }
}
