import Foundation

/// Finds the reading of the whole utterance that explains it best: which figures are prices,
/// and where one expense ends and the next begins.
struct EntrySegmenter {
    let lexicon: ParserLexicon

    struct Segment { var elements: [EntryElement]; var price: Int }     // index of its price in `elements`
    struct Decoded { var segments: [Segment]; var question: String? }

    private struct Reading { var score: Double; var segments: [Segment]; var prices: [Double] }

    func decode(_ all: [EntryElement]) -> Decoded {
        let figures = all.indices.filter { if case .number = all[$0] { return true }; return false }
        guard !figures.isEmpty, figures.count <= 24 else { return Decoded(segments: [], question: nil) }

        // A small bare figure right before a noun may be a count ("3 coffees 450").
        let maybeCounts = figures.filter { i in
            guard figures.count > 1, case .number(let n) = all[i], !n.hasCurrency, n.value <= 12, n.value == n.value.rounded(), i + 1 < all.count else { return false }
            switch all[i + 1] { case .word, .number: return true; default: return false }
        }.prefix(6)

        var readings: [Reading] = []
        for mask in 0..<(1 << maybeCounts.count) {
            var elements = all
            for (bit, i) in maybeCounts.enumerated() where mask & (1 << bit) != 0 {
                if case .number(let n) = all[i] { elements[i] = .quantity(n.value, unit: nil) }
            }
            let prices = figures.filter { if case .number = elements[$0] { return true }; return false }
            guard !prices.isEmpty else { continue }
            for nounFirst in [true, false] { readings.append(bestSplit(elements, prices, nounFirst: nounFirst)) }
        }
        readings.sort { $0.score > $1.score }
        let best = readings[0]
        var question: String?
        if let rival = readings.first(where: { $0.prices != best.prices }), best.score - rival.score < 0.75 {
            question = "Which figure is the price?"
        }
        return Decoded(segments: best.segments, question: question)
    }

    /// Dynamic programme over the gaps between prices.
    private func bestSplit(_ e: [EntryElement], _ prices: [Int], nounFirst: Bool) -> Reading {
        var states: [Int: (score: Double, cuts: [Int])] = [0: (0, [])]     // start of next segment → best so far
        for (k, price) in prices.enumerated() {
            let ends = k + 1 < prices.count ? Array((price + 1)...prices[k + 1]) : [e.count]
            var next: [Int: (score: Double, cuts: [Int])] = [:]
            for (start, state) in states.sorted(by: { $0.key < $1.key }) {     // same text, same answer
                for end in ends {
                    let s = state.score + score(e[start..<end], price: price, first: k == 0, nounFirst: nounFirst)
                        + (end == e.count ? 0 : cutScore(e, at: end))
                    if s > next[end]?.score ?? -.infinity { next[end] = (s, state.cuts + [start]) }
                }
            }
            states = next
        }
        let final = states[e.count]!
        let bounds = final.cuts + [e.count]
        let segments = prices.indices.map { k in Segment(elements: Array(e[bounds[k]..<bounds[k + 1]]), price: prices[k] - bounds[k]) }
        let values: [Double] = prices.map { if case .number(let n) = e[$0] { return n.value }; return 0 }
        return Reading(score: final.score, segments: segments, prices: values)
    }

    private func cutScore(_ e: [EntryElement], at i: Int) -> Double {
        if case .partOf = e[i] { return 10 }
        for j in [i, i - 1] { if case .separator(let strong, _) = e[j] { return strong ? 2 : 1.2 } }
        return -0.5
    }

    private func score(_ s: ArraySlice<EntryElement>, price: Int, first: Bool, nounFirst: Bool) -> Double {
        var before = 0, after = 0, looseAfter = 0, total = 0.0
        var hasAccount = false, governed = false, separatorSincePrice = false
        var lastWasMarker = false, sawContent = false
        // ₹3 for "3 coffees" is far less likely than three of them, more so when it leads its noun.
        if case .number(let n) = s[price], !n.hasCurrency, n.value == n.value.rounded(), n.value < 10, price + 1 < s.endIndex, case .word = s[price + 1] {
            if nouns(s[..<price]) == 0 { total -= 2 } else if n.value < 5 { total -= 2 }
        }
        for i in s.indices {
            var marker = false
            switch s[i] {
            case .word, .brand:
                if i < price { before += 1 } else {
                    after += 1
                    if !governed { looseAfter += 1 }
                    if separatorSincePrice, before > 0 { total -= 1 }
                }
                sawContent = true
            case .marker(let m):
                marker = true
                if i == s.startIndex, !first { total -= m == "for" || m == "on" ? 1.5 : 2 }
                if i > price { governed = true }
            case .partOf: if i > s.startIndex { total -= 10 }
            case .account: hasAccount = true
                if separatorSincePrice { total -= 1 }
            case .separator:
                if i > price { separatorSincePrice = true; governed = false }
                // "SBI and 40 cash", "butter and 300 for petrol": the comma cuts the noun off its price.
                else if sawContent || hasAccount { total -= hasLaterContent(s, price) ? 2 : (hasAccount && !sawContent ? 2 : 0) }
            case .quantity(let value, let unit):
                // "2 kg onions 60", not "60 2 kg": a count leads its own item.
                if i + 1 < s.endIndex, case .word = s[i + 1] { total += 0.5 } else if unit == nil { total -= 0.5 }
                if i > price, before > 0 { total -= 2 }
                // Three pens for ₹2 is not a count anyone would log.
                if unit == nil, case .number(let n) = s[price], n.value < 5 * value { total -= 1.5 }
                // "soap 10 shampoo 60": right after a noun, 10 is its price. "2 idli 1 vada 60" is still two counts.
                if value >= 5, unit == nil, i > s.startIndex, case .word = s[i - 1] { total -= 1.5 }
            case .total: total += i < price ? 1 : -1
                // "total 300 idli 120": what follows the total's figure is the breakdown.
                if i < price, price + 1 < s.endIndex, case .word = s[price + 1] { total -= 2 }
            default: break
            }
            lastWasMarker = marker
        }
        if lastWasMarker { total -= 3 }
        // "total 300" is complete without a noun.
        let isTotal = s[..<price].contains { if case .total = $0 { return true }; return false }
        if before == 0, after == 0, !isTotal { total -= hasAccount ? 1 : 3 }
        if before > 0, looseAfter > 0 { total -= 2 }
        if nounFirst ? before > 0 : after > 0 { total += 1 }
        return total
    }

    private func nouns(_ s: ArraySlice<EntryElement>) -> Int {
        s.filter { switch $0 { case .word, .brand: return true; default: return false } }.count
    }

    private func hasLaterContent(_ s: ArraySlice<EntryElement>, _ price: Int) -> Bool {
        // "at Burger King" after the price is the shop, not another thing bought.
        // "300 for petrol" is another thing bought.
        s[price...].prefix { if case .marker(let m) = $0 { return m == "for" }; return true }
            .contains { switch $0 { case .word, .brand: return true; default: return false } }
    }
}
