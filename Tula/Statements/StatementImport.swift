import Foundation
import SwiftData

/// A statement on its way into Tula: what each payment is, which ones are already here, and which are added.
struct StatementImport {
    enum Group: Int, CaseIterable, Identifiable {
        /// The balance doesn't bear the amount out, so a person has to look.
        case toCheck
        case new
        case known
        case leftOut
        /// A failed payment, a refund, or a purchase turned into instalments.
        case returned
        /// Cash taken out, card bills and moves between own accounts: the spending itself is logged elsewhere.
        case notSpending

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .toCheck: "Check These"
            case .new: "New"
            case .known: "Already in Tula"
            case .leftOut: "Left Out Before"
            case .returned: "Came Back"
            case .notSpending: "Not Counted as Spending"
            }
        }

        var note: String? {
            switch self {
            case .toCheck: "These amounts don't add up with the balance beside them. Compare them with the statement before you add them."
            case .new: nil
            case .known: "Same amount, on or near the same day. Tick one if it's a different payment."
            case .leftOut: "You left these out of an earlier import, or deleted them afterwards."
            case .returned: "The same amount came back later: a failed payment, a refund, or a purchase changed to EMI."
            case .notSpending: "Cash withdrawals, card bills and moves between your own accounts. Tick one if you want it as an expense."
            }
        }
    }

    struct Item: Identifiable {
        let id = UUID()
        let row: Statement.Row
        let narration: Narration
        var group: Group
        var isAdded: Bool
        /// What it is saved as in Tula, when it is.
        var knownAs: String?
        /// Something in Tula that could be this payment, but isn't surely it.
        var maybe: Maybe?
        var category: Category?
        /// Its money came back. When the payment is in Tula already, that still counts it.
        var isReturned = false
    }

    struct Maybe {
        let name: String?, amount: Double, date: Date, parts: Int
    }

    let statement: Statement
    private(set) var items: [Item]
    private(set) var account: Account?

    private var known: [StatementMatcher.Known], hidden: Set<UUID>, existing: Set<UUID>
    private let history: ImportHistory

    /// Everything that a payment can be saved as.
    struct Saved {
        /// All of them, so a private one isn't logged twice.
        let expenses: [Expense], transfers: [Transfer], debts: [DebtEntry]
        /// Whether an expense may not be named here.
        let isHidden: (Expense) -> Bool

        init(in context: ModelContext, isHidden: @escaping (Expense) -> Bool) throws {
            expenses = try context.fetch(FetchDescriptor<Expense>())
            transfers = try context.fetch(FetchDescriptor<Transfer>())
            debts = try context.fetch(FetchDescriptor<DebtEntry>())
            self.isHidden = isHidden
        }
    }

    init(_ statement: Statement, accounts: [Account], saved: Saved, categories: [Category], rules: [MerchantRule], history: ImportHistory) {
        self.statement = statement
        account = Self.account(for: statement, among: accounts)
        self.history = history
        (known, hidden, existing) = Self.known(saved, around: statement)
        let returned = statement.returned
        // When a row doesn't say which way its money went and the balance can't either, the person has to.
        items = statement.rows.indices.filter { !statement.rows[$0].isIncoming || statement.rows[$0].isDoubtful && !statement.hasSides }.map { index in
            let row = statement.rows[index], read = statement.narrations[index]
            let narration = row.isIncoming ? Narration(row.text, isIncoming: false, isCard: statement.isCard) : read
            let category = Self.isSpending(narration, statement) ? TransactionLogger.resolveCategory(merchant: narration.merchant, message: "", categories: categories, rules: rules) : nil
            return Item(row: row, narration: narration, group: .new, isAdded: true, category: category, isReturned: returned.contains(index))
        }
        sort()
    }

    private static func isSpending(_ narration: Narration, _ statement: Statement) -> Bool {
        [.spending, .charge].contains(narration.nature) && !statement.isHolder(narration.merchant)
    }

    private static func known(_ saved: Saved, around statement: Statement) -> (known: [StatementMatcher.Known], hidden: Set<UUID>, existing: Set<UUID>) {
        let days = statement.rows.map(\.date), week: TimeInterval = 8 * 86_400
        let span = ((days.min() ?? .now).addingTimeInterval(-week))...((days.max() ?? .now).addingTimeInterval(week))
        var known: [StatementMatcher.Known] = [], hidden = Set<UUID>()
        for expense in saved.expenses where span.contains(expense.date) {
            let isImported = expense.source == .imported && expense.rawInput != nil
            // An alert also has phone numbers in it, so there only the number it calls a reference counts.
            let reference = expense.rawInput.flatMap { isImported ? Narration($0, isIncoming: false, isCard: false).reference : BankMessageParser.extractReference(from: $0) }
            known.append(.init(id: expense.id, date: expense.date, amount: expense.amount, merchant: expense.merchant, account: expense.account?.id, source: expense.rawInput,
                               number: StatementMatcher.bankNumber(reference), isImported: isImported))
            if saved.isHidden(expense) { hidden.insert(expense.id) }
        }
        for transfer in saved.transfers where span.contains(transfer.date) {
            guard let from = transfer.fromAccount else { continue }
            known.append(.init(id: transfer.id, date: transfer.date, amount: transfer.amount, merchant: transfer.toAccount.map { "Transfer to \($0.name)" } ?? "Transfer", account: from.id, source: nil, isMove: true))
            if from.isVault || transfer.toAccount?.isVault == true { hidden.insert(transfer.id) }
        }
        for entry in saved.debts where span.contains(entry.date) {
            guard let debt = entry.debt, DebtMath.accountFlow(direction: debt.direction, kind: entry.kind, amount: entry.amount) < 0 else { continue }
            known.append(.init(id: entry.id, date: entry.date, amount: entry.amount, merchant: debt.person, account: entry.account?.id, source: entry.rawInput,
                               number: StatementMatcher.bankNumber(entry.rawInput.flatMap(BankMessageParser.extractReference(from:))), isMove: true))
            if debt.touchesVault { hidden.insert(entry.id) }
        }
        return (known, hidden, Set(saved.expenses.map(\.id)))
    }

    /// Looks again right before saving, as a bank alert can log a payment while the list is open.
    /// - Returns: how many ticked payments turned out to be in Tula by now.
    mutating func update(_ saved: Saved) -> Int {
        let before = Set(known.map(\.id)), ticks = items.map(\.isAdded)
        (known, hidden, existing) = Self.known(saved, around: statement)
        let matches = sort()
        var late = 0
        for (index, tick) in ticks.enumerated() {
            if tick, let match = matches[index], !before.contains(match.id) { late += 1 } else { items[index].isAdded = tick }
        }
        return late
    }

    /// Money in, which Tula doesn't track.
    var incoming: Int { statement.rows.count(where: \.isIncoming) }
    var added: Int { items.count(where: \.isAdded) }
    var addedTotal: Double { items.filter(\.isAdded).reduce(0) { $0 + $1.row.amount } }

    func items(in group: Group) -> [Item] { items.filter { $0.group == group } }

    mutating func toggle(_ id: Item.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isAdded.toggle()
    }

    mutating func set(_ group: Group, added: Bool) {
        for index in items.indices where items[index].group == group { items[index].isAdded = added }
    }

    /// The same payment can be known on one account and new on another.
    mutating func choose(_ account: Account?) {
        self.account = account
        sort()
    }

    @discardableResult
    private mutating func sort() -> [StatementMatcher.Known?] {
        let payments = items.map { StatementMatcher.Payment(date: $0.row.date, amount: $0.row.amount, merchant: $0.narration.merchant, reference: $0.narration.reference) }
        let past = history.past(keys, existing: existing)
        // What an import added stays known by its own row, however it was changed since.
        let added = past.map { if case .added(let id) = $0 { id } else { nil as UUID? } }, taken = Set(added.compactMap { $0 })
        let rest = items.indices.filter { added[$0] == nil }
        var matches = [StatementMatcher.Known?](repeating: nil, count: items.count)
        for (index, match) in zip(rest, StatementMatcher.matches(rest.map { payments[$0] }, in: known.filter { !taken.contains($0.id) }, account: account?.id)) { matches[index] = match }
        for (index, id) in added.enumerated() { matches[index] = id.flatMap { id in known.first { $0.id == id } } ?? matches[index] }
        let maybes = StatementMatcher.maybes(payments, matched: matches, in: known.filter { !hidden.contains($0.id) && !taken.contains($0.id) })

        for index in items.indices {
            let item = items[index], match = matches[index]
            let group: Group = match != nil || added[index] != nil ? .known : past[index] == .leftOut ? .leftOut : item.isReturned ? .returned
                : item.row.isDoubtful ? .toCheck : Self.isSpending(item.narration, statement) ? .new : .notSpending
            items[index].knownAs = match.flatMap { hidden.contains($0.id) ? nil : $0.merchant }
            items[index].maybe = group == .new || group == .toCheck ? maybes[index].first.map { Maybe(name: $0.merchant, amount: maybes[index].reduce(0) { $0 + $1.amount }, date: $0.date, parts: maybes[index].count) } : nil
            items[index].group = group
            items[index].isAdded = group == .new
        }
        return matches
    }

    private var keys: [String] { items.map { ImportHistory.key($0.row, reference: $0.narration.reference, account: statement.accountEnding) } }

    /// By the number on the statement, else by the bank's name among accounts of its kind.
    private static func account(for statement: Statement, among accounts: [Account]) -> Account? {
        let same = accounts.filter { ($0.kind == .creditCard) == statement.isCard && !$0.isPayLater && $0.kind != .cash }
        if let exact = AccountMatcher.match(accounts: accounts, last4: statement.accountEnding, hint: nil).account { return exact }
        guard !statement.banks.isEmpty else { return nil }
        // An account with another number isn't this one.
        let open = same.filter { $0.last4Digits == nil || statement.accountEnding == nil }
        return AccountMatcher.match(accounts: open, last4: nil, hint: statement.banks.sorted().joined(separator: " ")).account
    }

    /// Saves what is ticked, all of it or, when it throws, nothing.
    /// - Returns: what `undo` needs to take it back.
    @MainActor
    func save(into context: ModelContext) throws -> ImportHistory.Record {
        let monthAgo = Date.now.addingTimeInterval(-30 * 86_400), keys = keys
        var expenses: [Expense] = [], entries: [ImportHistory.Record.Entry] = []
        for (item, key) in zip(items, keys) {
            guard item.isAdded else {
                if [.new, .leftOut].contains(item.group) { entries.append(.init(key: key, expense: nil)) }
                continue
            }
            let expense = Expense(amount: item.row.amount, date: Self.moment(item.row.date), merchant: item.narration.merchant, source: .imported, category: item.category, account: account)
            expense.rawInput = item.row.text
            // Nobody remembers last year's payments, so those don't fill the review queue.
            if item.category == nil, item.row.date < monthAgo { expense.reviewedAt = .now }
            expenses.append(expense)
            entries.append(.init(key: key, expense: expense.id))
        }
        for expense in expenses { context.insert(expense) }
        // The balance the person gave last already had these taken off it.
        var correction: ImportHistory.Record.Correction?, corrected: (BalanceAdjustment, Double)?
        if let account, let check = account.adjustments.max(by: { ($0.date, $0.createdAt) < ($1.date, $1.createdAt) }) {
            let before = expenses.filter { $0.date <= check.date }.reduce(0) { $0 + $1.amount }
            let amount = account.kind == .creditCard ? -before : before
            corrected = (check, check.delta)
            check.delta += amount
            if amount != 0 { correction = .init(check: check.id, amount: amount) }
        }
        do {
            try context.save()
        } catch {
            for expense in expenses { context.delete(expense) }
            if let (check, delta) = corrected { check.delta = delta }
            throw error
        }
        return ImportHistory.Record(entries: entries, correction: correction)
    }

    /// Takes an import back, with the balance as it was before.
    @MainActor
    static func undo(_ record: ImportHistory.Record, in context: ModelContext) throws -> Int {
        let ids = Set(record.added), expenses = try context.fetch(FetchDescriptor<Expense>()).filter { ids.contains($0.id) }
        if let correction = record.correction {
            let id = correction.check
            try context.fetch(FetchDescriptor<BalanceAdjustment>(predicate: #Predicate { $0.id == id })).first?.delta -= correction.amount
        }
        for expense in expenses { context.delete(expense) }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        return expenses.count
    }

    /// Noon when the statement gives only a day, so it can't slip into the next one.
    private static func moment(_ date: Date) -> Date {
        let day = Calendar.current.startOfDay(for: date)
        return date == day ? Calendar.current.date(byAdding: .hour, value: 12, to: day) ?? date : date
    }
}
