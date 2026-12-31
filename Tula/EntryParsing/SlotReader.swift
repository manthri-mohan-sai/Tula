import Foundation

/// Fills the slots of each segment, then decides which segments are one bill and which slots they share.
struct SlotReader {
    let parser: EntryParser
    let category: CategoryReader
    /// The entry says money was handed over, so an unknown name can be who got it.
    let payVerb: Bool

    private var lexicon: ParserLexicon { parser.lexicon }
    private var intents: IntentWords { parser.intents }

    /// One segment, before grouping.
    private struct Part {
        var amount: Double
        var question: EntryQuestion?
        var items: [ItemDraft] = []
        var merchant: String?
        /// Merchant said before the first item ("at DMart milk 60 …") or after the last price ("… 60 at Udupi").
        var merchantLeads = false, merchantTrails = false
        var markedMerchant = false
        var account: AccountMention?
        var accountLeads = false
        var date: DateMention?
        var dateLeads = false
        var clock: DateMention?
        var saysTotal = false
        var charge = false
        var purpose: String?
        var hasCurrency = false
        /// "20 for pen": the marker ties the figure to its noun.
        var namedByMarker = false
        var priceLeads = false
        /// A comma, "and" or similar stands between this part and the next.
        var separated = false
        var choices: [Double] = []
        /// Said to be inside the amount before it.
        var isPart = false
        /// The words that say so cover a list, not just this figure.
        var startsList = false
        /// A full stop, "then" or "plus" comes before it.
        var startsAfresh = false
        /// A comma does too, except inside a list of parts.
        var afterComma = false
        /// What the amount was for, apart from the parts listed in `items`: only this decides the category.
        var about: [String]?
        /// "at 1947": the figure stands where a shop's name would.
        var figureAfterAt = false
        var empty: Bool { items.isEmpty && merchant == nil && account == nil && date == nil }
    }

    /// `alternative` is the other whole reading when two figures may be one thing or two; empty otherwise.
    func read(_ decoded: EntrySegmenter.Decoded) -> (drafts: [EntryDraft], alternative: [EntryDraft]) {
        var parts = decoded.segments.map(part)
        for i in parts.indices.dropLast() {
            let ends = decoded.segments[i].elements.last, starts = decoded.segments[i + 1].elements.first
            for edge in [ends, starts] {
                guard case .separator(let strong, let comma)? = edge else { continue }
                parts[i].separated = true
                if strong { parts[i + 1].startsAfresh = true }
                if comma { parts[i + 1].afterComma = true }
            }
        }
        askAboutCounts(&parts)
        parts = putInside(parts)
        if let q = decoded.question { parts[0].question = parts[0].question ?? EntryQuestion(kind: .twoPrices, text: q) }
        let verdicts = zip(parts, parts.dropFirst()).map { pair($0, $1, inList: parts.count > 2) }
        if let whole = asBreakdown(parts) {
            parts[0].question = parts[0].question ?? EntryQuestion(kind: .partOfTotal, text: "Is the rest part of the \(plain(parts[0].amount))?")
            return (drafts(joined(parts, verdicts, unsureIsOne: false)), drafts(whole))
        }
        let shown = drafts(joined(parts, verdicts, unsureIsOne: false))
        if verdicts.contains(.unsure) { return (shown, drafts(joined(parts, verdicts, unsureIsOne: true))) }
        if verdicts.contains(.one) { return (shown, drafts(parts)) }
        // Grouped only because the items go together: "Make it 3 expenses" is one tap.
        if shown.count == 1, parts.count > 1, parts.allSatisfy({ $0.question == nil && !$0.saysTotal }), isOneShopping(parts) {
            return (shown, share(parts.map { finish(Bill(parts: [$0], amount: $0.amount, items: $0.items, question: nil)) }, bills: parts.map { [$0] }))
        }
        return (shown, [])
    }

    /// "onions 80 and 1 coconut", "grocery 640 4 bags": after a price that follows its noun, a tiny figure in front of one
    /// is more likely how many than how much.
    private func askAboutCounts(_ parts: inout [Part]) {
        guard let head = parts.first, !head.priceLeads else { return }
        for i in parts.indices.dropFirst() where parts[i].priceLeads && !parts[i].namedByMarker && !parts[i].hasCurrency && parts[i].amount < 10 {
            parts[i].question = parts[i].question ?? EntryQuestion(kind: .twoPrices, text: "Is \(plain(parts[i].amount)) a count, or a price?")
        }
    }

