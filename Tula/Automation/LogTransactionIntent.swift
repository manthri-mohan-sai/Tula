import AppIntents
import Foundation
import SwiftData

/// Logs a bank or card transaction from its alert text.
///
/// Built for a Shortcuts personal automation on the **Message** trigger,
/// filtered by sender (`HDFCBK`, `ICICIB`) or content ("debited"). The whole
/// shortcut is one action: pass the message text in.
///
/// **Why the app parses rather than Shortcuts.** Keeping format knowledge in
/// Swift means a new bank is an app update with tests behind it, not regex
/// surgery in the Shortcuts editor on a phone. It also keeps deduplication,
/// account matching and categorisation in one place instead of duplicated
/// across one shortcut per bank.
struct LogTransactionIntent: AppIntent {

    static var title: LocalizedStringResource = "Log Bank Transaction"

    static var description = IntentDescription(
        """
        Reads a bank or credit-card alert and logs the spend in Tula. \
        Credits, refunds and reversals are recognised and ignored. Duplicate \
        alerts for the same transaction are detected and skipped.
        """,
        categoryName: "Automation"
    )

    /// Never open the app. An automation firing on every bank SMS that yanked
    /// the user out of what they were doing would be uninstalled within a day.
    static var openAppWhenRun: Bool = false
    static var isDiscoverable: Bool = true

    @Parameter(
        title: "Message",
        description: "The full text of the bank or card alert.",
        requestValueDialog: IntentDialog("Paste the transaction message")
    )
    var message: String

    static var parameterSummary: some ParameterSummary {
        Summary("Log transaction from \(\.$message)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let outcome = TransactionLogger.log(message: message)
        // `IntentDialog` is ExpressibleByStringLiteral, so the bare
        // `IntentDialog("...")` form only accepts a literal. `spoken` is a
        // computed String, which needs the explicit initialiser.
        return .result(
            value: outcome.shortcutValue,
            dialog: IntentDialog(stringLiteral: outcome.spoken)
        )
    }
}

// MARK: - Logger

/// The work behind `LogTransactionIntent`, factored out so it is testable
/// without invoking the intent machinery.
@MainActor
enum TransactionLogger {

    enum Outcome {
        case logged(amount: Double, merchant: String?, currency: String, needsReview: Bool)
        case skippedCredit(amount: Double, currency: String)
        case skippedDuplicate(reference: String?)
        /// A credit that looks like someone paying back a loan. Not recorded
        /// until the user confirms the notification.
        case pendingRepayment(amount: Double, person: String, currency: String)
        /// A credit that looks like money back for a bill marked as waiting.
        case pendingReimbursement(amount: Double, payer: String, currency: String)
        case unparsed
        case noAccounts

        /// Machine-readable value so a shortcut can branch on the result.
        var shortcutValue: String {
            switch self {
            case .logged(_, _, _, let needsReview): return needsReview ? "logged_review" : "logged"
            case .skippedCredit: return "skipped_credit"
            case .skippedDuplicate: return "skipped_duplicate"
            case .pendingRepayment: return "pending_repayment"
            case .pendingReimbursement: return "pending_reimbursement"
            case .unparsed: return "unparsed"
            case .noAccounts: return "no_accounts"
            }
        }

        /// Whether it is on record, or waiting for a tap in a notification.
        var isLogged: Bool {
            switch self {
            case .logged, .skippedDuplicate, .pendingRepayment, .pendingReimbursement: return true
            case .skippedCredit, .unparsed, .noAccounts: return false
            }
        }

        var spoken: String {
            switch self {
            case .logged(let amount, let merchant, let code, let needsReview):
                let formatted = Currency.format(amount, code: code)
                let base = merchant.map { "Logged \(formatted) at \($0)." }
                    ?? "Logged \(formatted)."
                return needsReview ? base + " Flagged for review." : base
            case .skippedCredit(let amount, let code):
                return "Ignored a credit of \(Currency.format(amount, code: code))."
            case .skippedDuplicate:
                return "Already logged — skipped duplicate."
            case .pendingRepayment(let amount, let person, let code):
                return "\(Currency.format(amount, code: code)) from \(person) — confirm the repayment in Tula's notification."
            case .pendingReimbursement(let amount, let payer, let code):
                return "\(Currency.format(amount, code: code)) came in, maybe from \(payer). Confirm it in Tula's notification."
            case .unparsed:
                return "Couldn't find a transaction in that message."
            case .noAccounts:
                return "Set up an account in Tula first."
            }
        }
    }

