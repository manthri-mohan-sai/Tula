import Foundation

extension EntryParser {
    /// Voice entry with what else was heard, best first: another engine's text, or the recogniser's own second guesses.
    /// The best one is always shown. If another hears different money ("fifteen" / "fifty"), the entry asks and offers
    /// the other reading. A name that only the other got right is taken over.
    func parse(hypotheses: [String], spoken: Bool = false) -> ParsedEntry {
        guard let first = hypotheses.first else { return parse("") }
        let best = hypotheses.dropFirst().reduce(first, withKnownNames)
        var entry = parse(best)
        for text in hypotheses.dropFirst() {
            let other = parse(text).drafts
            guard !other.isEmpty else { continue }
            // It heard part of the same entry, as an engine can lose what came before a pause. That is no disagreement.
            if other.count < entry.drafts.count, other.allSatisfy({ o in entry.drafts.contains { $0.amount.value == o.amount.value } }) { continue }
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
        if spoken { askAboutSwallowedWords(best, &entry) }
        return entry
    }

    /// One engine writes "using SPI" and "from Sugi" where the other, which knows the person's names, has SBI and Swiggy.
    /// Words that differ in the same place are swapped when only the other's are a name Tula knows, never a figure, and
    /// only if they sound alike or follow "using".
    func withKnownNames(_ text: String, from other: String) -> String {
        var mine = text.split(separator: " ").map(String.init)
        let theirs = other.split(separator: " ").map(String.init)
        func bare(_ w: String) -> String { w.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let changes = theirs.map(bare).difference(from: mine.map(bare))
        let gone = Set(changes.removals.compactMap { if case .remove(let i, _, _) = $0 { return i }; return nil })
        let new = Set(changes.insertions.compactMap { if case .insert(let i, _, _) = $0 { return i }; return nil })

        var i = 0, j = 0
        while i < mine.count, j < theirs.count {
            guard gone.contains(i), new.contains(j) else {
                if gone.contains(i) { i += 1 } else if new.contains(j) { j += 1 } else { i += 1; j += 1 }
                continue
            }
            let word = bare(mine[i]), name = bare(theirs[j])
            if !(word + name).contains(where: \.isNumber), !isName(word, at: i, in: mine.map(bare)), !EntryVocabulary.isItem(word),
               isName(name, at: j, in: theirs.map(bare)), soundAlike(word, name) || i > 0 && ["using", "via", "through", "with", "by"].contains(bare(mine[i - 1])) {
                let ending = mine[i].reversed().prefix { $0.isPunctuation }.reversed()
                mine[i] = theirs[j].trimmingCharacters(in: .punctuationCharacters) + String(ending)
            }
            i += 1; j += 1
        }
        return mine.joined(separator: " ")
    }

    /// Part of an account's name, or of a shop Tula knows ("mayur" in "mayur club").
    private func isName(_ word: String, at i: Int, in words: [String]) -> Bool {
        if word == "credit" || word == "debit" || accounts.contains(where: { $0.name.lowercased().split(separator: " ").contains(Substring(word)) }) { return true }
        return (max(0, i - 2)...i).contains { start in
            (i..<min(words.count, start + 3)).contains { end in isKnownShop(words[start...end].joined(separator: " ")) }
        }
    }

    private func soundAlike(_ a: String, _ b: String) -> Bool {
        let a = IndianPhonetics.key(a), b = IndianPhonetics.key(b)
        return min(a.count, b.count) > 1 && a.first == b.first && FuzzyMatcher.editDistance(a, b) < 2
    }

    /// "550 for shoes" is heard as "554 shoes", "220 at Mayur club" as "228 May club": the small word became the last digit.
    private func askAboutSwallowedWords(_ text: String, _ entry: inout ParsedEntry) {
        let tokens = EntryTokenizer(lexicon: lexicon, reference: referenceDate).tokenize(text)
        func isName(_ i: Int) -> Bool {
            guard tokens.indices.contains(i), tokens[i].isWord else { return false }
            let w = tokens[i].norm
            return lexicon.units[w] == nil && ![lexicon.fillers, lexicon.payWith, lexicon.places, lexicon.postpositions, lexicon.dativeWords, lexicon.eachWords,
                                               lexicon.totalWords, lexicon.reductions, ["for", "or", "with", "near"]].contains { $0.contains(w) }
        }
        for i in tokens.indices {
            guard let n = tokens[i].number, !n.hasCurrency, n.value >= 20, isName(i + 1),
                  let d = entry.drafts.firstIndex(where: { $0.amount.value == n.value && $0.amount.question == nil && $0.amountChoices.isEmpty }) else { continue }
            let word: String
            switch n.value.truncatingRemainder(dividingBy: 10) {
            case 4 where !isName(i - 1): word = "for"
            case 8 where isName(i - 1) && !EntryVocabulary.isItem(tokens[i + 1].norm): word = "at"
            default: continue
            }
            let other = n.value - n.value.truncatingRemainder(dividingBy: 10)
            entry.drafts[d].amountChoices = [other]
            entry.drafts[d].amount.confidence = .low
            entry.drafts[d].amount.question = EntryQuestion(kind: .reading, text: "\(Self.plain(n.value)), or \(Self.plain(other)) \(word) \(tokens[i + 1].text)?")
        }
    }
}
