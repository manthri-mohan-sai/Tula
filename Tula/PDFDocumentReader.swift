//
//  PDFDocumentReader.swift
//  Tula
//
//  Turns a shared PDF into what the receipt pipeline needs, on device:
//  Markdown from the text layer (sent to AI instead of page images), the
//  plain lines for the rule-based parser, a rendered first page for scanned
//  PDFs and the preview, and an offline check for bank statements so they
//  never reach AI at all.
//
//  XCODE TARGET MEMBERSHIP: Tula + TulaShare.
//

import Foundation
import PDFKit
import UIKit

nonisolated enum PDFDocumentReader {

    /// What a PDF turned out to be.
    enum Content {
        /// Has a usable text layer.
        case text(markdown: String, lines: [String], pageCount: Int)
        /// Image-only (a scan or a photo saved as PDF): read it like a photo.
        case scanned(pageCount: Int)
    }

    /// Pages read from a long PDF: the first two and the last. Invoices put
    /// the merchant on top and the grand total and taxes on the last page.
    static let maxPages = 3

    /// Below this many letters, the text layer is empty or junk.
    private static let minimumLetters = 40

    static func read(_ document: PDFDocument) -> Content {
        let indices = pageIndices(count: document.pageCount)
        var pages: [[[String]]] = []
        var letters = 0
        for index in indices {
            guard let page = document.page(at: index) else { continue }
            let rows = autoreleasepool { Self.rows(of: page) }
            letters += rows.joined().joined().filter(\.isLetter).count
            pages.append(rows)
        }
        guard letters >= minimumLetters else { return .scanned(pageCount: document.pageCount) }
        let skipped = document.pageCount - indices.count
        let markdown = PDFMarkdown.markdown(pages: pages, skippedPages: skipped)
        let lines = pages.flatMap { $0.map { $0.joined(separator: " ") } }
        return .text(markdown: markdown, lines: lines, pageCount: document.pageCount)
    }

    static func pageIndices(count: Int) -> [Int] {
        guard count > maxPages else { return Array(0..<max(count, 0)) }
        return [0, 1, count - 1]
    }

    /// Renders a page for the preview, the saved receipt image and the photo
    /// pipeline. Bounded size keeps the share extension well inside memory.
    static func render(_ page: PDFPage, maxPixels: CGFloat = 1500) -> UIImage {
        let bounds = page.bounds(for: .mediaBox)
        let longest = max(bounds.width, bounds.height, 1)
        let scale = min(maxPixels / longest, 3)
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        return page.thumbnail(of: size, for: .mediaBox)
    }

    // MARK: - Layout

    /// The page's text as visual rows, each a list of cells left to right.
    ///
    /// PDFKit returns text runs as "lines" in content order, which for
    /// invoices often splits one printed row into several runs (item, qty,
    /// price) or interleaves columns. Grouping runs by vertical position
    /// rebuilds the printed rows, so tables survive as tables.
    private static func rows(of page: PDFPage) -> [[String]] {
        let bounds = page.bounds(for: .mediaBox)
        guard let selection = page.selection(for: bounds) else { return [] }
        let runs: [PDFTextRun] = selection.selectionsByLine().compactMap { line in
            guard let text = line.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let box = line.bounds(for: page)
            return PDFTextRun(text: text, minX: box.minX, midY: box.midY, height: box.height)
        }
        return PDFMarkdown.rows(from: runs)
    }
}

/// A run of text and where it sits on the page (PDF coordinates: y grows up).
nonisolated struct PDFTextRun: Equatable {
    let text: String
    let minX: CGFloat
    let midY: CGFloat
    let height: CGFloat
}

