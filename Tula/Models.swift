import Foundation
import SwiftData

// MARK: - Account

/// A place money lives or originates from. Bank accounts, credit cards, cash,
/// wallets — all share this type, differentiated by `kind`.
///
/// Note on currency: `currencyCode` is stored on each account as a forward-
/// compatibility slot. v1 is single-currency (set globally via @AppStorage)
/// and all accounts inherit that on creation. Per-account currencies become
/// useful in v2 if/when we support multi-currency.
@Model
final class Account {
    /// Kept in history after deletion so sync can send the delete.
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
    var name: String = ""                  // User-visible: "HDFC Bank", "Cash", "ICICI CC"
    var kind: AccountKind = AccountKind.bank
    var currencyCode: String = "INR"
    var iconKey: String = "building.columns"
    var colorHex: String = "#4A90E2"
    var isArchived: Bool = false           // Soft-delete: hidden from pickers, data preserved
    var sortOrder: Int = 0
    var createdAt: Date = Date()

    /// Optional credit limit for credit cards. Nil for other account types.
    /// Used to show "₹X of ₹Y used" on the CC tile if set.
    var creditLimit: Double? = nil

    /// Optional opening balance (mainly for cash accounts where the user wants
    /// to track "I have ₹X in my wallet right now"). Defaults to 0.
    var openingBalance: Double = 0

    /// Optional last 4 digits of the card/account number.
    /// Used by receipt scanning to auto-match payment method.
    var last4Digits: String? = nil

    /// Pro: the account lives in the private vault. Everything on it is
    /// private (hidden while locked, one "Private" total elsewhere).
    var isVault: Bool = false

    /// A `.creditCard` that's really a tab: a club card, a canteen, a shop. See `AccountType`.
    var isPayLater: Bool = false

    @Relationship(deleteRule: .cascade, inverse: \Expense.account)
    var expenses: [Expense] = []

    @Relationship(deleteRule: .cascade, inverse: \Transfer.fromAccount)
    var outgoingTransfers: [Transfer] = []

    @Relationship(deleteRule: .cascade, inverse: \Transfer.toAccount)
    var incomingTransfers: [Transfer] = []

    @Relationship(deleteRule: .cascade, inverse: \BalanceAdjustment.account)
    var adjustments: [BalanceAdjustment] = []

    /// Money lent, borrowed or repaid through this account. Nullify, not
    /// cascade: deleting an account must not change what a person owes.
    @Relationship(deleteRule: .nullify, inverse: \DebtEntry.account)
    var debtEntries: [DebtEntry] = []

    init(name: String, kind: AccountKind, currencyCode: String = "INR",
         iconKey: String = "building.columns", colorHex: String = "#4A90E2",
         openingBalance: Double = 0, creditLimit: Double? = nil, sortOrder: Int = 0) {
        self.name = name
        self.kind = kind
        self.currencyCode = currencyCode
        self.iconKey = iconKey
        self.colorHex = colorHex
        self.openingBalance = openingBalance
        self.creditLimit = creditLimit
        self.sortOrder = sortOrder
    }

    /// Derived balance — different semantics by account kind:
    /// - **Credit card**: outstanding amount (what you owe). Positive = owed.
    ///                    Sum of expenses on this card minus payments received,
    ///                    plus money lent from it, minus money received into it.
    /// - **Bank/Cash/Wallet**: opening balance + incoming transfers
    ///                          - outgoing transfers - expenses paid from here
    ///                          ± money lent, borrowed and repaid through it.
    ///                          A spending-flow view, not a true bank balance
    ///                          (since we don't track income in v1).
    var derivedBalance: Double {
        derivedBalance(expenseTotal: expenses.reduce(0) { $0 + $1.amount } - refundsReceived)
    }

    /// Money that came back into this account for bills (refunds, reimbursements).
    var refundsReceived: Double {
        guard let context = modelContext else { return 0 }
        let accountID: UUID? = id
        let descriptor = FetchDescriptor<Expense>(predicate: #Predicate { $0.reimbursedToAccountID == accountID })
        return ((try? context.fetch(descriptor)) ?? []).reduce(0) { $0 + ($1.refundInflow?.amount ?? 0) }
    }

    /// The balance rule with the expense total supplied, so screens can
    /// take it from the spending index instead of walking `expenses`.
    func derivedBalance(expenseTotal: Double) -> Double {
        let outgoing = outgoingTransfers.reduce(0) { $0 + $1.amount }
        let incoming = incomingTransfers.reduce(0) { $0 + $1.amount }
        let adjustmentTotal = adjustments.reduce(0) { $0 + $1.delta }
        let debtFlow = debtEntries.reduce(0) { $0 + $1.accountFlow }

        switch kind {
        case .creditCard:
            return expenseTotal - incoming + adjustmentTotal - debtFlow
        case .bank, .cash, .wallet:
            return openingBalance + incoming - outgoing - expenseTotal + adjustmentTotal + debtFlow
        }
    }
}

enum AccountKind: String, Codable, CaseIterable {
    case bank
    case creditCard
    case cash
    case wallet

    var displayName: String {
        switch self {
        case .bank: return "Bank"
        case .creditCard: return "Credit Card"
        case .cash: return "Cash"
        case .wallet: return "Wallet"
        }
    }

    var defaultIcon: String {
        switch self {
        case .bank: return "building.columns"
        case .creditCard: return "creditcard"
        case .cash: return "banknote"
        case .wallet: return "wallet.pass"
        }
    }
}

// MARK: - Category

@Model
final class Category {
    /// Kept in history after deletion so sync can send the delete.
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
    var name: String = ""
    var iconKey: String = "questionmark.circle"
    var colorHex: String = "#888888"
    var isArchived: Bool = false
    var sortOrder: Int = 0
    var createdAt: Date = Date()

    /// Pro: every expense in this category is private, current and future.
    var isPrivate: Bool = false

    /// The person's own subcategories, after the fixed ones (`Subcategories`).
    var customSubcategories: [String] = []
    /// Subcategories taken away: their own deleted, or a fixed one hidden.
    var removedSubcategories: [String] = []

