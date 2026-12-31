import Foundation

/// The rows of a CSV or a sheet as text, and what can be told from them before anyone maps a column. Nothing here guesses
/// about money quietly: what can't be read is counted, so it can be shown.
nonisolated enum ImportTable {

    // MARK: CSV

    /// Commas, semicolons (Excel in much of Europe) or tabs. Quoted fields can hold any of them, and line breaks.
    static func rows(fromCSV text: String) -> [[String]] {
        // One bank separates with "~|~", and another writes ="0012" so that Excel keeps the zeros.
        let text = (text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text).replacingOccurrences(of: "~|~", with: "\t")
        let separator = Self.separator(in: text)
        var rows: [[String]] = [], row: [String] = [], field = "", isQuoted = false
        func endField() { row.append(field.trimmingCharacters(in: .whitespacesAndNewlines)); field = "" }
        func endRow() {
            endField()
            if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
            row = []
        }
        var characters = text.makeIterator(), next = characters.next()
        while let c = next {
            next = characters.next()
            if isQuoted {
                if c != "\"" { field.append(c) }
                else if next == "\"" { field.append(c); next = characters.next() }
                else { isQuoted = false }
            } else if c == "\"", field.allSatisfy({ $0.isWhitespace || $0 == "=" }) { isQuoted = true; field = "" }
            else if c == separator { endField() }
            else if c.isNewline { endRow() }
            else { field.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    private static func separator(in text: String) -> Character {
        let lines = text.split(whereSeparator: \.isNewline).prefix(20)
        // Whichever splits the most lines, and splits them most.
        let scored = ([",", ";", "\t"] as [Character]).map { c in (c, lines.reduce(0) { $0 + $1.filter { $0 == c }.count }) }
        return scored.max { $0.1 < $1.1 }.flatMap { $0.1 > 0 ? $0.0 : nil } ?? ","
    }

    // MARK: Headers

    private static let amountWords = ["amount", "debit", "withdrawal", "spent", "total", "paid", "cost", "price", "sum"]

    /// The row that names a date and an amount.
    static func headerRow(_ rows: [[String]]) -> Int? {
        rows.prefix(60).firstIndex { row in
            let cells = row.map { $0.lowercased() }
            return cells.contains { $0.contains("date") && $0.count < 30 }
                && cells.contains { cell in cell.count < 40 && amountWords.contains(where: cell.contains) && !cell.contains("date") }
        }
    }

    /// Bank statements start with the name, the address and the account; the table begins below them. Without a named row,
    /// the first with two cells is taken.
    static func fromHeader(_ rows: [[String]]) -> [[String]] {
        guard let start = headerRow(rows) ?? rows.firstIndex(where: { $0.filter { !$0.isEmpty }.count >= 2 }) else { return [] }
        let width = rows[start...].map(\.count).max() ?? 0
        return rows[start...].map { $0 + Array(repeating: "", count: width - $0.count) }
    }

    /// A first guess at the columns. The first that fits wins, and no column is used twice. Date and amount stay empty when
    /// nothing is named like one: a wrong column of numbers would import as money.
    static func suggestedMapping(_ headers: [String]) -> ImportManager.ColumnMapping {
        let names = headers.map { $0.lowercased() }
        var used = Set<Int>()
        func find(_ words: [String], not wrong: [String] = []) -> Int? {
            for word in words {
                let fits = names.indices.filter { i in !used.contains(i) && names[i].contains(word) && !wrong.contains { Self.has($0, in: names[i]) } }
                if let i = fits.first(where: { names[$0] == word }) ?? fits.first { used.insert(i); return i }
            }
            return nil
        }
        var mapping = ImportManager.ColumnMapping()
        mapping.dateCol = find(["date", "day", "time"])
        mapping.amountCol = find(amountWords, not: ["balance", "credit", "deposit", "by", "to"])
        mapping.categoryCol = find(["category", "type"])
        mapping.merchantCol = find(["merchant", "payee", "paid to", "shop", "store", "vendor", "description", "narration", "particulars", "details", "item", "name"], not: ["account"])
        mapping.accountCol = find(["account", "card", "wallet", "paid by", "payment mode", "bank"], not: ["number", "no."])
        mapping.noteCol = find(["note", "memo", "comment", "remark"])
        return mapping
    }

    /// Short words only as whole ones: "total" is not "to".
    private static func has(_ word: String, in name: String) -> Bool {
        word.count > 2 ? name.contains(word) : name.split { !$0.isLetter }.contains { $0 == word }
    }

    // MARK: Amounts

    /// A whole column, since "1.250" alone could be either: where the others are written "12,50", it is over a thousand.
    static func amounts(_ column: [String]) -> [Double?] {
        let stopsGroup = column.contains { $0.range(of: #"\d,\d{1,2}(\D|$)"#, options: .regularExpression) != nil }
        return column.map { amount($0, stopsGroup: stopsGroup) }
    }

    /// "₹1,234.50", "450.00 Dr", "500/-", "(300)", "1.234,50". Below zero is money the other way: "Cr", a minus or brackets.
    ///
    /// Only one number, with at most a currency, a sign and Dr or Cr around it. "2 x 50" and "Milk 2" are not amounts, and
    /// saying so is better than a wrong one.
    static func amount(_ text: String, stopsGroup: Bool = false) -> Double? {
        // Only these group digits. An ordinary space could stand between two numbers.
        var text = text.replacingOccurrences(of: #"(?<=\d)[\u00A0\u202F'’](?=\d{3})"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "−", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        var isOther = text.hasPrefix("(") && text.hasSuffix(")") && !text.dropFirst().contains("(")
        if isOther { text = String(text.dropFirst().dropLast()) }

        guard let range = text.range(of: #"\.?\d[\d.,]*"#, options: .regularExpression) else { return nil }
        // "Rs.450": the stop belongs to the word.
        var digits = String(text[range]), before = String(text[..<range.lowerBound]), after = String(text[range.upperBound...])
        if digits.hasPrefix("."), before.last?.isLetter == true { digits.removeFirst(); before += "." }
        while digits.last == "." || digits.last == "," { digits.removeLast() }
        guard let value = number(digits, stopsGroup: stopsGroup) else { return nil }

        after = after.trimmingCharacters(in: .whitespaces)
        if after.hasPrefix("/-") || after.hasPrefix("/=") { after.removeFirst(2) }
        let side = after.range(of: #"(?i)\b(dr|cr)\.?$"#, options: .regularExpression)
        if let side {
            isOther = isOther || after[side].lowercased().hasPrefix("cr")
            after.removeSubrange(side)
        }
        for part in [before, after] {
            var word = part.filter { !$0.isWhitespace && $0 != "+" }
            if let sign = word.firstIndex(of: "-") { isOther = true; word.remove(at: sign) }
            if word.hasPrefix("("), word.hasSuffix(")") { word = String(word.dropFirst().dropLast()) }
            guard isCurrency(word) else { return nil }
        }
        return isOther ? -value : value
    }

    private static func isCurrency(_ word: String) -> Bool {
        if word.isEmpty || ["rs", "rs.", "inr", "inr.", "rupee", "rupees"].contains(word.lowercased()) { return true }
        // "₹", "$", "US$", "AED".
        return word.range(of: #"^\p{Lu}{0,3}\p{Sc}$"#, options: .regularExpression) != nil || Locale.commonISOCurrencyCodes.contains(word)
    }

    /// Commas and stops, as long as they are where a person would put them: "1,2,3" and "4.3.2026" are no number.
    private static func number(_ digits: String, stopsGroup: Bool) -> Double? {
        func fits(_ form: String) -> Bool { digits.range(of: "^(\(form))$", options: .regularExpression) != nil }
        // Thousands, or lakhs and crores.
        if fits(#"\d*\.?\d+"#), !(stopsGroup && fits(#"\d{1,3}\.\d{3}"#)) { return Double(digits) }
        if fits(#"\d{1,3}(,\d{2,3})*,\d{3}(\.\d+)?"#) { return Double(digits.replacingOccurrences(of: ",", with: "")) }
        if fits(#"\d{1,3}(\.\d{3})+(,\d+)?|\d+,\d+"#) {
            return Double(digits.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "."))
        }
        return nil
    }

    // MARK: Direction

    private static let incoming: Set = ["cr", "credit", "credited", "c", "income", "received", "deposit", "in", "transfer", "transfer-in", "transfer-out"]
    private static let outgoing: Set = ["dr", "debit", "debited", "d", "expense", "expenses", "spent", "spending", "paid", "withdrawal", "out"]

    /// The column that says which way the money went, "Dr / Cr" or "Income/Expense", when a file keeps it apart from the amount.
    /// - Parameter rows: only those with a date, so a total below the table doesn't hide it.
    static func directionColumn(_ headers: [String], _ rows: [[String]]) -> Int? {
        headers.indices.first { column in
            // "Paid by: Credit" is a card.
            guard !["account", "card", "mode", "method", "by"].contains(where: { has($0, in: headers[column].lowercased()) }) else { return false }
            let cells = rows.compactMap { direction($0, column) }
            return !cells.isEmpty && cells.allSatisfy { incoming.contains($0) || outgoing.contains($0) }
        }
    }

    static func isIncoming(_ row: [String], _ column: Int) -> Bool { direction(row, column).map(incoming.contains) ?? false }

    private static func direction(_ row: [String], _ column: Int) -> String? {
        guard row.indices.contains(column) else { return nil }
        let word = row[column].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return word.isEmpty ? nil : word
    }

    // MARK: Dates

    private static let dayFirst = ["dd/MM/yyyy", "dd-MM-yyyy", "dd.MM.yyyy", "dd/MM/yy", "dd-MM-yy", "dd.MM.yy"]
    private static let monthFirst = ["MM/dd/yyyy", "MM-dd-yyyy", "MM/dd/yy", "MM-dd-yy"]
    private static let clear = ["yyyy-MM-dd", "yyyy/MM/dd", "yyyyMMdd", "dd MMM yyyy", "dd-MMM-yyyy", "dd/MMM/yyyy", "dd MMM yy", "dd-MMM-yy", "MMM dd, yyyy", "MMM dd yyyy"]
    private static let times = ["", " HH:mm", " HH:mm:ss", " h:mm a", " h:mm:ss a", "'T'HH:mm:ss", "'T'HH:mm:ssXXXXX", "'T'HH:mm:ss.SSSXXXXX"]

    /// Reads a whole column one way, so 03/04 and 25/04 can't end up in different orders. The way that fits most rows wins;
    /// when both orders fit them all, the region's own.
    static func dates(_ column: [String], region: Locale.Region? = Locale.current.region) -> [Date?] {
        let isMonthFirst = region?.identifier == "US"
        let formats = clear + (isMonthFirst ? monthFirst + dayFirst : dayFirst + monthFirst)
        let texts = column.map(tidy)
        // Spread over the file: its first days alone could all be below the 13th.
        let filled = texts.filter { !$0.isEmpty }
        let sample = stride(from: 0, to: filled.count, by: max(1, filled.count / 100)).map { filled[$0] }
        guard !sample.isEmpty else { return column.map { _ in nil } }

        // Rows can differ in whether they have a time, never in the order of day and month.
        let scored = formats.enumerated().map { place, format in
            let readers = Self.readers(format)
            return (place: place, format: format, fits: sample.filter { read($0, readers) != nil }.count)
        }
        guard let best = scored.max(by: { ($0.fits, -$0.place) < ($1.fits, -$1.place) }), best.fits > 0 else { return column.map { _ in nil } }
        let readers = Self.readers(best.format)
        return texts.map { read($0, readers) }
    }

    /// "25/03/2026, 6:45PM" and "4 Sept 2026" in the one form that the readers know.
    private static func tidy(_ text: String) -> String {
        text.split(separator: " ").joined(separator: " ")
            .replacingOccurrences(of: #",(?= \d{1,2}:)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?<=\d)(?=[ap]m$)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?<!\p{L})sept(?!\p{L})"#, with: "Sep", options: .regularExpression)
    }

    private static func readers(_ format: String) -> [DateFormatter] {
        times.map { time in
            let reader = DateFormatter()
            reader.locale = Locale(identifier: "en_US_POSIX")
            reader.isLenient = false
            reader.dateFormat = format + time
            return reader
        }
    }

    private static func read(_ text: String, _ readers: [DateFormatter]) -> Date? {
        for reader in readers {
            // "yyyy" takes "26" as the year 26.
            if let date = reader.date(from: text), (1970...2100).contains(Calendar(identifier: .gregorian).component(.year, from: date)) { return date }
        }
        return nil
    }
}
