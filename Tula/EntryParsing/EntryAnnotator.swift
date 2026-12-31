import Foundation

/// What a stretch of tokens means, once the closed sets (dates, accounts, brands, units) have claimed theirs.
/// Figures left over are the only candidates for money.
enum EntryElement {
    case number(NumberValue)
    case quantity(Double, unit: String?)
    /// "each", "per kg": the figure before it is a unit price.
    case per(unit: String?)
    case word(String)
    case brand(String)
    case account(AccountMention)
    case date(DateMention)
    case separator(strong: Bool, comma: Bool = false)
    case marker(String)
    case postposition
    case total
    /// "of which", "with", "jisme", "andulo": what follows is inside the amount before it. "700 of it" speaks for one
    /// figure, "of which 350 … and 300 …" for a list.
    case partOf(list: Bool)
    /// A figure or word that rules out saving without a question.
    case question(EntryQuestion)
}

struct AccountMention { var account: Account?; var confidence: FieldConfidence; var question: String? = nil }
struct DateMention { var day: Date?; var hour: Int?; var minute = 0; var question: String? = nil }

struct EntryAnnotator {
    let lexicon: ParserLexicon
    let accounts: [Account]
    let brands: [String: String]     // joined key → display name
    var savedShops: Set<String> = []
    let itemWords: Set<String>
    let reference: Date
    var calendar = Calendar.current

    func annotate(_ input: [EntryToken]) -> [EntryElement] {
        let tokens = settleArithmetic(joinNumberedShops(splitEndings(input)))
        let gives = tokens.contains { lexicon.givingVerbs.contains($0.norm) }
        var out: [EntryElement] = [], i = 0
        while i < tokens.count {
            if let w = tokens[i].when { out.append(contentsOf: dates(w)); i += 1; continue }
            if let (e, n) = part(tokens, i) { out.append(contentsOf: e); i += n; continue }
            if let (e, n) = account(tokens, i) ?? figure(tokens, i) ?? brand(tokens, i, after: out.last, namesThing: namesThing(out)) {
                out.append(contentsOf: e); i += n; continue
            }
            let t = tokens[i], w = t.norm
            switch t.kind {
            case .separator(let strong): out.append(.separator(strong: strong, comma: t.text == ","))
            case .number(let n): out.append(.number(n))
            case .symbol, .when: break
            case .word:
                if w == "coupon" || w == "coupons", isBought(out) { out.append(.word(t.text)) }
                else if lexicon.buyingVerbs.contains(w), namesPlace(out) { out.append(.marker("for")) }
                else if w == "buying" || w == "purchasing", !isPlace(out.last) { break }
                else if lexicon.totalWords.contains(w) { out.append(.total) }
                else if lexicon.reductions.contains(w) { out.append(.question(EntryQuestion(kind: .reduction, text: "Is the amount before or after the \(w)?"))) }
                else if lexicon.places.contains(w) || ["to", "for", "on", "with", "near", "or"].contains(w) { out.append(.marker(w)) }
                else if lexicon.vendorWords.contains(w), i + 1 < tokens.count, isCaseWord(tokens[i + 1]) { break }
                else if lexicon.postpositions.contains(w), out.last != nil {
                    // "doodh pe pachas" is fifty on milk; "Swiggy pe" is a shop.
                    if case .word(let before)? = out.last, lexicon.loosePostpositions.contains(w),
                       itemWords.contains(before.lowercased()) || before.first?.isUppercase != true && !isPlainPlace(before) { break }
                    if case .word(let before)? = out.last, lexicon.units[before.lowercased()] != nil { break }
                    out.append(.postposition)
                }
                else if lexicon.instrumentWords.contains(w), out.last != nil {
                    // "friends tho lunch": who with, like "with friends".
                    while case .word(let before)? = out.last, !itemWords.contains(before.lowercased()) { out.removeLast() }
                }
                else if lexicon.dativeWords.contains(w), out.last != nil {
                    if gives, case .word(let before)? = out.last, !itemWords.contains(before.lowercased()) { out.append(.postposition) }
                }
                else if lexicon.givingVerbs.contains(w) { break }
                else if !lexicon.fillers.contains(w), !lexicon.payWith.contains(w) { out.append(.word(t.text)) }
            }
            i += 1
        }
        return out
    }

