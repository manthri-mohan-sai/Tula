import Foundation

struct NumberValue: Equatable {
    var value: Double
    var hasCurrency = false
    /// Written as a word, or with an x: "two dosas" and "6x bread" are counts, never ₹2 or ₹6.
    var isSmallWord = false
    /// What to ask when the figure could be read another way ("1 20", "350,400"). Nil when certain.
    var doubt: String? = nil
    /// Other amounts it might be, best first ("600 less 100 off": 500, or 600).
    var choices: [Double] = []
}

/// When something happened, as said. A day without `question` is certain.
struct SpokenWhen: Equatable {
    var day: Date?
    var minuteOfDay: Int?
    var question: String? = nil
}

/// `text` is always the source text, so every figure typed or spoken can be found again in some token.
struct EntryToken: Equatable {
    enum Kind: Equatable { case word, number(NumberValue), separator(strong: Bool), when(SpokenWhen), symbol }
    var text: String
    var kind: Kind
    var norm: String { text.lowercased() }
    var number: NumberValue? { if case .number(let n) = kind { return n }; return nil }
    var when: SpokenWhen? { if case .when(let w) = kind { return w }; return nil }
    var isSeparator: Bool { if case .separator = kind { return true }; return false }
    var isWord: Bool { kind == .word }
}

/// Text to typed tokens. Names first, then dates, then numbers: once a figure belongs to a name or a date it cannot
/// be read again as money. Corrections come last because they need whole figures.
struct EntryTokenizer {
    let lexicon: ParserLexicon
    let reference: Date
    private let fixedNames: [[String]]

    init(lexicon: ParserLexicon, extraNames: [String] = [], reference: Date) {
        self.lexicon = lexicon
        self.reference = reference
        fixedNames = Self.split(lexicon.fixedNames + extraNames.map { $0.lowercased().replacingOccurrences(of: "&", with: "and") })
    }

    private static func split(_ names: [String]) -> [[String]] {
        names.map { $0.split(separator: " ").map(String.init) }.filter { $0.count > 1 || $0.first?.contains("/") == true }.sorted { $0.count > $1.count }
    }

    func tokenize(_ text: String) -> [EntryToken] {
        let numbers = NumberReader(lexicon: lexicon)
        let dates = DateReader(lexicon: lexicon, numbers: numbers, reference: reference)
        let raw = joinNames(readCounts(scan(Self.joinSpelledLetters(in: text))))
        return applyCorrections(numbers.fold(dates.fold(raw)))
    }

    // MARK: Scan

    private static let pattern = try! NSRegularExpression(pattern:
        #"\d{4}-\d{2}-\d{2}(?!\d)|\d{1,2}[/-]\d{1,2}(?:[/-]\d{2,4})?(?![\d/-])"# +           // 25/12
        #"|\d{1,2}:\d{2}|\d{1,2}\.\d{2}(?=\s?[ap]\.?m\b)"# +                                 // 5:30, 5.30 pm
        #"|\d[\d,]*\d(?:\.\d+)?|\d+(?:\.\d+)?"# +                                            // 1,25,000.50
        #"|[\p{L}\p{M}][\p{L}\p{M}\p{N}+]*(?:['’.\-][\p{L}\p{N}]+)*|[₹%@/&+,;.\n!?]"#,
        options: [.caseInsensitive])

    private func scan(_ text: String) -> [EntryToken] {
        // "Rs500" is a currency word and a figure, not a name.
        let text = text.replacingOccurrences(of: #"(?i)\b(rs|inr)\.?(?=\d)"#, with: "$1 ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?<=\p{L})['’]ll\b"#, with: " will", options: .regularExpression)
        let ns = text as NSString
        var out: [EntryToken] = []
        var lastEnd = -1
        for m in Self.pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let s = ns.substring(with: m.range).replacingOccurrences(of: "’", with: "'")
            let glued = m.range.location == lastEnd
            lastEnd = m.range.location + m.range.length
            guard let first = s.first else { continue }
            if first.isLetter {
                if glued, let last = out.last, last.number != nil || last.kind == .symbol, last.text.last?.isNumber == true { attach(s, to: &out); continue }
                let low = s.lowercased()
                // "ninety-five" is a figure said in words.
                let parts = s.split(separator: "-").map(String.init)
                if parts.count == 2, isEnglishTens(parts[0].lowercased()), lexicon.englishUnits.contains(parts[1].lowercased()) {
                    out += parts.map { EntryToken(text: $0, kind: .word) }
                    continue
                }
                if lexicon.strongSeparators.contains(low) { out.append(EntryToken(text: s, kind: .separator(strong: true))) }
                else if lexicon.softSeparators.contains(low) { out.append(EntryToken(text: s, kind: .separator(strong: false))) }
                else { out.append(EntryToken(text: s, kind: .word)) }
            } else if first.isNumber {
                if s.contains(":") || s.dropFirst().contains("/") || s.contains("-") { out.append(EntryToken(text: s, kind: .symbol)); continue }
                out += figures(s)
            } else if ",;+\n!?".contains(s) { out.append(EntryToken(text: s, kind: .separator(strong: true))) }
            else if s == "." {
                // The dot of "Rs." is not the end of a sentence.
                if lexicon.currency.contains(out.last?.norm ?? "") || lastEnd >= ns.length { continue }
                out.append(EntryToken(text: s, kind: .separator(strong: true)))
            }
            else if s == "&" { out.append(EntryToken(text: "and", kind: .separator(strong: false))) }
            else { out.append(EntryToken(text: s, kind: .symbol)) }
        }
        return out
    }