    @Relationship(deleteRule: .nullify, inverse: \Expense.category)
    var expenses: [Expense] = []

    init(name: String, iconKey: String, colorHex: String, sortOrder: Int = 0) {
        self.name = name
        self.iconKey = iconKey
        self.colorHex = colorHex
        self.sortOrder = sortOrder
    }
}

extension Category {
    /// The subcategories items can go under, fixed ones first.
    var subcategoryNames: [String] {
        Subcategories.effective(categoryName: name, custom: customSubcategories, removed: removedSubcategories)
    }
}

// MARK: - Expense

/// A consumption event. Reduces net worth. Counted in "spent this month".
@Model
final class Expense {
    /// Kept in history after deletion so sync can send the delete.
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
    var amount: Double = 0
    var date: Date = Date()
    var merchant: String? = nil
    var note: String? = nil
    var createdAt: Date = Date()

    /// The original text the user typed/dictated, if entered via NLP.
    /// Stored for two reasons: (1) re-parsing if NLP improves later,
    /// (2) debugging weird categorizations.
    var rawInput: String? = nil

    var source: ExpenseSource = ExpenseSource.manual

    /// Which reader the amount came from, what supported it, and whether the person changed it ("document.total.changed").
    /// Only for text from the share sheet. Stays on this phone.
    var amountSource: String? = nil

    /// Tax amount included in or added to this expense. Nil when not applicable.
    var tax: Double? = nil

    /// Discount amount subtracted from this expense. Nil when not applicable.
    var discount: Double? = nil

    /// Pro: marked private by the user. Category, merchant-rule and vault
    /// privacy also apply; `PrivacyScope.isPrivate(_:)` is the decision.
    var isPrivate: Bool = false

    /// When the user accepted this from the review queue without picking a
    /// category. Nil means nobody has looked at it yet. Kept separate from
    /// `category` so "left uncategorised on purpose" and "never reviewed"
    /// stay distinguishable — rules learned later can still backfill both.
    var reviewedAt: Date? = nil

    /// Optional receipt photo attached to this expense. JPEG-compressed
    /// to ~200KB before storage (1600px max dimension, quality 0.7) —
    /// see `ReceiptStorage.compress(_:)`. Nil for the majority of
    /// expenses (typed entries don't have receipts).
    ///
    /// **`.externalStorage` attribute** tells SwiftData to keep this
    /// blob outside the main SQLite store. Fetches of Expense don't load
    /// the image into memory; only when explicitly accessed. This is
    /// SwiftData's "have your cake and eat it" answer to the "store
    /// big blobs alongside small models" problem — backups + CloudKit
    /// sync capture it automatically, but everyday fetches stay fast.
    @Attribute(.externalStorage)
    var receiptImageData: Data? = nil

    /// Mirrors `receiptImageData != nil`, so lists and filters can tell a bill has a photo without loading it
    /// from external storage. Always written through `setReceipt(_:)`; old stores are backfilled at launch
    /// (`ExpenseDerivedFields`).
    var hasReceipt: Bool = false

    /// This bill's place in its EMI plan (1-based), saved when the installment is created so rows don't count
    /// the plan's other expenses to label it. Nil for anything that isn't an EMI installment, and for old rows
    /// until the launch backfill reaches them (`emiLabel` then works it out).
    var emiInstallment: Int? = nil

    var category: Category?
    var account: Account?

    /// Individual purchased items ("apples", "tomatoes", "ginger garlic paste").
    /// Populated by the parser for multi-item entries; empty for simple ones.
    /// Cascade-deletes with the expense.
    @Relationship(deleteRule: .cascade, inverse: \LineItem.expense)
    var items: [LineItem] = []

    /// If this expense was generated by a recurring rule, link back to it.
    var recurringRule: RecurringRule?

    /// Money coming back for this bill: `ReimburseKind` raw value, nil when none.
    var reimburseKind: String? = nil
    /// Who pays it back ("Agridence", "Amazon").
    var reimbursePayer: String? = nil
    /// Expected back; nil means the whole amount.
    var reimburseExpected: Double? = nil
    /// What came back, once it did.
    var reimbursedAmount: Double? = nil
    var reimbursedAt: Date? = nil
    /// The account the money came into. A plain id, not a relationship, so
    /// accounts don't carry an inverse list of refunds.
    var reimbursedToAccountID: UUID? = nil

    /// "EMI 2/3" when this expense is one installment of an EMI plan, else nil.
    /// Index = this installment's position by date among the plan's expenses.
    var emiLabel: String? {
        guard let rule = recurringRule else { return nil }
        let total = rule.emiInstallmentTotal
        guard total > 0 else { return nil }
        return RecurringRule.emiLabel(index: emiInstallment ?? computedEMIInstallment(in: rule), total: total)
    }

    /// The installment number by date among the plan's expenses: what `emiInstallment` stores.
    func computedEMIInstallment(in rule: RecurringRule) -> Int {
        rule.generatedExpenses.filter { $0.date <= date }.count
    }

    /// Sets or clears the receipt photo and keeps `hasReceipt` in step.
    func setReceipt(_ data: Data?) {
        receiptImageData = data
        hasReceipt = data != nil
    }

