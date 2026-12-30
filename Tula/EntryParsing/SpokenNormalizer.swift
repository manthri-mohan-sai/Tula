import Foundation

/// Number words, ready to look up. Indian spellings vary, so they are compared with doubled letters collapsed.
struct NumberWords {
    enum Word: Equatable {
        case unit(Int)          // 0-9
        case twoDigit(Int)      // 10-99 that takes no unit after it (teens, all Hindi)
        case tens(Int)          // 20...90 that may take one ("twenty five")
        case hundreds(Int)      // Tamil 200...900 in one word
        case scale(Double)
        case fixed(Double)      // dedh 1.5, dhai 2.5
        case offset(Double)     // saade +0.5, sava +0.25, paune -0.25
    }
    private var english: [String: Word] = [:], indian: [String: Word] = [:]
    private var weak: Set<String>

    init(_ l: ParserLexicon) {
        weak = Set(l.weakNumbers.map(Self.loose))
        func each(_ list: [String], _ body: (Int, String) -> Void) {
            for (i, group) in list.enumerated() { for w in group.split(separator: "/") { body(i, String(w)) } }
        }
        each(l.englishUnits) { english[$1] = .unit($0) }
        each(l.englishTeens) { english[$1] = .twoDigit($0 + 10) }
        each(l.englishTens) { english[$1] = .tens(($0 + 2) * 10) }
        for units in [l.tamilUnits, l.teluguUnits] { each(units) { indian[Self.loose($1)] = $0 < 9 ? .unit($0 + 1) : .twoDigit($0 + 1) } }
        for tens in [l.tamilTens, l.teluguTens] { each(tens) { indian[Self.loose($1)] = .tens(($0 + 2) * 10) } }
        each(l.tamilHundreds) { indian[Self.loose($1)] = .hundreds(($0 + 2) * 100) }
        each(l.hindi) { indian[Self.loose($1)] = $0 < 9 ? .unit($0 + 1) : .twoDigit($0 + 1) }
        for (w, v) in l.scales { indian[Self.loose(w)] = .scale(v) }
        for (w, v) in l.fractionNumbers { indian[Self.loose(w)] = .fixed(v) }
        for (w, v) in l.fractionShifts { indian[Self.loose(w)] = .offset(v) }
    }

    /// "chaalees", "chalis" → "chalis"; "gyarah", "gyara" → "gyara"; "sawa" → "sava".
    nonisolated static func loose(_ w: String) -> String {
        var s = w.replacingOccurrences(of: "ee", with: "i").replacingOccurrences(of: "oo", with: "u").replacingOccurrences(of: "w", with: "v")
        if s.hasSuffix("ah") { s.removeLast() }
        return String(s.reduce(into: [Character]()) { if $0.last != $1 { $0.append($1) } })
    }

    subscript(_ w: String) -> Word? { english[w] ?? indian[Self.loose(w)] }
    func isWeak(_ w: String) -> Bool { english[w] == nil && weak.contains(Self.loose(w)) }
    func isIndian(_ w: String) -> Bool { english[w] == nil && indian[Self.loose(w)] != nil }
}

/// Reads figures and number words into typed numbers with their currency.
struct NumberReader {
    let lexicon: ParserLexicon
    let words: NumberWords

    init(lexicon: ParserLexicon) { self.lexicon = lexicon; words = NumberWords(lexicon) }

    private static let afterAmount: Set<String> = ["for", "at", "on", "from", "using", "via", "paid", "to", "only", "in", "ka", "ki", "ke", "yesterday"]

    enum Atom { case word(NumberWords.Word, weak: Bool), digits(Double) }

    func atom(_ t: [EntryToken], _ i: Int) -> Atom? {
        guard i < t.count else { return nil }
        if let n = t[i].number { return .digits(n.value) }
        guard t[i].isWord else { return nil }
        let w = t[i].norm
        // "do sau" is often transcribed "do so".
        if w == "so", i > 0, case .unit? = words[t[i - 1].norm], words.isIndian(t[i - 1].norm) { return .word(.scale(100), weak: false) }
        return words[w].map { .word($0, weak: words.isWeak(w)) }
    }

    struct Reading { var value: Double; var certain = true; var scaled = false; var joined = false; var end: Int }

