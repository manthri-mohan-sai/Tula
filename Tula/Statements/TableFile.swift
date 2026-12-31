import Foundation

/// The sheets of any file that holds a table, by what is in the file. Its name says little: many banks call tab-separated
/// text or a web page ".xls".
nonisolated enum TableFile {

    static func sheets(in data: Data, named name: String, password: String? = nil) throws -> [ExcelReader.Sheet] {
        if data.starts(with: [0x50, 0x4B]) || data.starts(with: [0xD0, 0xCF]) { return try ExcelReader.sheets(in: data, password: password) }
        let text = Self.text(data), start = text.prefix(4000).lowercased()
        let isMarkup = ["<html", "<table", "<workbook", ":workbook"].contains(where: start.contains)
        let rows = isMarkup ? MarkupTable.rows(in: text) : ImportTable.rows(fromCSV: text)
        return rows.isEmpty ? [] : [ExcelReader.Sheet(name: name, rows: rows)]
    }

    /// Excel's own text files are UTF-16 or, from older versions, Windows text.
    static func text(_ data: Data) -> String {
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        return (isUTF16 ? String(data: data, encoding: .utf16) : String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)) ?? ""
    }
}

/// The statements in a file: none, one, or one for each account in it, the longest first.
nonisolated extension Statement {
    static func read(_ data: Data, named name: String, password: String? = nil) throws -> [Statement] {
        let sheets = try TableFile.sheets(in: data, named: name, password: password)
        let found = sheets.compactMap { StatementReader.read($0.rows) }.filter(\.isBankLike)
        if !found.isEmpty { return found.sorted { $0.rows.count > $1.rows.count } }
        // Plain text lined up with spaces is a printed page.
        guard !data.starts(with: [0x50, 0x4B]), !data.starts(with: [0xD0, 0xCF]) else { return [] }
        return read([StatementLayout.page(TableFile.text(data))])
    }

    static func read(_ pages: [[PageWord]]) -> [Statement] {
        let words = pages.joined().map(\.text).joined(separator: " ")
        return StatementLayout.tables(pages).compactMap { table in
            guard var statement = StatementReader.read(table.rows, around: table.around), statement.isBankLike else { return nil }
            // Cards print their number as a title inside the table.
            statement.accountEnding = statement.accountEnding ?? StatementReader.ending(in: words, atLeast: statement.isCard ? 2 : 5, isCard: statement.isCard)
            return statement
        }.sorted { $0.rows.count > $1.rows.count }
    }
}

/// The rows of a web page's tables, or of a workbook saved as XML. Banks' own pages are often not well formed, so this looks
/// only for where rows and cells start and end.
nonisolated enum MarkupTable {
    private static let mostRows = 50_000

    static func rows(in text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String]?, cell: String?, span = 0, isIgnored = false
        func endCell() {
            if let text = cell { row?.append(plain(text)) }
            cell = nil
        }
        func endRow() {
            endCell()
            if let found = row, found.contains(where: { !$0.isEmpty }) { rows.append(found) }
            row = nil
        }
        var rest = text[...]
        while !rest.isEmpty, rows.count < mostRows {
            guard let open = rest.firstIndex(of: "<") else { cell? += rest; break }
            if !isIgnored { cell? += rest[..<open] }
            guard let close = rest[open...].firstIndex(of: ">") else { break }
            let tag = rest[rest.index(after: open)..<close]
            rest = rest[rest.index(after: close)...]
            let isEnd = tag.hasPrefix("/")
            // "ss:Row" is a row.
            let name = tag.drop { $0 == "/" }.prefix { !$0.isWhitespace && $0 != "/" }.split(separator: ":").last?.lowercased() ?? ""
            switch name {
            case "style", "script": isIgnored = !isEnd
            case "table": endRow()
            case "tr", "row":
                endRow()
                if !isEnd { row = [] }
            case "td", "th", "cell":
                endCell()
                if !isEnd {
                    if row == nil { row = [] }
                    // Workbooks leave out empty cells and give the next one its place.
                    if let place = number("index", in: tag) { while (row?.count ?? 0) < min(place - 1, 200) { row?.append("") } }
                    if tag.hasSuffix("/") { row?.append("") } else { cell = "" }
                    span = (number("colspan", in: tag) ?? 1) - 1
                } else {
                    for _ in 0..<min(max(span, 0), 200) { row?.append("") }
                    span = 0
                }
            case "br", "p", "div": cell? += " "
            default: break
            }
        }
        endRow()
        return rows
    }

    private static func number(_ name: String, in tag: Substring) -> Int? {
        guard let range = tag.range(of: "(?i)\\b\(name)\\s*=\\s*[\"']?\\d+", options: .regularExpression) else { return nil }
        return Int(tag[range].reversed().prefix { $0.isNumber }.reversed().map(String.init).joined())
    }

    private static func plain(_ text: String) -> String {
        var text = text
        if text.contains("&") {
            for (code, character) in [("&nbsp;", " "), ("&#160;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&#8377;", "₹"), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: code, with: character, options: .caseInsensitive)
            }
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