    // MARK: Words after the noun

    private func isCaseWord(_ t: EntryToken) -> Bool {
        lexicon.postpositions.contains(t.norm) || lexicon.dativeWords.contains(t.norm) || lexicon.instrumentWords.contains(t.norm)
    }

    private func isPlainPlace(_ w: String) -> Bool { lexicon.plainPlaces.contains(w.lowercased()) || lexicon.shopNouns.contains(w.lowercased()) }

    /// "club-lo" and "clublo" are "club lo". Without the hyphen only for names already known, as "masala" is not "masa la".
    private func splitEndings(_ t: [EntryToken]) -> [EntryToken] {
        t.flatMap { token -> [EntryToken] in
            let w = token.norm
            guard token.isWord, !w.contains(" "), !itemWords.contains(w), brands[FuzzyMatcher.normalize(w)] == nil, !isPlainPlace(w),
                  let ending = lexicon.joinedEndings.first(where: { w.hasSuffix($0) && w.count > $0.count + 2 }) else { return [token] }
            let stem = String(token.text.dropLast(ending.count)), name = stem.hasSuffix("-") ? String(stem.dropLast()) : stem
            guard name != stem || isPlainPlace(name) || name.lowercased() == "card" || lexicon.vendorWords.contains(name.lowercased()) || name.count > 3 && brands[FuzzyMatcher.normalize(name.lowercased())] != nil
                    || accounts.contains(where: { distinctive($0).contains(name.lowercased()) }) else { return [token] }
            return [EntryToken(text: name, kind: .word), EntryToken(text: ending, kind: .word)]
        }
    }

    /// "650 for meals of which 350 …" says it before the part, "1200 on dinner, 700 of it …" after its figure.
    private func part(_ t: [EntryToken], _ i: Int) -> ([EntryElement], Int)? {
        func phrase(at i: Int) -> [String]? {
            lexicon.partPhrases.first { p in i + p.count <= t.count && zip(p, t[i...]).allSatisfy { $0 == $1.norm } }
        }
        guard t[..<i].contains(where: { $0.number != nil }) else { return nil }
        if lexicon.partWords.contains(t[i].norm), namesPart(t, i + 1) { return ([.partOf(list: true)], 1) }
        if let p = phrase(at: i) {
            let next = t[(i + p.count)...].first { !lexicon.fillers.contains($0.norm) }
            // "in that shop" is a place; "in that 350 …" is not.
            let saysPart = p[0] != "in" && p[0] != "among" || next?.number != nil
            return saysPart && t[(i + p.count)...].contains { $0.number != nil } ? ([.partOf(list: true)], p.count) : nil
        }
        guard let n = t[i].number, i + 1 < t.count, let p = phrase(at: i + 1), p[0] == "of" || p[0] == "out",
              i + 1 + p.count >= t.count || t[i + 1 + p.count].number == nil else { return nil }
        return ([.partOf(list: false), .number(n)], 1 + p.count)
    }

    /// "with 400 biryani" is part of the meal; "with 20 friends", "with 500 cash" and "with 200 discount" are not.
    private func namesPart(_ t: [EntryToken], _ i: Int) -> Bool {
        guard i + 1 < t.count, let n = t[i].number, n.hasCurrency || n.value >= 30, t[i + 1].isWord else { return false }
        let w = t[i + 1].norm
        return lexicon.units[w] == nil && !lexicon.people.contains(w) && !lexicon.reductions.contains(w) && w != "cash"
            && Self.generic[w] == nil && !Self.rails.contains(w) && account(t, i + 1) == nil
    }

    /// "650 for meals coupon": the coupon is what was bought, not something taken off.
    private func isBought(_ out: [EntryElement]) -> Bool {
        if case .word? = out.last { return namesThing(out) }
        return false
    }

    /// Inside "for …" or "on …".
    private func namesThing(_ out: [EntryElement]) -> Bool {
        let thing = out.reversed().prefix { if case .word = $0 { true } else { false } }
        guard case .marker(let m)? = out.dropLast(thing.count).last else { return false }
        return m == "for" || m == "on"
    }

    private func isPlace(_ e: EntryElement?) -> Bool {
        if case .marker(let m)? = e { return lexicon.places.contains(m) }
        return false
    }