    /// "650 for meals of which 350 non veg and 300 veg and 220 for lunch": the parts go inside the 650, up to where they
    /// fill it. They are never added to it; when it isn't clear where they end, it asks.
    private func putInside(_ input: [Part]) -> [Part] {
        var out: [Part] = [], i = 0
        while i < input.count {
            guard input[i].isPart, var whole = out.popLast() else { out.append(input[i]); i += 1; continue }
            guard input[i].amount < whole.amount else {
                whole.question = whole.question ?? EntryQuestion(kind: .partOfTotal, text: "Is \(plain(input[i].amount)) part of the \(plain(whole.amount))?")
                out += [whole, input[i]]; i += 1; continue
            }
            var end = i + 1, sum = input[i].amount
            var j = end
            while j < input.count, !input[j].saysTotal {
                sum += input[j].amount; j += 1
                if abs(sum - whole.amount) < 0.005 { end = j }
                if sum >= whole.amount { break }
            }
            let first = input[i], filled = end > i + 1
            // "Dinner 900 with 400 biryani. Petrol 500" adds up by chance. What doesn't read like the rest of the list is asked about.
            let strays = filled ? input[(i + 1)..<end].filter { !isSurelyInside($0, after: first, whole: whole) } : []
            if let stray = strays.first {
                whole.question = whole.question ?? EntryQuestion(kind: .partOfTotal, text: "Is \(plain(stray.amount)) part of the \(plain(whole.amount))?")
                whole.choices.append(strays.reduce(whole.amount) { $0 + $1.amount })
            }
            // "with 400 biryani and 300 starters" is one list; "and 220 for lunch" starts something of its own.
            var listed = first.amount
            while !filled, first.startsList, end < input.count, !input[end].isPart, !input[end].startsAfresh, !input[end].namedByMarker,
                  listed + input[end].amount <= whole.amount, mayBeInside(input[end], whole) {
                listed += input[end].amount; end += 1
            }
            // "of which 600 for meals, 200 for drinks, 300 for mojito": three or more said the same way are one list, even when
            // they don't add up. Beside the total they would be counted twice.
            let list = filled || !first.startsList ? end : endOfList(input, from: i, whole: whole)
            if list > end, list - i > 2 {
                end = list
                let parts = plain(input[i..<end].reduce(0) { $0 + $1.amount })
                if end == input.count || !goesOn(input[end], after: first, whole: whole) {
                    whole.question = whole.question ?? EntryQuestion(kind: .arithmetic, text: "Items add up to \(parts), not \(plain(whole.amount))")
                    whole.choices.append(input[i..<end].reduce(0) { $0 + $1.amount })
                }
            }
            let inside = input[i..<end]
            if !filled, end < input.count, input[end].amount < whole.amount,
               first.startsList ? input[end].merchant == nil && (goesOn(input[end], after: first, whole: whole) || !input[end].isPart && !input[end].startsAfresh)
                    : !input[end].isPart && !input[end].startsAfresh && listed + input[end].amount < whole.amount && mayBeInside(input[end], whole) {
                whole.question = whole.question ?? EntryQuestion(kind: .partOfTotal, text: "Is \(plain(input[end].amount)) also part of the \(plain(whole.amount))?")
            }
            whole.about = whole.items.isEmpty ? nil : (whole.about ?? whole.items.map(\.name))
            for p in inside {
                whole.items += p.items.count == 1 ? [ItemDraft(name: p.items[0].name, quantity: p.items[0].quantity, unit: p.items[0].unit, linePrice: p.amount)] : p.items
                whole.question = whole.question ?? p.question
                whole.account = whole.account ?? p.account
                whole.date = whole.date ?? p.date
                whole.clock = whole.clock ?? p.clock
                if whole.merchant == nil, p.merchant != nil {
                    whole.merchant = p.merchant; whole.markedMerchant = p.markedMerchant; whole.merchantTrails = p.merchantTrails
                }
            }
            whole.separated = input[end - 1].separated
            out.append(whole); i = end
        }
        return out
    }

    /// Said the same way as the part before it: "600 for meals, 200 for drinks". After a comma alone, "1200 dinner with 700
    /// drinks, 80 auto" can also be a new expense, so there another kind of spending ends the list.
    private func goesOn(_ p: Part, after first: Part, whole: Part) -> Bool {
        guard !p.isPart, !p.saysTotal, p.merchant == nil, !p.items.isEmpty, p.amount < whole.amount, !p.startsAfresh || p.afterComma else { return false }
        return first.namedByMarker ? true : !p.namedByMarker && (!p.afterComma || mayBeInside(p, whole))
    }

    /// Where a list of parts said the same way stops. What makes it too much and is another kind of spending is left out.
    private func endOfList(_ input: [Part], from start: Int, whole: Part) -> Int {
        var end = start + 1
        while end < input.count, goesOn(input[end], after: input[start], whole: whole) { end += 1 }
        while end > start + 1, input[start..<end].reduce(0, { $0 + $1.amount }) > whole.amount, !mayBeInside(input[end - 1], whole) { end -= 1 }
        return end
    }

