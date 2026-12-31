import Foundation

/// A word on a page. `top` grows downwards.
nonisolated struct PageWord: Equatable, Sendable {
    let text: String
    let left: Double, right: Double, top: Double, bottom: Double

    var middle: Double { (top + bottom) / 2 }
    var center: Double { (left + right) / 2 }
    var height: Double { bottom - top }
}

/// Rebuilds the table of a printed statement from the places of its words. Lines and boxes are ignored, as half of the banks
/// draw none.
///
/// The headings give the columns. A figure belongs to the heading it stands nearest to, and any other word to the
/// column whose gaps enclose it. A payment is one line with a date and a figure; what is printed around it, without either, is
/// the rest of its description.
nonisolated enum StatementLayout {

    struct Table {
        /// The headings first.
        var rows: [[String]]
        var around: String
    }

    /// The tables, one for each account in the file.
    static func tables(_ pages: [[PageWord]]) -> [Table] {
        let pages = pages.map { lines($0.flatMap(split)) }
        var tables: [Table] = [], main: [Column] = [], columns: [Column] = [], rows: [[String]] = [], around: [String] = [], ending: String?, style: Bool?
        func finish() {
            if !main.isEmpty, !rows.isEmpty { tables.append(Table(rows: [main.map(\.name)] + rows, around: around.joined(separator: "\n"))) }
            (main, columns, rows, around) = ([], [], [], [])
        }
        for page in pages {
            // Headings are printed again on most pages, and stand elsewhere when a page has other margins. A page can also
            // hold a second table, such as payments abroad.
            var rest = page[...], isNew = false
            while !rest.isEmpty {
                let found = headings(rest)
                var body = Array(rest[..<(found?.lines.lowerBound ?? rest.endIndex)])
                // Another account's number right above its own table.
                var title: [Line] = []
                let end = body.lastIndex { line in line.words.contains { isMoney($0.text) } && StatementDates.first(in: line.text) != nil } ?? -1
                if found != nil, let at = body.indices.last(where: { $0 > end && StatementReader.ending(in: body[$0].text, atLeast: 5) != nil }) ?? body.indices.last(where: { $0 > end && StatementReader.ending(in: body[$0].text, atLeast: 3) != nil }) {
                    let number = StatementReader.ending(in: body[at].text, atLeast: 3)
                    if !rows.isEmpty || !columns.isEmpty, let number, ending != nil, number != ending {
                        title = Array(body[at...])
                        body = Array(body[..<at])
                    }
                    ending = number
                }
                if columns.isEmpty { around += body.map(\.text) } else if !body.isEmpty {
                    let read = Self.rows(body, fitted(columns, to: body), startsAbove: &style, last: isNew ? nil : rows.last.map { _ in [String](repeating: "", count: columns.count) })
                    around += read.left
                    if !isNew, let end = read.end, !rows.isEmpty { rows[rows.count - 1] = joined(rows[rows.count - 1], moved(end, from: columns, to: main)) }
                    rows += read.rows.map { moved($0, from: columns, to: main) }
                }
                if !title.isEmpty {
                    finish()
                    around = title.map(\.text)
                }
                guard let found else { break }
                rest = rest[found.lines.upperBound...]
                isNew = true
                if main.isEmpty { main = found.columns }
                columns = Set(found.columns.compactMap(\.money)) == Set(main.compactMap(\.money)) ? found.columns : []
            }
        }
        finish()
        return tables.isEmpty ? unnamed(pages).map { [$0] } ?? [] : tables
    }

    /// The cells of one table under the headings of another. Text without a place of its own goes with the description.
    private static func moved(_ row: [String], from columns: [Column], to main: [Column]) -> [String] {
        guard columns.map(\.name) != main.map(\.name) else { return row }
        var cells = [String](repeating: "", count: main.count), used = Set<Int>()
        for (i, column) in columns.enumerated() where i < row.count && !row[i].isEmpty {
            if let place = main.indices.first(where: { !used.contains($0) && main[$0].heading == column.heading }) {
                cells[place] = row[i]
                used.insert(place)
            }
        }
        return cells
    }

    /// A list without headings, such as a mini statement: every line that starts with a day and has an amount.
    private static func unnamed(_ pages: [[Line]]) -> Table? {
        var rows: [[String]] = [], around: [String] = [], isBalanced = 0
        for line in pages.joined() {
            let start = line.words.prefix(3).map(\.text).joined(separator: " ")
            let day = start.range(of: #"^(\d{1,2}[-/. ]([A-Za-z]{3,9}|\d{1,2})([-/. ,]+'?\d{2,4})?|[A-Za-z]{3,9} \d{1,2})(?![\d/:-])"#, options: .regularExpression)
            let figures = line.words.filter { isMoney($0.text) }
            if let day, !figures.isEmpty {
                let date = String(start[day]), count = date.split(separator: " ").count
                let rest = line.words.dropFirst(count), side = rest.last.map { isSide($0.text) ? " " + $0.text : "" } ?? ""
                if figures.count > 1 { isBalanced += 1 }
                rows.append([date, rest.filter { !isMoney($0.text) && !isSide($0.text) }.map(\.text).joined(separator: " "),
                             figures.dropLast().last?.text ?? "", figures[figures.count - 1].text + side])
            } else {
                // "CR" is printed under the amount by some cards.
                if line.words.count == 1, isSide(line.text), !rows.isEmpty { rows[rows.count - 1][3] += " " + line.text } else { around.append(line.text) }
            }
        }
        guard rows.count >= 3 else { return nil }
        // Two figures on most lines are the amount and the balance. On a few, the first is in another currency.
        let hasBalance = isBalanced * 2 > rows.count
        let list = rows.map { hasBalance ? $0[2].isEmpty ? [$0[0], $0[1], $0[3], ""] : $0 : [$0[0], $0[1], $0[3], ""] }
        return Table(rows: [["Date", "Description", "Amount", hasBalance ? "Balance" : ""]] + list, around: around.joined(separator: "\n"))
    }

    /// A page of plain text, where every character is as wide as the next.
    static func page(_ text: String) -> [PageWord] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().flatMap { row, line in
            var words: [PageWord] = [], word = "", start = 0
            for (column, character) in (Array(line) + [" "]).enumerated() {
                if !character.isWhitespace {
                    if word.isEmpty { start = column }
                    word.append(character)
                } else if !word.isEmpty {
                    words.append(PageWord(text: word, left: Double(start) * 6, right: Double(column) * 6, top: Double(row) * 12, bottom: Double(row) * 12 + 11.5))
                    word = ""
                }
            }
            return words
        }
    }

    // MARK: Lines

    struct Line {
        var words: [PageWord]
        var top: Double { words.map(\.top).min() ?? 0 }
        var bottom: Double { words.map(\.bottom).max() ?? 0 }
        var middle: Double { words.map(\.middle).reduce(0, +) / Double(max(words.count, 1)) }
        var height: Double { words.map(\.height).sorted()[words.count / 2] }
        var text: String { words.map(\.text).joined(separator: " ") }
    }

    static func lines(_ words: [PageWord]) -> [Line] {
        // Kept beside each line, as working them out again for every word takes minutes on a file without line breaks.
        var lines: [(words: [PageWord], middles: Double, heights: [Double])] = []
        for word in words.sorted(by: { $0.middle < $1.middle }) {
            if let last = lines.last, abs(last.middles / Double(last.words.count) - word.middle) <= max(min(last.heights[last.words.count / 2], word.height) * 0.45, 1.5) {
                let i = lines.count - 1
                lines[i].words.append(word)
                lines[i].middles += word.middle
                lines[i].heights.insert(word.height, at: lines[i].heights.firstIndex { $0 >= word.height } ?? lines[i].heights.count)
            } else { lines.append(([word], word.middle, [word.height])) }
        }
        return lines.map { Line(words: $0.words.sorted { $0.left < $1.left }) }
    }

    /// Two right-aligned figures can come out as one word, "1,234.0012,345.00". Money has two decimals, so it can be told.
    private static func split(_ word: PageWord) -> [PageWord] {
        guard word.text.range(of: #"^(\d[\d,]*\.\d{2}(?i:cr|dr)?){2,}$"#, options: .regularExpression) != nil, let regex = try? NSRegularExpression(pattern: #"\d[\d,]*\.\d{2}(?i:cr|dr)?(?=\d)"#) else { return [word] }
        let text = word.text as NSString
        var cuts = regex.matches(in: word.text, range: NSRange(location: 0, length: text.length)).map { $0.range.location + $0.range.length }
        cuts = [0] + cuts + [text.length]
        let width = (word.right - word.left) / Double(text.length)
        return zip(cuts, cuts.dropFirst()).map { from, to in
            PageWord(text: text.substring(with: NSRange(location: from, length: to - from)), left: word.left + Double(from) * width, right: word.left + Double(to) * width, top: word.top, bottom: word.bottom)
        }
    }

    // MARK: Columns

    struct Column {
        var name: String, left: Double, right: Double
        /// What belongs to it, up to the gaps on both sides.
        var from = -Double.infinity, to = Double.infinity
        var center: Double { (left + right) / 2 }
        var heading: StatementReader.Heading? { StatementReader.heading(name) }
        var isMoney: Bool { money != nil }
        var money: StatementReader.Heading? { heading.flatMap { [.debit, .credit, .amount, .balance].contains($0) || $0 == .side && name.count > 5 ? $0 : nil } }
        func distance(to word: PageWord) -> Double { max(left - word.right, word.left - right, 0) }
    }

    /// One to three lines that together name a date and money.
    private static func headings(_ lines: ArraySlice<Line>) -> (columns: [Column], lines: Range<Int>)? {
        typealias Found = (columns: [Column], lines: Range<Int>, score: Int)
        func best(from start: Int) -> Found? {
            var best: Found?
            for count in 1...3 where start + count <= lines.endIndex {
                let block = Array(lines[start..<(start + count)])
                // No heading is this long, but a file without line breaks is.
                if block[count - 1].words.count > 60 { break }
                // The heading's own lines are close together.
                if count > 1, block[count - 1].top - block[count - 2].bottom > block[0].height * 1.2 { break }
                if count > 1, block[count - 1].words.contains(where: { isMoney($0.text) }) { break }
                let columns = cells(block), kinds = columns.map(\.heading)
                let hasDate = kinds.contains(.date) || kinds.contains(.valueDate), hasMoney = columns.contains(where: \.isMoney)
                let known = kinds.compactMap { $0 }.filter { $0 != .other }.count
                guard hasDate, hasMoney, known >= 3, !isPlan(columns), isFollowedByRows(columns, lines[(start + count)...]) else { continue }
                // Most columns named, least left over. A line that adds nothing is already a row, and one with a number is from above.
                let exact = kinds.count { $0 == .debit || $0 == .credit || $0 == .balance }
                let score = known * 3 + exact - kinds.count { $0 == nil || $0 == .other } - 4 * columns.count { hasDigit($0.name) }
                if best == nil || score > best!.score { best = (columns, start..<(start + count), score) }
            }
            return best
        }
        for start in lines.indices {
            guard var found = best(from: start) else { continue }
            // The table's title may stand right above.
            for next in (start + 1)..<min(start + 3, lines.endIndex) { if let other = best(from: next), other.score > found.score { found = other } }
            return (found.columns, found.lines)
        }
        return nil
    }

    /// Loans and instalments are listed with dates and amounts, but what was paid is in the main table already.
    private static func isPlan(_ columns: [Column]) -> Bool {
        StatementReader.has(#"\b(emi|loan|tenure|principal|instal?lments?|outstanding|maturity)\b"#, columns.map(\.name).joined(separator: " "))
    }

    /// A payment soon follows, with its date under the date and its amount under one of the amounts. Summaries name dates and
    /// amounts too.
    private static func isFollowedByRows(_ columns: [Column], _ lines: ArraySlice<Line>) -> Bool {
        let dates = columns.filter { $0.heading == .date || $0.heading == .valueDate }, money = columns.filter(\.isMoney)
        return lines.prefix(12).contains { line in
            guard line.words.contains(where: { word in word.text.contains(where: \.isNumber) && !isMoney(word.text) && dates.contains { $0.distance(to: word) < 25 } }) else { return false }
            return line.words.contains { word in isMoney(word.text) && money.contains { $0.distance(to: word) < 60 } }
                // Without paise, a number right below the heading of a line that begins with a date.
                || StatementDates.first(in: line.words.prefix(3).map(\.text).joined(separator: " ")) != nil && line.words.contains { word in isFigure(word.text) && money.contains { $0.distance(to: word) < 6 } }
        }
    }

    /// Words close together are one heading, and so are those above each other.
    private static func cells(_ block: [Line]) -> [Column] {
        var cells: [Column] = []
        for line in block {
            var parts: [Column] = []
            for word in line.words {
                if var last = parts.last, word.left - last.right < max(word.height, 4) * 0.55, !startsColumn(last.name, word.text) {
                    last.name += " " + word.text
                    last.right = word.right
                    parts[parts.count - 1] = last
                } else { parts.append(Column(name: word.text, left: word.left, right: word.right)) }
            }
            for part in parts {
                if let i = cells.firstIndex(where: { min($0.right, part.right) - max($0.left, part.left) > 0 }) {
                    // "With-" above "drawal".
                    cells[i].name = cells[i].name.hasSuffix("-") ? cells[i].name.dropLast() + part.name : cells[i].name + " " + part.name
                    cells[i].left = min(cells[i].left, part.left)
                    cells[i].right = max(cells[i].right, part.right)
                } else { cells.append(part) }
            }
        }
        return cells.sorted { $0.left < $1.left }
    }

    /// "Debit Credit Balance" printed close together is three headings, and "Debit Particulars" two.
    private static func startsColumn(_ name: String, _ word: String) -> Bool {
        let money: Set = ["debit", "credit", "balance", "withdrawal", "withdrawals", "deposit", "deposits"]
        let before = name.lowercased().split(separator: " ").map(String.init), next = word.lowercased()
        if money.contains(next) { return !before.allSatisfy { ["closing", "running", "available", "opening", "amount", "ledger"].contains($0) } }
        return before.last.map(money.contains) ?? false && next.first?.isLetter == true && !["amount", "amt", "amt.", "inr", "rs", "rs.", "in", "and", "or", "card"].contains(next)
    }

    /// Between two headings, the column ends where next to nothing is printed. A few lines may cross it, such as a total.
    private static func fitted(_ columns: [Column], to lines: [Line]) -> [Column] {
        var columns = columns
        let money = lines.indices.filter { lines[$0].words.contains { isMoney($0.text) } && lines[$0].words.contains { hasDigit($0.text) && !isMoney($0.text) } }
        guard let first = money.first, let last = money.last else { return columns }
        let lines = lines[first...last], few = lines.count / 20
        for i in columns.indices.dropLast() {
            let from = Int(columns[i].center), to = max(Int(columns[i + 1].center), from + 1)
            var covered = [Int](repeating: 0, count: to - from)
            for word in lines.flatMap(\.words) where Int(word.right) >= from && Int(word.left) < to {
                for x in max(Int(word.left) - from, 0)..<max(min(Int(word.right.rounded(.up)) - from, to - from), max(Int(word.left) - from, 0)) { covered[x] += 1 }
            }
            var widest = 0..<0, start: Int?
            for x in 0...covered.count {
                if x < covered.count, covered[x] <= few { start = start ?? x } else {
                    if let from = start, x - from > widest.count { widest = from..<x }
                    start = nil
                }
            }
            columns[i].to = widest.count > 1 ? Double(from) + Double(widest.lowerBound + widest.upperBound) / 2 : (columns[i].right + columns[i + 1].left) / 2
            columns[i + 1].from = columns[i].to
        }
        return columns
    }

    private static func column(of word: PageWord, in columns: [Column]) -> Int {
        if isMoney(word.text) || isSide(word.text) {
            let money = columns.indices.filter { columns[$0].isMoney }
            if let nearest = money.min(by: { (columns[$0].distance(to: word), abs(columns[$0].right - word.right)) < (columns[$1].distance(to: word), abs(columns[$1].right - word.right)) }),
               columns[nearest].distance(to: word) < 60, word.left >= columns[nearest].from - 40 || columns[nearest].from == -.infinity {
                // Money in a description stands inside its column.
                if let text = columns.indices.first(where: { !columns[$0].isMoney && word.left >= columns[$0].from && word.right <= columns[$0].to }), columns[nearest].distance(to: word) > 0 { return text }
                return nearest
            }
        }
        return columns.firstIndex { word.center < $0.to } ?? columns.count - 1
    }

    // MARK: Rows

    /// - Parameters:
    ///   - startsAbove: whether descriptions begin above their line, once that is known from a page.
    ///   - last: the last row of the page before, whose description can go on at the top of this one.
    /// - Returns: `end` is what belongs to that last row.
    private static func rows(_ lines: [Line], _ columns: [Column], startsAbove: inout Bool?, last: [String]?) -> (rows: [[String]], end: [String]?, left: [String]) {
        let dateColumns = columns.indices.filter { columns[$0].heading == .date || columns[$0].heading == .valueDate }
        let cells = lines.map { line in
            var cells = [String](repeating: "", count: columns.count)
            for word in line.words {
                let i = column(of: word, in: columns)
                cells[i] += (cells[i].isEmpty ? "" : " ") + word.text
            }
            return cells
        }
        /// A line with a figure is a payment, a balance or a total. Everything else can only add words to one.
        let anchors = lines.indices.filter { i in
            let isDated = dateColumns.contains { StatementDates.first(in: cells[i][$0]) != nil }
            return columns.indices.contains { columns[$0].isMoney && (isMoney(cells[i][$0]) || isDated && isFigure(cells[i][$0])) }
        }
        guard let first = anchors.first else { return ([], nil, lines.map(\.text)) }
        var rows: [[String]] = [], end = last
        let height = lines.map(\.height).sorted()[lines.count / 2]

        /// Words that can belong to a description: none under a figure's heading, and no sentence across the whole page.
        func canContinue(_ i: Int) -> Bool {
            let used = columns.indices.filter { !cells[i][$0].isEmpty }
            guard !used.contains(where: { columns[$0].isMoney && !isSide(cells[i][$0]) }), !isFooter(lines[i].text) else { return false }
            return used.contains { !columns[$0].isMoney }
        }
        // A line between two payments belongs to the nearer one; when both are as near, to where descriptions start here.
        var owner = [Int: Int]()
        for (place, anchor) in anchors.enumerated() {
            let next = place + 1 < anchors.count ? anchors[place + 1] : lines.count
            let between = Array((anchor + 1)..<next)
            guard !between.isEmpty else { continue }
            // Where the space between lines is widest, one row ends and the next begins.
            let chain = [anchor] + between + (next < lines.count ? [next] : [])
            let gaps = zip(chain, chain.dropFirst()).map { lines[$1].top - lines[$0].bottom }
            var cut = between.count
            if next < lines.count {
                let widest = gaps.max() ?? 0, others = gaps.filter { $0 < widest - 0.8 }
                if others.count == gaps.count - 1, let at = gaps.firstIndex(of: widest) {
                    cut = at
                    if startsAbove == nil { startsAbove = at < between.count }
                } else if startsAbove == true {
                    // Printed around the middle of the row: half above, half below.
                    cut = between.count { lines[$0].middle - lines[anchor].middle <= lines[next].middle - lines[$0].middle }
                }
            }
            var previous = anchor
            for i in between.prefix(cut) {
                guard canContinue(i), lines[i].top - lines[previous].bottom < height * 1.1 else { break }
                owner[i] = anchor
                previous = i
            }
            previous = next
            for i in between.dropFirst(cut).reversed() where next < lines.count {
                guard canContinue(i), lines[previous].top - lines[i].bottom < height * 1.1 else { break }
                owner[i] = next
                previous = i
            }
        }
        // Above the first payment: the end of the row before the page break, or the start of this one.
        var previous = first
        for i in (0..<first).reversed() {
            guard canContinue(i), lines[previous].top - lines[i].bottom < height * 1.1 else { break }
            if startsAbove == false || last != nil && startsAbove != true { owner[i] = -1 } else { owner[i] = first }
            previous = i
        }

        for i in lines.indices where owner[i] == -1 { end = end.map { joined($0, cells[i]) } }
        for anchor in anchors {
            var row = [String](repeating: "", count: columns.count)
            for i in lines.indices where i == anchor || owner[i] == anchor { row = joined(row, cells[i]) }
            rows.append(row)
        }
        // Totals and balances have a figure but no date. They can still say where the balances start.
        let left = lines.indices.filter { i in owner[i] == nil && (!anchors.contains(i) || dateColumns.allSatisfy { cells[i][$0].isEmpty }) }.map { lines[$0].text }
        return (rows, end, left)
    }

    private static func joined(_ row: [String], _ more: [String]) -> [String] {
        zip(row, more).map { $0.isEmpty ? $1 : $1.isEmpty ? $0 : $0 + " " + $1 }
    }

    // MARK: Words

    static func isMoney(_ text: String) -> Bool {
        text.range(of: #"^\W{0,3}(?i:rs\.?|inr|c|`)?\W{0,2}\d[\d,]*\.\d{2}\s?\)?\(?(?i:cr|dr|c|d)?\.?\)?$|^[-+−–]?\s?₹\s?\d[\d,]*(\.\d)?$"#, options: .regularExpression) != nil
    }

    /// Any number that a heading for money can have below it, on a line with a date: "500", "1,200", "450.5". What it is worth
    /// is decided later, so that nothing printed there goes missing without a word.
    private static func isFigure(_ text: String) -> Bool {
        text.count <= 16 && text.range(of: #"^\W{0,3}(?i:rs\.?|inr)?\W{0,2}\d[\d,. ]*\)?\s?\(?(?i:cr|dr)?\.?\)?$"#, options: .regularExpression) != nil
    }

    private static func isSide(_ text: String) -> Bool { ["cr", "dr", "cr.", "dr.", "(cr)", "(dr)", "c", "d"].contains(text.lowercased()) }

    private static func hasDigit(_ text: String) -> Bool { text.contains(where: \.isNumber) }

    private static func isFooter(_ text: String) -> Bool {
        StatementReader.has(#"^\W*page\s*(no\.?)?\s*:?\s*\d+|\bpage \d+ of \d+|computer[- ]generated|does not require|registered office|customer care|toll[- ]free|^\W*(end of|\*+)|disclaimer|statement summary|\bgstin?\b.*\d|www\.|https?:"#, text)
    }
}
