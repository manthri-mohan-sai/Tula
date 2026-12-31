import Compression
import Foundation

/// Reads the cells of an Excel workbook: a ZIP of XML files (.xlsx, .xlsm), or an older .xls. Only what an import needs: text, numbers and
/// dates as shown, sheet by sheet. The file is somebody else's, so nothing in it is trusted.
nonisolated enum ExcelReader {
    struct Sheet: Equatable, Sendable {
        let name: String
        let rows: [[String]]
    }

    enum Problem: LocalizedError {
        case needsPassword, wrongPassword, locked, notExcel, damaged, tooBig

        var errorDescription: String? {
            switch self {
            case .needsPassword: "This file is locked. Enter its password to read it."
            case .wrongPassword: "That password didn't work. Try again."
            case .locked: "This older Excel file has a password, which Tula can't open. Open it in Excel or Numbers and save a copy without one."
            case .notExcel: "This isn't an Excel file Tula can read. Save it as .xlsx or CSV and try again."
            case .damaged: "This Excel file is damaged. Open it in Excel or Numbers, save it again and try once more."
            case .tooBig: "This file is too big to import at once. Split it into smaller files."
            }
        }
    }

    /// The sheets with something in them, in the workbook's order. Hidden ones are left out.
    static func sheets(in data: Data, password: String? = nil) throws -> [Sheet] {
        // Old .xls files and locked .xlsx files share this container.
        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { return try OldExcelReader.sheets(in: data, password: password) }
        guard data.starts(with: [0x50, 0x4B]) else { throw Problem.notExcel }
        let zip = try ZipFile(data)
        guard let book = try zip.contents(of: "xl/workbook.xml") else { throw Problem.notExcel }
        let workbook = try parse(book, with: WorkbookXML())
        let targets = try zip.contents(of: "xl/_rels/workbook.xml.rels").map { try parse($0, with: RelationshipsXML()).targets } ?? [:]
        let texts = try zip.contents(of: "xl/sharedStrings.xml").map { try parse($0, with: SharedTextXML()).texts } ?? []
        let dateStyles = try zip.contents(of: "xl/styles.xml").map { try parse($0, with: StylesXML()).dateStyles } ?? []

        return try workbook.sheets.enumerated().compactMap { index, sheet in
            guard !sheet.isHidden else { return nil }
            let path = targets[sheet.relationship].map(Self.path) ?? "xl/worksheets/sheet\(index + 1).xml"
            guard let xml = try zip.contents(of: path) else { return nil }
            let rows = try parse(xml, with: SheetXML(texts: texts, dateStyles: dateStyles, startsIn1904: workbook.startsIn1904)).rows
            return rows.isEmpty ? nil : Sheet(name: sheet.name, rows: rows)
        }
    }

    private static func path(_ target: String) -> String {
        target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
    }

    private static func parse<Reader: XMLReader>(_ data: Data, with reader: Reader) throws -> Reader {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() else { throw reader.problem ?? Problem.damaged }
        return reader
    }

    /// Excel counts days from 30 December 1899, or from 1 January 1904 in some files from a Mac.
    static func text(ofSerial serial: Double, startsIn1904: Bool) -> String {
        if serial < 1, serial >= 0 { return clock(serial) }
        let days = serial + (startsIn1904 ? 1462 : 0)
        guard days < 2_958_466 else { return "" }      // the end of the year 9999
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        // To the second first: a day that is a hair short of midnight is the next one.
        let seconds = ((days - 25569) * 86400).rounded()
        let date = Date(timeIntervalSince1970: seconds)
        let part = utc.dateComponents([.year, .month, .day], from: date)
        let day = String(format: "%04d-%02d-%02d", part.year ?? 0, part.month ?? 0, part.day ?? 0)
        return seconds.truncatingRemainder(dividingBy: 86400) == 0 ? day : day + " " + clock(days - days.rounded(.down))
    }

    private static func clock(_ dayFraction: Double) -> String {
        let minutes = min(Int((dayFraction * 1440).rounded()), 1439)
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    /// The numbers Excel keeps for its own date and time formats.
    static func isDateFormat(_ number: Int) -> Bool { [14...22, 27...36, 45...47, 50...58].contains { $0.contains(number) } }

    /// 0.05 can be stored as 5.0000000000000003E-2, and 0.3 as 0.30000000000000004.
    static func text(of number: Double) -> String {
        if number == number.rounded(), abs(number) < 1e15 { return String(Int(number)) }
        return String(format: "%.10f", locale: Locale(identifier: "en_US_POSIX"), number).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    }

    /// Whether a number format shows a date or a time: "dd/mm/yyyy" does, "#,##0.00" and "[Red]0" don't.
    static func showsDate(_ format: String) -> Bool {
        var bare = "", isQuoted = false, isBracketed = false, isEscaped = false
        for c in format.lowercased() {
            if isEscaped { isEscaped = false; continue }
            switch c {
            case "\\", "_", "*": if !isQuoted { isEscaped = true }
            case "\"": isQuoted.toggle()
            case "[": isBracketed = true
            case "]": isBracketed = false
            default: if !isQuoted, !isBracketed { bare.append(c) }
            }
        }
        return bare != "general" && bare.contains { "ymdhs".contains($0) }
    }
}

// MARK: - XML

/// Has all three methods, so the readers override them. Left out here, a subclass's own would never be called.
nonisolated private class XMLReader: NSObject, XMLParserDelegate {
    var problem: ExcelReader.Problem?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {}
    func parser(_ parser: XMLParser, foundCharacters string: String) {}
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {}
}

nonisolated private final class WorkbookXML: XMLReader {
    var sheets: [(name: String, relationship: String, isHidden: Bool)] = []
    var startsIn1904 = false

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "sheet":
            sheets.append((attributes["name"] ?? "Sheet", attributes.first { $0.key == "id" || $0.key.hasSuffix(":id") }?.value ?? "", ["hidden", "veryHidden"].contains(attributes["state"])))
        case "workbookPr": startsIn1904 = ["1", "true"].contains(attributes["date1904"])
        default: break
        }
    }
}