    /// "trip 900, 400 hotel and 300 cab": a list keeps one word order. When it turns after the first figure and the rest
    /// fits inside that figure, the rest may be what it was made of.
    private func asBreakdown(_ parts: [Part]) -> [Part]? {
        guard parts.count > 2, !parts.contains(where: { $0.saysTotal || $0.isPart || $0.items.isEmpty }) else { return nil }
        let head = parts[0], rest = parts.dropFirst()
        func order(_ p: Part) -> [Bool] { [p.priceLeads, p.namedByMarker] }
        guard rest.allSatisfy({ order($0) != order(head) && $0.priceLeads && !$0.namedByMarker && $0.merchant == nil }),
              rest.reduce(0, { $0 + $1.amount }) < head.amount else { return nil }
        return putInside([head] + rest.map { var p = $0; p.isPart = true; return p })
    }

    /// "350 for non veg, 300 for veg" is one way of saying it, whatever they are. Said another way, only the same kind of
    /// spending in the same sentence is.
    private func isSurelyInside(_ p: Part, after first: Part, whole: Part) -> Bool {
        guard !p.startsAfresh || p.afterComma else { return false }
        if first.namedByMarker && p.namedByMarker || p.isPart || mayBeInside(p, whole) { return true }
        // "chicken" alone is groceries, on a bill for food it isn't.
        let kinds = [p.items.map(\.name), whole.about ?? whole.items.map(\.name)].map { category.of(items: $0)?.name }
        return p.merchant == nil && kinds.allSatisfy { ["Food", "Groceries"].contains($0) }
    }

    /// Another part, unless it has its own shop or is clearly a different kind of spending.
    private func mayBeInside(_ p: Part, _ whole: Part) -> Bool {
        guard p.merchant == nil, let a = category.of(items: p.items.map(\.name)), let b = category.of(items: whole.about ?? whole.items.map(\.name)) else { return p.merchant == nil }
        return a === b
    }

    private func drafts(_ input: [Part]) -> [EntryDraft] {
        let bills = group(absorbStray(input))
        return share(bills.map(finish), bills: bills.map(\.parts))
    }

    /// A price with nothing said about it is a figure we did not understand. One is shown, the other is a tap away.
    private func absorbStray(_ input: [Part]) -> [Part] {
        var parts = input
        guard parts.count > 1, let i = parts.firstIndex(where: { $0.empty && !$0.saysTotal }) else { return parts }
        let stray = parts.remove(at: i), owner = max(0, i - 1)
        // "Cafe 1980 620": the price comes last, unless the last figure is too small to be one.
        let later = i > owner ? stray.amount : parts[owner].amount
        let kept = later >= 10 && !parts[min(i, owner)].separated && !stray.separated ? later : max(parts[owner].amount, stray.amount), other = kept == stray.amount ? parts[owner].amount : stray.amount
        parts[owner].amount = kept
        parts[owner].choices.append(other)
        parts[owner].question = EntryQuestion(kind: .twoPrices, text: "\(plain(kept)) or \(plain(other))?")
        return parts
    }

    // MARK: Two figures, one thing or two

    private enum Verdict { case two, one, unsure }

    /// "size 32 jeans 1799" and "dolo 650 strip 32" look just like "milk 60 bread 40".
    /// Structure settles it where it can. Otherwise known goods are two things, and an unknown noun asks.
    private func pair(_ a: Part, _ b: Part, inList: Bool) -> Verdict {
        if a.separated || a.saysTotal || b.saysTotal || b.charge || a.namedByMarker && b.namedByMarker || a.hasCurrency && b.hasCurrency { return .two }
        if isPlanLength(b, after: a) { return .one }
        if b.items.isEmpty { return b.markedMerchant && !a.items.isEmpty && a.merchant == nil ? .one : .two }
        guard !a.items.isEmpty else { return .two }
        if a.figureAfterAt, !b.figureAfterAt { return .one }                                                   // "lunch at 1947 restaurant 860"
        func says(_ p: Part, _ set: Set<String>) -> Bool { p.items.contains { $0.name.split(separator: " ").contains { set.contains(String($0)) } } }
        if says(a, intents.attributes) || !b.priceLeads && says(b, intents.completing) { return .one }
        let known = [a, b].allSatisfy { p in p.merchant != nil || p.items.contains { category.knows($0.name) } }
        if known || inList { return .two }
        return a.priceLeads && !b.priceLeads ? .one : .unsure                                                  // "99 store shopping 450"
    }

    /// "jio 299 plan 28": how many days it runs, not a second purchase.
    private func isPlanLength(_ b: Part, after a: Part) -> Bool {
        b.items.map(\.name) == ["plan"] && b.merchant == nil && !b.priceLeads && !b.hasCurrency && b.amount < a.amount
    }