    init(amount: Double, date: Date = .now, merchant: String? = nil,
         note: String? = nil, source: ExpenseSource = .manual,
         category: Category? = nil, account: Account? = nil) {
        self.amount = amount
        self.date = date
        self.merchant = merchant
        self.note = note
        self.source = source
        self.category = category
        self.account = account
    }
}

// MARK: - Deliveries

/// Someone who brings something on a schedule and is paid later: the milkman,
/// the newspaper, water cans, house help. Deliveries tick themselves on
/// scheduled days; `marks` holds the days that differ (0 = skipped, 2 = extra).
/// Nothing is spending until the person settles up, which logs one expense.
/// Android's `Supplier` follows the same rules (`DeliveryLedger`).
@Model
final class Supplier {
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
    var name: String = ""
    /// What comes, e.g. "Milk · 1 L".
    var item: String = ""
    /// Per delivery, or per month when `billing` is monthly.
    var price: Double = 0
    /// `SupplierBilling` raw value.
    var billing: String = SupplierBilling.perDelivery.rawValue
    /// Delivery days: bit 0 = Sunday … bit 6 = Saturday. 127 = every day.
    var weekdaysMask: Int = 127
    var startDate: Date = Date()
    var isPaused: Bool = false
    var categoryID: UUID? = nil
    /// Within `categoryID`; settling logs one item with it so it counts in subcategory stats.
    var subcategory: String? = nil
    var accountID: UUID? = nil
    /// `DayKey` → quantity on days that differ from the usual one.
    var marks: [String: Int] = [:]
    /// `DayKey` → price from that day on (a price rise).
    var priceChanges: [String: Double] = [:]
    /// The last day already paid for, nil before the first settlement.
    var settledThrough: Date? = nil
    /// SF Symbol picked for it, by its plain name (drawn filled); nil uses its category's.
    /// Android maps the same names to its own icons (IconCatalog).
    var iconKey: String? = nil
    /// Colour picked for its icon ("#RRGGBB"); nil uses its category's.
    var colorHex: String? = nil
    /// `SupplierKind` raw value: a delivery (milk) or a service (house help).
    var kind: String = SupplierKind.delivery.rawValue
    /// `SupplierTiming` raw value: when it usually comes.
    var timing: String = SupplierTiming.varies.rawValue
    /// Minutes from midnight, when `timing` is fixed.
    var fixedTime: Int? = nil
    /// Minutes from midnight, when `timing` is a window.
    var windowStart: Int? = nil
    var windowEnd: Int? = nil
    /// Ask "did it come?" after the time or window (never for "varies").
    var checkInEnabled: Bool = true
    /// Monthly pay: leaves a month before any cut; nil counts every leave.
    var allowedLeaves: Int? = nil
    /// Monthly pay: cut for each leave over `allowedLeaves`; nil only counts them.
    var leaveDeduction: Double? = nil
    /// `DayKey` → when that day was marked (came, didn't, present, leave).
    var markTimes: [String: Date] = [:]
    /// Paid from a Pay Later account: the `DayKey` from which each day marked as came is an
    /// expense there. Nil settles up instead.
    var loggedFrom: String? = nil
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(name: String, item: String = "", price: Double, billing: SupplierBilling = .perDelivery) {
        self.name = name
        self.item = item
        self.price = price
        self.billing = billing.rawValue
    }
}

nonisolated enum SupplierBilling: String, CaseIterable, Sendable {
    /// Paid for each delivery (milk, newspaper, water cans).
    case perDelivery
    /// A fixed amount a month (house help, a monthly tiffin).
    case monthly
}

nonisolated enum SupplierKind: String, CaseIterable, Sendable {
    /// Something brought to the door: milk, water cans, the newspaper.
    case delivery
    /// Someone who comes to work: house help, a cook, a driver.
    case service
}

nonisolated enum SupplierTiming: String, CaseIterable, Sendable {
    case fixed
    case window
    case varies
}

// MARK: - Renewals

/// Something that runs out and gets renewed: a policy, a warranty, a document
/// or a membership. Tula reminds before `endDate`; renewing moves it on, and
/// "not renewing" (`closedAt`) stops the reminders. Android's `Renewal` and
/// `RenewalRules` follow the same rules (Renewals.swift).
@Model
final class Renewal {
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
    /// `RenewalKind` raw value.
    var kind: String = RenewalKind.insurance.rawValue
    var title: String = ""
    var provider: String? = nil
    /// `InsuranceCover` raw value; insurance only.
    var cover: String? = nil
    var endDate: Date = Date()
    /// The last premium or price paid.
    var amount: Double? = nil
    /// The expense it came from, for the bill.
    var expenseID: UUID? = nil
    var note: String? = nil
    var closedAt: Date? = nil
    /// The person's own type when `kind` is other, e.g. "Domain".
    var typeName: String? = nil
    /// Days before the end date to remind on, as chosen in the form. Nil means never chosen:
    /// the type's own rule applies. Empty means no reminders.
    var reminderOffsets: [Int]? = nil
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(kind: RenewalKind, title: String, endDate: Date) {
        self.kind = kind.rawValue
        self.title = title
        self.endDate = endDate
    }
}

nonisolated enum RenewalKind: String, CaseIterable, Sendable {
    case insurance, warranty, document, membership, other

    var label: String {
        switch self {
        case .insurance: "Insurance"
        case .warranty: "Warranty"
        case .document: "Document"
        case .membership: "Membership"
        case .other: "Other"
        }
    }
}

/// The kind of insurance, which decides the reminder days.
nonisolated enum InsuranceCover: String, CaseIterable, Sendable {
    case vehicle, health, life, other

    var label: String {
        switch self {
        case .vehicle: "Vehicle"
        case .health: "Health"
        case .life: "Life"
        case .other: "Other"
        }
    }
}

// MARK: - Reimbursement

/// Who pays a bill back. A friend paying you back is Lend & borrow, not this.
nonisolated enum ReimburseKind: String, CaseIterable, Sendable {
    case work, refund

    var label: String {
        switch self {
        case .work: "Work"
        case .refund: "Refund"
        }
    }
}

/// How much of a bill counts as spending once money is coming back. In paise,
/// so iOS and Android round the same way. Android's `Reimbursement` matches.
nonisolated enum Reimbursement {
    /// What's left out of spending: only what actually came back, never more
    /// than the bill. A claim still waiting counts in full: it may be paid
    /// late, in part (a yearly allowance) or not at all.
    static func excluded(amount: Double, kind: String?, expected: Double?, received: Double?, receivedAt: Date?) -> Double {
        guard kind != nil, receivedAt != nil else { return 0 }
        return Double(min(paise(amount), max(0, paise(received ?? 0)))) / 100
    }

    static func spend(amount: Double, kind: String?, expected: Double?, received: Double?, receivedAt: Date?) -> Double {
        Double(paise(amount) - paise(excluded(amount: amount, kind: kind, expected: expected, received: received, receivedAt: receivedAt))) / 100
    }

    private static func paise(_ value: Double) -> Int64 { Int64((value * 100).rounded()) }
}

extension Expense {
    var reimbursement: ReimburseKind? { reimburseKind.flatMap(ReimburseKind.init) }
    /// Marked as coming back, and it hasn't yet.
    var isAwaitingReimbursement: Bool { reimburseKind != nil && reimbursedAt == nil }
    var reimburseExpectedAmount: Double { reimburseExpected ?? amount }
    /// The part that counts as spending.
    var spendAmount: Double {
        Reimbursement.spend(amount: amount, kind: reimburseKind, expected: reimburseExpected,
                            received: reimbursedAmount, receivedAt: reimbursedAt)
    }
    /// Money that came back into an account (may exceed the bill, as with cashback).
    var refundInflow: (accountID: UUID, amount: Double)? {
        guard reimburseKind != nil, reimbursedAt != nil, let id = reimbursedToAccountID,
              let amount = reimbursedAmount, amount > 0 else { return nil }
        return (id, amount)
    }