nonisolated private final class RelationshipsXML: XMLReader {
    var targets: [String: String] = [:]

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "Relationship", let id = attributes["Id"], let target = attributes["Target"] { targets[id] = target }
    }
}

/// Text used in more than one cell is kept once, here.
nonisolated private final class SharedTextXML: XMLReader {
    var texts: [String] = []
    private var text = "", isReading = false, isPhonetic = false

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "si": text = ""
        case "rPh": isPhonetic = true
        case "t": isReading = !isPhonetic
        default: break
        }
    }

    override func parser(_ parser: XMLParser, foundCharacters string: String) { if isReading { text += string } }

    override func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "si": texts.append(text)
        case "rPh": isPhonetic = false
        case "t": isReading = false
        default: break
        }
    }
}

/// Dates are plain numbers in the cells; only the cell's style says that they are dates.
nonisolated private final class StylesXML: XMLReader {
    var dateStyles: Set<Int> = []
    private var customDates: [Int: Bool] = [:]
    private var isInCells = false, style = 0

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "numFmt":
            if let id = attributes["numFmtId"].flatMap({ Int($0) }) { customDates[id] = ExcelReader.showsDate(attributes["formatCode"] ?? "") }
        case "cellXfs": isInCells = true
        case "xf" where isInCells:
            let id = attributes["numFmtId"].flatMap { Int($0) } ?? 0
            if customDates[id] ?? ExcelReader.isDateFormat(id) { dateStyles.insert(style) }
            style += 1
        default: break
        }
    }

    override func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "cellXfs" { isInCells = false }
    }
}