    /// Letters right after a figure: a known suffix ("5k", "2kg", "25th", "5pm") or part of a name ("7up", "2BHK", "27B").
    private func attach(_ s: String, to out: inout [EntryToken]) {
        let low = s.lowercased(), last = out[out.count - 1]
        if ["st", "nd", "rd", "th"].contains(low) { out[out.count - 1] = EntryToken(text: last.text + s, kind: .symbol); return }
        let known = lexicon.units[low] != nil || lexicon.currency.contains(low) || lexicon.scaleLetters[low] != nil
            || lexicon.scales[low] != nil || ["am", "pm"].contains(low) || lexicon.months.contains { $0 == low || $0.prefix(3) == low }
        // "6eggs" is a count and a thing. "3roses" is split too, and joinNames puts it back together.
        let isThing = last.number != nil && (low.count > 2 && EntryVocabulary.isItem(low) || low == lexicon.timesSign)
        if known || isThing { out.append(EntryToken(text: s, kind: .word)) } else { out[out.count - 1] = EntryToken(text: last.text + s, kind: .word) }
    }

    /// "1,25,000" is one figure; "60,40" is two.
    private func figures(_ s: String) -> [EntryToken] {
        func token(_ source: String, doubt: String? = nil) -> EntryToken {
            EntryToken(text: source, kind: .number(NumberValue(value: Double(source.replacingOccurrences(of: ",", with: "")) ?? 0, doubt: doubt)))
        }
        func matches(_ p: String) -> Bool { s.range(of: p, options: .regularExpression) != nil }
        if !s.contains(",") || matches(#"^\d{1,2}(,\d{2})*,\d{3}(\.\d+)?$"#) || matches(#"^\d{1,2}(,\d{3})+(\.\d+)?$"#) { return [token(s)] }
        // Indian grouping never has three digits before a lone comma.
        if matches(#"^\d{3}(,\d{3})+(\.\d+)?$"#) { return [token(s, doubt: "\(s): one amount or two?")] }
        return Array(s.split(separator: ",").flatMap { [token(String($0)), EntryToken(text: ",", kind: .separator(strong: true))] }.dropLast())
    }

    // MARK: Counts

    /// "6x bread" is six breads. With nothing bought after it, "6x" stays as it was said: it could be anything.
    private func readCounts(_ tokens: [EntryToken]) -> [EntryToken] {
        var out: [EntryToken] = [], tokens = tokens, i = -1
        while i + 1 < tokens.count {
            i += 1
            let t = tokens[i]
            guard t.isWord, t.norm == lexicon.timesSign, let last = out.last else { out.append(t); continue }
            // "6x 500ml bottles": the size is part of what was counted, not another count.
            if i + 2 < tokens.count, tokens[i + 1].number != nil, ["kg", "g", "mg", "l", "ml"].contains(lexicon.units[tokens[i + 2].norm] ?? "") {
                tokens.replaceSubrange(i + 1...i + 2, with: [EntryToken(text: tokens[i + 1].text + tokens[i + 2].text, kind: .word)])
            }
            let next = tokens.indices.contains(i + 1) ? tokens[i + 1] : nil
            let countsNext = next.map { $0.isWord && !endsThing($0.norm) } ?? false
            if countsNext, isEnglishNumber(last.norm) { continue }      // "six x bread"
            guard var n = last.number, !n.hasCurrency, n.value >= 1, n.value <= 100, n.value == n.value.rounded() else { out.append(t); continue }
            // "milk 2x 60": the count belongs to the noun before it.
            let followsItem = out.count > 1 && out[out.count - 2].isWord && EntryVocabulary.isItem(out[out.count - 2].norm)
            if countsNext, !followsItem {
                n.isSmallWord = true
                out[out.count - 1].kind = .number(n)
            } else {
                out[out.count - 1] = EntryToken(text: last.text + t.text, kind: .word)
            }
        }
        return out
    }

    /// Words that can't name what was counted.
    private func endsThing(_ w: String) -> Bool {
        if w == "of" { return false }
        return lexicon.places.contains(w) || lexicon.payWith.contains(w) || lexicon.postpositions.contains(w) || lexicon.currency.contains(w)
            || lexicon.fillers.contains(w) || lexicon.dayWords[w] != nil || lexicon.dayparts[w] != nil || lexicon.months.contains(w)
            || (lexicon.weekdays + lexicon.vagueDates).contains { $0.split { $0 == "/" || $0 == " " }.contains(Substring(w)) }
            || isEnglishNumber(w) || ["for", "on", "to", "with", "near", "or"].contains(w)
    }

    private func isEnglishTens(_ w: String) -> Bool { lexicon.englishTens.contains { $0.split(separator: "/").contains(Substring(w)) } }

    private func isEnglishNumber(_ w: String) -> Bool {
        (lexicon.englishUnits + lexicon.englishTeens + lexicon.englishTens.flatMap { $0.split(separator: "/").map(String.init) }).contains(w)
    }

    // MARK: Names

    private func joinNames(_ tokens: [EntryToken]) -> [EntryToken] {
        let figures = tokens.filter { $0.number != nil }.count
        let names = figures > 1 ? fixedNames + Self.split(lexicon.fixedNamesBesidePrice) : fixedNames
        var out: [EntryToken] = [], i = 0
        while i < tokens.count {
            if let name = names.first(where: { name in
                i + name.count <= tokens.count && zip(name, tokens[i...]).allSatisfy { digits($0) == digits($1.norm) }
            }) {
                out.append(EntryToken(text: tokens[i..<(i + name.count)].map(\.text).joined(separator: " "), kind: .word))
                i += name.count
            } else { out.append(tokens[i]); i += 1 }
        }
        guard figures > 0, !out.contains(where: { $0.number != nil }), let last = tokens.lastIndex(where: { $0.number != nil }),
              last == tokens.count - 1, var n = tokens[last].number else { return out }
        // "cafe 1980" may be the shop or the bill. With no other figure, take it as the price and ask.
        var plain = tokens
        n.doubt = "\(tokens[last].text): is that the price?"
        plain[last].kind = .number(n)
        return plain
    }

    /// "seven" and "7" are the same part of a name.
    private func digits(_ word: String) -> String {
        if let n = lexicon.englishUnits.firstIndex(of: word) { return String(n) }
        return lexicon.englishTeens.firstIndex(of: word).map { String($0 + 10) } ?? word
    }

    // MARK: Corrections

    /// "350 swiggy no sorry 450" replaces the last figure; "scratch that" takes back the expense before it.
    /// The words taken back stay in a token's text, so nothing said disappears without a trace.
    private func applyCorrections(_ input: [EntryToken]) -> [EntryToken] {
        var out: [EntryToken] = [], i = 0
        func isCue(_ t: EntryToken) -> Bool { t.isWord && (lexicon.correctionCues.contains(t.norm) || lexicon.weakCorrectionCues.contains(t.norm)) }
        while i < input.count {
            let next = i + 1 < input.count ? input[i + 1].norm : ""
            if lexicon.undoWords.contains(input[i].norm), next == "that", !out.isEmpty {
                while out.last?.isSeparator == true { out.removeLast() }
                // Back to the previous break or figure: "milk 60 bread 40 scratch that" keeps the milk.
                let lastBreak = out.lastIndex(where: \.isSeparator).map { $0 + 1 } ?? 0
                let earlier = out.indices.filter { out[$0].number != nil }.dropLast().last.map { $0 + 1 } ?? 0
                let cut = max(lastBreak, earlier)
                let said = (out[cut...] + input[i...(i + 1)]).map(\.text).joined(separator: " ")
                out.removeSubrange(cut...)
                out.append(EntryToken(text: said, kind: .symbol))
                i += 2; continue
            }
            let startsPhrase = input[i].norm == "i" && ["mean", "meant"].contains(next)
            if isCue(input[i]), let (count, fixed) = repeatedItem(input, after: i, in: out) {
                out[fixed.at] = fixed.token
                while out.last?.isSeparator == true { out.removeLast() }
                i += count; continue
            }
            // "chai 20 no samosa 30": instead of the chai, or as well?
            if isCue(input[i]), out.last?.number != nil || out.last?.isSeparator == true, let old = out.last(where: { $0.number != nil }) {
                let words = input[(i + 1)...].prefix { $0.isWord || $0.isSeparator }.count, at = i + 1 + words
                if words > 0, words < 4, at < input.count, !isCue(input[at - 1]), var n = input[at].number, n.doubt == nil,
                   !input[(i + 1)..<at].contains(where: { lexicon.correctionFillers.contains($0.norm) || isCue($0) }) {
                    n.doubt = "Instead of \(old.text), or as well?"
                    out += input[(i + 1)..<at] + [EntryToken(text: input[at].text, kind: .number(n))]
                    i = at + 1; continue
                }
            }
            if isCue(input[i]) || startsPhrase {
                var j = i, cues = 0, strong = false
                while j < input.count, input[j].isSeparator || isCue(input[j]) || lexicon.correctionFillers.contains(input[j].norm)
                        || input[j].number != nil && input[j - 1].norm == "not" && j > i {          // "sorry, not 70, it was 90"
                    if isCue(input[j]) { cues += 1; strong = strong || lexicon.correctionCues.contains(input[j].norm) }
                    j += 1
                }
                // A lone "no" needs a figure right before it: "30 no 40" but not "flat no 40".
                if j < input.count, var n = input[j].number, let old = out.lastIndex(where: { $0.number != nil }),
                   strong || cues > 1 || startsPhrase || next == "it" || out.last?.number != nil {
                    if !strong && cues == 1 && !startsPhrase { n.doubt = "\(input[j].text) instead of \(out[old].text)?" }
                    if out[old].number?.hasCurrency == true { n.hasCurrency = true }
                    let said = ([out[old]] + input[i...j]).map(\.text).joined(separator: " ")
                    out[old] = EntryToken(text: said, kind: .number(n))
                    while out.last?.isSeparator == true { out.removeLast() }
                    i = j + 1; continue
                }
            }
            out.append(input[i]); i += 1
        }
        return out
    }

    /// "bread 40, no, bread 50" and "sorry milk was 70": the item is said again with its new price.
    /// Returns how many tokens that took and the figure it replaces.
    private func repeatedItem(_ input: [EntryToken], after cue: Int, in out: [EntryToken]) -> (Int, (at: Int, token: EntryToken))? {
        var j = cue
        while j < input.count, input[j].isSeparator || lexicon.correctionCues.contains(input[j].norm) || lexicon.weakCorrectionCues.contains(input[j].norm) { j += 1 }
        let start = j
        while j < input.count, input[j].isWord, j - start < 4 { j += 1 }
        guard j > start, j < input.count, let n = input[j].number else { return nil }
        let said = input[start..<j].map(\.norm).filter { !lexicon.correctionFillers.contains($0) }
        guard !said.isEmpty else { return nil }
        for at in out.indices.reversed() where out[at].number != nil {
            let before = out[..<at].suffix(said.count).map(\.norm), after = out[(at + 1)...].prefix(said.count).map(\.norm)
            if before == said || after == said {
                return (j + 1 - cue, (at, EntryToken(text: ([out[at]] + input[cue...j]).map(\.text).joined(separator: " "), kind: .number(n))))
            }
        }
        return nil
    }

    // MARK: Spelled letters

    /// "s b i" and "S.B.I." become "sbi": the recogniser often spells bank names out.
    static func joinSpelledLetters(in text: String) -> String {
        var result = text

        // Step 1: Remove dots after single letters so "S.B.I." becomes
        // "S B I " — ready for the letter-run collapse in step 2.
        result = result.replacingOccurrences(
            of: #"(?<=\b[A-Za-z])\.\s*"#,
            with: " ",
            options: .regularExpression
        )

        // Step 2: Collapse runs of 2+ consecutive single-letter words
        // into one token: "s b i" → "sbi", "h d f c" → "hdfc".
        let tokens = result.split(separator: " ", omittingEmptySubsequences: true)
            .map(String.init)
        var collapsed: [String] = []
        var letterRun: [String] = []

        for token in tokens {
            let stripped = token.trimmingCharacters(in: .punctuationCharacters)
            if stripped.count == 1, stripped.first?.isLetter == true {
                letterRun.append(stripped)
            } else {
                if letterRun.count >= 2 {
                    collapsed.append(letterRun.joined())
                } else {
                    collapsed.append(contentsOf: letterRun)
                }
                letterRun = []
                collapsed.append(token)
            }
        }
        if letterRun.count >= 2 {
            collapsed.append(letterRun.joined())
        } else {
            collapsed.append(contentsOf: letterRun)
        }

        return collapsed.joined(separator: " ")
    }
}