    // MARK: Entry

    /// Logs `message` only if it looks like a machine-generated bank alert.
    /// Returns nil for ordinary human input so the caller can fall through to
    /// its normal free-text path.
    ///
    /// The discriminator is deliberately narrow: masked account digits, a
    /// bank reference or a past-tense debit/credit verb. None appears in
    /// anything a person types by hand ("450 swiggy hdfc cc"), and at least
    /// one is present in essentially every bank or card alert.
    ///
    /// Decided on the message's *shape*, not on whether it parsed: an alert
    /// the parser cannot read must still stop here. Falling through to the
    /// free-text interpreter is how an SBI alert with no currency marker got
    /// its account digits logged as the amount.
    static func logIfBankAlert(message: String, now: Date = .now) -> Outcome? {
        guard BankMessageParser.looksLikeBankAlert(message) else { return nil }
        return log(message: message, now: now)
    }

    static func log(message: String, now: Date = .now) -> Outcome {
        guard let transaction = BankMessageParser.parse(message, receivedAt: now) else { return .unparsed }

        // Credits, refunds and reversals are never expenses. An unknown
        // direction is treated the same way: guessing wrong turns a salary
        // credit into a five-figure expense, and a missed spend is far
        // cheaper to fix than a fabricated one.
        guard transaction.isLoggableExpense else {
            if transaction.direction == .credit,
               let outcome = proposeReimbursement(for: transaction, message: message, now: now)
                ?? proposeRepayment(for: transaction, message: message, now: now) {
                return outcome
            }
            return .skippedCredit(
                amount: transaction.amount,
                currency: transaction.currencyCode ?? primaryCurrency
            )
        }

        guard let context = try? sharedAutomationContext() else { return .unparsed }

        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let active = accounts.filter { !$0.isArchived }
        guard !active.isEmpty else { return .noAccounts }

        if isDuplicate(transaction, in: context, now: now) {
            return .skippedDuplicate(reference: transaction.reference)
        }

        let match = AccountMatcher.match(
            accounts: accounts, last4: transaction.accountLast4, hint: message
        )
        guard let account = match.account ?? fallbackAccount(from: active) else {
            return .noAccounts
        }

        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let merchantRules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        let category = resolveCategory(
            merchant: transaction.merchant,
            message: message,
            categories: categories,
            rules: merchantRules
        )

        // The amount is only ever taken from an anchored figure (currency
        // marker, transaction verb or "amount" label), so it is reliable. What can be wrong is *attribution* — which account,
        // which category. Leaving the category off when it is uncertain puts
        // the expense straight into the app's existing review banner rather
        // than burying a bad classification in the totals.
        let needsReview = category == nil || !match.isConfident

        let expense = Expense(
            amount: transaction.amount,
            date: transaction.date ?? now,
            merchant: transaction.merchant,
            note: nil,
            source: .automation,
            category: category,
            account: account
        )
        // Full alert retained: it is the audit trail, and it carries the
        // reference that deduplication depends on.
        expense.rawInput = message

        ExpenseWriter.commit(
            built: [expense],
            in: context,
            options: ExpenseWriter.Options(postSavedNotification: false)
        )

        // Ask now, while the user still remembers what it was. A payment to
        // someone with an open ledger asks about that instead.
        if category == nil {
            if let link = debtLink(forPayee: transaction.merchant, in: context) {
                DebtNotifications.proposeDebitLink(expense: expense, debt: link.debt, kind: link.kind)
            } else {
                ReviewNotifications.prompt(for: expense, categories: categories)
            }
        }

        return .logged(
            amount: transaction.amount,
            merchant: transaction.merchant,
            currency: transaction.currencyCode ?? account.currencyCode,
            needsReview: needsReview
        )
    }

    // MARK: Lend & borrow