/// Pure layout → Markdown, separated from PDFKit so it can be unit-tested.
nonisolated enum PDFMarkdown {

    /// Groups runs into rows top to bottom; within a row, cells left to right.
    /// A run that itself holds wide gaps ("Paneer Tikka    2    ₹480") is
    /// split into cells on those gaps.
    static func rows(from runs: [PDFTextRun]) -> [[String]] {
        let sorted = runs.sorted { $0.midY > $1.midY }
        var rows: [[PDFTextRun]] = []
        for run in sorted {
            let tolerance = max(run.height * 0.5, 2)
            if let last = rows.last?.first, abs(last.midY - run.midY) <= tolerance {
                rows[rows.count - 1].append(run)
            } else {
                rows.append([run])
            }
        }
        return rows.map { row in
            row.sorted { $0.minX < $1.minX }.flatMap { splitOnGaps($0.text) }
        }
    }

    static func splitOnGaps(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\t", with: "   ")
            .components(separatedBy: "   ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Consecutive multi-cell rows become a Markdown table; single-cell rows
    /// stay as lines. Pages are separated so the model knows where totals sit.
    static func markdown(pages: [[[String]]], skippedPages: Int = 0) -> String {
        var out: [String] = []
        for (index, rows) in pages.enumerated() {
            if pages.count > 1 {
                let isLast = index == pages.count - 1
                let label = isLast && skippedPages > 0 ? "Last page" : "Page \(index + 1)"
                out.append("## \(label)")
            }
            var table: [[String]] = []
            func flushTable() {
                guard !table.isEmpty else { return }
                if table.count == 1 {
                    out.append(table[0].joined(separator: " · "))
                } else {
                    let width = table.map(\.count).max() ?? 1
                    for (rowIndex, row) in table.enumerated() {
                        let padded = row + Array(repeating: "", count: width - row.count)
                        out.append("| " + padded.map(escape).joined(separator: " | ") + " |")
                        if rowIndex == 0 {
                            out.append("|" + Array(repeating: " --- |", count: width).joined())
                        }
                    }
                }
                table.removeAll()
            }
            for row in rows where !row.isEmpty {
                if row.count > 1 {
                    table.append(row)
                } else {
                    flushTable()
                    out.append(row[0])
                }
            }
            flushTable()
            out.append("")
        }
        if skippedPages > 0 {
            out.append("(\(skippedPages) middle page\(skippedPages == 1 ? "" : "s") not included)")
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func escape(_ cell: String) -> String {
        cell.replacingOccurrences(of: "|", with: "\\|")
    }
}

/// Recognises bank and card statements offline, so they get a clear "not
/// supported yet" instead of costing an AI call that would log one huge,
/// wrong expense.
///
/// Deterministic rules rather than an on-device model: statements have an
/// unmistakable shape — statement vocabulary plus many dated rows that each
/// carry an amount — while a bill has one or two dates. Rules are instant,
/// free, explainable and testable; a model would be none of those here.
nonisolated enum StatementDetector {

    private static let phrases = [
        "statement of account", "account statement", "statement period", "statement date",
        "opening balance", "closing balance", "transaction details", "minimum amount due",
        "total amount due", "credit limit", "available credit", "brought forward",
        "value date", "txn date", "transaction date", "narration", "withdrawal", "deposit",
        "debit card statement", "credit card statement",
    ]

    private static let datePattern = try! NSRegularExpression(
        pattern: #"\b(\d{1,2}[/\-.](\d{1,2}|[a-z]{3})[/\-.]\d{2,4}|\d{1,2}\s+[a-z]{3}\s+\d{2,4}|\d{4}-\d{2}-\d{2})\b"#,
        options: [.caseInsensitive]
    )
    private static let amountPattern = try! NSRegularExpression(
        pattern: #"\d{1,3}(,\d{2,3})+(\.\d{1,2})?|\d+\.\d{2}\b"#
    )

    static func looksLikeStatement(_ lines: [String]) -> Bool {
        let text = lines.joined(separator: "\n").lowercased()
        let phraseHits = phrases.filter { text.contains($0) }.count
        let datedAmountRows = lines.filter { line in
            let range = NSRange(line.startIndex..., in: line)
            return datePattern.firstMatch(in: line, range: range) != nil
                && amountPattern.firstMatch(in: line, range: range) != nil
        }.count
        if datedAmountRows >= 8 { return true }
        if phraseHits >= 2 && datedAmountRows >= 4 { return true }
        return phraseHits >= 4
    }
}