    /// "at organic cream": a place word with a name after it, and nothing since.
    private func namesPlace(_ out: [EntryElement]) -> Bool {
        let name = out.reversed().prefix { switch $0 { case .word, .brand: true; default: false } }
        return !name.isEmpty && isPlace(out.dropLast(name.count).last)
    }

    // MARK: Numbers in names

    /// "lunch 860 at 1947 restaurant", "coffee 320 at Cafe 1980", "Seven Hills 1500": a number that belongs to a shop
    /// nobody has saved yet. Only where the price is already known, or the capitals say it is a name.
    private func joinNumberedShops(_ t: [EntryToken]) -> [EntryToken] {
        func name(_ i: Int) -> Bool {
            guard t.indices.contains(i), t[i].isWord else { return false }
            let w = t[i].norm
            return !itemWords.contains(w) && !itemWords.contains(ItemTaxonomy.singular(w)) && !lexicon.fillers.contains(w) && !lexicon.payWith.contains(w)
                && !lexicon.eachWords.contains(w) && !lexicon.perWords.contains(w) && lexicon.units[w] == nil && w != "for" && w != "to"
        }
        func capital(_ i: Int) -> Bool { t[i].text.first?.isUppercase == true }
        func ends(_ i: Int) -> Bool { !t.indices.contains(i) || t[i].isSeparator || lexicon.payWith.contains(t[i].norm) || t[i].when != nil }
        var out: [EntryToken] = [], i = 0
        while i < t.count {
            if let n = t[i].number, !n.hasCurrency, name(i + 1) {
                let afterPrice = i >= 2 && lexicon.places.contains(t[i - 1].norm) && t[i - 2].number != nil
                if afterPrice || n.isSmallWord && capital(i) && capital(i + 1) {
                    var end = i + 2
                    while end < i + 4, name(end), capital(end) { end += 1 }
                    out.append(EntryToken(text: t[i..<end].map(\.text).joined(separator: " "), kind: .word)); i = end; continue
                }
            }
            // "320 at Cafe 1980"
            if i >= 2, lexicon.places.contains(t[i - 1].norm), t[i - 2].number != nil, name(i) {
                var last = i + 1
                while name(last), last < i + 3 { last += 1 }
                if t.indices.contains(last), let n = t[last].number, !n.hasCurrency, ends(last + 1) {
                    out.append(EntryToken(text: t[i...last].map(\.text).joined(separator: " "), kind: .word)); i = last + 1; continue
                }
            }
            out.append(t[i]); i += 1
        }
        return out
    }

    // MARK: Two figures, one payment

    /// Replaces two figures about one payment by the likelier amount, the others as choices. Always a question.
    /// Works on one clause at a time, and only when it holds exactly the two figures.
    private func settleArithmetic(_ input: [EntryToken]) -> [EntryToken] {
        var out: [EntryToken] = [], clause: [EntryToken] = []
        for t in settleRanges(input) {
            if t.isSeparator { out += settle(clause) + [t]; clause = [] } else { clause.append(t) }
        }
        return out + settle(clause)
    }

    /// "between 200 and 300 for cab", "200 to 300", "toll 85 twice": one payment whose size is in doubt.
    private func settleRanges(_ t: [EntryToken]) -> [EntryToken] {
        var out: [EntryToken] = [], i = 0
        func merged(_ range: Range<Int>, _ value: Double, or other: Double) -> EntryToken {
            EntryToken(text: t[range].map(\.text).joined(separator: " "),
                       kind: .number(NumberValue(value: value, hasCurrency: true, doubt: "\(NumberReader.plain(value)) or \(NumberReader.plain(other))?", choices: [other])))
        }
        while i < t.count {
            let start = t[i].norm == "between" ? i + 1 : i
            if start + 2 < t.count, let a = t[start].number?.value, let b = t[start + 2].number?.value, a < b,
               start > i ? t[start + 1].isSeparator : t[start + 1].norm == "to" {
                out.append(merged(i..<(start + 3), a, or: b)); i = start + 3; continue
            }
            if i + 1 < t.count, let each = t[i].number?.value, let times = lexicon.repeats[t[i + 1].norm] {
                out.append(merged(i..<(i + 2), each * times, or: each)); i += 2; continue
            }
            out.append(t[i]); i += 1
        }
        return out
    }

