import Foundation

/// Reads the cells of an Excel 97-2003 workbook (.xls), which is what most banks still give: a file system in one file, with
/// a stream of records in it. Nothing in the file is trusted: every place and size is checked before use.
nonisolated enum OldExcelReader {

    static func sheets(in data: Data, password: String?) throws -> [ExcelReader.Sheet] {
        let container = try CompoundFile([UInt8](data))
        // An .xlsx with a password is kept in the same kind of container.
        if let package = try container.stream("EncryptedPackage"), let info = try container.stream("EncryptionInfo") {
            guard let password else { throw ExcelReader.Problem.needsPassword }
            return try ExcelReader.sheets(in: LockedExcel.open(info: info, package: package, password: password))
        }
        guard let book = try container.stream("Workbook") ?? container.stream("Book") else { throw ExcelReader.Problem.notExcel }
        return try Workbook(book).sheets()
    }
}

// MARK: - The container

/// Fixed-size sectors, chained by a table that says which one comes next.
nonisolated private struct CompoundFile {
    private struct Entry { let name: String, start: Int, size: Int }

    private let bytes: [UInt8], sectorSize: Int
    private var table: [Int] = [], smallTable: [Int] = [], entries: [Entry] = [], smallStream: [UInt8] = []
    private var smallestBig = 4096
    private static let mostSectors = 200_000

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        guard bytes.count >= 512, bytes.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) else { throw ExcelReader.Problem.notExcel }
        let shift = Int(bytes.number(30, 2))
        guard shift == 9 || shift == 12 else { throw ExcelReader.Problem.damaged }
        sectorSize = 1 << shift
        smallestBig = bytes.number(56, 4)

        // Where the table itself is: 109 places in the header, and more in a chain when the file is large.
        var places = (0..<109).map { bytes.number(76 + $0 * 4, 4) }, next = bytes.number(68, 4), seen = 0
        while Self.isSector(next), seen <= bytes.count / sectorSize {
            let sector = try self.sector(next)
            places += stride(from: 0, to: sectorSize - 4, by: 4).map { sector.number($0, 4) }
            next = sector.number(sectorSize - 4, 4)
            seen += 1
        }
        for place in places where Self.isSector(place) {
            let sector = try self.sector(place)
            table += stride(from: 0, to: sectorSize, by: 4).map { sector.number($0, 4) }
        }
        let list = try chain(from: bytes.number(48, 4))
        for at in stride(from: 0, to: list.count - 127, by: 128) where list[at + 66] != 0 {
            let length = max(0, min(list.number(at + 64, 2), 64) - 2)
            entries.append(Entry(name: String(decoding: stride(from: at, to: at + length, by: 2).map { UInt16(list.number($0, 2)) }, as: UTF16.self),
                                 start: list.number(at + 116, 4), size: list.number(at + 120, 4)))
        }
        if let root = entries.first, Self.isSector(root.start) { smallStream = try chain(from: root.start) }
        if Self.isSector(bytes.number(60, 4)) {
            let raw = try chain(from: bytes.number(60, 4))
            smallTable = stride(from: 0, to: raw.count - 3, by: 4).map { raw.number($0, 4) }
        }
    }

    func stream(_ name: String) throws -> [UInt8]? {
        guard let entry = entries.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        guard entry.size < smallestBig else { return Array(try chain(from: entry.start).prefix(entry.size)) }
        // Small ones share a stream, in pieces of 64 bytes.
        var found: [UInt8] = [], at = entry.start, seen = 0
        while Self.isSector(at), found.count < entry.size, seen <= smallTable.count {
            guard (at + 1) * 64 <= smallStream.count + 63, at * 64 < smallStream.count, smallTable.indices.contains(at) else { throw ExcelReader.Problem.damaged }
            found += smallStream[(at * 64)..<min((at + 1) * 64, smallStream.count)]
            at = smallTable[at]
            seen += 1
        }
        return Array(found.prefix(entry.size))
    }

    private static func isSector(_ place: Int) -> Bool { place < 0xFFFF_FFFA }

    private func sector(_ place: Int) throws -> ArraySlice<UInt8>.SubSequence {
        let start = (place + 1) * sectorSize
        guard place >= 0, start < bytes.count else { throw ExcelReader.Problem.damaged }
        // Some banks' tools leave the last sector short.
        guard start + sectorSize <= bytes.count else { return (Array(bytes[start...]) + [UInt8](repeating: 0, count: start + sectorSize - bytes.count))[...] }
        return Array(bytes[start..<(start + sectorSize)])[...]
    }

    private func chain(from start: Int) throws -> [UInt8] {
        var found: [UInt8] = [], at = start, seen = 0
        while Self.isSector(at) {
            guard seen <= table.count, seen < Self.mostSectors else { throw ExcelReader.Problem.damaged }
            found += try sector(at)
            guard table.indices.contains(at) else { break }
            at = table[at]
            seen += 1
        }
        return found
    }
}