    /// Reads the longest number starting at `start`; nil when the words are better read as ordinary words.
    func number(in t: [EntryToken], at start: Int) -> Reading? {
        if let run = spelledDigits(t, start) { return run }

        enum Open { case nothing, unit, tens, closed, hundred, multiplicand }
        var total = 0.0, current: Double?, open = Open.nothing, lastScale = Double.infinity
        var r = Reading(value: 0, end: start)
        var strong = false, looseUnit = false
        var i = start

        reading: while let a = atom(t, i) {
            var value = 0.0
            var next = Open.closed
            switch a {
            case .digits(let v):
                strong = true
                if t[i].number?.doubt != nil { r.certain = false }
                value = v
                next = v < 10 && v == v.rounded() ? .unit : (v < 100 ? .multiplicand : .closed)
                if open == .multiplicand || (open == .unit && v < 10) { break reading }
                if open == .unit, t[i].text.count == 2 { r.certain = false }         // "1 20"
            case .word(let w, let isWeak):
                if !isWeak { strong = true }
                if t[i].norm == "so" { r.certain = false }
                if open == .unit, t[i - 1].number != nil, case .tens = w { r.certain = false }      // "6 fifty"
                switch w {
                case .unit(let v): value = Double(v); next = .unit
                    if open == .unit || open == .multiplicand { break reading }
                case .twoDigit(let v): value = Double(v)
                case .tens(let v): value = Double(v); next = .tens
                case .hundreds(let v): value = Double(v); next = .hundred
                case .fixed(let v): value = v; next = .multiplicand
                case .offset(let d):
                    guard case .word(let following, _)? = atom(t, i + 1) else { break reading }
                    switch following {
                    case .unit(let n), .twoDigit(let n): value = Double(n) + d; i += 1
                    case .scale: value = 1 + d
                    default: break reading
                    }
                    next = .multiplicand
                case .scale(let s):
                    r.scaled = true
                    if s == 100 {
                        guard open != .hundred, (current ?? 1) < 100 else { break reading }
                        current = (current ?? 1) * 100; open = .hundred
                    } else {
                        guard s < lastScale, current != nil || total == 0 else { break reading }
                        total += (current ?? 1) * s; current = nil; open = .nothing; lastScale = s
                    }
                    i += 1
                    if let resumed = skipAnd(t, i, after: open == .hundred ? 100 : lastScale) { i = resumed }
                    continue reading
                }
            }

            switch (current, open) {
            case (nil, _):
                guard value < lastScale else { break reading }
                // "two thousand five" is 2005 to some and 2500 to others.
                if total > 0, value < 10, next == .unit, t[i - 1].norm != "and", atom(t, i + 1) == nil { r.certain = false }
                current = value; open = next
            case (let c?, .hundred) where value < 100:
                looseUnit = value < 10
                current = c + value; open = next == .tens ? .tens : .closed
            case (let c?, .tens) where value < 10 && next == .unit:
                current = c + value; open = .multiplicand
            case (let c?, .unit) where c >= 1 && value >= 10 && value < 100:
                current = c * 100 + value                    // "two fifty", "two fifty five"
                open = next == .tens ? .tens : .closed
            case (let c?, _) where c >= 10 && c < 100 && value >= 10 && value < 100 && c == c.rounded():
                current = c * 100 + value; r.joined = true   // "sixteen fifty"
                open = next == .tens ? .tens : .closed
            default: break reading
            }
            i += 1

            if let c = current, let (fraction, end) = fraction(t, i, wordsOnly: t[i - 1].isWord && c < 10) {
                current = c + fraction; open = .multiplicand; i = end
            }
        }

        guard i > start, current != nil || total > 0 else { return nil }
        // "three hundred two coffees": 302, or 300 for two.
        if looseUnit, i < t.count, t[i].isWord, !lexicon.currency.contains(t[i].norm), !Self.afterAmount.contains(t[i].norm) { r.certain = false }
        // "do", "teen", "saath": a number only beside currency. "bees aur biscuit ke liye das rupaye" lists two prices; ask.
        let closesPhrase = i == start + 1 && start > 0 && (i == t.count || t[i].isSeparator) && t[start - 1].isWord
        if !strong, closesPhrase, t.indices.contains(where: { $0 > i && words.isIndian(t[$0].norm) && followedByCurrency(t, $0 + 1) }) { strong = true; r.certain = false }
        guard strong || followedByCurrency(t, i) || (start > 0 && lexicon.leadingCurrency.contains(t[start - 1].norm)) else { return nil }
        r.value = total + (current ?? 0); r.end = i
        return r
    }

