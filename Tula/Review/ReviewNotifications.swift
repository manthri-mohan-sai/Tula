import Foundation
import SwiftData
import UserNotifications

extension Notification.Name {
    /// Posted when a "what was this?" notification is tapped; Home opens Review.
    static let tulaOpenReview = Notification.Name("tula.openReview")
}

/// Asks what an uncategorised bank spend was, the moment it is logged.
///
/// Seconds after paying, the user knows the answer; a week later in the
/// review queue, an opaque UPI code is unanswerable. The notification
/// carries the user's most-used categories as actions, so one press on the
/// Lock Screen categorises it — and teaches a rule for that payee — without
/// opening the app.
@MainActor
enum ReviewNotifications {
    static let categoryID = "tula.review.spend"
    /// Payments to a person also offer "Lent to them".
    static let personCategoryID = "tula.review.person"
    static let enabledKey = "reviewPromptsEnabled"

    private static let actionPrefix = "tula.review.cat."
    private static let lendActionID = "tula.review.lend"
    /// Last registered shortlist, as `[[uuid, name]]`. Notification actions
    /// are fixed per category registration, so the shortlist is persisted
    /// and re-registered at launch alongside the other categories.
    private static let shortlistKey = "reviewPromptShortlist"
    /// iOS shows four actions comfortably; more scroll.
    private static let shortlistSize = 4

    /// On unless the user turns it off in Notifications settings.
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    // MARK: - Registration

    static func handles(categoryID id: String) -> Bool {
        id == categoryID || id == personCategoryID
    }

    /// Registered by `NotificationManager.registerCategories()`.
    static func notificationCategories() -> [UNNotificationCategory] {
        let categoryActions = storedShortlist().map { entry in
            UNNotificationAction(identifier: actionPrefix + entry.id.uuidString,
                                 title: entry.name, options: [])
        }
        let lend = UNNotificationAction(identifier: lendActionID, title: "Lent to them", options: [])
        return [
            UNNotificationCategory(
                identifier: categoryID,
                actions: categoryActions,
                intentIdentifiers: [],
                hiddenPreviewsBodyPlaceholder: NotificationPrivacy.hiddenPreviewPlaceholder,
                options: []
            ),
            UNNotificationCategory(
                identifier: personCategoryID,
                actions: [lend] + categoryActions.prefix(shortlistSize - 1),
                intentIdentifiers: [],
                hiddenPreviewsBodyPlaceholder: NotificationPrivacy.hiddenPreviewPlaceholder,
                options: []
            ),
        ]
    }

    private static func storedShortlist() -> [(id: UUID, name: String)] {
        let raw = UserDefaults.standard.array(forKey: shortlistKey) as? [[String]] ?? []
        return raw.compactMap { pair in
            guard pair.count == 2, let id = UUID(uuidString: pair[0]) else { return nil }
            return (id, pair[1])
        }
    }

    /// Most-used active categories. Private ones never appear: action titles
    /// show on the Lock Screen even when the notification text is generic.
    private static func updateShortlist(from categories: [Category]) {
        let shortlist = categories
            .filter { !$0.isArchived && !$0.isPrivate }
            .sorted { $0.expenses.count > $1.expenses.count }
            .prefix(shortlistSize)
            .map { [$0.id.uuidString, $0.name] }
        let current = UserDefaults.standard.array(forKey: shortlistKey) as? [[String]] ?? []
        guard Array(shortlist) != current else { return }
        UserDefaults.standard.set(Array(shortlist), forKey: shortlistKey)
        NotificationManager.registerCategories()
    }

    // MARK: - Posting

    /// Posts the prompt for a freshly logged, uncategorised expense.
    static func prompt(for expense: Expense, categories: [Category]) {
        guard isEnabled, expense.category == nil else { return }
        // Vault spending is never itemised outside the vault.
        guard expense.account?.isVault != true else { return }
        updateShortlist(from: categories)

        let isPrivate = PrivacyScopeStore.load().isPrivate(
            flagged: expense.isPrivate, categoryID: nil,
            accountID: expense.account?.id, merchant: expense.merchant
        )
        let code = expense.account?.currencyCode
            ?? UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let amount = Currency.format(expense.amount, code: code)

        let payee = ReviewCounterparty(merchant: expense.merchant)
        let content = UNMutableNotificationContent()
        content.title = payee.map { "\(amount) · \($0.title)" } ?? amount
        let account = expense.account.map { "\($0.name) · " } ?? ""
        content.body = account + "What was this? Press and hold to pick a category."
        content.categoryIdentifier = payee?.kind == .person && DebtLedger.canAddPrincipal
            ? personCategoryID : categoryID
        content.threadIdentifier = categoryID
        content.userInfo = ["expenseID": expense.id.uuidString]
        NotificationPrivacy.apply(to: content, kind: .expense, containsPrivate: isPrivate)

        let request = UNNotificationRequest(
            identifier: requestID(for: expense.id),
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Removes prompts for expenses handled in the app, so a stale one
    /// can't be answered later.
    static func clearDelivered(for expenseIDs: [UUID]) {
        guard !expenseIDs.isEmpty else { return }
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: expenseIDs.map(requestID(for:)))
    }

    private static func requestID(for expenseID: UUID) -> String {
        "tula.review.\(expenseID.uuidString)"
    }

    // MARK: - Response

    /// Handles a response to a prompt. A category action categorises the
    /// expense in the background; a plain tap opens the review queue.
    static func handle(_ response: UNNotificationResponse) {
        let action = response.actionIdentifier
        if action == UNNotificationDefaultActionIdentifier {
            NotificationCenter.default.post(name: .tulaOpenReview, object: nil)
            return
        }
        guard let idString = response.notification.request.content.userInfo["expenseID"] as? String,
              let expenseID = UUID(uuidString: idString),
              let container = RecurringConfirmationHandler.sharedContainer()
        else { return }

        let context = ModelContext(container)
        let expenseFetch = FetchDescriptor<Expense>(predicate: #Predicate { $0.id == expenseID })
        // Already categorised in the app, or deleted since: the user's later
        // decision wins over a stale notification.
        guard let expense = (try? context.fetch(expenseFetch))?.first,
              expense.category == nil
        else { return }

        if action == lendActionID {
            guard let payee = ReviewCounterparty(merchant: expense.merchant) else { return }
            try? DebtLedger.convert(expense, to: .lent, kind: .principal,
                                    person: payee.title, in: context)
            return
        }

        guard action.hasPrefix(actionPrefix),
              let categoryID = UUID(uuidString: String(action.dropFirst(actionPrefix.count)))
        else { return }
        let categoryFetch = FetchDescriptor<Category>(predicate: #Predicate { $0.id == categoryID })
        guard let category = (try? context.fetch(categoryFetch))?.first,
              !category.isArchived
        else { return }

        _ = ReviewActions.assign(category, to: [expense],
                                 payee: ReviewCounterparty(merchant: expense.merchant),
                                 in: context)
        WidgetRefresh.refresh(using: context)
    }
}
