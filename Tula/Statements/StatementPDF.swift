import Foundation
import PDFKit

/// The words of a PDF and where each stands on its page.
nonisolated enum StatementPDF {
    enum Problem: LocalizedError {
        case unreadable, picture, tooLong

        var errorDescription: String? {
            switch self {
            case .unreadable: "Tula couldn't open this PDF. Download it from your bank again and try once more."
            case .picture: "This PDF is a picture, so its amounts can't be read safely. Download the statement from your bank's app or website instead of a scan."
            case .tooLong: "This statement is too long to read at once. Download a shorter period, such as a year."
            }
        }
    }

    private static let mostPages = 300

    static func pages(in document: PDFDocument) throws -> [[PageWord]] {
        guard document.pageCount <= mostPages else { throw Problem.tooLong }
        let pages = (0..<document.pageCount).map { index in autoreleasepool { document.page(at: index).map(words) ?? [] } }
        guard pages.joined().reduce(0, { $0 + $1.text.count }) >= 40 else { throw Problem.picture }
        return pages
    }

    private static func words(on page: PDFPage) -> [PageWord] {
        let bounds = page.bounds(for: .mediaBox)
        guard let all = page.selection(for: bounds) else { return [] }
        return all.selectionsByLine().flatMap { line -> [PageWord] in
            guard let text = line.string as NSString?, text.length > 0 else { return [] }
            let whole = line.bounds(for: page), start = line.numberOfTextRanges(on: page) == 1 ? line.range(at: 0, on: page).location : nil
            return ranges(in: text).map { range in
                let word = text.substring(with: range)
                // Asked for by itself, a word gives its own place, as long as PDFKit means the same characters by the range.
                // Otherwise its share of the line is close enough.
                let share = whole.width / CGFloat(text.length)
                var box = CGRect(x: whole.minX + CGFloat(range.location) * share, y: whole.minY, width: CGFloat(range.length) * share, height: whole.height)
                if let start, let own = page.selection(for: NSRange(location: start + range.location, length: range.length)),
                   own.string?.trimmingCharacters(in: .whitespacesAndNewlines) == word {
                    box = own.bounds(for: page)
                }
                return placed(word, box, bounds, page.rotation)
            }
        }
    }

    private static func ranges(in text: NSString) -> [NSRange] {
        guard let regex = try? NSRegularExpression(pattern: #"\S+"#) else { return [] }
        return regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map(\.range)
    }

    /// PDF pages are measured from the bottom, and a page printed sideways from another corner.
    private static func placed(_ text: String, _ box: CGRect, _ page: CGRect, _ rotation: Int) -> PageWord {
        let box = box.offsetBy(dx: -page.minX, dy: -page.minY)
        let turned: (left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) = switch ((rotation % 360) + 360) % 360 {
        case 90: (box.minY, box.maxY, box.minX, box.maxX)
        case 180: (page.width - box.maxX, page.width - box.minX, box.minY, box.maxY)
        case 270: (page.height - box.maxY, page.height - box.minY, page.width - box.maxX, page.width - box.minX)
        default: (box.minX, box.maxX, page.height - box.maxY, page.height - box.minY)
        }
        return PageWord(text: text, left: turned.left, right: turned.right, top: turned.top, bottom: turned.bottom)
    }
}