    func markAwaiting(_ kind: ReimburseKind, payer: String?, expected: Double?) {
        reimburseKind = kind.rawValue
        reimbursePayer = Self.cleanPayer(payer)
        reimburseExpected = expected.flatMap { abs($0 - amount) < 0.005 ? nil : $0 }
        reimbursedAmount = nil
        reimbursedAt = nil
        reimbursedToAccountID = nil
    }

    func markReceived(_ amount: Double, on date: Date, into accountID: UUID?, kind: ReimburseKind? = nil, payer: String? = nil) {
        if reimburseKind == nil { reimburseKind = (kind ?? .refund).rawValue }
        if let payer { reimbursePayer = Self.cleanPayer(payer) }
        reimbursedAmount = amount
        reimbursedAt = date
        reimbursedToAccountID = accountID
    }

    private static func cleanPayer(_ payer: String?) -> String? {
        let trimmed = payer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : String(trimmed.prefix(TextLimits.name))
    }

    /// Not coming back after all: the whole bill is spending again.
    func clearReimbursement() {
        reimburseKind = nil
        reimbursePayer = nil
        reimburseExpected = nil
        reimbursedAmount = nil
        reimbursedAt = nil
        reimbursedToAccountID = nil
    }
}

// MARK: - Review

/// When an uncategorised expense still asks for attention.
///
/// The queue is a convenience, not a gate: every expense already counts in
/// totals. Anything nobody touches within `window` is treated as accepted,
/// so the queue can never grow into a backlog.
nonisolated enum ExpenseReviewPolicy {
    static let window: TimeInterval = 7 * 24 * 60 * 60

    static func needsReview(hasCategory: Bool, reviewedAt: Date?, createdAt: Date,
                            now: Date = .now) -> Bool {
        guard !hasCategory, reviewedAt == nil else { return false }
        return now.timeIntervalSince(createdAt) < window
    }
}

extension Expense {
    var needsReview: Bool {
        ExpenseReviewPolicy.needsReview(hasCategory: category != nil,
                                        reviewedAt: reviewedAt, createdAt: createdAt)
    }
}

/// A saved expense whose category AI may still work out. Saved together with the expense and kept until it is answered,
/// refused or a week old, so closing Tula or losing the network loses nothing. Its own record, never synced or backed
/// up: written on the expense, each retry would look like an edit and could overwrite a real one from another phone.
@Model
final class EnrichmentTask {
    /// The same on every retry (`TulaAIRequest.requestId`).
    var id: UUID = UUID()
    var expenseID: UUID = UUID()
    /// What the expense looked like when asked about (`Expense.enrichmentStamp`).
    var stamp: String = ""
    /// The recogniser's other transcripts.
    var alsoHeard: [String] = []
    var attempts: Int = 0
    var nextTry: Date = Date()
    /// Answered: the item `suggestedFor` was probably this word. Kept until the person says yes or no.
    var suggestion: String? = nil
    var suggestedFor: String? = nil
    var suggestedCategoryID: UUID? = nil
    var createdAt: Date = Date()

    init(expenseID: UUID, stamp: String, alsoHeard: [String], now: Date) {
        self.expenseID = expenseID
        self.stamp = stamp
        self.alsoHeard = alsoHeard
        nextTry = now
        createdAt = now
    }
}

/// A single purchased item within an expense. Kept lightweight — a name and an
/// optional per-item price (voice/quick-log items usually have no price; only
/// receipts do). Belongs to exactly one `Expense`.
@Model
final class LineItem {
    var id: UUID = UUID()
    var name: String = ""
    /// Per-item price when known (receipts); nil for free-text items. The
    /// line total: `quantity` units together.
    var price: Double? = nil
    /// How many of the item were bought (1 unless a receipt or the user says more).
    var quantity: Int = 1
    /// The item's own category when it isn't the expense's (face wash on a
    /// grocery bill); nil means the expense's.
    var categoryID: UUID? = nil
    /// One of `ItemTaxonomy`'s subcategories of the item's category; nil when unsorted.
    var subcategory: String? = nil
    var createdAt: Date = Date()

    /// Owning expense (inverse of `Expense.items`).
    var expense: Expense?

    init(name: String, price: Double? = nil, quantity: Int = 1) {
        self.name = name
        self.price = price
        self.quantity = max(quantity, 1)
    }
}

extension LineItem {
    /// Items for one expense, `createdAt` a millisecond apart so `Expense.orderedItems`
    /// keeps the order they were entered in.
    static func sequence(_ entries: [(name: String, price: Double?, quantity: Int)], from start: Date = .now) -> [LineItem] {
        entries.enumerated().map { index, entry in
            let item = LineItem(name: entry.name, price: entry.price, quantity: entry.quantity)
            item.createdAt = start.addingTimeInterval(Double(index) / 1000)
            return item
        }
    }
}

extension Account {
    /// The account that already holds this card: same last 4 digits and the
    /// same kind (credit card, or bank for a debit card), archived ones
    /// included, so one card can't become two accounts. `excluding` is the
    /// account being edited.
    static func holdingCard(last4: String?, kind: AccountKind, in accounts: [Account], excluding id: UUID? = nil) -> Account? {
        guard kind == .bank || kind == .creditCard,
              let digits = last4?.trimmingCharacters(in: .whitespaces), digits.count == 4 else { return nil }
        return accounts.first { $0.id != id && $0.kind == kind && $0.last4Digits == digits }
    }

