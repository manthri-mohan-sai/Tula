extension EntryParser {
    /// Voice entry with the recogniser's alternatives, best first. The best one is always shown. If another hears
    /// different money ("fifteen" / "fifty"), the entry asks and offers the other reading.
    func parse(hypotheses: [String]) -> ParsedEntry {
        guard let best = hypotheses.first else { return parse("") }
        var entry = parse(best)
        for text in hypotheses.dropFirst() {
            let other = parse(text).drafts
            guard !other.isEmpty else { continue }
            // "milk 60 bread 40" against "milk 6240": not one figure in doubt but the whole reading.
            guard other.count == entry.drafts.count else {
                entry.note = entry.note ?? "I may have misheard. Is this right?"
                if entry.alternative.isEmpty { entry.alternative = other }
                continue
            }
            for i in entry.drafts.indices {
                let value = other[i].amount.value, shown = entry.drafts[i].amount.value
                guard value != shown, !entry.drafts[i].amountChoices.contains(value) else { continue }
                entry.drafts[i].amountChoices.append(value)
                entry.drafts[i].amount.confidence = .low
                entry.drafts[i].amount.question = entry.drafts[i].amount.question ?? EntryQuestion(kind: .reading, text: "\(Self.plain(shown)) or \(Self.plain(value))?")
            }
        }
        return entry
    }
}
