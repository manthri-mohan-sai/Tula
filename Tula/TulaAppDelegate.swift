import UIKit
import UserNotifications
import SwiftData
import BackgroundTasks

/// AppDelegate adapter — exists for one reason: to receive
/// `UNNotificationResponse` callbacks when the user taps Log/Skip on a
/// recurring confirmation notification. SwiftUI's app lifecycle alone
/// doesn't surface these callbacks, hence the bridge.
///
/// The delegate registers itself as `UNUserNotificationCenter.delegate`
/// at launch, sets up the notification category (with the Log/Skip
/// action buttons), and routes tap responses to `handleResponse`.
final class TulaAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    /// Pending shortcut URL from a Home Screen Quick Action. TulaApp
    /// reads and clears this when the scene becomes `.active`.
    var pendingShortcutURL: URL?

    /// True when the app was cold-launched via a widget deep link.
    /// TulaApp checks this to skip the launch animation.
    var launchedFromDeepLink = false

    static let widgetRefreshTaskID = "com.app.Tula.widgetRefresh"

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        KeyboardDismissal.shared.start()
        NotificationManager.registerCategories()
        LogRecurringIntent.logOccurrence = { id, due in await RecurringConfirmationHandler.logOccurrence(ruleID: id, dueDate: due) }

        // Plans: Firebase (if GoogleService-Info.plist is bundled), then the
        // non-blocking identity / purchases / entitlements bootstrap.
        FirebaseBootstrap.configureIfPossible()
        AppServices.shared.start()
        application.shortcutItems = nil

        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.widgetRefreshTaskID,
            using: nil
        ) { task in
            self.handleWidgetRefresh(task as! BGAppRefreshTask)
        }
        // Monthly report: built on the 1st (also on the first foreground).
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: MonthlyReportCenter.backgroundTaskID,
            using: nil
        ) { task in
            self.handleMonthlyReport(task as! BGAppRefreshTask)
        }

        // Cloud backup: daily, on any network (contract v2.7).
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: CloudBackupCenter.backgroundTaskID,
            using: nil
        ) { task in
            self.handleCloudBackup(task as! BGProcessingTask)
        }

        if let shortcut = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem,
           let urlString = shortcut.userInfo?["url"] as? String {
            pendingShortcutURL = URL(string: urlString)
        }
        if let url = launchOptions?[.url] as? URL, url.scheme == "tula" {
            launchedFromDeepLink = true
        }

        return true
    }

    // MARK: - Push

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushCenter.shared.received(apnsToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushCenter.shared.failedToRegister(error)
    }

    /// Nil for everything the phone scheduled itself.
    private static func serverPush(_ notification: UNNotification) -> ServerPush? {
        guard notification.request.trigger is UNPushNotificationTrigger else { return nil }
        let content = notification.request.content
        return ServerPush(userInfo: content.userInfo, title: content.title, body: content.body)
    }

    // MARK: - Background Widget Refresh

    func scheduleWidgetRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.widgetRefreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func handleWidgetRefresh(_ task: BGAppRefreshTask) {
        scheduleWidgetRefresh()

        task.expirationHandler = { task.setTaskCompleted(success: false) }

        Task { @MainActor in
            guard let container = RecurringConfirmationHandler.sharedContainer() else {
                task.setTaskCompleted(success: false)
                return
            }
            let context = ModelContext(container)
            RecurringEngine.generateMissing(in: context)
            context.safeSave()
            WidgetRefresh.refresh(
                using: context,
                upcomingRecurrings: buildUpcomingRecurrings(in: context)
            )
            // Top up the reminder queue while we have a context and a free
            // wake. Without this the queue drains after a week for a user who
            // never opens the app.
            NotificationManager.refreshDailyReminder(using: context)
            await NotificationPlanner.planNow()
            task.setTaskCompleted(success: true)
        }
    }

    private func handleMonthlyReport(_ task: BGAppRefreshTask) {
        task.expirationHandler = { task.setTaskCompleted(success: false) }
        Task { @MainActor in
            guard let container = RecurringConfirmationHandler.sharedContainer() else {
                task.setTaskCompleted(success: false)
                return
            }
            await MonthlyReportCenter.shared.runIfNeeded(container: container)
            task.setTaskCompleted(success: true)
        }
    }

    private func handleCloudBackup(_ task: BGProcessingTask) {
        let work = Task { @MainActor in
            guard let container = RecurringConfirmationHandler.sharedContainer() else {
                task.setTaskCompleted(success: false)
                return
            }
            await CloudSyncCenter.shared.syncInBackground(fallback: container)
            await CloudBackupCenter.shared.runIfDue(container: container)
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }

    // MARK: - Home Screen Quick Actions

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let shortcut = options.shortcutItem,
           let urlString = shortcut.userInfo?["url"] as? String {
            pendingShortcutURL = URL(string: urlString)
        }
        if !options.urlContexts.isEmpty {
            launchedFromDeepLink = true
        }
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = TulaSceneDelegate.self
        return config
    }

    // MARK: - Foreground presentation

    /// Show banners + play sound even when the app is in foreground.
    /// Without this iOS suppresses banners while the app is open, which
    /// hides the Log/Skip action affordance from in-app users.
    /// A message from the server becomes the banner on Home instead.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                  willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if let push = Self.serverPush(notification) {
            if case .message(let message, let wantsPage) = push { AppMessageCenter.shared.arrive(message, wantsPage: wantsPage) }
            return []
        }
        return [.banner, .sound]
    }

    // MARK: - Response routing

    /// Called when the user interacts with a notification — either taps
    /// the body, or taps one of the inline action buttons. We only care
    /// about the confirmation category here; anything else gets default
    /// behavior (delivered, no app action).
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                  didReceive response: UNNotificationResponse) async {
        if let push = Self.serverPush(response.notification) {
            if case .message(let message, let wantsPage) = push, response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                AppMessageCenter.shared.open(message, wantsPage: wantsPage)
            }
            return
        }
        let info = response.notification.request.content.userInfo
        let categoryID = response.notification.request.content.categoryIdentifier

        if ReviewNotifications.handles(categoryID: categoryID) {
            await ReviewNotifications.handle(response)
            return
        }
        if ReimbursementNotifications.handles(categoryID: categoryID) {
            await ReimbursementNotifications.handle(response)
            return
        }
        if DebtNotifications.handles(categoryID: categoryID) {
            await DebtNotifications.handle(response)
            return
        }
        if DeliveryCheckIns.handles(categoryID: categoryID) {
            await DeliveryCheckIns.handle(response)
            return
        }
        if NudgeCenter.handles(categoryID: categoryID) {
            await NudgeCenter.handle(response)
            return
        }

        // Lock Screen actions on the nightly log reminder. Handled before the
        // route check so the text field and "Nothing spent" work regardless of
        // which copy variant the reminder was scheduled with.
        if categoryID == NotificationManager.logCategoryID {
            switch response.actionIdentifier {
            case NotificationManager.logTextActionID:
                let typed = (response as? UNTextInputNotificationResponse)?.userText ?? ""
                await QuickLogNotificationHandler.log(text: typed)
                return
            case NotificationManager.logNoSpendActionID:
                await MainActor.run { QuickLogNotificationHandler.markNoSpendToday() }
                return
            default:
                break   // a plain tap falls through to the route check below
            }
        }

        // Daily summary tapped — open that day's live summary in the app.
        if info["route"] as? String == NotificationManager.daySummaryRoute,
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let day = (info["day"] as? String).flatMap { DayKey.date(from: $0) } ?? .now
            await MainActor.run { DaySummaryRouter.open(day: day) }
            return
        }

        // Gap-aware log reminder tapped — take the user straight to catch-up.
        if info["route"] as? String == NotificationManager.catchUpRoute,
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            await MainActor.run {
                NotificationCenter.default.post(name: .tulaOpenCatchUp, object: nil)
            }
            return
        }

        // Several recurring items at once: Home has each one's Log and Skip.
        if info["route"] as? String == NotificationPlan.recurringGroupRoute,
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            await MainActor.run {
                if let url = URL(string: "tula://home") { QuickActionRouter.open(url) }
            }
            return
        }

        // Handle bill reminder "Pay Now" action
        if categoryID == NotificationManager.billCategoryID,
           response.actionIdentifier == NotificationManager.billPayActionID,
           let ruleIDStr = info["ruleID"] as? String,
           let ruleID = UUID(uuidString: ruleIDStr) {
            await Self.handleBillPayAction(ruleID: ruleID)
            return
        }

        if categoryID == NotificationPlan.askAmountCategoryID, response.actionIdentifier != NotificationManager.confirmSkipActionID {
            guard response.actionIdentifier != UNNotificationDismissActionIdentifier,
                  let ruleID = (info["ruleID"] as? String).flatMap(UUID.init(uuidString:)) else { return }
            let due = (info["dueDate"] as? TimeInterval).map(Date.init(timeIntervalSince1970:))
            if response.actionIdentifier == NotificationManager.paidAmountActionID, let due {
                let typed = (response as? UNTextInputNotificationResponse)?.userText ?? ""
                guard let answer = AnsweredAmount(typed) else {
                    await Self.askAmountAgain(response.notification.request)
                    return
                }
                await RecurringConfirmationHandler.logOccurrence(ruleID: ruleID, dueDate: due, fallbackName: info["ruleName"] as? String,
                                                                  amount: answer.amount, paidOn: answer.day)
                return
            }
            await MainActor.run { QuickActionRouter.open(RecurringAmountRouter.url(ruleID: ruleID, due: due)) }
            return
        }

        guard
            categoryID == NotificationManager.confirmCategoryID || categoryID == NotificationPlan.askAmountCategoryID,
            let ruleIDStr = info["ruleID"] as? String,
            let ruleID = UUID(uuidString: ruleIDStr),
            let dueEpoch = info["dueDate"] as? TimeInterval
        else { return }

        let dueDate = Date(timeIntervalSince1970: dueEpoch)

        let ruleName = info["ruleName"] as? String

        switch response.actionIdentifier {
        case NotificationManager.confirmLogActionID:
            NotificationManager.NotificationDiagnostics.recordActionTapped(.log, ruleID: ruleID)
            await RecurringConfirmationHandler.logOccurrence(ruleID: ruleID, dueDate: dueDate, fallbackName: ruleName)
        case NotificationManager.confirmSkipActionID:
            NotificationManager.NotificationDiagnostics.recordActionTapped(.skip, ruleID: ruleID)
            await RecurringConfirmationHandler.skipOccurrence(ruleID: ruleID, dueDate: dueDate)
        case UNNotificationDefaultActionIdentifier:
            NotificationManager.NotificationDiagnostics.recordActionTapped(.body, ruleID: ruleID)
            break
        default:
            break
        }

        // After handling, reschedule upcoming confirmations so the
        // notification queue stays topped up. Without this, the pre-queued
        // 14 notifications would eventually run out if the user never
        // opens the app — each action response is a free wake that lets
        // us replenish the queue.
        await RecurringConfirmationHandler.rescheduleAll()
    }
    /// The notification went away with the answer, so it comes back with the question.
    @MainActor
    private static func askAmountAgain(_ request: UNNotificationRequest) async {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return }
        content.body = "Nothing was saved. Tap Paid and enter just the amount, like 1240."
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil))
    }

    // MARK: - Bill Pay Action

    /// Handles the "Pay Now" action from a bill reminder notification.
    /// Looks up the bill rule and marks it as paid (creates expense +
    /// updates lastPaidDate).
    @MainActor
    private static func handleBillPayAction(ruleID: UUID) async {
        guard let container = RecurringConfirmationHandler.sharedContainer() else { return }
        let context = ModelContext(container)

        let descriptor = FetchDescriptor<RecurringRule>(
            predicate: #Predicate { $0.id == ruleID }
        )
        guard let rule = (try? context.fetch(descriptor))?.first, rule.isBill else { return }

        // A reminder from before the bill's amount was set to vary.
        if rule.asksAmount {
            QuickActionRouter.open(RecurringAmountRouter.url(ruleID: ruleID, due: nil))
            return
        }
        BillReminderEngine.markAsPaid(rule: rule, in: context)

        await NotificationPlanner.planNow()
    }
}

