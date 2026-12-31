import Foundation

/// Every figure that was said has to have a job in what is saved. Checked after the reading and without its help, so a
/// phrase nobody thought of ends in a question instead of money that went missing.
struct FigureLedger {
    let drafts: [EntryDraft]
    let units: [String: String]
    let accountDigits: Set<String>

    /// The figures with no job, as they were said.
    func unexplained(_ tokens: [EntryToken]) -> [String] {
        // Each amount or count explains one figure: of "coffee 40 tea 40", one 40 can't stand for both.
        var amounts = drafts.flatMap { d -> [Double] in
            let prices = d.items.compactMap(\.linePrice).filter { d.items.count > 1 || !same($0, d.amount.value) }
            // "650 of which 350 and 300" on a bill with more: the 650 counts only if it really was added in.
            let added = d.addends.count > 1 && same(d.addends.reduce(0, +), d.amount.value) ? d.addends.filter { a in !prices.contains { same($0, a) } } : []
            return [d.amount.value] + prices + added
        }
        var counts = drafts.flatMap { $0.items.compactMap(\.quantity) }
        let measured = tokens.indices.filter { isMeasure(tokens, $0) }.compactMap { tokens[$0].number?.value }
        let times = counts + measured, prices = amounts, names = Set(drafts.flatMap(namedWords))
        let total = drafts.reduce(0) { $0 + $1.amount.value }

        func take(_ value: Double, from list: inout [Double]) -> Bool {
            guard let i = list.firstIndex(where: { same($0, value) }) else { return false }
            list.remove(at: i); return true
        }
        return tokens.indices.compactMap { i in
            guard let value = tokens[i].number?.value else { return nil }
            let explained = isMeasure(tokens, i)                                                // "28 days", "15 km"
                || take(value, from: &amounts) || take(value, from: &counts)
                || times.contains { n in prices.contains { same(n * value, $0) } }              // "3 coffees 150 each"
                || accountDigits.contains(tokens[i].text)
                || same(value, total)                                                           // "milk 60 bread 40 total 100"
                || tokens[i].norm.split(separator: " ").allSatisfy { names.contains(String($0)) } // "iPhone 15", "Cafe 1980"
            return explained ? nil : tokens[i].text
        }
    }

    private func isMeasure(_ tokens: [EntryToken], _ i: Int) -> Bool {
        guard tokens[i].number?.hasCurrency == false, i + 1 < tokens.count, let unit = units[tokens[i + 1].norm] else { return false }
        return EntryDraft.measures.contains(unit)
    }

    private func namedWords(_ d: EntryDraft) -> [String] {
        (d.items.map(\.name) + [d.merchant.value, d.note].compactMap { $0 })
            .flatMap { $0.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }
    }

    private func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.005 }
}