nonisolated private extension RandomAccessCollection where Element == UInt8, Index == Int {
    /// Little-endian, and 0 for bytes that aren't there.
    func number(_ at: Int, _ length: Int) -> Int {
        (0..<length).reduce(0) { sum, i in
            let place = startIndex + at + i
            return at >= 0 && place < endIndex ? sum | Int(self[place]) << (8 * i) : sum
        }
    }
}

// MARK: - The records

nonisolated private final class Workbook {
    private struct Record { let kind: Int, data: ArraySlice<UInt8> }

    private let bytes: [UInt8]
    private var isUnicode = true, startsIn1904 = false
    private var found: [(name: String, start: Int, isHidden: Bool)] = []
    private var texts: [String] = [], formats: [Int: Bool] = [:], styles: [Int] = []

    private static let mostRows = 50_000, mostColumns = 200

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        guard bytes.number(0, 2) == 0x809 else { throw ExcelReader.Problem.notExcel }
        isUnicode = bytes.number(4, 2) >= 0x600
        var at = 0, shared: [ArraySlice<UInt8>] = []
        while let record = record(&at), record.kind != 0x0A {
            switch record.kind {
            case 0x2F: throw ExcelReader.Problem.locked
            case 0x22: startsIn1904 = record.data.number(0, 2) == 1
            case 0x85:
                let name = isUnicode ? unicode(record.data, at: 6, lengthBytes: 1) : bytesText(record.data, at: 6, lengthBytes: 1)
                // Only sheets have cells; charts and macros are listed too.
                if record.data.number(5, 1) == 0 { found.append((name, record.data.number(0, 4), record.data.number(4, 1) & 3 != 0)) }
            case 0x41E:
                let format = isUnicode ? unicode(record.data, at: 2, lengthBytes: 2) : bytesText(record.data, at: 2, lengthBytes: 1)
                formats[record.data.number(0, 2)] = ExcelReader.showsDate(format)
            case 0xE0: styles.append(record.data.number(2, 2))
            case 0xFC:
                shared = [record.data]
                // A list of texts that is too long for one record goes on in the next.
                var next = at
                while let more = self.record(&next), more.kind == 0x3C { shared.append(more.data); at = next }
            default: break
            }
        }
        if !shared.isEmpty { texts = SharedTexts(shared).all() }
    }

    func sheets() throws -> [ExcelReader.Sheet] {
        try found.compactMap { sheet in
            guard !sheet.isHidden else { return nil }
            let rows = try rows(from: sheet.start)
            return rows.isEmpty ? nil : ExcelReader.Sheet(name: sheet.name, rows: rows)
        }
    }

    private func record(_ at: inout Int) -> Record? {
        guard at + 4 <= bytes.count else { return nil }
        let kind = bytes.number(at, 2), size = bytes.number(at + 2, 2), start = at + 4
        guard start + size <= bytes.count, kind != 0 || size != 0 else { return nil }
        at = start + size
        return Record(kind: kind, data: bytes[start..<(start + size)])
    }

    private func rows(from start: Int) throws -> [[String]] {
        var cells: [Int: [Int: String]] = [:], at = start, depth = 0, waiting: (Int, Int)?
        func put(_ row: Int, _ column: Int, _ text: String) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, column < Self.mostColumns { cells[row, default: [:]][column] = text }
        }
        while let record = record(&at) {
            let data = record.data, row = data.number(0, 2), column = data.number(2, 2), style = data.number(4, 2)
            switch record.kind {
            case 0x809: depth += 1
            case 0x0A:
                depth -= 1
                // A chart inside the sheet has its own start and end.
                if depth <= 0 { return try list(cells) }
            case 0xFD:
                let index = data.number(6, 4)
                if texts.indices.contains(index) { put(row, column, texts[index]) }
            case 0x204, 0xD6: put(row, column, isUnicode ? unicode(data, at: 6, lengthBytes: 2) : bytesText(data, at: 6, lengthBytes: 2))
            case 0x203: put(row, column, shown(double(data, at: 6), style))
            case 0x27E: put(row, column, shown(Self.packed(data.number(6, 4)), style))
            case 0xBD:
                for (offset, place) in stride(from: 4, to: data.count - 7, by: 6).enumerated() {
                    put(row, column + offset, shown(Self.packed(data.number(place + 2, 4)), data.number(place, 2)))
                }
            case 0x06:
                // The result of a formula: a number, or a text that follows in its own record.
                if data.number(12, 2) == 0xFFFF { waiting = data.number(6, 1) == 0 ? (row, column) : nil } else { put(row, column, shown(double(data, at: 6), style)) }
            case 0x207:
                if let cell = waiting { put(cell.0, cell.1, isUnicode ? unicode(data, at: 0, lengthBytes: 2) : bytesText(data, at: 0, lengthBytes: 2)) }
                waiting = nil
            default: break
            }
            if cells.count > Self.mostRows { throw ExcelReader.Problem.tooBig }
        }
        return try list(cells)
    }

    private func list(_ cells: [Int: [Int: String]]) throws -> [[String]] {
        cells.keys.sorted().map { row in
            let columns = cells[row] ?? [:]
            return (0...(columns.keys.max() ?? 0)).map { columns[$0] ?? "" }
        }
    }

    /// A number in four bytes: a whole one, or the first half of a longer one, either of them maybe times a hundred.
    private static func packed(_ raw: Int) -> Double {
        let value = raw & 2 != 0 ? Double(Int32(truncatingIfNeeded: raw) >> 2) : Double(bitPattern: UInt64(raw & 0xFFFF_FFFC) << 32)
        return raw & 1 != 0 ? value / 100 : value
    }

    private func double(_ data: ArraySlice<UInt8>, at: Int) -> Double {
        Double(bitPattern: UInt64(data.number(at, 4)) | UInt64(data.number(at + 4, 4)) << 32)
    }

    private func shown(_ number: Double, _ style: Int) -> String {
        guard number.isFinite else { return "" }
        let format = styles.indices.contains(style) ? styles[style] : 0
        if formats[format] ?? ExcelReader.isDateFormat(format) { return ExcelReader.text(ofSerial: number, startsIn1904: startsIn1904) }
        return ExcelReader.text(of: number)
    }

    /// One byte for each character where they all fit in one, two otherwise.
    private func unicode(_ data: ArraySlice<UInt8>, at: Int, lengthBytes: Int) -> String {
        let count = data.number(at, lengthBytes), flags = data.number(at + lengthBytes, 1), start = at + lengthBytes + 1
        let width = flags & 1 == 1 ? 2 : 1
        guard start + count * width <= data.count else { return "" }
        return String(decoding: (0..<count).map { UInt16(data.number(start + $0 * width, width)) }, as: UTF16.self)
    }

    private func bytesText(_ data: ArraySlice<UInt8>, at: Int, lengthBytes: Int) -> String {
        let start = data.startIndex + at + lengthBytes, end = min(start + data.number(at, lengthBytes), data.endIndex)
        return start < end ? String(data: Data(data[start..<end]), encoding: .windowsCP1252) ?? "" : ""
    }
}