    /// "point five", "and a half", "and half lakh". But "240 and half kg" is a price and then a half kilo.
    private func fraction(_ t: [EntryToken], _ i: Int, wordsOnly small: Bool) -> (Double, end: Int)? {
        guard i + 1 < t.count else { return nil }
        if t[i].norm == "point" {
            var digits = "", j = i + 1
            while let a = atom(t, j) {
                if case .word(.unit(let d), _) = a { digits += String(d) }
                else if case .digits = a, digits.isEmpty { digits = t[j].text; j += 1; break }
                else { break }
                j += 1
            }
            return Double("0." + digits).flatMap { digits.isEmpty ? nil : ($0, j) }
        }
        guard t[i].norm == "and" else { return nil }
        let article = t[i + 1].norm == "a"
        let half = article ? i + 2 : i + 1
        guard half < t.count, lexicon.halves.contains(t[half].norm) else { return nil }
        if case .word(.scale, _)? = atom(t, half + 1) { return (0.5, half + 1) }
        return small ? (0.5, half + 1) : nil
    }

    /// After a scale word, "and" continues the number only if what follows fits below that scale and isn't itself hundreds.
    private func skipAnd(_ t: [EntryToken], _ i: Int, after scale: Double) -> Int? {
        guard i + 1 < t.count, t[i].norm == "and", let a = atom(t, i + 1) else { return nil }
        if case .word(.scale(100), _)? = atom(t, i + 2) { return nil }
        switch a {
        case .digits(let v): return v < min(scale, 100) ? i + 1 : nil
        case .word(.unit, _):
            // "eighteen hundred and one jeans": the "one" counts the jeans.
            guard i + 2 < t.count, t[i + 2].isWord, atom(t, i + 2) == nil else { return i + 1 }
            return lexicon.currency.contains(t[i + 2].norm) || Self.afterAmount.contains(t[i + 2].norm) ? i + 1 : nil
        case .word(.twoDigit, _), .word(.tens, _): return i + 1
        default: return nil
        }
    }

    /// "one two five", "five double zero", "one oh five": three or more digits said one by one.
    private func spelledDigits(_ t: [EntryToken], _ start: Int) -> Reading? {
        var digits = "", i = start
        func digit(_ k: Int) -> Int? {
            guard k < t.count else { return nil }
            if t[k].norm == "oh" || t[k].norm == "o" { return digits.isEmpty ? nil : 0 }
            if case .word(.unit(let d), let weak)? = atom(t, k), !weak { return d }
            if case .digits(let v)? = atom(t, k), v < 10, t[k].text.count == 1 { return Int(v) }
            return nil
        }
        while i < t.count {
            let copies = ["double": 2, "triple": 3][t[i].norm]
            if let copies, let d = digit(i + 1) { digits += String(repeating: String(d), count: copies); i += 2 }
            else if let d = digit(i) { digits += String(d); i += 1 }
            else { break }
        }
        // A number word after the run means its last digit belongs there ("one two hundred").
        guard digits.count >= 3, digits.count <= 6, digits.first != "0", let v = Double(digits) else { return nil }
        if case .word? = atom(t, i) { return nil }
        return Reading(value: v, certain: false, end: i)
    }

    func followedByCurrency(_ t: [EntryToken], _ i: Int) -> Bool { i < t.count && t[i].isWord && lexicon.currency.contains(t[i].norm) || i < t.count && t[i].text == "₹" }

