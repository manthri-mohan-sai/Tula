import Foundation
import SwiftData

/// Every write to lend & borrow ledgers goes through here, so settling,
/// reminders and validation behave the same from forms, Review and bank
/// alerts.
@MainActor
enum DebtLedger {

    enum LedgerError: LocalizedError {
        case invalidAmount
        case emptyName
        case exceedsOutstanding(Double)
        case requiresPlus

        var errorDescription: String? {
            switch self {
            case .requiresPlus: return "Lend & Borrow is part of Tula Plus."
            case .invalidAmount: return "Enter an amount above zero."
            case .emptyName: return "Enter a name."
            case .exceedsOutstanding: return "That's more than what's left."
            }
        }
    }

    // MARK: - Lookup

    /// The ledger for `person` in `direction`, if one exists.
    static func ledger(for person: String, direction: DebtDirection,
                       in context: ModelContext) -> Debt? {
        let key = DebtMath.personKey(person)
        guard !key.isEmpty else { return nil }
        let descriptor = FetchDescriptor<Debt>(predicate: #Predicate { $0.personKey == key })
        return ((try? context.fetch(descriptor)) ?? []).first { $0.direction == direction }
    }

    /// Every ledger for `personKey`, both directions.
    static func ledgers(forKey key: String, in context: ModelContext) -> [Debt] {
        let descriptor = FetchDescriptor<Debt>(predicate: #Predicate { $0.personKey == key })
        return (try? context.fetch(descriptor)) ?? []
    }

    // MARK: - Writes

    /// Whether new money may be lent or borrowed on the current plan.
    /// Repayments, write-offs and deletes stay open on every plan, so a
    /// downgrade never traps what someone owes.
    static var canAddPrincipal: Bool {
        EntitlementsStore.shared.access(.lendBorrow).isGranted
    }

    /// Adds money lent or borrowed, creating the ledger on first use.
    @discardableResult
    static func addPrincipal(person: String, direction: DebtDirection, amount: Double,
                             account: Account?, date: Date = .now, note: String? = nil,
                             rawInput: String? = nil, matchKey: String? = nil,
                             in context: ModelContext) throws -> DebtEntry {
        guard canAddPrincipal else { throw LedgerError.requiresPlus }
        let name = person.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !DebtMath.personKey(name).isEmpty else { throw LedgerError.emptyName }
        guard AmountLimits.isAcceptable(amount) else { throw LedgerError.invalidAmount }

        let debt: Debt
        if let existing = ledger(for: name, direction: direction, in: context) {
            debt = existing
        } else {
            debt = Debt(person: name, direction: direction)
            context.insert(debt)
        }
        if let matchKey { remember(matchKey, on: debt) }
        rememberRealName(of: debt)
        let entry = insertEntry(amount: amount, kind: .principal, date: date,
                                account: account, note: note, rawInput: rawInput,
                                on: debt, in: context)
        finishWrite(on: debt, in: context)
        return entry
    }

    /// Records money coming back (lent) or paid back (borrowed). Never more
    /// than what's outstanding: an overpayment would invent a debt the other
    /// way that nobody agreed to.
    @discardableResult
    static func addRepayment(on debt: Debt, amount: Double, account: Account?,
                             date: Date = .now, note: String? = nil,
                             rawInput: String? = nil, matchKey: String? = nil,
                             in context: ModelContext) throws -> DebtEntry {
        guard AmountLimits.isAcceptable(amount) else { throw LedgerError.invalidAmount }
        let outstanding = debt.outstanding
        guard amount <= outstanding + DebtMath.epsilon else {
            throw LedgerError.exceedsOutstanding(outstanding)
        }
        if let matchKey { remember(matchKey, on: debt) }
        let entry = insertEntry(amount: min(amount, outstanding), kind: .repayment, date: date,
                                account: account, note: note, rawInput: rawInput,
                                on: debt, in: context)
        finishWrite(on: debt, in: context)
        return entry
    }

    /// Forgives (lent) or waives (borrowed) whatever is left. No money moves.
    static func writeOff(_ debt: Debt, note: String? = nil, in context: ModelContext) {
        let remaining = debt.outstanding
        guard remaining >= DebtMath.epsilon else { return }
        insertEntry(amount: remaining, kind: .writeOff, date: .now, account: nil,
                    note: note, rawInput: nil, on: debt, in: context)
        finishWrite(on: debt, in: context)
    }

    static func delete(_ entry: DebtEntry, in context: ModelContext) {
        guard let debt = entry.debt else {
            context.delete(entry)
            context.safeSave()
            return
        }
        debt.entries.removeAll { $0 === entry }
        context.delete(entry)
        if debt.entries.isEmpty {
            DebtReminders.cancel(for: debt)
            context.delete(debt)
            context.safeSave()
            refreshDependents(in: context)
        } else {
            finishWrite(on: debt, in: context)
        }
    }

    static func delete(_ debt: Debt, in context: ModelContext) {
        DebtReminders.cancel(for: debt)
        context.delete(debt)
        context.safeSave()
        refreshDependents(in: context)
    }

    /// Renames the person on every ledger they have, so both directions
    /// stay one person.
    static func rename(personKey: String, to newName: String, in context: ModelContext) throws {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newKey = DebtMath.personKey(name)
        guard !newKey.isEmpty else { throw LedgerError.emptyName }
        let affected = ledgers(forKey: personKey, in: context)
        for debt in affected {
            // Merging into an existing ledger for the new name would need a
            // proper merge; keep them distinct rather than lose entries.
            if newKey != personKey,
               let clash = ledger(for: name, direction: debt.direction, in: context),
               clash !== debt {
                for entry in debt.entries { entry.debt = clash }
                clash.matchKeys = Array(Set(clash.matchKeys + debt.matchKeys + [debt.person]))
                context.delete(debt)
                finishWrite(on: clash, in: context)
                continue
            }
            if !debt.matchKeys.contains(debt.person) { debt.matchKeys.append(debt.person) }
            debt.person = name
            debt.personKey = newKey
            rememberRealName(of: debt)
        }
        context.safeSave()
    }

    static func setReminder(_ date: Date?, on debt: Debt, in context: ModelContext) {
        debt.remindAt = date
        context.safeSave()
        DebtReminders.reschedule(for: debt)
    }

    // MARK: - Converting expenses

    /// Turns a logged expense into lending, or into repaying what was
    /// borrowed: same amount, date, account and alert text; the expense goes.
    /// A repayment larger than what's owed keeps the excess as an expense.
    @discardableResult
    static func convert(_ expense: Expense, to direction: DebtDirection, kind: DebtEntryKind,
                        person: String, in context: ModelContext) throws -> DebtEntry {
        let payeeKey = expense.merchant.map(DebtMath.personKey)
        let entry: DebtEntry
        switch kind {
        case .principal:
            entry = try addPrincipal(person: person, direction: direction, amount: expense.amount,
                                     account: expense.account, date: expense.date,
                                     note: expense.note, rawInput: expense.rawInput,
                                     matchKey: payeeKey, in: context)
        case .repayment:
            guard let debt = ledger(for: person, direction: direction, in: context) else {
                throw LedgerError.emptyName
            }
            let applied = min(expense.amount, debt.outstanding)
            entry = try addRepayment(on: debt, amount: applied,
                                     account: expense.account, date: expense.date,
                                     note: expense.note, rawInput: expense.rawInput,
                                     matchKey: payeeKey, in: context)
            // Paid more than was owed: the rest stays an expense, so the
            // account balance still accounts for every rupee.
            let remainder = expense.amount - applied
            if remainder >= DebtMath.epsilon {
                expense.amount = remainder
                context.safeSave()
                refreshDependents(in: context)
                return entry
            }
        case .writeOff:
            throw LedgerError.invalidAmount
        }
        context.delete(expense)
        context.safeSave()
        refreshDependents(in: context)
        return entry
    }

    // MARK: - Matching bank alerts

    /// The open ledger in `direction` whose person best matches a payee name
    /// from a bank alert, or nil when none is close enough to ask about.
    static func bestOpenMatch(for payee: String, direction: DebtDirection,
                              in context: ModelContext) -> Debt? {
        let all: [Debt] = (try? context.fetch(FetchDescriptor<Debt>())) ?? []
        var best: Debt?
        var bestScore = DebtMath.matchThreshold
        for debt in all where debt.direction == direction && !debt.isSettled {
            var score = DebtMath.matchScore(payee, debt.person)
            for key in debt.matchKeys {
                score = max(score, DebtMath.matchScore(payee, key))
            }
            guard score >= bestScore else { continue }
            // Equal scores: the person dealt with most recently wins.
            var isNewer = true
            if let current = best { isNewer = debt.lastActivity > current.lastActivity }
            if score > bestScore || isNewer {
                best = debt
                bestScore = score
            }
        }
        return best
    }

    /// Whether an alert with this bank reference is already on a ledger.
    static func hasEntry(withReference reference: String, in context: ModelContext) -> Bool {
        let entries = (try? context.fetch(FetchDescriptor<DebtEntry>())) ?? []
        return entries.contains { entry in
            guard let raw = entry.rawInput else { return false }
            return BankMessageParser.extractReference(from: raw) == reference
        }
    }

    // MARK: - Internals

    @discardableResult
    private static func insertEntry(amount: Double, kind: DebtEntryKind, date: Date,
                                    account: Account?, note: String?, rawInput: String?,
                                    on debt: Debt, in context: ModelContext) -> DebtEntry {
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = DebtEntry(amount: amount, kind: kind, date: date, account: account,
                              note: trimmedNote?.isEmpty == false ? trimmedNote : nil)
        entry.rawInput = rawInput
        context.insert(entry)
        entry.debt = debt
        return entry
    }

    /// Bank alerts carry "Ravi Kumar", never the nickname in "Ravi Kumar (Chintu)".
    private static func rememberRealName(of debt: Debt) {
        if let realName = PersonName(debt.person).realName { remember(realName, on: debt) }
    }

    private static func remember(_ matchKey: String, on debt: Debt) {
        let key = DebtMath.personKey(matchKey)
        guard !key.isEmpty, key != debt.personKey, !debt.matchKeys.contains(key) else { return }
        debt.matchKeys.append(key)
    }

    /// Settled state, reminders, save, and the screens that read balances.
    private static func finishWrite(on debt: Debt, in context: ModelContext) {
        if debt.isSettled {
            if debt.settledAt == nil { debt.settledAt = .now }
            debt.remindAt = nil
        } else {
            debt.settledAt = nil
        }
        context.safeSave()
        DebtReminders.reschedule(for: debt)
        refreshDependents(in: context)
    }

    private static func refreshDependents(in context: ModelContext) {
        WidgetRefresh.refresh(using: context)
    }
}