    /// A credit from someone who owes the user money becomes a proposal,
    /// never an entry: alert names are matched fuzzily, so the user confirms.
    /// A credit that looks like money coming back for a bill marked as
    /// waiting: proposed, never recorded without a tap.
    private static func proposeReimbursement(for transaction: BankTransaction,
                                             message: String, now: Date) -> Outcome? {
        guard let context = try? sharedAutomationContext(),
              let expense = ReimbursementMatcher.bestMatch(amount: transaction.amount, counterparty: transaction.counterparty,
                                                           message: message, in: context)
        else { return nil }
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let account = AccountMatcher.match(accounts: accounts, last4: transaction.accountLast4, hint: message).account
        ReimbursementNotifications.proposeReceived(expense, amount: transaction.amount, date: transaction.date ?? now,
                                                   accountID: account?.id ?? expense.account?.id, message: message)
        return .pendingReimbursement(
            amount: transaction.amount,
            payer: expense.reimbursePayer ?? "a bill you're waiting on",
            currency: transaction.currencyCode ?? account?.currencyCode ?? primaryCurrency
        )
    }

    private static func proposeRepayment(for transaction: BankTransaction,
                                         message: String, now: Date) -> Outcome? {
        guard let payer = transaction.counterparty,
              let context = try? sharedAutomationContext(),
              let debt = DebtLedger.bestOpenMatch(for: payer, direction: .lent, in: context)
        else { return nil }

        if let reference = transaction.reference,
           DebtLedger.hasEntry(withReference: reference, in: context) {
            return .skippedDuplicate(reference: reference)
        }

        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let account = AccountMatcher.match(
            accounts: accounts, last4: transaction.accountLast4, hint: message
        ).account
        DebtNotifications.proposeRepayment(
            on: debt, amount: transaction.amount, date: transaction.date ?? now,
            accountID: account?.id, payer: payer, message: message
        )
        return .pendingRepayment(
            amount: transaction.amount,
            person: debt.person,
            currency: transaction.currencyCode ?? account?.currencyCode ?? primaryCurrency
        )
    }

    /// An open ledger the payee of a debit matches: one the user owes
    /// (likely a repayment), else one they've lent on (likely lending more).
    private static func debtLink(forPayee payee: String?,
                                 in context: ModelContext) -> (debt: Debt, kind: DebtEntryKind)? {
        guard let payee else { return nil }
        if let owed = DebtLedger.bestOpenMatch(for: payee, direction: .borrowed, in: context) {
            return (owed, .repayment)
        }
        if DebtLedger.canAddPrincipal,
           let lent = DebtLedger.bestOpenMatch(for: payee, direction: .lent, in: context) {
            return (lent, .principal)
        }
        return nil
    }

    // MARK: Duplicates

    /// Window for duplicate detection.
    ///
    /// Long enough to catch the issuing bank and the card network sending the
    /// same purchase minutes apart; short enough that two genuine ₹120 coffees
    /// on the same card in one afternoon are not collapsed into one.
    private static let duplicateWindow: TimeInterval = 30 * 60
    private static let referenceLookback: TimeInterval = 7 * 24 * 60 * 60

    /// Two tests, strongest first.
    ///
    /// A bank reference is definitive: identical reference means identical
    /// transaction, whatever else differs. Without one, an exact amount match
    /// on the same account inside the window is the best available proxy.
    private static func isDuplicate(
        _ transaction: BankTransaction,
        in context: ModelContext,
        now: Date
    ) -> Bool {
        if let reference = transaction.reference {
            let recent = fetchRecentlyWritten(within: referenceLookback, in: context, now: now)
            let seen = recent.contains { expense in
                // Only alerts this intent created carry a bank reference.
                // Without this guard, a manual note containing a 12-digit
                // number could falsely suppress a real transaction.
                guard expense.source == .automation else { return false }
                guard let raw = expense.rawInput else { return false }
                guard let existing = BankMessageParser.extractReference(from: raw) else {
                    return false
                }
                return existing == reference
            }
            if seen { return true }
        }

        let recent = fetchRecentlyWritten(within: duplicateWindow, in: context, now: now)
        return recent.contains { isSameTransaction(transaction, as: $0) }
    }