    /// Replaces each run of number tokens by one, with its currency and paise.
    func fold(_ t: [EntryToken]) -> [EntryToken] {
        var out: [EntryToken] = [], joined: [Int] = []
        let figures = t.filter { $0.number != nil }.count
        var i = 0
        while i < t.count {
            // "1/2 kg", "half kg"
            if i + 1 < t.count, lexicon.units[t[i + 1].norm] != nil {
                let parts = t[i].kind == .symbol ? t[i].text.split(separator: "/").compactMap { Double($0) } : []
                if let v = lexicon.halves.contains(t[i].norm) ? 0.5 : parts.count == 2 && parts[1] > 0 ? parts[0] / parts[1] : nil {
                    out.append(EntryToken(text: t[i].text, kind: .number(NumberValue(value: v)))); i += 1; continue
                }
            }
            let weakCount = i + 1 < t.count && lexicon.units[t[i + 1].norm] != nil && words.isWeak(t[i].norm) ? words[t[i].norm] : nil
            if case .unit(let v)? = weakCount { out.append(EntryToken(text: t[i].text, kind: .number(NumberValue(value: Double(v), isSmallWord: true)))); i += 1; continue }
            // "teen chai tees rupaye", "do chai 40": a weak word that opens a priced clause is a count.
            if case .unit(let v)? = words[t[i].norm], words.isWeak(t[i].norm), i == 0 || t[i - 1].isSeparator, i + 1 < t.count, t[i + 1].isWord, t[i + 1].norm != "so", words[t[i + 1].norm] == nil,
               t[(i + 1)...].prefix(while: { !$0.isSeparator }).indices.contains(where: { number(in: t, at: $0) != nil }) {
                out.append(EntryToken(text: t[i].text, kind: .number(NumberValue(value: Double(v), isSmallWord: true)))); i += 1; continue
            }
            guard let r = number(in: t, at: i) else { out.append(t[i]); i += 1; continue }

            var start = i, end = r.end, certain = r.certain
            var n = NumberValue(value: r.value, hasCurrency: r.scaled && lexicon.units[end < t.count ? t[end].norm : ""] == nil)
            func money() { n.hasCurrency = true }
            if end < t.count, t[end].isWord, n.value < 1_000 {
                if let m = lexicon.scaleLetters[t[end].norm] { n.value *= m; money(); end += 1 }
                // "2L car" is two lakh; with another figure present it is litres.
                else if t[end].text == "L", figures == 1 { n.value *= 100_000; money(); certain = false; end += 1 }
            }
            let isUnitNext = end < t.count && lexicon.units[t[end].norm] != nil
            let small = n.value >= 10 && n.value < 100 && n.value == n.value.rounded() && !n.hasCurrency && !isUnitNext
            // "to fifty", "too fifty": a misheard "two fifty". "for fifty for auto": a misheard "four fifty". Ask.
            if let last = out.last, small, !followedByCurrency(t, end) {
                let next = end < t.count ? t[end].norm : ""
                if ["to", "too"].contains(last.norm) { n.value += 200; certain = false; out.removeLast(); start -= 1 }
                else if last.norm == "for", ["for", "on"].contains(next), out.count < 3 { n.value += 400; certain = false; out.removeLast(); start -= 1 }
            }
            if let last = out.last, lexicon.leadingCurrency.contains(last.norm) { out.removeLast(); start -= 1; money() }
            if followedByCurrency(t, end) {
                money(); end += 1
                let p = end < t.count && t[end].norm == "and" ? end + 1 : end
                if let c = number(in: t, at: p), c.value < 100, c.end < t.count, lexicon.paise.contains(t[c.end].norm) { n.value += c.value / 100; end = c.end + 1 }
            } else if end < t.count, lexicon.paise.contains(t[end].norm), n.value < 100 { n.value /= 100; money(); end += 1 }

            n.value = (n.value * 100).rounded() / 100
            n.isSmallWord = !n.hasCurrency && r.end == i + 1 && t[i].isWord && n.value < 10
            let said = t[max(0, start)..<end].map(\.text).joined(separator: " ")
            if !certain { n.doubt = t[i..<end].compactMap { $0.number?.doubt }.first ?? "“\(said)”: \(Self.plain(n.value))?" }
            // "petrol 1 100": 1100 with a pause, or one for 100.
            if let last = out.last?.number, !last.hasCurrency, !n.hasCurrency, out.last?.text.count == 1, said.count == 3, said.allSatisfy(\.isNumber) {
                n.doubt = "\(said), or \(Self.plain(last.value * 1000 + n.value))?"
                n.choices = [last.value * 1000 + n.value]
            }
            if r.joined { joined.append(out.count) }
            out.append(EntryToken(text: said, kind: .number(n)))
            i = end
        }
        // "sixteen fifty" is 1650, unless something else was priced too: then it may be 16 and 50.
        if out.filter({ $0.number != nil }).count > 1 {
            for k in joined { if var n = out[k].number, n.doubt == nil { n.doubt = "“\(out[k].text)”: \(Self.plain(n.value))?"; out[k].kind = .number(n) } }
        }
        return out
    }