    private func settle(_ c: [EntryToken]) -> [EntryToken] {
        let at = c.indices.filter { c[$0].number != nil }
        guard at.count == 2, let a = c[at[0]].number?.value, let b = c[at[1]].number?.value else { return c }
        func word(_ i: Int) -> String { c.indices.contains(i) ? c[i].norm : "" }
        func has(_ words: Set<String>, before end: Int) -> Bool { c[..<end].contains { words.contains($0.norm) } }

        /// Keeps one figure with `value`, drops the listed tokens. Their words stay in the token's text.
        func one(_ value: Double, at keep: Int, dropping drop: Set<Int>, _ choices: [Double]) -> [EntryToken] {
            let v = (value * 100).rounded() / 100
            let others = choices.filter { $0 != v }
            let text = ([v] + others).map(NumberReader.plain).joined(separator: " or ") + "?"
            let said = c.indices.filter { drop.contains($0) || $0 == keep }.map { c[$0].text }.joined(separator: " ")
            let merged = EntryToken(text: said, kind: .number(NumberValue(value: v, hasCurrency: true, doubt: text, choices: others)))
            return c.indices.compactMap { $0 == keep ? merged : drop.contains($0) ? nil : c[$0] }
        }

        // "veg roll with 50 extra cheese 120": the 50 may be inside the 120, or on top of it.
        if lexicon.partWords.contains(word(at[0] - 1)), at[0] > 1, at[1] - at[0] > 1, a < b, namesPart(c, at[0]),
           c[(at[0] + 1)..<at[1]].allSatisfy({ $0.isWord && !lexicon.places.contains($0.norm) && !lexicon.payWith.contains($0.norm) }) {
            return one(b, at: at[1], dropping: [at[0] - 1, at[0]], [a + b])
        }

        // "gave 500 got 120 change"
        if word(at[1] + 1) == "change", a > b { return one(a - b, at: at[0], dropping: [at[1], at[1] + 1], [a, b]) }

        // "2100 divided by 3"
        if word(at[1] - 1) == "by", ["divided", "divide"].contains(word(at[1] - 2)), b >= 2, b <= 50 {
            return one(a / b, at: at[0], dropping: [at[1] - 2, at[1] - 1, at[1]], [a])
        }

        // "were 4000 but got them for 2600"
        if let but = c[at[0]..<at[1]].firstIndex(where: { $0.norm == "but" }), has(lexicon.formerPriceWords, before: at[0]) {
            let cues = c.indices.filter { $0 < at[0] && lexicon.formerPriceWords.contains(c[$0].norm) }
            return one(b, at: at[1], dropping: Set(cues + [at[0]] + Array(but..<at[1])), [a])
        }

        // "600 less 100 off", "20 percent off", "after 500 discount"
        guard let mark = c.lastIndex(where: { lexicon.reductions.contains($0.norm) }) else { return c }
        // "minus 200" is followed by the reduction, "200 off" preceded by it.
        let leads = ["minus", "less"].contains(c[mark].norm)
        guard let cut = at.filter({ !leads || $0 > mark }).min(by: { abs($0 - mark) < abs($1 - mark) }) else { return c }
        let price = cut == at[0] ? at[1] : at[0]
        let percent = ["%", "percent"].contains(word(cut + 1))
        let full = c[price].number!.value, part = percent ? full * c[cut].number!.value / 100 : c[cut].number!.value
        // The reduction must touch its word: "sugar less tea 40 biscuit 30" has none.
        guard abs(cut - mark) <= (percent ? 2 : 1) || word(cut - 1) == "of" && cut - mark == 2, part < full, !percent || part > 0 else { return c }
        var drop = Set(c.indices.filter { $0 != price && (lexicon.reductions.contains(c[$0].norm) || $0 == cut) })
        if percent { drop.insert(cut + 1) }
        let first = min(cut, mark)
        let afterwards = word(first - 1) == "after"
        if ["after", "with", "got", "of"].contains(word(first - 1)) { drop.insert(first - 1) }
        let isNet = c.contains { lexicon.netReductions.contains($0.norm) } && !afterwards
        return one(isNet ? full - part : full, at: price, dropping: drop, [full - part, full])
    }