    private func joined(_ input: [Part], _ verdicts: [Verdict], unsureIsOne: Bool) -> [Part] {
        var out = [input[0]]
        for (b, verdict) in zip(input.dropFirst(), verdicts) {
            let a = out[out.count - 1]
            if verdict == .unsure, !unsureIsOne {
                out[out.count - 1].question = EntryQuestion(kind: .twoPrices, text: "Two expenses, \(plain(a.amount)) and \(plain(b.amount)), or one?")
            }
            guard verdict == .one || verdict == .unsure && unsureIsOne else { out.append(b); continue }
            // A figure that describes comes before the price, unless the first one was marked as money.
            let first = a.hasCurrency || a.namedByMarker && !b.hasCurrency || isPlanLength(b, after: a)
            var one = first ? a : b
            let other = first ? b.amount : a.amount, figure = plain(a.amount)
            let left = a.items.map(\.name).joined(separator: " "), right = b.items.map(\.name).joined(separator: " ")
            let name = (a.priceLeads ? [figure, left, right] : [left, figure, right]).filter { !$0.isEmpty }.joined(separator: " ")
            one.items = isPlanLength(b, after: a) ? a.items + b.items : first ? a.items : [ItemDraft(name: name)]
            one.merchant = a.merchant ?? b.merchant; one.markedMerchant = a.markedMerchant || b.markedMerchant
            if a.figureAfterAt, !right.isEmpty, a.merchant == nil {
                one.items = a.items; one.merchant = "\(figure) \(right)"; one.markedMerchant = true
            }
            one.account = a.account ?? b.account; one.date = a.date ?? b.date; one.clock = a.clock ?? b.clock
            one.separated = b.separated
            one.question = EntryQuestion(kind: .twoPrices, text: "Is the price \(plain(one.amount)), or \(plain(other))?")
            one.choices = [other]
            out[out.count - 1] = one
        }
        return out
    }

    // MARK: One segment