    nonisolated static func plain(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : String(v) }
}

/// Finds dates and times and replaces them by one `.when` token.
struct DateReader {
    let lexicon: ParserLexicon
    let numbers: NumberReader
    let reference: Date
    var calendar = Calendar.current

    private var today: Date { calendar.startOfDay(for: reference) }
    private func daysBack(_ n: Int) -> Date { calendar.date(byAdding: .day, value: -n, to: today) ?? today }
    private var nowMinute: Int { calendar.component(.hour, from: reference) * 60 + calendar.component(.minute, from: reference) }

    /// One expression while it is being read. `openClock`: "7 baje" is 7 am or 7 pm until a part of the day settles it.
    private struct Part { var day: Date?; var minute: Int?; var question: String?; var isDaypart = false; var openClock = false }

    func fold(_ t: [EntryToken]) -> [EntryToken] {
        var out: [EntryToken] = [], i = 0
        var lastDay: Date?       // what "the day before" counts from
        while i < t.count {
            guard var (w, end) = relative(t, i, to: lastDay) ?? read(t, i) ?? unresolved(t, i) else { out.append(t[i]); i += 1; continue }
            // "kal shaam 7 baje", "25 december at 5 pm" are one moment.
            while end < t.count {
                var j = end
                while j < t.count, ["at", "around", "on", "ko", "by", "ke"].contains(t[j].norm) { j += 1 }
                guard let (more, e) = read(t, j, afterDay: true) else { break }
                if let d = more.day {
                    if let have = w.day, have != d { w.question = "Which day?" }
                    w.day = d
                }
                add(more, to: &w)
                w.question = w.question ?? more.question
                end = e
            }
            if w.day == today, !w.isDaypart, let m = w.minute, m > nowMinute { w.question = w.question ?? "That time hasn't come yet. Yesterday?" }
            lastDay = w.day ?? lastDay
            var start = i
            while let last = out.last, last.isWord, ["on", "at", "around", "by", "dated", "since", "in"].contains(last.norm) { out.removeLast(); start -= 1 }
            if end < t.count, ["ko", "ki", "ka", "ke"].contains(t[end].norm) { end += 1 }
            out.append(EntryToken(text: t[start..<end].map(\.text).joined(separator: " "),
                             kind: .when(SpokenWhen(day: w.day, minuteOfDay: w.minute, question: w.question))))
            i = end
        }
        return out
    }

    /// "yesterday 80 for auto and the day before 95": counted from the day said earlier. With none said, ask.
    private func relative(_ t: [EntryToken], _ i: Int, to said: Date?) -> (Part, Int)? {
        let k = t[i].norm == "the" ? i + 1 : i
        guard k + 1 < t.count, ["day": ["before", "after"], "next": ["day"]][t[k].norm]?.contains(t[k + 1].norm) == true else { return nil }
        if k + 2 < t.count, ["yesterday", "tomorrow"].contains(t[k + 2].norm) { return nil }
        let step = t[k + 1].norm == "before" ? -1 : 1
        guard let said, let day = calendar.date(byAdding: .day, value: step, to: said) else {
            return (Part(day: nil, question: "Which day?"), k + 2)
        }
        return (Part(day: day, question: day > today ? "That date is in the future" : nil), k + 2)
    }

    /// "last month", "few days ago", "on diwali": a date was said, but not which one. Never let it pass for today.
    private func unresolved(_ t: [EntryToken], _ i: Int) -> (Part, Int)? {
        for phrase in lexicon.vagueDates {
            let words = phrase.split(separator: " ").map(String.init)
            if i + words.count <= t.count, zip(words, t[i...]).allSatisfy({ $0 == $1.norm }) { return (Part(question: "Which day?"), i + words.count) }
        }
        if ["on", "last", "during"].contains(t[i].norm), i + 1 < t.count, lexicon.movableFestivals.contains(t[i + 1].norm) { return (Part(question: "Which day?"), i + 2) }
        if t[i].norm == "ago" || t[i].norm == "pehle" { return (Part(question: "Which day?"), i + 1) }
        return nil
    }