// MARK: - Scene Delegate (Quick Actions)

final class TulaSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        if let shortcut = connectionOptions.shortcutItem,
           let urlString = shortcut.userInfo?["url"] as? String,
           let appDelegate = UIApplication.shared.delegate as? TulaAppDelegate {
            appDelegate.pendingShortcutURL = URL(string: urlString)
        }
    }

    func windowScene(_ windowScene: UIWindowScene,
                     performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        guard let urlString = shortcutItem.userInfo?["url"] as? String,
              let url = URL(string: urlString) else {
            completionHandler(false)
            return
        }
        NotificationCenter.default.post(name: .tulaQuickAction, object: url)
        completionHandler(true)
    }
}

// MARK: - Confirmation handler

/// Executes the "Log it" branch of a confirmation notification — builds
/// a fresh SwiftData container (since the response can arrive when the
/// app isn't running), looks up the rule, and creates the expense.
@MainActor
enum RecurringConfirmationHandler {

    /// Builds a ModelContainer pointing at the shared App Group store.
    /// Falls back to the default local store if the group isn't configured.
    static func sharedContainer() -> ModelContainer? {
        makeContainer()
    }

    private static func makeContainer() -> ModelContainer? {
        let schema = SharedStorage.schema
        if let storeURL = SharedStorage.sharedStoreURL {
            let config = ModelConfiguration("Tula", schema: schema, url: storeURL)
            return try? ModelContainer(for: schema, configurations: [config])
        }
        let config = ModelConfiguration("Tula", schema: schema)
        return try? ModelContainer(for: schema, configurations: [config])
    }

