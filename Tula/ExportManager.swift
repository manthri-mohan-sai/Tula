import Foundation
import SwiftData
import PDFKit
import SwiftUI
import UIKit

// MARK: - Export Range

/// The period an export covers: one calendar month, one calendar year,
/// everything, or dates picked by hand.
enum ExportRange: Hashable, Identifiable {
    /// A calendar month, held as its first moment so the same month is always the same value.
    case month(Date)
    /// A calendar year, held as its first moment.
    case year(Date)
    case allTime
    /// Dates picked by hand: whole days, both included.
    case custom(from: Date, through: Date)

    static func monthContaining(_ date: Date, calendar: Calendar = .current) -> ExportRange {
        .month(calendar.dateInterval(of: .month, for: date)?.start ?? date)
    }

    static func yearContaining(_ date: Date, calendar: Calendar = .current) -> ExportRange {
        .year(calendar.dateInterval(of: .year, for: date)?.start ?? date)
    }

    var id: String { fileSlug }

    /// "December 2026", "2026", "All time", "12 Mar 2026 to 4 Apr 2026".
    var displayName: String {
        switch self {
        case .month(let start):
            return start.formatted(.dateTime.month(.wide).year())
        case .year(let start):
            return start.formatted(.dateTime.year())
        case .allTime:
            return "All time"
        case .custom(let from, let through):
            let style = Date.FormatStyle.dateTime.day().month(.abbreviated).year()
            return "\(from.formatted(style)) to \(through.formatted(style))"
        }
    }

    /// The period as it appears in the file's name: "2026-12", "2026",
    /// "all-time", "2026-03-12-to-2026-04-04".
    var fileSlug: String {
        func stamp(_ date: Date, _ format: String) -> String {
            let df = DateFormatter()
            df.dateFormat = format
            return df.string(from: date)
        }
        switch self {
        case .month(let start):
            return stamp(start, "yyyy-MM")
        case .year(let start):
            return stamp(start, "yyyy")
        case .allTime:
            return "all-time"
        case .custom(let from, let through):
            return "\(stamp(from, "yyyy-MM-dd"))-to-\(stamp(through, "yyyy-MM-dd"))"
        }
    }

    /// Half-open `[start, end)` window for the range.
    func interval(calendar: Calendar = .current) -> (start: Date, end: Date) {
        switch self {
        case .month(let start):
            let i = calendar.dateInterval(of: .month, for: start) ?? DateInterval(start: start, duration: 0)
            return (i.start, i.end)
        case .year(let start):
            let i = calendar.dateInterval(of: .year, for: start) ?? DateInterval(start: start, duration: 0)
            return (i.start, i.end)
        case .allTime:
            return (.distantPast, .distantFuture)
        case .custom(let from, let through):
            let start = calendar.startOfDay(for: min(from, through))
            let lastDay = calendar.startOfDay(for: max(from, through))
            return (start, calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay)
        }
    }

    /// The period isn't over yet: `now` falls inside it.
    func isRunning(now: Date = .now, calendar: Calendar = .current) -> Bool {
        let window = interval(calendar: calendar)
        return window.start <= now && now < window.end
    }
}

// MARK: - Export Format

enum ExportFormat: String, CaseIterable, Identifiable {
    case csv
    case pdf

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .csv: return "CSV (Spreadsheet)"
        case .pdf: return "PDF (Report)"
        }
    }

    var fileExtension: String { rawValue }
}

// MARK: - Export Manager

/// Generates expense exports in CSV or PDF formats.
///
/// Architecture: both formats share `ExportInsights` for the heavy
/// computational lifting (totals, breakdowns, daily series) — only the
/// rendering differs.
///
/// PDF is drawn by `ExportReportPDF` (cover, categories with their
/// subcategories, shops, budgets, transactions). CSV gets a compact
/// summary preamble followed by the standard transaction table — works
/// cleanly in Excel/Numbers because the preamble is separated from the
/// data table by a blank line.
enum ExportManager {

    // MARK: - Public API

    /// `privateLeftOut`: private expenses were left out of `expenses`; the PDF says so.
    static func export(
        expenses: [Expense],
        range: ExportRange,
        format: ExportFormat,
        currencyCode: String,
        privateLeftOut: Bool = false
    ) throws -> URL {
        let data: Data
        switch format {
        case .csv:
            let (filtered, insights) = read(expenses, in: range)
            data = generateCSV(
                expenses: filtered,
                insights: insights,
                range: range,
                currencyCode: currencyCode
            )
        case .pdf:
            data = pdf(expenses: expenses, range: range, currencyCode: currencyCode, privateLeftOut: privateLeftOut)
        }

        let filename = makeFilename(range: range, format: format)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// `password` locks the file, for opening and for changing it.
    static func pdf(expenses: [Expense], range: ExportRange, currencyCode: String, privateLeftOut: Bool, password: String? = nil) -> Data {
        let (filtered, insights) = read(expenses, in: range)
        let content = ExportReportContent.make(inRange: filtered, all: expenses, insights: insights,
                                               range: range, privateLeftOut: privateLeftOut)
        return ExportReportPDF.render(content, currencyCode: currencyCode, password: password)
    }

    private static func read(_ expenses: [Expense], in range: ExportRange) -> ([Expense], ExportInsights) {
        let window = range.interval()
        let filtered = expenses
            .filter { $0.date >= window.start && $0.date < window.end }
            .sorted { $0.date > $1.date }
        return (filtered, ExportInsights.compute(expenses: filtered, rangeStart: window.start, rangeEnd: window.end))
    }

    private static func makeFilename(range: ExportRange, format: ExportFormat) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let today = df.string(from: .now)
        return "tula-\(range.fileSlug)-\(today).\(format.fileExtension)"
    }

