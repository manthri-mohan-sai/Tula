import Foundation
import SwiftData
import UserNotifications

/// Proposals raised from bank alerts that look like lending or repayments.
///
/// Name matching between alerts is fuzzy, so nothing here writes on its own:
/// every proposal waits for one tap. Ignoring it leaves things exactly as
/// they would have been without lend & borrow.
@MainActor
enum DebtNotifications {
    /// "₹500 from Gopi — a repayment?" on a credit.
    static let creditCategoryID = "tula.debt.credit"
    /// "₹500 to Ravi — paying back what you borrowed?" on a debit.
    static let debitCategoryID = "tula.debt.debit"

    private static let confirmActionID = "tula.debt.confirm"
    private static let declineActionID = "tula.debt.decline"

    static func notificationCategories() -> [UNNotificationCategory] {
        let creditConfirm = UNNotificationAction(identifier: confirmActionID,
                                                 title: "Record repayment", options: [])
        let creditDecline = UNNotificationAction(identifier: declineActionID,
                                                 title: "Not a repayment", options: [])
        let debitConfirm = UNNotificationAction(identifier: confirmActionID,
                                                title: "Yes, record it", options: [])
        let debitDecline = UNNotificationAction(identifier: declineActionID,
                                                title: "No, it's spending", options: [])
        return [
            UNNotificationCategory(identifier: creditCategoryID,
                                   actions: [creditConfirm, creditDecline],
                                   intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: NotificationPrivacy.hiddenPreviewPlaceholder,
                                   options: []),
            UNNotificationCategory(identifier: debitCategoryID,
                                   actions: [debitConfirm, debitDecline],
                                   intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: NotificationPrivacy.hiddenPreviewPlaceholder,
                                   options: []),
        ]
    }

    static func handles(categoryID: String) -> Bool {
        categoryID == creditCategoryID || categoryID == debitCategoryID
    }

    // MARK: - Proposals

    /// A credit from someone who owes the user money.
    static func proposeRepayment(on debt: Debt, amount: Double, date: Date,
                                 accountID: UUID?, payer: String, message: String) {
        let code = UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let shown = min(amount, debt.outstanding)
        let content = UNMutableNotificationContent()
        content.title = "\(Currency.format(amount, code: code)) from \(PersonName(debt.person).shown)"
        content.body = amount > debt.outstanding + DebtMath.epsilon
            ? "They owe you \(Currency.format(debt.outstanding, code: code)). Record \(Currency.format(shown, code: code)) as paid back?"
            : "Paid back? They owe you \(Currency.format(debt.outstanding, code: code))."
        content.categoryIdentifier = creditCategoryID
        content.userInfo = [
            "debtID": debt.id.uuidString,
            "amount": shown,
            "date": date.timeIntervalSince1970,
            "accountID": accountID?.uuidString ?? "",
            "payer": payer,
            "message": message,
        ]
        post(content, debt: debt, id: "tula.debt.credit.\(UUID().uuidString)")
    }

    /// A debit to someone the user owes (`kind == .repayment`) or has lent
    /// to before (`kind == .principal`).
    static func proposeDebitLink(expense: Expense, debt: Debt, kind: DebtEntryKind) {
        let code = expense.account?.currencyCode
            ?? UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let amount = Currency.format(expense.amount, code: code)
        let content = UNMutableNotificationContent()
        content.title = "\(amount) to \(PersonName(debt.person).shown)"
        switch kind {
        case .repayment:
            content.body = "Paying back what you borrowed? You owe \(Currency.format(debt.outstanding, code: code))."
        case .principal, .writeOff:
            content.body = "Lending more? They already owe you \(Currency.format(debt.outstanding, code: code))."
        }
        content.categoryIdentifier = debitCategoryID
        content.userInfo = [
            "debtID": debt.id.uuidString,
            "expenseID": expense.id.uuidString,
            "kind": kind.rawValue,
        ]
        post(content, debt: debt, id: "tula.debt.debit.\(expense.id.uuidString)")
    }

    private static func post(_ content: UNMutableNotificationContent, debt: Debt, id: String) {
        content.threadIdentifier = "tula.debt"
        NotificationPrivacy.apply(to: content, kind: .expense, containsPrivate: debt.touchesVault)
        UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    // MARK: - Responses

    static func handle(_ response: UNNotificationResponse) {
        guard response.actionIdentifier == confirmActionID,
              let container = RecurringConfirmationHandler.sharedContainer()
        else { return }
        let info = response.notification.request.content.userInfo
        let context = ModelContext(container)
        guard let debtID = (info["debtID"] as? String).flatMap({ UUID(uuidString: $0) }),
              let debt = fetchDebt(debtID, in: context)
        else { return }

        switch response.notification.request.content.categoryIdentifier {
        case creditCategoryID:
            confirmRepayment(info: info, debt: debt, in: context)
        case debitCategoryID:
            confirmDebitLink(info: info, debt: debt, in: context)
        default:
            break
        }
    }

    private static func confirmRepayment(info: [AnyHashable: Any], debt: Debt, in context: ModelContext) {
        guard let amount = info["amount"] as? Double, amount > 0 else { return }
        let message = info["message"] as? String
        // Answered twice (Watch and phone), or recorded since by hand.
        if let message, let reference = BankMessageParser.extractReference(from: message),
           DebtLedger.hasEntry(withReference: reference, in: context) {
            return
        }
        let date = (info["date"] as? TimeInterval).map(Date.init(timeIntervalSince1970:)) ?? .now
        let account = (info["accountID"] as? String).flatMap { UUID(uuidString: $0) }
            .flatMap { fetchAccount($0, in: context) }
        try? DebtLedger.addRepayment(on: debt, amount: min(amount, debt.outstanding),
                                     account: account, date: date, rawInput: message,
                                     matchKey: info["payer"] as? String, in: context)
    }

    private static func confirmDebitLink(info: [AnyHashable: Any], debt: Debt, in context: ModelContext) {
        guard let expenseID = (info["expenseID"] as? String).flatMap({ UUID(uuidString: $0) }),
              let expense = fetchExpense(expenseID, in: context),
              let kind = (info["kind"] as? String).flatMap(DebtEntryKind.init(rawValue:))
        else { return }
        try? DebtLedger.convert(expense, to: debt.direction, kind: kind,
                                person: debt.person, in: context)
    }

    private static func fetchDebt(_ id: UUID, in context: ModelContext) -> Debt? {
        try? context.fetch(FetchDescriptor<Debt>(predicate: #Predicate { $0.id == id })).first
    }

    private static func fetchExpense(_ id: UUID, in context: ModelContext) -> Expense? {
        try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id })).first
    }

    private static func fetchAccount(_ id: UUID, in context: ModelContext) -> Account? {
        try? context.fetch(FetchDescriptor<Account>(predicate: #Predicate { $0.id == id })).first
    }
}