    static func logOccurrence(ruleID: UUID, dueDate: Date, fallbackName: String? = nil, amount: Double? = nil, paidOn: Date? = nil) async {
        guard let container = makeContainer() else { return }
        let context = ModelContext(container)

        let descriptor = FetchDescriptor<RecurringRule>(
            predicate: #Predicate { $0.id == ruleID }
        )
        guard let rule = (try? context.fetch(descriptor))?.first else { return }

        RecurringEngine.logOccurrence(rule: rule, due: dueDate, paidOn: paidOn ?? RecurringEngine.defaultPaidDate(for: rule, due: dueDate),
                                      in: context, fallbackName: fallbackName, customAmount: amount)
        // With bills paid this way, bills still due stay on the Upcoming widget.
        context.safeSave(); WidgetRefresh.refresh(using: context, upcomingRecurrings: buildUpcomingRecurrings(in: context))
        NotificationManager.refreshDailyReminder(using: context)
        await NotificationPlanner.planNow()
    }

    /// Marks an occurrence as skipped without creating an expense.
    /// Called from the notification's Skip action button.
    static func skipOccurrence(ruleID: UUID, dueDate: Date) async {
        guard let container = makeContainer() else { return }
        let context = ModelContext(container)

        let descriptor = FetchDescriptor<RecurringRule>(
            predicate: #Predicate { $0.id == ruleID }
        )
        guard let rule = (try? context.fetch(descriptor))?.first else { return }

        RecurringEngine.skipOccurrence(rule: rule, dueDate: dueDate)
        context.safeSave(); WidgetRefresh.refresh(using: context)
    }

    /// Re-runs the confirmation scheduling logic for all active rules.
    /// Called after each notification action so the queue stays topped up
    /// even if the user never fully opens the app.
    static func rescheduleAll() async {
        guard let container = makeContainer() else { return }
        let context = ModelContext(container)
        RecurringEngine.generateMissing(in: context)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
        await NotificationPlanner.planNow()
    }
}