    private func part(_ segment: EntrySegmenter.Segment) -> Part {
        let e = segment.elements
        guard case .number(let n) = e[segment.price] else { return Part(amount: 0) }
        var p = Part(amount: n.value, question: n.doubt.map { EntryQuestion(kind: .reading, text: $0) })
        p.hasCurrency = n.hasCurrency
        p.choices = n.choices
        if segment.price > 0, case .marker("at") = e[segment.price - 1] { p.figureAfterAt = true }
        if n.value > EntryParser.unusuallyLarge { p.question = EntryQuestion(kind: .reading, text: "\(plain(n.value)): is that right?") }
        if !AmountLimits.isAcceptable(n.value) { p.question = EntryQuestion(kind: .reading, text: "What was the amount?") }

        var marker: String?, phrase: [String] = [], quantity: (Double, String?)?, rateUnit: String??
        var spans: [(items: [String], quantity: (Double, String?)?)] = []
        var spare: (Double, String?)?, measured: (Double, String?)?

        func isAfterPrice(_ i: Int) -> Bool { i > segment.price }
        func close(at i: Int, beforeFigure: Bool = false) {
            defer { phrase = []; marker = nil; quantity = nil }
            guard !phrase.isEmpty else { if let q = quantity { spare = q }; return }
            var words = phrase
            switch marker {
            case "at"?, "from"?:
                // "at Green Park milk 60": the noun next to the price is the item, not the shop.
                var item: [String] = []
                if beforeFigure, spans.isEmpty { while words.count > 1, category.isThing(words.last!) { item.insert(words.removeLast(), at: 0) } }
                if p.merchant == nil {
                    p.merchant = words.joined(separator: " "); p.markedMerchant = true
                    p.merchantLeads = spans.isEmpty && !isAfterPrice(i - 1); p.merchantTrails = isAfterPrice(i - 1)
                } else { spans.append((words, quantity)) }
                if !item.isEmpty { spans.append((item, quantity)) }
            case nil where payVerb && spans.isEmpty && p.merchant == nil && words.count == 1 && intents.payees.contains(words[0].lowercased()):
                p.merchant = words[0]; p.markedMerchant = true                          // "paid the plumber 650"
            case "to"?:
                // "uber to airport" is a destination; "500 to Ramesh" is who was paid.
                let riding = p.merchant.map { category.of(shop: $0)?.name == "Transport" } ?? false
                    || spans.contains { category.of(items: $0.items)?.name == "Transport" }
                if !riding, payVerb || spans.isEmpty, p.merchant == nil { p.merchant = words.joined(separator: " "); p.markedMerchant = true }
            case "with"?, "near"?: break
            case "for"? where words.allSatisfy({ lexicon.people.contains($0.lowercased()) }) || !spans.isEmpty && isPurpose(words):
                p.purpose = "For " + words.joined(separator: " ").capitalized
            case nil where payVerb && spans.isEmpty && p.merchant == nil && !isAfterPrice(i - 1) && quantity == nil
                && words.allSatisfy({ $0.first!.isUppercase && !EntryVocabulary.isItem($0) }):
                p.merchant = words.joined(separator: " "); p.markedMerchant = true      // "paid Lakshmi 4000"
            case nil where p.merchant == nil && shopEnd(words) != nil:
                let end = shopEnd(words)!
                p.merchant = words[..<end].joined(separator: " "); p.markedMerchant = true
                p.merchantTrails = isAfterPrice(i - 1)
                if end < words.count { spans.append((Array(words[end...]), quantity)) }
            default:
                if spans.isEmpty { p.priceLeads = isAfterPrice(i - 1); p.namedByMarker = p.priceLeads && (marker == "for" || marker == "on") }
                spans.append((words, quantity))
            }
        }

        for (i, element) in e.enumerated() {
            switch element {
            case .word(let w): phrase.append(w)
            case .brand(let name):
                // "at Reliance Digital mall": keep the whole phrase as the shop when a place word introduced it.
                if let m = marker, lexicon.places.contains(m) { phrase.append(name); continue }
                if p.merchant == nil { close(at: i); p.merchant = name; p.merchantTrails = i > segment.price }
                else { phrase.append(name) }
            case .marker(let m):
                if m == "or" { p.question = EntryQuestion(kind: .twoPrices, text: "Which amount?") ; continue }
                close(at: i); marker = m
            case .postposition:
                // "paalu 60 perugu 40 Ratnadeep lo" names the shop as plainly as "at Ratnadeep".
                if i > 0, case .brand = e[i - 1], phrase.isEmpty { p.markedMerchant = true }
                guard p.merchant == nil, !phrase.isEmpty else { continue }
                var item: [String] = []
                // "hotel mein khana", "lunch club lo": where, but no shop's name.
                if isPlainPlace(phrase.last!), phrase.dropLast().allSatisfy(category.isThing) {
                    p.purpose = p.purpose ?? "At " + phrase.removeLast()
                    if !phrase.isEmpty { spans.append((phrase, quantity)); quantity = nil }
                    phrase = []; continue
                }
                guard !phrase.allSatisfy(isBoughtThing) else { continue }      // "doodh pe 50"
                // "dawai Apollo se": the item can sit in front of the shop.
                while phrase.count > 1, isBoughtThing(phrase[0]) { item.append(phrase.removeFirst()) }
                if !item.isEmpty { spans.append((item, quantity)); quantity = nil }
                p.merchant = phrase.joined(separator: " "); p.markedMerchant = true; p.merchantTrails = isAfterPrice(i); phrase = []
            case .separator: let keep = marker; close(at: i); if keep == "for" || keep == "on" || keep == "with" { marker = keep }
            case .number:
                if i == segment.price { close(at: i, beforeFigure: true) }
            case .quantity(let v, let unit?) where EntryDraft.measures.contains(unit):
                measured = (v, unit)       // "for 84 days", "15 km auto": explained, and nothing was counted
            case .quantity(let v, let unit):
                // "tomatoes 2 kg 80" counts what came before; "2 kg tomatoes" what comes after.
                let next: EntryElement? = i + 1 < e.count ? e[i + 1] : nil
                if case .word? = next { let keep = marker; if !phrase.isEmpty { close(at: i) }; marker = keep; quantity = (v, unit) }
                else {
                    if !phrase.isEmpty { quantity = (v, unit) } else { spare = (v, unit) }
                    if unit == nil, i + 1 == segment.price { p.question = EntryQuestion(kind: .twoPrices, text: "\(plain(v)) of them for \(plain(p.amount))?") }
                }
            case .per(let unit): rateUnit = .some(unit)
            case .account(let a): close(at: i); if p.account == nil { p.account = a; p.accountLeads = spans.isEmpty && i < segment.price }
            case .date(let d):
                close(at: i)
                if d.hour != nil { p.clock = d } else if d.day != nil || d.question != nil, p.date == nil { p.date = d; p.dateLeads = spans.isEmpty && i < segment.price }
            case .total: p.saysTotal = true
            case .partOf(let list): p.isPart = true; p.startsList = list
            case .question(let q): close(at: i); p.question = q
            }
        }
        close(at: e.count)

        for span in spans {
            var names = splitList(span.items).filter { $0 != "bill" }
            guard !names.isEmpty else { continue }
            var first = ItemDraft(name: names.removeFirst())
            if let q = span.quantity { first.quantity = q.0; first.unit = q.1 }
            p.items.append(first)
            p.items += names.map { ItemDraft(name: $0) }
        }
        // "BP and sugar medicines" is one purchase: both words say what the medicines are for.
        if p.items.count > 1, let last = p.items.last, last.name.split(separator: " ").last.map({ EntryVocabulary.isMedical(String($0)) }) == true,
           p.items.dropLast().allSatisfy({ $0.quantity == nil && $0.name.split(separator: " ").allSatisfy { EntryVocabulary.ailments.contains(String($0)) } }) {
            p.items = [ItemDraft(name: p.items.map(\.name).joined(separator: " and "), quantity: last.quantity, unit: last.unit)]
        }
        if let q = spare, p.items.count == 1, p.items[0].quantity == nil { p.items[0].quantity = q.0; p.items[0].unit = q.1 }
        applyRate(rateUnit, count: p.items.count == 1 ? p.items[0].quantity.map { ($0, p.items[0].unit) } ?? measured : measured, to: &p)
        if p.items.count == 1, p.items[0].quantity != nil { p.items[0].linePrice = p.amount }
        p.charge = !p.items.isEmpty && p.merchant == nil && p.items.allSatisfy {
            $0.name.split(separator: " ").allSatisfy { lexicon.billCharges.contains(String($0)) }
        }
        return p
    }