    /// How to name this account when saying a card is already added. A vault
    /// account is never named, since the vault may be locked.
    var cardLabel: String {
        let digits = last4Digits ?? ""
        return isVault ? "A card ending \(digits)" : "\(name) •• \(digits)"
    }
}

extension Expense {
    /// Items in entry order. SwiftData doesn't keep a to-many relationship's order.
    var orderedItems: [LineItem] {
        items.sorted { ($0.createdAt, $0.name) < ($1.createdAt, $1.name) }
    }
}

enum ExpenseSource: String, Codable {
    case manual       // Typed into the form
    case nlp          // Parsed from natural language (rule-based parser)
    case smartParsed  // Parsed by on-device Foundation Models (voice flow)
    case siri         // Via Siri shortcut
    case widget       // Quick-add from widget
    case recurring    // Auto-created by a RecurringRule
    case imported     // Imported from a file
    case automation   // Parsed from a bank/card alert via Shortcuts
    case watch        // Quick-logged from the Apple Watch app
    /// Retired "Pay through Tula" flow. Kept so rows saved by test builds still decode.
    case upiPay
}

// MARK: - Transfer

/// Money moving between the user's own accounts. NOT counted as a spend.
/// Examples: ATM withdrawal (Bank → Cash), credit card bill payment
/// (Bank → CC), bank-to-bank transfer.
@Model
final class Transfer {
    /// Kept in history after deletion so sync can send the delete.
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
    var amount: Double = 0
    var date: Date = Date()
    var note: String? = nil
    var createdAt: Date = Date()

    /// Distinguishes a card bill payment from a generic transfer so the UI
    /// can surface it on the CC's history.
    var kind: TransferKind = TransferKind.generic

    var fromAccount: Account?
    var toAccount: Account?

    var recurringRule: RecurringRule?

    init(amount: Double, fromAccount: Account?, toAccount: Account?,
         date: Date = .now, kind: TransferKind = .generic, note: String? = nil) {
        self.amount = amount
        self.fromAccount = fromAccount
        self.toAccount = toAccount
        self.date = date
        self.kind = kind
        self.note = note
    }
}

enum TransferKind: String, Codable {
    case generic
    case cardBillPayment   // Bank → Credit Card
    case withdrawal        // Bank → Cash (ATM, etc.)
    case deposit           // Cash → Bank
    case topUp             // External → Wallet/Cash (cashback, rewards, refund)
}

// MARK: - Lend & Borrow

/// Which way a ledger runs, from the user's side.
enum DebtDirection: String, Codable, CaseIterable {
    /// The user gave money; the person owes the user.
    case lent
    /// The user received money; the user owes the person.
    case borrowed
}

enum DebtEntryKind: String, Codable {
    /// Money changing hands that creates or grows the debt.
    case principal
    /// Money coming back against it.
    case repayment
    /// The rest is forgiven (lent) or waived (borrowed). No money moves.
    case writeOff
}

/// Everything the user and one person owe each other in one direction: a
/// running ledger, not one loan. People think "Gopi owes me ₹2,500 in all",
/// so lending again adds to the same ledger, and a repayment simply reduces
/// it — no picking which loan it pays off.
///
/// Lending is not spending. Entries move money in and out of accounts
/// (`DebtEntry.accountFlow`) but never touch spend totals or budgets.
@Model
final class Debt {
    /// Kept in history after deletion so sync can send the delete.
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
    /// As the user wrote it — "Kaavuri Gopi".
    var person: String = ""
    /// `DebtMath.personKey(person)`: one ledger per person and direction.
    var personKey: String = ""
    var direction: DebtDirection = DebtDirection.lent
    var note: String? = nil
    var createdAt: Date = Date()
    /// When the outstanding amount last reached zero; nil while open.
    var settledAt: Date? = nil
    /// Optional nudge to follow up. Approximate by design — see `DebtReminders`.
    var remindAt: Date? = nil
    /// Payee strings from bank alerts known to be this person ("MADHUPADA
    /// SATYANARAYANA", "satyanarayana m"). Repayment alerts are matched against
    /// these as well as `person`.
    var matchKeys: [String] = []

    @Relationship(deleteRule: .cascade, inverse: \DebtEntry.debt)
    var entries: [DebtEntry] = []

    init(person: String, direction: DebtDirection) {
        self.person = person
        self.personKey = DebtMath.personKey(person)
        self.direction = direction
    }

    var outstanding: Double {
        DebtMath.outstanding(entries.map { ($0.kind, $0.amount) })
    }

    var isSettled: Bool { outstanding < DebtMath.epsilon }

    var lastActivity: Date {
        entries.map(\.date).max() ?? createdAt
    }

    /// Whether any money moved through a vault account. Such ledgers stay
    /// out of the main People screen, like vault spending stays out of lists.
    var touchesVault: Bool {
        entries.contains { $0.account?.isVault == true }
    }
}

/// One movement on a ledger.
@Model
final class DebtEntry {
    var id: UUID = UUID()
    var amount: Double = 0
    var date: Date = Date()
    var kind: DebtEntryKind = DebtEntryKind.principal
    var note: String? = nil
    var createdAt: Date = Date()
    /// The bank alert this came from, when it did. Audit trail, and carries
    /// the reference that stops the same alert being recorded twice.
    var rawInput: String? = nil

    var debt: Debt?
    /// Where the money went from or came into. Nil for write-offs, and for
    /// entries whose account was deleted.
    var account: Account?

    init(amount: Double, kind: DebtEntryKind, date: Date = .now,
         account: Account? = nil, note: String? = nil) {
        self.amount = amount
        self.kind = kind
        self.date = date
        self.account = account
        self.note = note
    }