    // MARK: - CSV

    /// CSV with a summary preamble. Layout:
    ///
    ///     Tula Expense Report
    ///     Range,December 2026
    ///     Total,50000.00
    ///     Count,42
    ///     ...
    ///     <blank line>
    ///     Date,Time,Amount,...
    ///     2025-...
    ///
    /// Excel and Numbers handle this cleanly — the preamble shows up as
    /// a small table at the top, the data table starts below the blank
    /// row. Pure-CSV consumers can either ingest both blocks or skip
    /// past the blank line.
    private static func generateCSV(
        expenses: [Expense],
        insights: ExportInsights,
        range: ExportRange,
        currencyCode: String
    ) -> Data {
        var lines: [String] = []

        // Preamble — summary block
        lines.append("Tula Expense Report")
        lines.append("Range,\(range.displayName)")
        if let s = insights.effectiveStart, let e = insights.effectiveEnd {
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd"
            lines.append("Period,\(df.string(from: s)) to \(df.string(from: e))")
        }
        lines.append("Currency,\(currencyCode)")
        lines.append("Total,\(String(format: "%.2f", insights.total))")
        lines.append("Count,\(insights.count)")
        lines.append("Average per Expense,\(String(format: "%.2f", insights.averagePerExpense))")
        lines.append("Average per Day,\(String(format: "%.2f", insights.averagePerDay))")
        if let top = insights.categoryBreakdown.first {
            lines.append("Top Category,\(csvEscape(top.name)),\(String(format: "%.2f", top.amount))")
        }
        if let topMerchant = insights.merchantBreakdown.first {
            lines.append("Top Merchant,\(csvEscape(topMerchant.name)),\(String(format: "%.2f", topMerchant.amount))")
        }
        lines.append("Generated,\(ISO8601DateFormatter().string(from: .now))")

        // Blank row before category breakdown
        lines.append("")

        // Category breakdown block
        lines.append("Category Breakdown")
        lines.append("Category,Amount,Count,Percent")
        for stat in insights.categoryBreakdown {
            let pct = insights.total > 0 ? Int((stat.amount / insights.total * 100).rounded()) : 0
            lines.append([
                csvEscape(stat.name),
                String(format: "%.2f", stat.amount),
                "\(stat.count)",
                "\(pct)%"
            ].joined(separator: ","))
        }

        // Blank row before the main transaction table
        lines.append("")

        // Transactions header
        lines.append([
            "Date", "Time", "Amount", "Currency", "Merchant",
            "Category", "Account", "Source", "Note"
        ].joined(separator: ","))

        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm"

        for e in expenses {
            let fields = [
                dateFmt.string(from: e.date),
                timeFmt.string(from: e.date),
                String(format: "%.2f", e.amount),
                currencyCode,
                e.merchant ?? "",
                e.category?.name ?? "",
                e.account?.name ?? "",
                e.source.rawValue,
                e.note ?? "",
            ]
            lines.append(fields.map(csvEscape).joined(separator: ","))
        }

        let body = lines.joined(separator: "\r\n")
        // BOM (0xEF 0xBB 0xBF) — improves compatibility with Excel.
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(body.data(using: .utf8) ?? Data())
        return data
    }

    nonisolated private static func csvEscape(_ field: String) -> String {
        guard field.contains(",") || field.contains("\"") ||
              field.contains("\n") || field.contains("\r") else {
            return field
        }
        let escaped = field.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}

// MARK: - UIColor hex helper

extension UIColor {
    /// PDF-side hex initializer mirroring `Color(hex:)`. Returns gray for
    /// malformed input rather than crashing.
    static func from(hex: String) -> UIColor {
        let cleaned = hex.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "#", with: "")
        var rgb: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&rgb), cleaned.count == 6 else {
            return .gray
        }
        let r = CGFloat((rgb & 0xFF0000) >> 16) / 255
        let g = CGFloat((rgb & 0x00FF00) >> 8) / 255
        let b = CGFloat(rgb & 0x0000FF) / 255
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }
}
