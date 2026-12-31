import Foundation
import SwiftData

// MARK: - Import Manager

/// Turns the rows of a CSV or Excel file into expenses.
///
/// 1. **Tula export**, also after Excel has saved it: read as it is.
/// 2. **Anything else** with a date and an amount: the person says which column is which.
///
/// A row with the same day, amount and merchant as a saved expense is a duplicate and is skipped.
nonisolated enum ImportManager {

    // MARK: - Types

    struct ParsedRow: Identifiable {
        let id = UUID()
        var date: Date
        var amount: Double
        var merchant: String?
        var categoryName: String?
        var accountName: String?
        var note: String?
        var isDuplicate: Bool = false
    }

    enum Format {
        case tulaExport
        case generic
    }

    /// What came out of a file, and how many rows didn't.
    struct Reading {
        var rows: [ParsedRow] = []
        /// A date or an amount that is missing or makes no sense.
        var unreadable = 0
        /// No amount, or money the other way, such as a deposit on a bank statement.
        var notSpending = 0
    }

    struct ColumnMapping {
        var dateCol: Int? = nil
        var amountCol: Int? = nil
        var merchantCol: Int? = nil
        var categoryCol: Int? = nil
        var accountCol: Int? = nil
        var noteCol: Int? = nil
    }

    struct ImportResult {
        var imported: Int = 0
        var skipped: Int = 0
        var added: [UUID] = []
    }

    // MARK: - Reading

    static func detectFormat(_ rows: [[String]]) -> Format {
        rows.first?.first?.contains("Tula Expense Report") == true && tulaHeader(rows) != nil ? .tulaExport : .generic
    }

    private static func tulaHeader(_ rows: [[String]]) -> Int? { rows.firstIndex { $0.starts(with: ["Date", "Time", "Amount"]) } }

    /// Date, Time, Amount, Currency, Merchant, Category, Account, Source, Note, below a summary.
    static func parseTulaFormat(_ rows: [[String]]) -> Reading {
        guard let header = tulaHeader(rows) else { return Reading() }
        let body = rows[(header + 1)...].map { $0 + Array(repeating: "", count: max(0, 9 - $0.count)) }
        let dates = ImportTable.dates(body.map { "\($0[0]) \($0[1])".trimmingCharacters(in: .whitespaces) })
        var reading = Reading()
        for (row, date) in zip(body, dates) {
            guard let date, let amount = money(ImportTable.amount(row[2])), amount > 0 else { reading.unreadable += 1; continue }
            reading.rows.append(ParsedRow(date: date, amount: amount, merchant: nilIfEmpty(row[4]), categoryName: nilIfEmpty(row[5]),
                                          accountName: nilIfEmpty(row[6]), note: nilIfEmpty(row[8])))
        }
        return reading
    }

    /// - Parameter table: the header row first, every row as wide as it. See `ImportTable.fromHeader`.
    static func parseGeneric(_ table: [[String]], mapping: ColumnMapping) -> Reading {
        guard let header = table.first, let dateCol = mapping.dateCol, let amountCol = mapping.amountCol,
              header.indices.contains(dateCol), header.indices.contains(amountCol) else { return Reading() }
        let body = Array(table.dropFirst())
        let dates = ImportTable.dates(body.map { $0[dateCol] }), amounts = ImportTable.amounts(body.map { $0[amountCol] }).map(money)
        let direction = ImportTable.directionColumn(header, zip(body, dates).compactMap { $1 == nil ? nil : $0 })
        let isIncoming = body.map { row in direction.map { ImportTable.isIncoming(row, $0) } ?? false }
        // Some apps write spending as -450 and income as 450. Most rows of an expense list are spending.
        let spending = zip(amounts, isIncoming).compactMap { $1 ? nil : $0 }
        let negative = spending.count { $0 < 0 }, positive = spending.count { $0 > 0 }
        let sign: Double = negative > positive ? -1 : 1

        var reading = Reading()
        for (index, row) in body.enumerated() {
            func text(_ column: Int?) -> String? { column.flatMap { row.indices.contains($0) ? nilIfEmpty(row[$0]) : nil } }
            let hasAmount = text(amountCol) != nil
            guard let date = dates[index] else {
                // Counted even when it is only a total: money with no day must not go missing unseen.
                if amounts[index] != nil || hasAmount && text(dateCol) != nil { reading.unreadable += 1 }
                continue
            }
            guard let value = amounts[index] else {
                if hasAmount { reading.unreadable += 1 } else { reading.notSpending += 1 }
                continue
            }
            guard value * sign > 0, !isIncoming[index] else { reading.notSpending += 1; continue }
            reading.rows.append(ParsedRow(date: date, amount: value * sign, merchant: text(mapping.merchantCol), categoryName: mapping.categoryCol == direction ? nil : text(mapping.categoryCol),
                                          accountName: text(mapping.accountCol), note: text(mapping.noteCol)))
        }
        return reading
    }

    /// To the paisa: Excel keeps 0.3 as 0.30000000000000004.
    private static func money(_ value: Double?) -> Double? {
        guard let value, abs(value) <= AmountLimits.maximum else { return nil }
        return (value * 100).rounded() / 100
    }

    // MARK: - Duplicate Detection

    /// Marks rows that match existing expenses as duplicates.
    /// Match criteria: same calendar day + same amount + same merchant (case-insensitive).
    @MainActor
    static func markDuplicates(_ rows: inout [ParsedRow], existing: [Expense]) {
        let calendar = Calendar.current
        // Build a set of (day, amount, merchant) keys from existing expenses
        var existingKeys = Set<String>()
        for expense in existing {
            let day = calendar.startOfDay(for: expense.date)
            let key = "\(day.timeIntervalSince1970)|\(expense.amount)|\((expense.merchant ?? "").lowercased())"
            existingKeys.insert(key)
        }

        for i in rows.indices {
            let day = calendar.startOfDay(for: rows[i].date)
            let key = "\(day.timeIntervalSince1970)|\(rows[i].amount)|\((rows[i].merchant ?? "").lowercased())"
            rows[i].isDuplicate = existingKeys.contains(key)
        }
    }

    // MARK: - Commit

    /// Saves the rows that aren't duplicates, all of them or, when it throws, none.
    @MainActor
    static func commit(
        rows: [ParsedRow],
        into context: ModelContext,
        categories: [Category],
        accounts: [Account]
    ) throws -> ImportResult {
        var result = ImportResult(), added: [Expense] = []

        // Build lookup dictionaries (case-insensitive)
        // Two categories can share a name (one archived, or from two phones): keep the first.
        let categoryMap = Dictionary(categories.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let accountMap = Dictionary(accounts.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })

        for row in rows {
            if row.isDuplicate {
                result.skipped += 1
                continue
            }

            let matchedCategory = row.categoryName.flatMap { categoryMap[$0.lowercased()] }
            let matchedAccount = row.accountName.flatMap { accountMap[$0.lowercased()] }

            let expense = Expense(
                amount: row.amount,
                date: row.date,
                merchant: row.merchant,
                note: row.note,
                source: ExpenseSource.imported,
                category: matchedCategory,
                account: matchedAccount
            )

            context.insert(expense)
            added.append(expense)
            result.added.append(expense.id)
            result.imported += 1
        }

        do {
            try context.save()
        } catch {
            for expense in added { context.delete(expense) }
            throw error
        }

        return result
    }

    // MARK: - Helpers

    private static func nilIfEmpty(_ s: String) -> String? {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}
