import Foundation

/// A bank or card statement: every payment in it, each amount checked against the balance beside it.
nonisolated struct Statement: Sendable {
    struct Row: Sendable, Equatable {
        let date: Date
        let amount: Double
        let isIncoming: Bool
        let balance: Double?
        let text: String
        /// The balance after this row doesn't follow from the one before it: a figure was read wrong, or a row is missing.
        var isDoubtful = false
    }

    /// In the file's own order.
    var rows: [Row]
    /// Rows with money in them that couldn't be read.
    var unreadable: Int
    var isCard: Bool
    /// How many rows the balances prove, and how many have one.
    var proven: Int
    var balances: Int
    /// Whether the rows themselves say which way the money went.
    var hasSides: Bool
    var accountEnding: String?
    var banks: Set<String>
    /// What is printed after "Name", "Mr." and the like, in small letters.
    var holders: [String] = []
    /// What each row says, worked out with the file and not on the main thread.
    var narrations: [Narration] = []

    /// A person's own list of expenses also has dates and amounts. A balance, an account or a bank says who wrote it.
    var isBankLike: Bool { proven > 0 || isCard || hasSides || balances > 0 && rows.count <= 2 || narrations.count { StatementMatcher.bankNumber($0.reference) != nil } * 2 > rows.count }
    /// Every balance follows from the one before, but for the first, which may have none before it.
    var isProven: Bool { balances > 0 && proven >= balances - 1 && !rows.contains(where: \.isDoubtful) }

    /// Money sent to the name on the statement only moved. A single name, such as "Ravi", could be anyone.
    func isHolder(_ name: String?) -> Bool {
        guard let name = name?.lowercased(), name.contains(" "), name.filter(\.isLetter).count >= 7 else { return false }
        return holders.contains { $0.hasPrefix(name) }
    }
}