    private func isPlainPlace(_ w: String) -> Bool { lexicon.plainPlaces.contains(w.lowercased()) || lexicon.shopNouns.contains(w.lowercased()) }

    /// "Apollo" is known for what it sells, but written as a name in front of "se" it is the shop. A ride never is.
    private func isBoughtThing(_ w: String) -> Bool {
        EntryVocabulary.isItem(w) || category.isThing(w) && (w.first?.isUppercase != true || category.of(items: [w])?.name == "Transport")
    }

    /// "Parson's Cafe coffee" → the shop's name is the first two words. A lone "cafe", or "hotel food", names no shop.
    private func shopEnd(_ words: [String]) -> Int? {
        guard let noun = words.lastIndex(where: { lexicon.shopNouns.contains($0.lowercased()) }), noun > 0,
              !words[..<noun].contains(where: { category.isThing($0) || lexicon.shopNouns.contains($0.lowercased()) || lexicon.movableFestivals.contains($0.lowercased()) }) else { return nil }
        return noun + 1
    }

    /// "for pooja", "for Sunitha": after the thing bought, a word nobody sells says who or what it was for.
    private func isPurpose(_ words: [String]) -> Bool {
        words.allSatisfy { lexicon.purposes.contains($0.lowercased()) } || words.count <= 2 && !words.contains(where: category.isThing)
    }

    /// "3 coffees 150 each" is ₹450, and only when the count is known in the same unit.
    private func applyRate(_ rate: String??, count: (Double, String?)?, to p: inout Part) {
        guard case .some(let unit) = rate else { return }
        guard let (q, counted) = count, counted == unit || unit == nil else {
            p.question = p.question ?? EntryQuestion(kind: .arithmetic, text: "How many, at \(plain(p.amount)) each?")
            return
        }
        p.amount = (p.amount * q * 100).rounded() / 100
    }

    /// "onions tomatoes ginger garlic paste" → three items, but "curd rice" stays one.
    /// Splits only when known names cover the whole phrase; unsplit is the safe failure.
    private func splitList(_ words: [String]) -> [String] {
        let w = words.map { $0.lowercased() }
        let whole = w.joined(separator: " ")
        guard w.count > 1, !lexicon.compounds.contains(whole) else { return [whole] }
        var out: [String] = [], i = 0
        while i < w.count {
            guard let n = (1...min(4, w.count - i)).reversed().first(where: { n in
                let s = w[i..<(i + n)].joined(separator: " ")
                return lexicon.compounds.contains(s) || EntryVocabulary.isGrocery(s)
            }) else { return [whole] }
            out.append(w[i..<(i + n)].joined(separator: " ")); i += n
        }
        return out
    }

    // MARK: One bill or several

    private struct Bill { var parts: [Part]; var amount: Double; var items: [ItemDraft]; var question: EntryQuestion?; var unsure = false }