    // MARK: Figures that are not money

    private func figure(_ t: [EntryToken], _ i: Int) -> ([EntryElement], Int)? {
        let next = i + 1 < t.count ? t[i + 1].norm : ""
        let w = t[i].norm
        let following = i + 1 < t.count ? t[i + 1].number : nil
        let others = t.indices.contains { $0 != i + 1 && t[$0].number != nil }
        if let n = following, !n.hasCurrency {
            let q = "Is \(t[i + 1].text) a \(w), not a price?"
            if lexicon.pricedReferences.contains(w) {
                // "room 204 hotel 3500" is a room number; "room 1200" is what the room cost.
                if n.value < 1_000, others { return ([.word(t[i].text), .number(NumberValue(value: n.value, doubt: n.doubt ?? q))], 2) }
            } else if lexicon.referenceWords.contains(w) || w == "no" && i > 0 && t[i - 1].isWord { return ([.question(EntryQuestion(kind: .reference, text: q))], 2) }
            if lexicon.routeWords.contains(w), i + 2 < t.count, lexicon.fareWords.contains(t[i + 2].norm) { return ([.word("\(t[i].text) \(t[i + 1].text)")], 2) }
        }
        if t[i].number != nil, t[i].text.range(of: #"^[6-9]\d{9}$"#, options: .regularExpression) != nil {
            return ([.question(EntryQuestion(kind: .reference, text: "Is \(t[i].text) a phone number?"))], 1)
        }
        if t[i].number != nil, next == "of", i + 2 < t.count, t[i + 2].number != nil {
            return ([.question(EntryQuestion(kind: .instalment, text: "\(t[i].text) of \(t[i + 2].text): is that an instalment?"))], 3)
        }
        if w == "share" { return ([.question(EntryQuestion(kind: .share, text: "Full amount, or your share?"))], 1) }
        if w == "split" {
            var end = i + 1
            while end < t.count, t[end].number != nil || ["with", "between", "among", "in", "ways", "people", "us", "of"].contains(t[end].norm) { end += 1 }
            return ([.question(EntryQuestion(kind: .share, text: "Full amount, or your share?"))], end - i)
        }
        if lexicon.modelPrefixes.contains(w), let n = i + 1 < t.count ? t[i + 1].number : nil, !n.hasCurrency, n.value < 100,
           t[(i + 2)...].prefix(while: { !$0.isSeparator }).contains(where: { $0.number != nil }) {      // "iphone 40 and tea 15" is a price
            return ([.word("\(t[i].text) \(t[i + 1].text)")], 2)
        }
        if lexicon.eachWords.contains(w) { return ([.per(unit: nil)], 1) }
        if lexicon.perWords.contains(w), let unit = lexicon.units[next] { return ([.per(unit: unit)], 2) }
        guard let n = t[i].number else { return nil }
        if next == "%" || next == "percent" { return ([.question(EntryQuestion(kind: .reduction, text: "Is the amount before or after the \(t[i].text)%?"))], 2) }
        // "2 kilo atta 42 rupaye kilo": money for one of a unit that was already counted.
        if n.hasCurrency, let unit = lexicon.units[next],
           t[..<i].indices.contains(where: { t[$0].number?.hasCurrency == false && lexicon.units[t[$0 + 1].norm] == unit }) {
            return ([.number(n), .per(unit: unit)], 2)
        }
        if !n.hasCurrency, let unit = lexicon.units[next] { return ([.quantity(n.value, unit: unit)], 2) }
        if n.isSmallWord { return ([.quantity(n.value, unit: nil)], 1) }
        return nil
    }

    // MARK: Brands

    private func brand(_ t: [EntryToken], _ i: Int, after last: EntryElement?, namesThing: Bool) -> ([EntryElement], Int)? {
        guard t[i].isWord else { return nil }
        for length in stride(from: min(3, t.count - i), through: 1, by: -1) {
            let span = t[i..<(i + length)]
            guard span.allSatisfy(\.isWord) else { continue }
            let key = span.map { FuzzyMatcher.normalize(numeral($0.norm)) }.joined()
            guard let name = brands[key] else { continue }
            if savedShops.contains(key), !isShipped(key), namesThing && sentenceOverrules(span, in: t) || length == 1 && !t[i].text.contains(" ") && !fitsShop(t, i, namesThing: namesThing) { continue }
            if case .marker(let m)? = last, lexicon.places.contains(m) { return ([.brand(name)], length) }
            if !lexicon.ambiguousBrands.contains(key) { return ([.brand(name)], length) }
        }
        return nil
    }