    private func add(_ more: Part, to w: inout Part) {
        guard let m = more.minute else { return }
        guard let mine = w.minute else { w.minute = m; w.isDaypart = more.isDaypart; w.openClock = more.openClock; return }
        guard w.isDaypart != more.isDaypart else { return }
        let part = w.isDaypart ? mine : m, clock = w.isDaypart ? more : w
        if let c = clock.minute { w.minute = clock.openClock ? c % 720 + (part >= 720 ? 720 : 0) : c }
        w.isDaypart = false; w.openClock = false
    }

    /// One date or time expression starting at `i`.
    private func read(_ t: [EntryToken], _ i: Int, afterDay: Bool = false) -> (Part, Int)? {
        guard i < t.count, !t[i].isSeparator else { return nil }
        let w = t[i].norm
        func at(_ k: Int) -> String { i + k < t.count && !t[i + k].isSeparator ? t[i + k].norm : "" }

        // Clock times
        if t[i].kind == .symbol, w.contains(":") || w.contains(".") {
            let p = w.split { ":.".contains($0) }.compactMap { Int($0) }
            guard p.count == 2, p[0] < 24, p[1] < 60 else { return nil }
            let (part, used) = clock(p[0], p[1], suffix: at(1))
            return (part, i + 1 + used)
        }
        if let r = numbers.number(in: t, at: i), !r.scaled, r.value == r.value.rounded(), r.end < t.count, Self.meridiems.contains(t[r.end].norm) {
            let v = Int(r.value), h = v >= 100 ? v / 100 : v, m = v >= 100 ? v % 100 : 0
            if h < 24, m < 60 { return (clock(h, m, suffix: t[r.end].norm).0, r.end + 1) }
        }
        if w == "half" || w == "quarter", ["past", "to"].contains(at(1)), let (h, end) = count(t, i + 2), h <= 12 {
            let (part, used) = clock(h, 0, suffix: end < t.count ? t[end].norm : "")
            var p = part
            p.minute = p.minute.map { $0 + (w == "half" ? 30 : 15) * (at(1) == "past" ? 1 : -1) }
            return (p, end + used)
        }

        // Named days
        if w == "day", at(1) == "before", at(2) == "yesterday" { return (Part(day: daysBack(2)), i + 3) }
        // The recogniser writes "parson" for "parso", but "parson travels" is a name.
        if w == "parson", i + 1 == t.count || !t[i + 1].isWord || ["ka", "ki", "ke", "ko"].contains(at(1)) { return (Part(day: daysBack(2)), i + 1) }
        if let back = lexicon.dayWords[w] {
            return (Part(day: daysBack(back), question: back < 0 ? "Not spent yet. Which day?" : nil), i + 1)
        }
        if w == "last", at(1) == "night" { return (Part(day: daysBack(1), minute: 21 * 60, isDaypart: true), i + 2) }
        if w == "last", at(1) == "week" { return (Part(day: daysBack(7), question: "Which day last week?"), i + 2) }
        if ["on", "last"].contains(w), let md = lexicon.holidays[at(1)] { return calendarDay(md[1], md[0], nil).map { ($0, i + 2) } }

        // Parts of the day
        if let h = lexicon.dayparts[w], afterDay || lexicon.freeDayparts.contains(w) { return (daypart(h, afterDay), i + 1) }
        if ["this", "in"].contains(w) {
            let k = at(1) == "the" ? 2 : 1
            if let h = lexicon.dayparts[at(k)] { return (daypart(h, afterDay), i + k + 1) }
        }

        // N days ago
        if lexicon.halves.contains(w), at(1) == "an", at(2) == "hour", lexicon.agoWords.contains(at(3)) { return (ago(minutes: 30), i + 4) }
        let counted = ["a", "an", "one"].contains(w) ? (1, i + 1) : count(t, i)
        if let (n, u) = counted, n <= 60, u + 1 < t.count, lexicon.agoWords.contains(t[u + 1].norm) {
            switch lexicon.units[t[u].norm] {
            case "day": return (Part(day: daysBack(n)), u + 2)
            case "week": return (Part(day: daysBack(7 * n)), u + 2)
            case "month": return (Part(day: calendar.date(byAdding: .month, value: -n, to: today), question: "Which day?"), u + 2)
            case "hour": return (ago(minutes: 60 * n), u + 2)
            case "minute": return (ago(minutes: n), u + 2)
            default:
                // "two sundays ago": the last one, and one more week.
                if let target = weekday(String(t[u].norm.dropLast(t[u].norm.hasSuffix("s") ? 1 : 0)), short: false) {
                    let back = (calendar.component(.weekday, from: reference) - target + 6) % 7 + 1
                    return (Part(day: daysBack(back + 7 * (n - 1))), u + 2)
                }
            }
        }

        // 25/12, 2026-12-25
        if t[i].kind == .symbol, w.contains("/") || w.contains("-"), !lexicon.fixedNames.contains(w), lexicon.units[at(1)] == nil {
            let p = w.split { "/-".contains($0) }.compactMap { Int($0) }
            if p.count == 3, p[0] > 31 { return calendarDay(p[2], p[1], p[0]).map { ($0, i + 1) } }
            if p.count >= 2 { return calendarDay(p[0], p[1], p.count == 3 ? (p[2] < 100 ? 2000 + p[2] : p[2]) : nil).map { ($0, i + 1) } }
        }
        // 25 december, on the 25th, december 25
        if let (d, ordinal, end) = dayNumber(t, i) {
            let j = end < t.count && t[end].norm == "of" ? end + 1 : end
            if j < t.count, let m = month(t[j].norm) { return withYear(d, m, t, j + 1) }
            if j < t.count, ["tarikh", "tareekh"].contains(t[j].norm) { return thisMonth(d).map { ($0, j + 1) } }
            let on = i > 0 && t[i - 1].norm == "on" || i > 1 && t[i - 1].norm == "the" && t[i - 2].norm == "on"
            if ordinal, on || t[i].kind == .symbol { return thisMonth(d).map { ($0, end) } }
        }
        if t[i].isWord, let m = month(w), let (d, _, end) = dayNumber(t, i + 1) {
            // "december 15 thousand rent": the 15 is money.
            if case .word(.scale, _)? = numbers.atom(t, end) { return nil }
            if numbers.followedByCurrency(t, end) || end < t.count && lexicon.scaleLetters[t[end].norm] != nil { return nil }
            return withYear(d, m, t, end)
        }

        // Weekdays
        let qualified = ["last", "pichle", "pichli", "this", "on", "next"].contains(w)
        let name = at(qualified ? 1 : 0)
        if let target = weekday(name, short: qualified) {
            if !qualified, i > 0, ["at", "from", "in", "to", "for"].contains(t[i - 1].norm) { return nil }
            if lexicon.weekdayCompounds.contains(at(qualified ? 2 : 1)) { return nil }
            let end = i + (qualified ? 2 : 1)
            var back = calendar.component(.weekday, from: reference) - target
            if w == "next" { return (Part(day: daysBack(back >= 0 ? back - 7 : back), question: "Not spent yet. Which day?"), end) }
            if back < 0 || back == 0 && ["last", "pichle", "pichli"].contains(w) { back += 7 }
            return (Part(day: daysBack(back), question: back == 0 ? "Today or last \(name.capitalized)?" : nil), end)
        }
        return nil
    }