/// Finds the statement in a table, whatever the bank calls its columns and wherever the table starts.
nonisolated enum StatementReader {

    struct Columns: Equatable {
        var date: Int, valueDate: Int?, text: [Int], debit: Int?, credit: Int?, amount: Int?, side: Int?, balance: Int?
    }

    /// Nil when the table isn't a statement.
    /// - Parameter around: text outside the table, which can hold the account number and the bank.
    static func read(_ rows: [[String]], around: String = "") -> Statement? {
        guard let (header, columns) = header(rows) else { return nil }
        let intro = around + " " + rows[..<header].joined().joined(separator: " ")
        let width = rows[header].count, description = columns.text.first
        let body = rows[(header + 1)...].map { $0.count > width ? narrowed($0, to: width, description: description) : $0 }
        return read(body, columns, intro: intro, headings: rows[header].joined(separator: " "))
    }

    /// Some banks don't quote cells that hold a comma, so "1,20,595.50" comes out as three and "NETBANK, MUM" as two.
    private static func narrowed(_ row: [String], to width: Int, description: Int?) -> [String] {
        var cells: [String] = [], at = 0
        while at < row.count {
            // The longest run that reads as one number in lakhs, or in thousands.
            let run = (2...4).reversed().first { count in
                at + count <= row.count && row[at..<(at + count)].joined(separator: ",").range(of: #"^(\d{1,2}(,\d{2})*,\d{3}|\d{3},\d{3})\.\d{2}$"#, options: .regularExpression) != nil
            } ?? 1
            cells.append(row[at..<(at + run)].joined(separator: ","))
            at += run
        }
        guard cells.count > width, let description else { return cells }
        let extra = cells.count - width, last = min(description + extra, cells.count - 1)
        return Array(cells[..<description]) + [cells[description...last].joined(separator: ", ")] + Array(cells[(last + 1)...])
    }

    // MARK: Headings

    enum Heading { case date, valueDate, text, reference, debit, credit, amount, side, balance, other }

    static func heading(_ cell: String) -> Heading? {
        let name = cell.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined().split(separator: " ").joined(separator: " ")
        guard !name.isEmpty, name.count <= 45 else { return nil }
        func has(_ words: String...) -> Bool { words.contains { (" " + name + " ").contains(" " + $0 + " ") } }
        func starts(_ words: String...) -> Bool { words.contains { name.hasPrefix($0) } }
        // Fund units and loans have balances of another kind.
        if has("unit", "units") { return .other }
        if name.contains("balance") || has("bal") { return .balance }
        let isDebit = name.contains("debit") || name.contains("withdrawal") || name.contains("withdrawn") || has("dr", "withdrawals", "paid out", "money out")
        let isCredit = name.contains("credit") || name.contains("deposit") || has("cr", "paid in", "money in")
        if isDebit, isCredit { return .side }
        if name.contains("date") || has("dt", "dat") { return has("value", "val", "posting", "post", "posted") ? .valueDate : .date }
        if name == "date time" || name == "day" || name == "when" { return .date }
        if isDebit { return .debit }
        if isCredit { return .credit }
        if has("intl", "international", "foreign", "forex", "reward", "rewards", "points") { return .other }
        if name.contains("amount") || has("amt", "inr", "rs") { return .amount }
        if name == "type" || has("txn type", "transaction type", "tran type") { return .side }
        if name.contains("narration") || name.contains("description") || name.contains("particular") || name.contains("details") || name.contains("remark") || has("merchant", "transactions", "payee") || name == "transaction" { return .text }
        if has("ref", "chq", "cheque", "reference", "instrument", "utr", "rrn") || starts("chq", "ref") || name.contains("transaction id") { return .reference }
        return .other
    }

    /// The first row that names a date and money, and that dated rows follow.
    static func header(_ rows: [[String]]) -> (Int, Columns)? {
        for (index, row) in rows.prefix(150).enumerated() {
            let kinds = row.map { heading($0) }
            guard kinds.contains(.date) || kinds.contains(.valueDate), kinds.compactMap({ $0 }).filter({ $0 != .other }).count >= 3 else { continue }
            guard let columns = columns(kinds, below: rows[(index + 1)...]) else { continue }
            return (index, columns)
        }
        return nil
    }

    private static func columns(_ kinds: [Heading?], below: ArraySlice<[String]>) -> Columns? {
        func first(_ kind: Heading) -> Int? { kinds.firstIndex(of: kind) }
        func filled(_ column: Int) -> Int { below.prefix(200).count { $0.indices.contains(column) && !$0[column].isEmpty } }
        guard let date = first(.date) ?? first(.valueDate) else { return nil }
        // "Transaction type" can say "Domestic".
        let sides = kinds.indices.filter { kinds[$0] == .side }
        var debit = first(.debit), credit = first(.credit), amount = first(.amount), side = sides.first { isSide(below, $0) } ?? sides.last
        // "Debit/Credit" can hold "DR", or the amount itself: "450.00 Dr".
        if let column = side, amount == nil, debit == nil {
            amount = column
            side = nil
        }
        // "Dr/Cr" without a heading, right after the amount.
        if let column = amount, side == nil {
            side = kinds.indices.first { $0 != column && kinds[$0] != .balance && kinds[$0] != .text && isSide(below, $0) }
        }
        // A lone "Debit" is the amount of a list of payments.
        if debit != nil, credit == nil, amount == nil { amount = debit; debit = nil }
        if debit != nil, credit != nil { amount = nil; side = nil }
        guard debit != nil || amount != nil else { return nil }
        // What the payment was for; a reference goes with it.
        let texts = kinds.indices.filter { kinds[$0] == .text || kinds[$0] == .reference }.filter { filled($0) > 0 }
        var main = texts.filter { kinds[$0] == .text }
        // "Item" or "Shop" isn't a bank's word for it, but it is still what most of the words are under.
        if main.isEmpty {
            func words(_ column: Int) -> Int { below.prefix(200).count { $0.indices.contains(column) && $0[column].filter(\.isLetter).count >= 3 } }
            if let other = kinds.indices.filter({ kinds[$0] == .other && words($0) > 0 }).max(by: { words($0) < words($1) }) { main = [other] }
        }
        let ordered = main + texts.filter { !main.contains($0) }
        return Columns(date: date, valueDate: first(.date) == nil ? nil : first(.valueDate), text: ordered, debit: debit, credit: credit, amount: amount, side: side, balance: first(.balance))
    }

    private static func isSide(_ rows: ArraySlice<[String]>, _ column: Int) -> Bool {
        let cells = rows.prefix(100).compactMap { $0.indices.contains(column) && !$0[column].isEmpty ? sideWord($0[column]) ?? .some(nil) : nil }
        return cells.count >= 1 && cells.allSatisfy { $0 != nil }
    }

    /// True for money coming in, nil when it's no such word.
    private static func sideWord(_ text: String) -> Bool? {
        switch text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ()")) {
        case "cr", "c", "credit", "deposit", "+": true
        case "dr", "d", "debit", "withdrawal", "-": false
        default: nil
        }
    }

    // MARK: Rows

    private struct Draft {
        var date: Date?, hasDateText: Bool, amount: Double?, isIncoming: Bool, isSideCertain: Bool, balance: Double?, text: String, hasMoneyText: Bool
        /// Its own column or word says which way the money went, and not only a sign.
        var isSideStated = false
    }

    private static func read(_ body: [[String]], _ columns: Columns, intro: String, headings: String) -> Statement? {
        func cell(_ row: [String], _ column: Int?) -> String { column.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? "" }
        // What stands below the table can hold the balance it started from.
        let whole = intro + " " + body.suffix(40).filter { $0.filter { !$0.isEmpty }.count > 0 && !cell($0, columns.date).contains(where: \.isNumber) }.joined().joined(separator: " ")
        let dates = StatementDates.read(body.map { cell($0, columns.date) }, in: whole)
        let isCard = columns.balance == nil && Self.has(#"credit ?card|card (no|number|statement)|minimum (amount|payment)|total (amount|payment) due|finance charge|american express|payment due date|credit limit"#, whole + " " + headings)

        // Beside a balance, a minus is money out. Without one, whichever sign most rows have is.
        let signs = body.compactMap { figure(cell($0, columns.amount)) }.filter { $0.isIncoming == nil && $0.value != 0 }
        let negative = signs.count(where: \.isNegative), spendsNegative = columns.balance != nil ? negative > 0 : negative * 2 > signs.count

        var drafts: [Draft] = [], opening: Double?
        for (row, date) in zip(body, dates) {
            let text = columns.text.map { cell(row, $0) }.filter { !$0.isEmpty && $0 != "-" }.joined(separator: " ")
                // The value date, where it has no heading of its own.
                .replacingOccurrences(of: #"^\d{1,2}[-/ ]([A-Za-z]{3}|\d{2})[-/ ]\d{2,4}( \d{1,2}:\d{2}(:\d{2})?( ?[AP]M)?)? (?=\S)"#, with: "", options: .regularExpression)
            let balance = Self.balance(cell(row, columns.balance))
            var draft = Draft(date: date, hasDateText: StatementDates.first(in: cell(row, columns.date)) != nil, amount: nil, isIncoming: false, isSideCertain: false, balance: balance, text: text, hasMoneyText: false)
            if let debit = columns.debit, let credit = columns.credit {
                let out = cell(row, debit), into = cell(row, credit)
                let outValue = figure(out)?.value ?? 0, inValue = figure(into)?.value ?? 0
                draft.hasMoneyText = outValue > 0 || inValue > 0 || Self.isUnread(out) || Self.isUnread(into)
                // Both filled is a total, or a row that can't be trusted.
                if (outValue > 0) != (inValue > 0), !Self.isUnread(out), !Self.isUnread(into) {
                    (draft.amount, draft.isIncoming, draft.isSideCertain) = (max(outValue, inValue), inValue > 0, true)
                    draft.isSideStated = true
                }
            } else {
                let raw = cell(row, columns.amount)
                draft.hasMoneyText = raw.contains(where: \.isNumber)
                if let figure = figure(raw), figure.value != 0 {
                    let side = sideWord(cell(row, columns.side)) ?? figure.isIncoming
                    draft.amount = figure.value
                    // A list with both signs has more spending in it than anything else.
                    draft.isIncoming = side ?? (figure.isNegative != spendsNegative)
                    draft.isSideCertain = side != nil || figure.isNegative || spendsNegative
                    draft.isSideStated = side != nil
                    // Payment apps say it in words: "Received from Ravi".
                    if side == nil, columns.balance == nil, Self.has(#"^\W*(received from|refund from|money received)\b"#, text) { (draft.isIncoming, draft.isSideCertain) = (true, true) }
                }
            }
            // "Opening balance", "B/F": where the balances start. Totals and the last balance are not payments either.
            if Self.has(#"^\W*(opening|op) bal|\bopening balance\b|\bb/?f\b|brought forward|balance forward|(balance from|previous) (previous )?(statement|balance)"#, text + " " + cell(row, columns.date)), draft.amount == nil || draft.amount == balance || date == nil {
                if drafts.isEmpty, opening == nil { opening = balance ?? draft.amount }
                continue
            }
            if Self.has(#"(^|\n)\W*(closing balance|total\b|grand total|sub ?total|page total|c/?f\b|carried forward|new balance|statement summary)"#, text + "\n" + cell(row, columns.date) + "\n" + cell(row, 0)), date == nil || draft.amount == nil { continue }
            drafts.append(draft)
        }
        // Some print the day only once, above all of its payments.
        if columns.balance != nil, !drafts.isEmpty {
            var end = drafts.lastIndex { $0.date != nil } ?? 0
            // Below the last day there can be more of its payments, or a summary. Only a balance that fits can tell.
            let from = drafts[...end].lastIndex { $0.balance != nil } ?? end
            var running = drafts[from].balance
            for index in drafts.indices.dropFirst(from + 1) {
                guard let amount = drafts[index].amount, let last = running else { break }
                running = last + (drafts[index].isIncoming ? amount : -amount)
                if index > end, let balance = drafts[index].balance, let sum = running, abs(balance - sum) < 0.011 { end = index }
            }
            for index in drafts.indices.dropFirst().prefix(end) where drafts[index].date == nil && !drafts[index].hasDateText && drafts[index].amount != nil {
                drafts[index].date = drafts[index - 1].date
            }
        }
        return assemble(drafts, opening: opening ?? StatementReader.opening(in: whole), isCard: isCard, whole: whole)
    }

    private static func assemble(_ all: [Draft], opening: Double?, isCard: Bool, whole: String) -> Statement? {
        var rows: [Statement.Row] = [], certain: [Bool] = [], stated: [Bool] = [], unreadable = 0
        // What follows the last payment without a date is a summary.
        let end = all.lastIndex { $0.date != nil && $0.amount != nil } ?? -1
        for (index, draft) in all.enumerated() {
            if let date = draft.date, let amount = draft.amount, amount <= AmountLimits.maximum {
                rows.append(Statement.Row(date: date, amount: (amount * 100).rounded() / 100, isIncoming: draft.isIncoming, balance: draft.balance, text: draft.text))
                certain.append(draft.isSideCertain)
                stated.append(draft.isSideStated)
            } else if draft.hasMoneyText, draft.hasDateText || index < end {
                unreadable += 1
            }
        }
        guard !rows.isEmpty, rows.count >= unreadable else { return nil }
        let balances = rows.count { $0.balance != nil }, proven = prove(&rows, certain: certain, stated: stated, opening: opening)
        // Balances that never follow from each other are something else, such as prices.
        guard proven > 0 || balances < 3 else { return nil }
        return Statement(rows: rows, unreadable: unreadable, isCard: isCard, proven: proven, balances: balances, hasSides: certain.contains(true), accountEnding: ending(in: whole), banks: BankNames.banks(in: whole),
                         holders: holders(in: whole), narrations: rows.map { Narration($0.text, isIncoming: $0.isIncoming, isCard: isCard) })
    }

    private static func holders(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)\b(?:name|holder|customer|mr|mrs|ms|shri|smt|dear)\b[\s:.\-]*(?=(.{7,60}))"#) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range(at: 1), in: text), let start = Range(match.range, in: text)?.lowerBound else { return nil }
            return has(#"\b(nominee|branch|bank|guardian|manager)\b"#, String(text[..<start].suffix(22))) ? nil : text[range].lowercased()
        }
    }

    /// Each balance has to be the one before it, less what went out or with what came in. That proves the amount and the
    /// direction however the file was laid out. Some banks list the newest first, and some loans and cards what is owed.
    ///
    /// Two equal amounts in a row fit in either order, so a direction that the row itself states has to agree.
    private static func prove(_ rows: inout [Statement.Row], certain: [Bool], stated: [Bool], opening: Double?) -> Int {
        let balances = rows.count { $0.balance != nil }
        guard balances >= 2 || balances == 1 && opening != nil else { return 0 }
        struct Finding { var proven = 0, doubtful: Set<Int> = [], incoming: [Int: Bool] = [:] }
        func check(newestFirst: Bool, owed: Bool) -> Finding {
            var finding = Finding(), last = opening
            for index in newestFirst ? Array(rows.indices.reversed()) : Array(rows.indices) {
                let row = rows[index]
                guard let balance = row.balance else { last = last.map { $0 + (row.isIncoming != owed ? row.amount : -row.amount) }; continue }
                if let last {
                    let change = balance - last, isIncoming = (change > 0) != owed
                    if abs(abs(change) - row.amount) < 0.011, !stated[index] || isIncoming == row.isIncoming {
                        finding.proven += 1
                        finding.incoming[index] = isIncoming
                    } else { finding.doubtful.insert(index) }
                }
                last = balance
            }
            return finding
        }
        // Only one reading can explain the balances; it must explain most of them before it may doubt a row.
        var best = check(newestFirst: false, owed: false)
        for (newestFirst, owed) in [(true, false), (false, true), (true, true)] {
            let other = check(newestFirst: newestFirst, owed: owed)
            if other.proven > best.proven { best = other }
        }
        guard best.proven * 2 > balances || best.proven + 1 >= balances || stated.contains(true) && best.proven * 2 >= balances - 1, best.proven > 0 else {
            for index in rows.indices where rows.count > 1 { rows[index].isDoubtful = true }
            return 0
        }
        for index in rows.indices {
            let row = rows[index]
            rows[index] = Statement.Row(date: row.date, amount: row.amount, isIncoming: best.incoming[index] ?? row.isIncoming, balance: row.balance, text: row.text,
                                        isDoubtful: best.doubtful.contains(index) || best.incoming[index] == nil && !certain[index] && row.balance != nil)
        }
        return best.proven
    }

    // MARK: Figures

    /// An amount and what is printed around it: "1,119.00 (Dr)", "+ ₹18,450.25", "INR 45.00". Some fonts give the rupee
    /// sign as a "C" or a "`".
    struct Figure { let value: Double, isIncoming: Bool?, isNegative: Bool }

    static func figure(_ text: String) -> Figure? {
        let text = plainDashes(text).trimmingCharacters(in: .whitespaces)
        let side = sideSuffix(text)
        let bare = text.replacingOccurrences(of: #"(?i)\s*\(?(?<![A-Za-z])(cr|dr|c|d)\.?\)?\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^([+\-]?)\s*[C`]\s?(?=\d)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"^([+\-])\s+"#, with: "$1", options: .regularExpression)
        guard let value = ImportTable.amount(bare) else { return nil }
        return Figure(value: abs(value), isIncoming: side ?? (bare.hasPrefix("+") ? true : nil), isNegative: value < 0)
    }

    /// Printed statements use long dashes for a minus and inside dates.
    static func plainDashes(_ text: String) -> String { text.replacingOccurrences(of: "[−–—‐‑]", with: "-", options: .regularExpression).replacingOccurrences(of: "\u{A0}", with: " ") }

    private static func isUnread(_ text: String) -> Bool { text.contains(where: \.isNumber) && figure(text) == nil }

    /// "1,234.50 Cr" is money there, "1,234.50 Dr" is money owed.
    private static func balance(_ text: String) -> Double? {
        guard let figure = figure(text) else { return nil }
        return figure.isIncoming == false || figure.isNegative ? -figure.value : figure.value
    }

    private static func sideSuffix(_ text: String) -> Bool? {
        guard let range = text.range(of: #"(?i)(?<![A-Za-z])(cr|dr|c|d)\.?\)?\s*$"#, options: .regularExpression) else { return nil }
        return text[range].lowercased().contains("c")
    }

    private static func opening(in text: String) -> Double? {
        guard let range = text.range(of: #"(?i)opening balance[^0-9\-]{0,25}-?[\d,]+\.\d{2}(\s*(cr|dr)\b)?"#, options: .regularExpression),
              let figure = text[range].range(of: #"(?i)-?[\d,]+\.\d{2}(\s*(cr|dr)\b)?$"#, options: .regularExpression) else { return nil }
        return balance(String(text[figure]))
    }

    /// The last four digits of the account or card. Statements are full of other long numbers, so what is written before one counts.
    static func ending(in text: String, atLeast least: Int = 1, isCard: Bool = true) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\dA-Za-z])(?:[\dXx*•]{2,6}(?:[ -][\dXx*•]{2,8}){1,5}|[\dXx*•]{6,})(?![\dXx*•/:.])"#) else { return nil }
        var best: (ending: String, score: Int)?
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let number = text[range], isMasked = number.contains { "Xx*•".contains($0) }
            let bare = number.filter { !" -".contains($0) }, last = String(bare.suffix(4))
            guard last.count == 4, last.allSatisfy(\.isNumber), last != "0000", number.range(of: #"\d{2}-\d{2}-\d{2,4}"#, options: .regularExpression) == nil else { continue }
            guard isMasked || number.filter(\.isNumber).count >= 9, number.filter({ !" -".contains($0) }).count >= 6 else { continue }
            let before = String(text[..<range.lowerBound].suffix(45))
            var score = isMasked ? 2 : 0
            if has(#"(card|a/?c|acc(oun)?t)[^\d\n]{0,30}$"#, before) { score += 3 }
            if has(#"(cust|cif|crn|phone|mobile|reference|alternate|micr|gst|serial|reln)[^\d\n]{0,25}$"#, before) { score -= 5 }
            if !isCard, has(#"(card|billpay)\b.{0,20}$"#, before) { score -= 5 }
            if score >= least, score > best?.score ?? 0 { best = (last, score) }
        }
        return best?.ending
    }

    static func has(_ pattern: String, _ text: String) -> Bool { text.range(of: "(?i)" + pattern, options: .regularExpression) != nil }
}

/// Dates as statements write them, some with a time beside them and some without a year.
nonisolated enum StatementDates {

    static func first(in cell: String) -> String? {
        let cell = StatementReader.plainDashes(cell)
        let month = "(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]{0,6}"
        return cell.range(of: "(?i)(?<!\\d)(\\d{4}[-/]\\d{2}[-/]\\d{2}|\\d{1,2}([-/]\\d{1,2}|\\.\\d{1,2}(?=\\.\\d{2})|[-/. ]?\(month))\\.?([-/., ]{0,2}[’'‘]?(\\d{4}|\\d{2}))?(?![\\d.])|\(month) \\d{1,2}(,? \\d{4})?(?!\\d))([ ,T|]*\\d{1,2}:\\d{2}[^A-Z]*([AP]M\\b)?)?", options: .regularExpression).map { String(cell[$0]) }
    }

    /// The days a statement covers, from "01 Apr 2025 to 31 Mar 2026", or up to the last full date it names.
    static func period(in text: String) -> (from: Date?, to: Date)? {
        let day = #"(?:\d{1,2}(?:st|nd|rd|th)?[-/. ]{0,2}(?:\d{1,2}|[A-Za-z]{3,9})[-/., ’'‘]{0,3}(?:20)?\d{2}|[A-Za-z]{3,9} \d{1,2},? 20\d{2}|20\d{2}-\d{2}-\d{2})(?!\d)"#
        func date(_ text: Substring) -> Date? {
            let tidy = text.replacingOccurrences(of: #"(?<=\d)(st|nd|rd|th)\b|[’'‘]"#, with: "", options: .regularExpression)
            return read([tidy], in: "").first ?? nil
        }
        let text = StatementReader.plainDashes(text)
        if let regex = try? NSRegularExpression(pattern: "(?i)(?<!\\d)(\(day))\\s*(?:-|to|and|till|until|through)\\s*(?:to|date|:|\\s)*(\(day))") {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let first = Range(match.range(at: 1), in: text), let second = Range(match.range(at: 2), in: text), let from = date(text[first]), let to = date(text[second]), from <= to else { continue }
                return (from, to)
            }
        }
        guard let regex = try? NSRegularExpression(pattern: "(?<!\\d)" + day) else { return nil }
        let days = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).flatMap { date(text[$0]) } }
        return days.max().map { (nil, $0) }
    }

    /// - Parameter around: the rest of the statement, whose dates give the year where the rows leave it out.
    static func read(_ column: [String], in around: String) -> [Date?] {
        let tidy = column.map { cell in
            // A name or the start of a description can be printed in the same column.
            let text = first(in: cell) ?? cell
            // "04/03/2026 | 18:20", "04-Mar-2026 (04-Mar-2026)".
            return text.replacingOccurrences(of: #"\s*[|(].*$|[’'‘]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^([A-Za-z]{3,9})\.? (\d{1,2})$"#, with: "$2 $1", options: .regularExpression)
                .replacingOccurrences(of: #"(?<=\d)(?=[A-Za-z]{3})|(?<=[A-Za-z]{3})(?=\d{2,4}$)"#, with: " ", options: .regularExpression)
        }
        let region = Locale.Region("IN"), dates = ImportTable.dates(tidy, region: region)
        guard dates.allSatisfy({ $0 == nil }), !around.isEmpty, let period = period(in: around) else { return dates }
        // "04 Mar", "04/03": the last such day that the statement can still cover. A card can post a day or two later.
        let calendar = Calendar.current, end = calendar.date(byAdding: .day, value: 3, to: period.to) ?? period.to, year = calendar.component(.year, from: end)
        let short = tidy.map { $0.range(of: #"^\d{1,2}[-/ ]([A-Za-z]{3,9}|\d{1,2})$"#, options: .regularExpression) == nil ? "" : $0 }
        let latest = ImportTable.dates(short.map { $0.isEmpty ? "" : joined($0, year) }, region: region)
        let earlier = ImportTable.dates(short.map { $0.isEmpty ? "" : joined($0, year - 1) }, region: region)
        return zip(latest, earlier).map { late, early in
            // 29 February is a day in one of the two years only.
            guard let late else { return early }
            return late > end ? early : late
        }
    }

    private static func joined(_ text: String, _ year: Int) -> String { text + (text.contains("/") ? "/" : text.contains("-") ? "-" : " ") + String(year) }
}