    /// A saved shop is a hint, and what was said comes first. After "for" it is what was bought when the sentence names
    /// a place itself ("for dinner parcel … at Mayur club") or the name is a meal. Otherwise the hint stands:
    /// "200 for organic cream" is a shop only because it was saved as one.
    private func sentenceOverrules(_ name: ArraySlice<EntryToken>, in t: [EntryToken]) -> Bool {
        let namesPlace = t.indices.dropLast().contains { lexicon.places.contains(t[$0].norm) && t[$0 + 1].isWord }
        let words = name.flatMap { $0.norm.split(separator: " ").map(String.init) }
        return namesPlace || words.contains { lexicon.meals.contains($0) || $0 == "meal" || $0 == "meals" }
    }

    /// One remembered word is weak evidence, as the shop may have been misread. It counts first or last in the sentence,
    /// when nothing else there is named as the place or says it was bought.
    private func fitsShop(_ t: [EntryToken], _ i: Int, namesThing: Bool) -> Bool {
        let atEdge = i == 0 || i == t.count - 1 || t[i - 1].isSeparator || t[i + 1].isSeparator
        return atEdge && !namesThing && !t.indices.dropLast().contains { lexicon.places.contains(t[$0].norm) && $0 + 1 != i && t[$0 + 1].isWord }
    }

    private func isShipped(_ key: String) -> Bool {
        ReceiptMeta.knownMerchantCategories.keys.contains { FuzzyMatcher.normalize($0) == key }
    }

    /// "seven eleven" finds "7 eleven".
    private func numeral(_ name: String) -> String {
        guard brands[FuzzyMatcher.normalize(name)] == nil else { return name }
        return name.split(separator: " ").map { w in lexicon.englishUnits.firstIndex(of: String(w)).map(String.init) ?? String(w) }.joined(separator: " ")
    }

    // MARK: Accounts

    private static let generic: [String: Set<AccountKind>] = [
        "card": [.creditCard, .bank], "credit": [.creditCard], "cc": [.creditCard], "debit": [.bank], "bank": [.bank],
        "account": [.bank], "savings": [.bank], "wallet": [.wallet], "ac": [.bank]]
    private static let rails: Set<String> = ["upi", "gpay", "phonepe", "bhim", "googlepay", "cred", "netbanking"]