    private static let meridiems: Set<String> = ["am", "pm", "a.m", "p.m", "baje", "o'clock", "oclock"]

    private func clock(_ hour: Int, _ minute: Int, suffix: String) -> (Part, used: Int) {
        switch suffix.replacingOccurrences(of: ".", with: "") {
        case "pm": return (Part(minute: (hour % 12 + 12) * 60 + minute), 1)
        case "am": return (Part(minute: hour % 12 * 60 + minute), 1)
        default:
            // No am or pm: 1 to 6 is the afternoon.
            let h = (1...6).contains(hour) ? hour + 12 : hour
            return (Part(minute: h * 60 + minute, openClock: (1...12).contains(hour)), Self.meridiems.contains(suffix) ? 1 : 0)
        }
    }

    /// "This evening" said at 4 pm only means today: no clock time is better than one still to come.
    private func daypart(_ hour: Int, _ afterDay: Bool) -> Part {
        if !afterDay, hour * 60 > nowMinute { return Part(day: today) }
        return Part(day: afterDay ? nil : today, minute: hour * 60, isDaypart: true)
    }

    private func ago(minutes: Int) -> Part {
        let d = calendar.date(byAdding: .minute, value: -minutes, to: reference) ?? reference
        return Part(day: calendar.startOfDay(for: d), minute: calendar.component(.hour, from: d) * 60 + calendar.component(.minute, from: d))
    }