nonisolated private final class SheetXML: XMLReader {
    private(set) var rows: [[String]] = []
    private let texts: [String], dateStyles: Set<Int>, startsIn1904: Bool
    private var row: [String] = [], value = "", kind = "n", style = 0, column = 0, isReading = false
    private static let mostRows = 50_000, mostColumns = 200

    init(texts: [String], dateStyles: Set<Int>, startsIn1904: Bool) {
        self.texts = texts
        self.dateStyles = dateStyles
        self.startsIn1904 = startsIn1904
    }

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "row":
            row = []
            column = 0
        case "c":
            // Empty cells are left out of the file, so the place comes from the name: "C5" is the third.
            column = attributes["r"].flatMap(Self.column) ?? column + 1
            kind = attributes["t"] ?? "n"
            style = attributes["s"].flatMap { Int($0) } ?? 0
            value = ""
        case "v", "t": isReading = true
        default: break
        }
    }

    override func parser(_ parser: XMLParser, foundCharacters string: String) { if isReading { value += string } }

    override func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "v", "t": isReading = false
        case "c":
            guard (1...Self.mostColumns).contains(column) else { return }
            let text = shown.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            while row.count < column { row.append("") }
            row[column - 1] = text
        case "row":
            guard !row.isEmpty else { return }
            rows.append(row)
            if rows.count > Self.mostRows { problem = .tooBig; parser.abortParsing() }
        default: break
        }
    }

    /// The cell as a person would see it, with dates as year-month-day so they can only be read one way.
    private var shown: String {
        switch kind {
        case "s": return Int(value).flatMap { texts.indices.contains($0) ? texts[$0] : nil } ?? ""
        case "b": return value == "1" ? "TRUE" : "FALSE"
        case "e": return ""
        case "d": return String(value.prefix(16)).replacingOccurrences(of: "T", with: " ")
        case "n":
            guard let number = Double(value), number.isFinite else { return value }
            if dateStyles.contains(style) { return ExcelReader.text(ofSerial: number, startsIn1904: startsIn1904) }
            return ExcelReader.text(of: number)
        default: return value
        }
    }

    private static func column(_ cell: String) -> Int? {
        let letters = cell.uppercased().prefix { $0.isASCII && $0.isLetter }
        guard (1...3).contains(letters.count) else { return nil }
        return letters.unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 }
    }
}

// MARK: - ZIP

/// The files in a ZIP, by name. Sizes and places are checked before use, since the file itself claims them.
nonisolated private struct ZipFile {
    private struct Entry { let method: Int, packed: Int, unpacked: Int, header: Int }
    private let bytes: [UInt8]
    private var entries: [String: Entry] = [:]
    private static let mostUnpacked = 150_000_000

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        // The list of files is at the end, before a comment of up to 65,535 bytes.
        guard bytes.count >= 22, let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1)
            .first(where: { bytes[$0] == 0x50 && bytes[$0 + 1] == 0x4B && bytes[$0 + 2] == 5 && bytes[$0 + 3] == 6 }) else { throw ExcelReader.Problem.damaged }
        var at = try number(end + 16, 4)
        for _ in 0..<(try number(end + 10, 2)) {
            guard try number(at, 4) == 0x02014B50 else { throw ExcelReader.Problem.damaged }
            let nameLength = try number(at + 28, 2), skip = try number(at + 30, 2) + number(at + 32, 2)
            guard at + 46 + nameLength <= bytes.count else { throw ExcelReader.Problem.damaged }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            entries[name.lowercased()] = Entry(method: try number(at + 10, 2), packed: try number(at + 20, 4), unpacked: try number(at + 24, 4), header: try number(at + 42, 4))
            at += 46 + nameLength + skip
        }
    }

    /// Nil when there is no such file.
    func contents(of name: String) throws -> Data? {
        guard let entry = entries[name.lowercased()] else { return nil }
        guard entry.unpacked <= Self.mostUnpacked else { throw ExcelReader.Problem.tooBig }
        guard try number(entry.header, 4) == 0x04034B50 else { throw ExcelReader.Problem.damaged }
        let start = try entry.header + 30 + number(entry.header + 26, 2) + number(entry.header + 28, 2)
        guard start + entry.packed <= bytes.count else { throw ExcelReader.Problem.damaged }
        let packed = Array(bytes[start..<(start + entry.packed)])
        switch entry.method {
        case 0: return Data(packed)
        case 8: return try Self.inflate(packed, to: entry.unpacked)
        default: throw ExcelReader.Problem.damaged
        }
    }

    private static func inflate(_ packed: [UInt8], to size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var unpacked = [UInt8](repeating: 0, count: size)
        // Apple's name for the raw DEFLATE that ZIP uses.
        let written = compression_decode_buffer(&unpacked, size, packed, packed.count, nil, COMPRESSION_ZLIB)
        guard written == size else { throw ExcelReader.Problem.damaged }
        return Data(unpacked)
    }

    private func number(_ at: Int, _ length: Int) throws -> Int {
        guard at >= 0, at + length <= bytes.count else { throw ExcelReader.Problem.damaged }
        return (0..<length).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
    }
}