    /// Signed money into `account`: positive in, negative out, zero for
    /// write-offs or entries without an account.
    var accountFlow: Double {
        guard account != nil, let direction = debt?.direction else { return 0 }
        return DebtMath.accountFlow(direction: direction, kind: kind, amount: amount)
    }
}

/// The ledger arithmetic, on plain values so it is testable without a store.
nonisolated enum DebtMath {
    /// Below this, an amount is zero. Keeps ₹0.004 of float residue from
    /// leaving a ledger open forever.
    static let epsilon = 0.005

    static func outstanding(_ entries: [(kind: DebtEntryKind, amount: Double)]) -> Double {
        let total = entries.reduce(0.0) { sum, entry in
            switch entry.kind {
            case .principal: return sum + entry.amount
            case .repayment, .writeOff: return sum - entry.amount
            }
        }
        return max(0, total)
    }

    /// Lent principal and repaying what you borrowed take money out; the
    /// other two bring it in. Write-offs move nothing.
    static func accountFlow(direction: DebtDirection, kind: DebtEntryKind, amount: Double) -> Double {
        switch (direction, kind) {
        case (_, .writeOff): return 0
        case (.lent, .principal), (.borrowed, .repayment): return -amount
        case (.lent, .repayment), (.borrowed, .principal): return amount
        }
    }

    private static let honorifics: Set<String> = [
        "mr", "mrs", "ms", "miss", "dr", "sri", "shri", "smt", "kum", "master",
    ]

    /// Lowercased name with punctuation, honorifics and extra spaces removed:
    /// "Mr. Kaavuri  Gopi" → "kaavuri gopi".
    static func personKey(_ name: String) -> String {
        tokens(name).joined(separator: " ")
    }

    static func tokens(_ name: String) -> [String] {
        name.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !honorifics.contains($0) }
    }

    /// How well a payee name from a bank alert matches a known person, 0…1.
    ///
    /// Alerts spell the same person differently — "MADHUPADA SATYANARAYANA" on
    /// a debit, "satyanarayana.m@ybl" on a credit — so exact matching misses
    /// most real repayments. Shared name parts of four or more letters count;
    /// short parts ("M", "Sri") are too common to mean anything. The result
    /// only ever proposes a match: the user confirms every one.
    static func matchScore(_ payee: String, _ known: String) -> Double {
        let a = tokens(payee), b = tokens(known)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        let strongA = Set(a.filter { $0.count >= 4 })
        let strongB = Set(b.filter { $0.count >= 4 })
        let shared = strongA.intersection(strongB)
        guard !shared.isEmpty else { return 0 }
        return Double(shared.count) / Double(max(strongA.count, strongB.count)) * 0.9
    }

    /// Minimum `matchScore` worth asking the user about.
    static let matchThreshold = 0.4
}

// MARK: - Balance Adjustment

/// A manual correction that re-anchors an account's balance to the real
/// value the user's bank/card shows. It is NOT spending — never counted in
/// "Spent this month", budgets, or the expense list. Auditable: each
/// reconcile is its own record, shown in the account's history and
/// individually deletable.
@Model
final class BalanceAdjustment {
    /// Kept in history after deletion so sync can send the delete.
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

    /// Signed correction applied to the account balance: target − previous.
    /// Positive raised the balance, negative lowered it.
    var delta: Double = 0

    /// The balance the user reconciled TO, snapshotted so history rows can
    /// show "Balance updated to ₹X" without recomputing historical state.
    var resultingBalance: Double = 0

    var date: Date = Date()
    var createdAt: Date = Date()
    var note: String? = nil
    var source: AdjustmentSource = AdjustmentSource.manual

    var account: Account?

    init(delta: Double, resultingBalance: Double, account: Account?,
         date: Date = .now, source: AdjustmentSource = .manual, note: String? = nil) {
        self.delta = delta
        self.resultingBalance = resultingBalance
        self.account = account
        self.date = date
        self.source = source
        self.note = note
    }
}

enum AdjustmentSource: String, Codable, CaseIterable {
    case manual        // standalone "Update balance"
    case billPayment   // captured during the pay-bill flow
}

// MARK: - Recurring Rule

/// A user-defined schedule that auto-creates expenses or transfers.
/// e.g. "Netflix ₹649 on HDFC CC on the 12th every month."
@Model
final class RecurringRule {
    /// Kept in history after deletion so sync can send the delete.
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
    var name: String = ""
    var amount: Double = 0
    var kind: RecurringKind = RecurringKind.expense

    /// Recurrence frequency (weekly / monthly / yearly). Stored as String
    /// for SwiftData compatibility — use `frequencyEnum` for typed access.
    /// Defaults to monthly to preserve behavior of pre-v2 rules.
    var frequencyRaw: String = RecurringFrequency.monthly.rawValue

    /// Day of month, 1-31, clamped to month length for short months.
    /// Only used when frequency == .monthly.
    var dayOfMonth: Int = 1

    /// Bitmask of weekdays the rule should fire on, when frequency == .weekly.
    /// Bit 0 = Sunday, bit 1 = Monday, ..., bit 6 = Saturday — matching
    /// `Calendar.component(.weekday, from:)` minus one.
    ///
    /// **A mask of 0 means "use startDate's weekday"** — preserves the
    /// original single-weekday behavior for pre-multi-day rules. Any
    /// non-zero mask overrides startDate's weekday: the rule fires on
    /// every day whose bit is set.
    ///
    /// Examples:
    /// - 0           → legacy: same weekday as startDate
    /// - 0b0111110   → weekdays only (Mon-Fri)
    /// - 0b1000001   → weekends only (Sat + Sun)
    /// - 0b1111111   → every day
    var weekdaysMask: Int = 0

    /// For custom recurrence — number of units per cycle. Defaults to 1
    /// so a fresh-default custom rule starts as "every 1 month" before
    /// the user adjusts it. Ignored for non-custom frequencies.
    var customInterval: Int = 1