/// Texts used in the cells, each kept once. One can start in a record and end in the next, where its characters may
/// change from one byte to two.
nonisolated private struct SharedTexts {
    private let parts: [ArraySlice<UInt8>]
    private var part = 0, at = 0

    init(_ parts: [ArraySlice<UInt8>]) { self.parts = parts }

    func all() -> [String] {
        var reader = self
        return reader.read()
    }

    private mutating func read() -> [String] {
        _ = number(4)
        let count = number(4)
        var texts: [String] = []
        while texts.count < count, part < parts.count {
            if at >= parts[part].count { nextPart() }
            guard part < parts.count else { break }
            texts.append(text())
        }
        return texts
    }

    private mutating func text() -> String {
        var left = number(2)
        var flags = number(1)
        let runs = flags & 8 != 0 ? number(2) : 0, extra = flags & 4 != 0 ? number(4) : 0
        var units: [UInt16] = []
        while left > 0, part < parts.count {
            let width = flags & 1 == 1 ? 2 : 1, room = (parts[part].count - at) / width, take = min(left, room)
            for i in 0..<take { units.append(UInt16(parts[part].number(at + i * width, width))) }
            at += take * width
            left -= take
            if left > 0 {
                nextPart()
                flags = number(1)
            }
        }
        skip(runs * 4 + extra)
        return String(decoding: units, as: UTF16.self)
    }

    private mutating func number(_ length: Int) -> Int {
        guard part < parts.count else { return 0 }
        if at >= parts[part].count { nextPart() }
        guard part < parts.count else { return 0 }
        defer { at += length }
        return parts[part].number(at, length)
    }

    private mutating func skip(_ length: Int) {
        var left = length
        while left > 0, part < parts.count {
            let take = min(left, parts[part].count - at)
            at += take
            left -= take
            if left > 0 { nextPart() }
        }
    }

    private mutating func nextPart() { part += 1; at = 0 }
}