    private func count(_ t: [EntryToken], _ i: Int) -> (Int, end: Int)? {
        if let r = numbers.number(in: t, at: i) { return r.scaled || r.value != r.value.rounded() || r.value > 1000 ? nil : (Int(r.value), r.end) }
        guard i < t.count, t[i].isWord else { return nil }
        switch numbers.words[t[i].norm] { case .unit(let v)?, .twoDigit(let v)?: return (v, i + 1); default: return nil }
    }

    private func month(_ w: String) -> Int? {
        guard w.count >= 3 else { return nil }
        return lexicon.months.firstIndex { $0 == w || $0.prefix(3) == w || w == "sept" && $0 == "september" }.map { $0 + 1 }
    }

    private func weekday(_ w: String, short: Bool) -> Int? {
        lexicon.weekdays.firstIndex { $0.split(separator: "/").contains { $0 == w } || short && w.count >= 3 && $0.prefix(3) == w.prefix(3) && $0.hasPrefix(w) }.map { $0 + 1 }
    }

    private func dayNumber(_ t: [EntryToken], _ i: Int) -> (day: Int, ordinal: Bool, end: Int)? {
        guard i < t.count else { return nil }
        let w = t[i].norm
        if t[i].kind == .symbol {
            guard ["st", "nd", "rd", "th"].contains(String(w.suffix(2))), let d = Int(w.dropLast(2)), (1...31).contains(d) else { return nil }
            return (d, true, i + 1)
        }
        if case .tens(let v)? = numbers.words[w], v <= 30, i + 1 < t.count, let o = lexicon.ordinals.firstIndex(of: t[i + 1].norm), o < 9, v + o + 1 <= 31 {
            return (v + o + 1, true, i + 2)
        }
        if let o = w == "thirtieth" ? 29 : lexicon.ordinals.firstIndex(of: w) { return (o + 1, true, i + 1) }
        guard let r = numbers.number(in: t, at: i), !r.scaled, r.value >= 1, r.value <= 31, r.value == r.value.rounded() else { return nil }
        return (Int(r.value), false, r.end)
    }

    private func withYear(_ d: Int, _ m: Int, _ t: [EntryToken], _ end: Int) -> (Part, Int)? {
        // "25 december 2026": a price of 2026 right after a date is the rarer reading.
        if end < t.count, t[end].text.count == 4, let y = Int(t[end].text), (2015...2100).contains(y) { return calendarDay(d, m, y).map { ($0, end + 1) } }
        return calendarDay(d, m, nil).map { ($0, end) }
    }

    private func thisMonth(_ day: Int) -> Part? {
        let c = calendar.dateComponents([.year, .month, .day], from: reference)
        guard let y = c.year, let m = c.month, let d = c.day else { return nil }
        return day <= d ? calendarDay(day, m, y) : m == 1 ? calendarDay(day, 12, y - 1) : calendarDay(day, m - 1, y)
    }

    /// Without a year, the most recent past occurrence. In the future or about a year back, ask.
    private func calendarDay(_ day: Int, _ month: Int, _ year: Int?) -> Part? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        func make(_ y: Int) -> Date? {
            calendar.date(from: DateComponents(year: y, month: month, day: day)).flatMap { calendar.component(.day, from: $0) == day ? $0 : nil }
        }
        let thisYear = calendar.component(.year, from: reference)
        guard var d = make(year ?? thisYear) ?? make(thisYear - 1) else { return nil }
        if year == nil, d > today, let earlier = make(thisYear - 1) { d = earlier }
        let age = calendar.dateComponents([.day], from: d, to: today).day ?? 0
        return Part(day: d, question: age < 0 ? "That date is in the future" : age > 180 ? "That is \(age) days ago. Right?" : nil)
    }
}