    /// Whether `expense` looks like the row `transaction` would create.
    ///
    /// Split out as a pure comparison so the rules are testable without a
    /// container, and so the reasoning sits in one place rather than inline
    /// in a fetch closure.
    static func isSameTransaction(
        _ transaction: BankTransaction,
        as expense: Expense
    ) -> Bool {
        guard expense.source == .automation else { return false }
        guard abs(expense.amount - transaction.amount) < 0.01 else { return false }

        // Different card is a different transaction, full stop.
        if let last4 = transaction.accountLast4,
           let digits = expense.account?.last4Digits,
           digits.count >= 4 {
            guard digits.suffix(4) == last4 else { return false }
        }

        // When both sides name a merchant and the names disagree, these are
        // two different purchases that happen to cost the same. Only compared
        // when both are present: the issuing bank and the card network often
        // send the same purchase with one of them omitting the payee.
        if let incoming = transaction.merchant?.lowercased(),
           let existing = expense.merchant?.lowercased(),
           incoming != existing {
            return false
        }

        return true
    }

    /// Rows written in the last `window`, by `createdAt`.
    ///
    /// Deliberately not `date`: that is when the *purchase* happened, which an
    /// alert can report as hours or days ago, and searching it with a window
    /// anchored on `now` misses exactly the rows we just wrote.
    private static func fetchRecentlyWritten(
        within window: TimeInterval,
        in context: ModelContext,
        now: Date
    ) -> [Expense] {
        let since = now.addingTimeInterval(-window)
        let descriptor = FetchDescriptor<Expense>(
            predicate: #Predicate { $0.createdAt >= since }
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    // MARK: Category

    /// User-defined merchant rules win over the generic classifier — an
    /// explicit rule is the user telling us the answer.
    private static func resolveCategory(
        merchant: String?,
        message: String,
        categories: [Category],
        rules: [MerchantRule]
    ) -> Category? {
        let active = categories.filter { !$0.isArchived }
        guard !active.isEmpty else { return nil }

        if let merchant {
            let lowered = merchant.lowercased()
            let userRules = rules.filter { $0.isUserDefined }
            if let hit = userRules.first(where: { lowered.contains($0.pattern) })?.category {
                return hit
            }
            if let hit = rules.first(where: { lowered.contains($0.pattern) })?.category {
                return hit
            }
            if let hit = knownBrandCategory(merchant: lowered, in: active) {
                return hit
            }
            if let inferred = CategoryClassifier.classify(merchant, into: active) {
                return inferred
            }
        }
        return CategoryClassifier.classify(message, into: active)
    }

    /// The shipped brand table (`ReceiptMeta.knownMerchantCategories`),
    /// matched on whole words only. Bank merchant fields are short and
    /// truncated, so a loose substring test would let "mar" or "pay" hit
    /// brands it has nothing to do with.
    private static func knownBrandCategory(merchant lowered: String,
                                           in active: [Category]) -> Category? {
        let words = String(lowered.map { $0.isLetter || $0.isNumber ? $0 : " " })
        let padded = " " + words + " "
        guard let name = ReceiptMeta.knownMerchantCategories
            .filter({ $0.key.count >= 4 && padded.contains(" \($0.key) ") })
            .max(by: { $0.key.count < $1.key.count })?
            .value.lowercased()
        else { return nil }
        return active.first { $0.name.lowercased() == name }
            ?? active.first { $0.name.lowercased().contains(name) }
    }

    // MARK: Helpers

    private static var primaryCurrency: String {
        UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
    }

    private static func fallbackAccount(from active: [Account]) -> Account? {
        let stored = UserDefaults.standard.string(forKey: "lastUsedAccountID") ?? ""
        if !stored.isEmpty, let uuid = UUID(uuidString: stored),
           let hit = active.first(where: { $0.id == uuid }) {
            return hit
        }
        return active.first
    }

    private static func sharedAutomationContext() throws -> ModelContext {
        guard let container = RecurringConfirmationHandler.sharedContainer() else {
            throw AutomationError.storeUnavailable
        }
        return ModelContext(container)
    }

    enum AutomationError: Error {
        case storeUnavailable
    }
}