    /// "using HDFC credit card", "card ending 4321", "cash". A person or an item must never match:
    /// names match whole words, and sound-alikes only where a payment word makes an account expected.
    private func account(_ t: [EntryToken], _ i: Int) -> ([EntryElement], Int)? {
        var p = i
        while p < t.count, lexicon.payWith.contains(t[p].norm) || (p > i && ["my", "the"].contains(t[p].norm)) { p += 1 }
        guard p < t.count, p - i <= 3 else { return nil }
        let marked = p > i, strong = t[i..<p].contains { ["using", "via", "by", "through"].contains($0.norm) }

        if t[p].norm == "google", p + 1 < t.count, t[p + 1].norm == "pay" { return rail("Google Pay", p + 2 - i) }
        if t[p].norm == "phone", p + 1 < t.count, t[p + 1].norm == "pe" { return rail("PhonePe", p + 2 - i) }
        if t[p].norm == "cash" || t[p].norm == "naqad" {
            let cash = accounts.filter { $0.kind == .cash }
            let hit = cash.first { $0.name.lowercased() == "cash" } ?? (cash.count == 1 ? cash[0] : nil)
            return ([.account(AccountMention(account: hit, confidence: hit == nil ? .low : .high, question: hit == nil ? "Which cash account?" : nil))],
                    p + 1 - i + (p + 2 < t.count && t[p + 1].norm == "on" && t[p + 2].norm == "delivery" ? 2 : 0))
        }

        // The longest run of words that could name an account, with the kind words kept apart.
        var end = p, named: [String] = [], kinds: [Set<AccountKind>] = [], digits: String?
        scan: while end < t.count {
            let w = t[end].norm
            if let n = t[end].number, !n.hasCurrency, t[end].text.count == 4,
               accounts.contains(where: { $0.last4Digits == t[end].text }) || t[p..<end].contains(where: { $0.norm == "ending" }),
               end > p || marked { digits = t[end].text; end += 1; break }
            if ["ending", "in", "with"].contains(w), end > p, end + 1 < t.count, t[end + 1].number != nil || t[end + 1].norm == "in" || t[end + 1].norm == "with" { end += 1; continue }
            if ["ending", "number"].contains(w), end > p { end += 1; continue }
            if let k = Self.generic[w] { kinds.append(k); end += 1; continue }
            if named.isEmpty || end == p + named.count, accounts.contains(where: { distinctive($0).contains(w) }) { named.append(w); end += 1; continue }
            break scan
        }
        if let digits, let hit = accounts.first(where: { $0.last4Digits == digits }) {
            return ([.account(AccountMention(account: hit, confidence: .high))], end - i)
        }
        // "card ending 4321" is a card, known or not, and never ₹4,321.
        if let digits { return ([.account(AccountMention(account: nil, confidence: .low, question: "Which account ends in \(digits)?"))], end - i) }
        if named.isEmpty, kinds.isEmpty || !marked {
            if Self.rails.contains(t[p].norm) { return rail(t[p].text, p + 1 - i) }
            return soundAlike(t, i, p, strong: strong) ?? unknownAccount(t, i, p, strong: strong, marked: marked)
        }
        if named.isEmpty, kinds.count == end - p, end < t.count, t[end].isWord, !strong, marked, t[i].norm == "from" || t[i].norm == "on" { return nil }
        // "at Mayur club" is a shop, even with a card called Mayur.
        if !marked, kinds.isEmpty, end < t.count, isPlainPlace(t[end].norm) { return nil }
        // An account called "Milk" is only meant after a payment word.
        if !marked, named.contains(where: itemWords.contains) { return nil }
        if marked, !strong, t[p - 1].norm != "from", t[p - 1].norm != "paid", named.contains(where: itemWords.contains) { return nil }

        let allowed = kinds.reduce(Set([AccountKind.bank, .creditCard, .cash, .wallet])) { $0.intersection($1) }
        let byName = named.isEmpty ? accounts : accounts.filter { a in named.allSatisfy(distinctive(a).contains) }
        let fitting = byName.filter { allowed.contains($0.kind) }
        if fitting.count == 1 { return ([.account(AccountMention(account: fitting[0], confidence: .high))], end - i) }
        let options = fitting.isEmpty ? byName : fitting
        let question = "Which account: \(options.map(\.name).joined(separator: ", "))?"
        return ([.account(AccountMention(account: nil, confidence: .low, question: question))], end - i)
    }

    /// Google Pay and PhonePe say how it was paid, not which account the money left, so without an account of
    /// that name this is the same as naming none.
    private func rail(_ name: String, _ count: Int) -> ([EntryElement], Int) {
        let key = FuzzyMatcher.normalize(name.lowercased())
        let own = accounts.filter { FuzzyMatcher.normalize($0.name.lowercased()).contains(key) }
        return ([.account(AccountMention(account: own.count == 1 ? own[0] : nil, confidence: own.count == 1 ? .high : .low))], count)
    }