    private func group(_ input: [Part]) -> [Bill] {
        func single(_ p: Part) -> Bill { Bill(parts: [p], amount: p.amount, items: p.items, question: p.question) }
        func priced(_ parts: [Part]) -> [ItemDraft] {
            parts.flatMap { p in
                p.items.count == 1 ? [ItemDraft(name: p.items[0].name, quantity: p.items[0].quantity, unit: p.items[0].unit, linePrice: p.amount)] : p.items
            }
        }
        func sum(_ parts: [Part]) -> Double { (parts.reduce(0) { $0 + $1.amount } * 100).rounded() / 100 }
        let firstQuestion = input.compactMap(\.question).first
        guard input.count > 1 else { return input.map(single) }

        // Total plus breakdown: "450 at DMart, milk 60, rice 390", "milk 60 bread 40 total 100".
        var input = input
        // "Pai Brothers bill was 640, thali 440 and juice 200": the unknown name whose figure the rest adds up to is the shop.
        if input.count > 2, input[0].merchant == nil, !input[0].items.isEmpty, input[0].separated, !input[0].items.contains(where: { category.knows($0.name) }),
           abs(sum(Array(input.dropFirst())) - input[0].amount) < 0.005 {
            input[0].merchant = input[0].items.map(\.name).joined(separator: " ").replacingOccurrences(of: " bill", with: "")
            input[0].items = []
        }
        for i in [0, input.count - 1] where input.count > 2 || input[i].saysTotal {
            let head = input[i], rest = input.indices.filter { $0 != i }.map { input[$0] }
            // A stated total may have its shop at the end of the list: "total 300 idli 120 vada 180 at Udupi".
            let shops = rest.filter { $0.merchant != nil }.count
            let itemsOnly = rest.allSatisfy { !$0.items.isEmpty } && (shops == 0 || head.saysTotal && head.merchant == nil && shops == 1)
            guard itemsOnly, head.saysTotal || (i == 0 && head.merchant != nil) || abs(sum(rest) - head.amount) < 0.005 && head.empty else { continue }
            let agrees = abs(sum(rest) - head.amount) < 0.005
            let oneKind = Set(rest.compactMap { category.of(items: $0.items.map(\.name))?.name }).count <= 1
            guard agrees || head.saysTotal || (oneKind && sum(rest) < head.amount && head.items.isEmpty) else { continue }
            return [Bill(parts: [head] + rest, amount: head.amount, items: priced(rest),
                         question: firstQuestion ?? (agrees ? nil : EntryQuestion(kind: .arithmetic, text: "Items add up to \(plain(sum(rest))), not \(plain(head.amount))")))]
        }

        // A shop said before a list covers what follows it; said after one, it covers the goods before it.
        func kind(_ p: Part) -> String? { category.of(items: p.about ?? p.items.map(\.name))?.name.lowercased() }
        func bill(_ parts: [Part], sure: Bool) -> Bill {
            let kinds = Set(parts.map { kind($0) ?? "" })
            return Bill(parts: parts, amount: sum(parts), items: priced(parts), question: parts.compactMap(\.question).first,
                        unsure: !sure && kinds.count > 1 && kinds.contains("shopping"))     // "chai 20 and shoes 2000 at Bata"
        }
        // A doubtful figure is never added up: the parts stay apart until the person has answered.
        let certain = input.allSatisfy { $0.question == nil }
        if certain, input[0].merchantLeads, input.allSatisfy({ !$0.items.isEmpty }), input.dropFirst().allSatisfy({ $0.merchant == nil }) {
            return [bill(input, sure: true)]
        }

        // "petrol 1000, 500 cash and 500 card", "lunch 250, coffee 100 cake 150": the rest adds up to the first figure, so it
        // may be the total. One card either way: with the parts beside it, picking the larger sum would count them twice.
        // "milk 100 bread 40 eggs 60" adds up by chance: milk is one of the goods.
        if input.count > 2, certain, abs(sum(Array(input.dropFirst())) - input[0].amount) < 0.005, couldBeTotal(input[0], of: Array(input.dropFirst())) {
            let parts = Array(input.dropFirst())
            input[0].choices = [sum(input)]
            return [Bill(parts: input, amount: input[0].amount, items: parts.allSatisfy { !$0.items.isEmpty } ? priced(parts) : input[0].items,
                         question: EntryQuestion(kind: .arithmetic, text: "\(plain(input[0].amount)) in all, or \(plain(sum(input)))?"))]
        }

        // After the check above: "medical shop 415, dolo 35 cough syrup 380" is ₹415, not ₹830.
        if input.allSatisfy({ $0.question == nil }), isOneShopping(input) { return [bill(input, sure: true)] }

        // A tip or tax joins the expense before it.
        var bills: [Bill] = []
        for p in input {
            if certain, p.merchantTrails, p.markedMerchant, !p.items.isEmpty {
                var run: [Part] = []
                while let last = bills.last, last.parts.count == 1, last.parts[0].merchant == nil, last.parts[0].account == nil, last.parts[0].date == nil,
                      isGoods(p) && isGoods(last.parts[0]) || kind(p) != nil && kind(p) == kind(last.parts[0]) {
                    run.insert(bills.removeLast().parts[0], at: 0)
                }
                bills.append(run.isEmpty ? single(p) : bill(run + [p], sure: false))
            } else if certain, p.charge, var last = bills.popLast() {
                if last.items.count == 1, last.items[0].linePrice == nil { last.items[0].linePrice = last.amount }
                last.parts.append(p); last.amount = sum(last.parts); last.items += priced([p]); last.question = last.question ?? p.question
                bills.append(last)
            } else { bills.append(single(p)) }
        }
        return bills
    }

    /// "milk 60 bread 40 eggs 90": no shop named, but every item is in one main category that a shop sells.
    /// One mixed item, a second account or day, or two meals, and they stay separate.
    private func isOneShopping(_ parts: [Part]) -> Bool {
        let goods = parts.filter { !$0.charge }
        guard goods.count > 1, goods.allSatisfy({ $0.merchant == nil && !$0.items.isEmpty }) else { return false }
        let kinds = goods.map { category.of(items: $0.items.map(\.name)) }
        guard let kind = kinds[0], kinds.allSatisfy({ $0 === kind }), lexicon.goodsCategories.contains(kind.name.lowercased()) else { return false }
        let meals = Set(goods.flatMap(\.items).flatMap { $0.name.split(separator: " ").map(String.init) }).intersection(lexicon.meals)
        // An account or day said first or last covers the list; said in the middle it belongs to one item.
        let inner = parts.indices.contains { i in
            let p = parts[i], edge = i == parts.count - 1
            return p.account != nil && !edge && !(i == 0 && p.accountLeads) || p.date != nil && !edge && !(i == 0 && p.dateLeads) || p.clock != nil && !edge
        }
        let accounts = parts.compactMap(\.account).count, days = parts.compactMap(\.date).count
        return meals.count < 2 && !inner && accounts < 2 && days < 2
    }