    /// For custom recurrence — the unit (day/week/month/year). Stored
    /// as String for SwiftData; use `customUnit` for typed access.
    var customUnitRaw: String = CustomIntervalUnit.month.rawValue

    var startDate: Date = Date()
    var endDate: Date? = nil
    var isPaused: Bool = false

    /// When set, the rule is treated as paused only until this date,
    /// then auto-resumes on the next engine run. Used for "snooze
    /// while on vacation" — set `pausedUntil` to the return date, the
    /// engine skips all due-dates before it, then resumes naturally.
    /// nil means indefinite pause (relies on `isPaused`).
    var pausedUntil: Date? = nil

    // For expense rules:
    var category: Category? = nil
    var account: Account? = nil

    // For transfer rules:
    var fromAccount: Account? = nil
    var toAccount: Account? = nil

    var merchant: String? = nil
    var note: String? = nil
    var createdAt: Date = Date()

    /// Last date the rule actually generated a transaction. The dedup key —
    /// when the app launches and walks recurring rules, it generates any
    /// missing transactions for past due dates and updates this field.
    var lastGeneratedDate: Date? = nil

    /// When true, this rule fires at a specific time of day (taken from
    /// `startDate`'s time-of-day component). When false, it's an all-day
    /// rule — due "today" without a specific time. Affects home-screen
    /// display: time-scheduled rules show only the nearest one (since
    /// they have ordering by time), while all-day rules stack together.
    ///
    /// Defaults to false (all-day) for safety — existing rules created
    /// before this field existed silently become general/all-day rules,
    /// which matches the looser intent of pre-this-update behavior.
    var hasSpecificTime: Bool = false

    /// When true, the engine doesn't auto-log this rule's occurrences.
    /// Instead, it sends an interactive notification with "Log it" / "Skip"
    /// actions, so the user can decide per-occurrence. Designed for daily
    /// patterns the user might skip (e.g. mess meals, gym fees on rest days,
    /// commute fare on WFH days).
    ///
    /// Defaults to false to preserve pre-confirmation behavior on existing
    /// rules — they keep auto-logging exactly as before.
    var confirmationRequired: Bool = false

    /// When true, the amount on this rule is a reference only — the actual
    /// amount varies each period (e.g. power bills, fuel). The rule always
    /// uses confirmation mode: it reminds the user and opens the log form
    /// with merchant + category pre-filled but amount empty, showing the
    /// last/average amount as a hint. Fixed-amount rules (false) can
    /// auto-log the exact amount.
    var isVariable: Bool = false

    /// Nothing to log until someone enters an amount.
    var asksAmount: Bool { isVariable || amount <= 0 }

    // MARK: - Bill-specific fields

    /// When true, this rule represents a bill with due-date tracking,
    /// countdown badges, and advance-warning notifications.
    var isBill: Bool = false

    /// Day of month the bill is due (1-31). 0 means use `dayOfMonth`.
    /// Separate from `dayOfMonth` so bills can have a due date that
    /// differs from the transaction generation date.
    var dueDayOfMonth: Int = 0

    /// How many days before the due date to send the first reminder.
    var reminderDaysBefore: Int = 3

    /// "Notify me". On: a notification at each occurrence (the Log/Skip
    /// question, an "added for you" note for auto-logged items, or a bill's
    /// reminders). Off: no notification, only the Home card on the day; a
    /// bill still gets its due-day reminder. Synced.
    var notify: Bool = true

    /// When this bill was last paid/logged. Used to determine if the
    /// current period's bill is overdue.
    var lastPaidDate: Date? = nil

    // MARK: - EMI / installment fields

    /// When true, this rule is a finite EMI/installment plan (created by
    /// EMIPlanner), not an open-ended recurring expense. Drives the "EMI X/N"
    /// badge and outstanding-balance display.
    var isEMI: Bool = false

    /// Total number of installments in the EMI plan. 0 for non-EMI rules.
    var installmentTotal: Int = 0

    /// Installments already generated / paid. Derived from linked expenses.
    var installmentsPaid: Int { generatedExpenses.count }

    /// The plan's installment count. A rule whose EMI flags were lost (seen on a synced copy)
    /// still carries EMIPlanner's "EMI · N months" note, so the count is read back from it.
    var emiInstallmentTotal: Int {
        Self.emiInstallmentTotal(isEMI: isEMI, installmentTotal: installmentTotal, note: note)
    }

    nonisolated static func emiInstallmentTotal(isEMI: Bool, installmentTotal: Int, note: String?) -> Int {
        if isEMI, installmentTotal > 0 { return installmentTotal }
        guard let note, note.hasPrefix("EMI · "), note.hasSuffix(" months") else { return 0 }
        let digits = note.dropFirst("EMI · ".count).dropLast(" months".count)
        return Int(digits).map { max($0, 0) } ?? 0
    }

    /// "EMI 3/6": this installment's position among the plan's payments, never below 1.
    nonisolated static func emiLabel(index: Int, total: Int) -> String {
        "EMI \(min(max(index, 1), total))/\(total)"
    }

    /// Amount still owed across the remaining installments. 0 when complete.
    var outstandingAmount: Double {
        guard isEMI, installmentTotal > 0 else { return 0 }
        let remaining = max(installmentTotal - installmentsPaid, 0)
        return Double(remaining) * amount
    }

    @Relationship(deleteRule: .nullify, inverse: \Expense.recurringRule)
    var generatedExpenses: [Expense] = []

    @Relationship(deleteRule: .nullify, inverse: \Transfer.recurringRule)
    var generatedTransfers: [Transfer] = []

    init(name: String, amount: Double, kind: RecurringKind, dayOfMonth: Int,
         frequency: RecurringFrequency = .monthly,
         startDate: Date = .now) {
        self.name = name
        self.amount = amount
        self.kind = kind
        self.dayOfMonth = dayOfMonth
        self.frequencyRaw = frequency.rawValue
        self.startDate = startDate
    }

    /// Typed access to the frequency. Falls back to `.monthly` for legacy
    /// rules that predate the field.
    var frequency: RecurringFrequency {
        get { RecurringFrequency(rawValue: frequencyRaw) ?? .monthly }
        set { frequencyRaw = newValue.rawValue }
    }