    /// "using Mayur card": the words say it was paid with, so an account Tula doesn't have is asked about, not bought.
    private func unknownAccount(_ t: [EntryToken], _ i: Int, _ p: Int, strong: Bool, marked: Bool) -> ([EntryElement], Int)? {
        if marked, t[p].isWord, lexicon.bankNames.contains(t[p].norm), !lexicon.weakBankNames.contains(t[p].norm), !itemWords.contains(t[p].norm) {
            return askingFor(t[p].text.uppercased(), p + 1 - i)
        }
        let name = t[p...].prefix(marked ? 2 : 1).prefix { $0.isWord && Self.generic[$0.norm] == nil }
        guard !name.isEmpty, name.allSatisfy({ w in
            !itemWords.contains(w.norm) && !(lexicon.otherCards.contains(w.norm) && !(strong && w.norm == "gift")) && !lexicon.fillers.contains(w.norm)
                && lexicon.units[w.norm] == nil && !lexicon.people.contains(w.norm) && !lexicon.payWith.contains(w.norm)
        }) else { return nil }
        let kinds = t[name.endIndex...].prefix { Self.generic[$0.norm] != nil }
        guard kinds.contains(where: { ["card", "cc", "wallet", "account"].contains($0.norm) }) else { return nil }
        // "Mayur card tho 500": here the word that says so comes after.
        guard marked || kinds.endIndex < t.count && (t[kinds.endIndex].norm == "se" || lexicon.instrumentWords.contains(t[kinds.endIndex].norm)) else { return nil }
        return askingFor((name + kinds).map(\.text).joined(separator: " "), kinds.endIndex - i)
    }

    private func askingFor(_ name: String, _ count: Int) -> ([EntryElement], Int) {
        ([.account(AccountMention(account: nil, confidence: .low, question: "No \(name) in Tula. Which account?"))], count)
    }

    private func soundAlike(_ t: [EntryToken], _ i: Int, _ p: Int, strong: Bool) -> ([EntryElement], Int)? {
        let w = t[p].norm
        let kindFollows = p + 1 < t.count && Self.generic[t[p + 1].norm] != nil
        if strong, let near = wholeName(t, p) {
            return ([.account(AccountMention(account: near.account, confidence: .medium, question: "Heard “\(t[p..<near.end].map(\.text).joined(separator: " "))”. \(near.account.name)?"))], near.end - i)
        }
        guard strong || kindFollows, w.count >= 4, !itemWords.contains(w), t[p].isWord else { return nil }
        let key = IndianPhonetics.key(w)
        let hits = accounts.filter { a in distinctive(a).contains { $0.count >= 4 && IndianPhonetics.key($0) == key } }
        guard hits.count == 1, key.count >= 2 else {
            guard lexicon.bankNames.contains(w) else { return nil }
            var end = p + 1
            while end < t.count, Self.generic[t[end].norm] != nil { end += 1 }
            return ([.account(AccountMention(account: nil, confidence: .low, question: "No \(t[p].text.uppercased()) account in Tula. Which one?"))], end - i)
        }
        var end = p + 1
        while end < t.count, Self.generic[t[end].norm] != nil { end += 1 }
        return ([.account(AccountMention(account: hits[0], confidence: .medium, question: "Heard “\(t[p].text)”. \(hits[0].name)?"))], end - i)
    }

    private func distinctive(_ a: Account) -> Set<String> {
        Set(a.name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { Self.generic[$0] == nil && $0.count > 1 })
    }

    /// Up to four words, joined, compared with each whole account name: "indus in rupee" is IndusInd Rupay.
    private func wholeName(_ t: [EntryToken], _ p: Int) -> (account: Account, end: Int)? {
        let words = t[p...].prefix(4).prefix { $0.isWord }.map(\.norm)
        for length in stride(from: words.count, through: 2, by: -1) {
            let said = FuzzyMatcher.normalize(words[..<length].joined())
            if let hit = accounts.first(where: { a in
                let name = FuzzyMatcher.normalize(a.name.lowercased())
                return name.count >= 8 && FuzzyMatcher.editDistance(said, name) * 4 <= name.count
            }) { return (hit, p + length) }
        }
        return nil
    }

    // MARK: Dates

    /// A day and a clock time said together arrive as two elements. A day keeps the time of entry.
    private func dates(_ w: SpokenWhen) -> [EntryElement] {
        var out: [EntryElement] = []
        if let d = w.day {
            let now = calendar.dateComponents([.hour, .minute], from: reference)
            out.append(.date(DateMention(day: calendar.date(bySettingHour: now.hour ?? 0, minute: now.minute ?? 0, second: 0, of: d) ?? d, hour: nil, question: w.question)))
        }
        else if w.minuteOfDay == nil { out.append(.date(DateMention(day: nil, hour: nil, question: w.question))) }
        if let m = w.minuteOfDay { out.append(.date(DateMention(day: nil, hour: m / 60, minute: m % 60, question: w.day == nil ? w.question : nil))) }
        return out
    }
}