    private func couldBeTotal(_ head: Part, of parts: [Part]) -> Bool {
        let words = Set(head.items.flatMap { $0.name.split(separator: " ").map(String.init) })
        if words.contains("meal") || words.contains("meals") { return true }
        return parts.contains { $0.items.isEmpty } || !head.items.contains { category.knows($0.name) }
            || !words.isDisjoint(with: lexicon.meals.union(lexicon.shopNouns).union(["shop", "bill"]))
    }

    private func isGoods(_ p: Part) -> Bool {
        guard !p.items.isEmpty else { return false }
        return category.of(items: p.items.map(\.name)).map { lexicon.goodsCategories.contains($0.name.lowercased()) } ?? true
    }

    // MARK: Slots

    private func finish(_ bill: Bill) -> EntryDraft {
        let shop = bill.parts.first { $0.merchant != nil }
        let account = bill.parts.compactMap(\.account).first
        let kind = category.read(items: bill.parts.contains { $0.about != nil } ? bill.parts.flatMap { $0.about ?? $0.items.map(\.name) } : bill.items.map(\.name), shop: shop?.merchant)
        return EntryDraft(
            amount: ParsedField(value: bill.amount, confidence: bill.question == nil ? .high : .low, question: bill.question),
            amountChoices: bill.parts.flatMap(\.choices),
            merchant: ParsedField(value: shop?.merchant?.capitalized, confidence: shop == nil ? .low : (shop!.markedMerchant ? .high : .medium)),
            items: bill.items,
            account: ParsedField(value: account?.account, confidence: account?.confidence ?? .low, question: account?.question.map { EntryQuestion(kind: .account, text: $0) }),
            category: kind.field, categoryChoices: kind.choices,
            date: date(bill.parts.compactMap(\.date).first, clock: bill.parts.compactMap(\.clock).first),
            note: bill.parts.compactMap(\.purpose).first,
            groupingUnsure: bill.unsure, addends: bill.parts.map(\.amount))
    }

    /// Account and date said before everything, or only at the very end, cover every expense.
    /// Said in the middle they belong to the expense they sit in.
    private func share(_ drafts: [EntryDraft], bills: [[Part]]) -> [EntryDraft] {
        var out = drafts
        if drafts.count > 1 {
            let withAccount = bills.indices.filter { bills[$0].contains { $0.account != nil } }
            if withAccount.count == 1, let i = withAccount.first, i == bills.count - 1 || bills[0][0].accountLeads {
                for j in out.indices { out[j].account = out[i].account }
            }
            let withDate = bills.indices.filter { bills[$0].contains { $0.date != nil } }
            if withDate.count == 1, let i = withDate.first, i == bills.count - 1 || bills[0][0].dateLeads {
                for j in out.indices where j != i { out[j].date = out[i].date }
            }
        }
        // "tomatoes and onions 140 SBI and 40 cash": the second price is for the same things.
        for j in out.indices.dropFirst() where out[j].category.value == nil && out[j].items.isEmpty && out[j].merchant.value == nil {
            out[j].category = ParsedField(value: out[j - 1].category.value, confidence: .low)
        }
        for j in out.indices where out[j].account.value == nil {
            // The default is an assumption, and it stays marked as one.
            out[j].account.value = parser.defaultAccount
            out[j].account.confidence = .low
        }
        return out
    }

    /// Spending is in the past, and rarely most of a year ago. A clock time that hasn't come is not stored.
    private func date(_ said: DateMention?, clock: DateMention?) -> ParsedField<Date> {
        let cal = Calendar.current, now = parser.referenceDate
        var day = said?.day ?? now
        var question = said?.question ?? clock?.question
        if let hour = clock?.hour, let t = cal.date(bySettingHour: hour, minute: clock!.minute, second: 0, of: day) {
            if t > now, cal.isDate(t, inSameDayAs: now) { question = question ?? "That time hasn't come yet. Yesterday?" } else { day = t }
        }
        if question == nil {
            let age = cal.dateComponents([.day], from: cal.startOfDay(for: day), to: cal.startOfDay(for: now)).day ?? 0
            if age < 0 { question = "That day hasn't come yet. Already paid?" }
            else if age > 180 { question = "That is \(age) days ago. Right?" }
        }
        return ParsedField(value: day, confidence: question == nil ? .high : .low, question: question.map { EntryQuestion(kind: .date, text: $0) })
    }

    private func plain(_ v: Double) -> String { EntryParser.plain(v) }
}