    /// Typed access to the custom interval unit. Only meaningful when
    /// frequency == .custom; safe to read otherwise (just returns month).
    var customUnit: CustomIntervalUnit {
        get { CustomIntervalUnit(rawValue: customUnitRaw) ?? .month }
        set { customUnitRaw = newValue.rawValue }
    }

    /// Every day: weekly on all seven days, or custom every 1 day. Such items
    /// show on Home on the day only, and start with "Notify me" off when
    /// migrated or synced from a version without the switch.
    var isDaily: Bool {
        (frequency == .weekly && weekdaysSet.count == 7)
            || (frequency == .custom && customUnit == .day && customInterval == 1)
    }

    /// The set of weekdays this rule should fire on, derived from
    /// `weekdaysMask`. Uses Calendar's 1-7 convention (1 = Sunday).
    /// Empty set means "use startDate's weekday" (legacy single-day mode).
    var weekdaysSet: Set<Int> {
        get {
            guard weekdaysMask != 0 else { return [] }
            var result: Set<Int> = []
            for i in 0..<7 where (weekdaysMask & (1 << i)) != 0 {
                result.insert(i + 1)   // 1-indexed (Sun=1)
            }
            return result
        }
        set {
            weekdaysMask = newValue.reduce(0) { acc, weekday in
                acc | (1 << (weekday - 1))
            }
        }
    }

    /// Human-readable description of the cadence. Used in row subtitles.
    var cadenceLabel: String {
        switch frequency {
        case .weekly:
            // If multi-day mask is set, describe the days. Otherwise just
            // say "every week" — same as before for legacy rules.
            return weekdaysSummary ?? frequency.shortDescription
        case .monthly, .yearly:
            return frequency.shortDescription
        case .custom:
            return "every \(customInterval) \(customUnit.label(for: customInterval))"
        }
    }

    /// Compact description of weekday selection — "Weekdays", "Weekends",
    /// "Every day", or "Mon, Wed, Fri". Nil when no multi-day mask is set
    /// (caller should fall back to single-day description).
    var weekdaysSummary: String? {
        let days = weekdaysSet
        guard !days.isEmpty else { return nil }
        if days == Set(1...7) { return "every day" }
        if days == [2, 3, 4, 5, 6] { return "weekdays" }
        if days == [1, 7] { return "weekends" }
        // List form: "Mon, Wed, Fri". Order Sun→Sat for consistency.
        let names = [1: "Sun", 2: "Mon", 3: "Tue", 4: "Wed",
                     5: "Thu", 6: "Fri", 7: "Sat"]
        return days.sorted().compactMap { names[$0] }.joined(separator: ", ")
    }
}

enum RecurringKind: String, Codable {
    case expense
    case transfer
    case cardPayment   // Specifically a card bill payment transfer
}

/// How often a recurring rule fires.
/// - **weekly**: fires on the same weekday as `startDate`
/// - **monthly**: fires on `dayOfMonth` each month
/// - **yearly**: fires on the same month + day as `startDate`
/// - **custom**: fires every N units (days/weeks/months/years) from
///   `startDate` — interval/unit live on `RecurringRule`
enum RecurringFrequency: String, Codable, CaseIterable, Identifiable {
    case weekly
    case monthly
    case yearly
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .weekly:  return "Weekly"
        case .monthly: return "Monthly"
        case .yearly:  return "Yearly"
        case .custom:  return "Custom"
        }
    }

    var shortDescription: String {
        switch self {
        case .weekly:  return "every week"
        case .monthly: return "every month"
        case .yearly:  return "every year"
        case .custom:  return "custom"
        }
    }
}

/// Unit for a custom recurring interval. Stored as String on RecurringRule
/// for SwiftData compatibility; the typed `CustomInterval` enum wraps it.
enum CustomIntervalUnit: String, Codable, CaseIterable, Identifiable {
    case day
    case week
    case month
    case year

    var id: String { rawValue }

    /// Singular/plural-aware label for "Every N <unit>".
    func label(for count: Int) -> String {
        switch self {
        case .day:   return count == 1 ? "day" : "days"
        case .week:  return count == 1 ? "week" : "weeks"
        case .month: return count == 1 ? "month" : "months"
        case .year:  return count == 1 ? "year" : "years"
        }
    }

    nonisolated var calendarComponent: Calendar.Component {
        switch self {
        case .day:   return .day
        case .week:  return .weekOfYear
        case .month: return .month
        case .year:  return .year
        }
    }
}

// MARK: - Merchant Rule

/// Maps merchant substring → category, so the app can auto-categorize.
/// Shipped with sensible defaults (Swiggy → Food, Uber → Transport, etc.)
/// and grows as the user logs new merchants.
@Model
final class ItemRule {
    /// The same on every phone for the same item (`StableID.itemRule`), and
    /// kept after deletion so sync can send the delete.
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
    /// `ItemTaxonomy.key` of the item name: "curd", "himalaya face wash".
    var pattern: String = ""
    /// Where the person put it; nil keeps the bill's category.
    var categoryID: UUID? = nil
    var subcategory: String? = nil
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(pattern: String, categoryID: UUID?, subcategory: String?) {
        self.pattern = pattern
        self.categoryID = categoryID
        self.subcategory = subcategory
    }
}

@Model
final class MerchantRule {
    /// Kept in history after deletion so sync can send the delete.
    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
    var pattern: String = ""           // Lowercased substring. "swiggy", "zomato"
    var category: Category?
    var account: Account?              // Optional default account for this merchant
    var createdAt: Date = Date()

    /// User-defined rules outrank default-shipped ones when both match.
    var isUserDefined: Bool = false

    /// Pro: expenses whose merchant matches this pattern are private.
    var isPrivate: Bool = false

    init(pattern: String, category: Category?, account: Account? = nil,
         isUserDefined: Bool = false) {
        self.pattern = pattern.lowercased()
        self.category = category
        self.account = account
        self.isUserDefined = isUserDefined
    }
}
