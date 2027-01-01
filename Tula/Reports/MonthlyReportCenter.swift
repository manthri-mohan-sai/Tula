//
//  MonthlyReportCenter.swift
//  Tula
//
//  Builds last month's report on the 1st (BGAppRefreshTask) or on the first
//  foreground after it, keeps the last 12 locally, schedules the 9:00
//  notification on the 1st, and — only when the user opted in — submits the
//  summary for the email, retrying on later launches until it's sent.
//

import CryptoKit
import Foundation
import Observation
import SwiftData
import BackgroundTasks
import UserNotifications

@MainActor
@Observable
final class MonthlyReportCenter {
    static let shared = MonthlyReportCenter()

    static let backgroundTaskID = "com.app.Tula.monthlyReport"
    static let notificationID = "tula.monthlyReport"
    static let keepMonths = 12

    private enum Keys {
        static let archive = "reports.archive.v1"
        static let sources = "reports.sources"
        static let dismissedCard = "reports.dismissedCardMonth"
        static let emailEnabled = "reports.emailEnabled"
        static let emailStatement = "reports.emailStatement"
        static let emailDone = "reports.emailDoneMonths"
    }

    /// Newest first.
    private(set) var reports: [MonthlyReport] = []
    private(set) var dismissedCardMonth: String?
    private(set) var emailEnabled = false
    /// The locked PDF goes with the email. The same on every phone signed in to the account.
    private(set) var emailsStatement = false

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var isSubmitting = false
    /// Kept from the last run so privacy changes can rebuild the archive.
    @ObservationIgnored private(set) var container: ModelContainer?

    /// Private items: one total only with the Pro option on, else left out.
    static var privacyMode: ReportPrivacyMode {
        PrivacySettings.reportIncludesPrivate && EntitlementsStore.shared.access(.privateExpenses).isGranted
            ? .oneTotal : .exclude
    }

    private init() {
        reload()
    }

    func reload() {
        if let data = defaults.data(forKey: Keys.archive),
           let decoded = try? JSONDecoder().decode([MonthlyReport].self, from: data) {
            reports = decoded
        } else {
            reports = []
        }
        dismissedCardMonth = defaults.string(forKey: Keys.dismissedCard)
        emailEnabled = defaults.bool(forKey: Keys.emailEnabled)
        emailsStatement = defaults.bool(forKey: Keys.emailStatement)
    }

    // MARK: Home card

    /// Days into the month the tile stays on Home; after that the report is in Stats › Reports.
    static let homeCardDays = 7

    /// Last month's report in the month's first week, until it's closed. Opening it doesn't take it away.
    func homeCardReport(now: Date = .now, calendar: Calendar = .current) -> MonthlyReport? {
        let month = MonthlyReportBuilder.monthKey(MonthlyReportBuilder.previousMonth(of: now, calendar: calendar),
                                                  calendar: calendar)
        guard dismissedCardMonth != month, calendar.component(.day, from: now) <= Self.homeCardDays else { return nil }
        // Someone who started this month has nothing to look back on.
        return reports.first { $0.month == month && $0.transactions > 0 }
    }

    func dismissHomeCard(_ report: MonthlyReport) {
        dismissedCardMonth = report.month
        defaults.set(report.month, forKey: Keys.dismissedCard)
    }

    #if DEBUG
    func restoreHomeCard() {
        dismissedCardMonth = nil
        defaults.removeObject(forKey: Keys.dismissedCard)
    }
    #endif

    func previousReport(before report: MonthlyReport) -> MonthlyReport? {
        reports.first { $0.month < report.month }
    }

    // MARK: Build

    /// Builds last month's report if it isn't stored yet or its expenses have
    /// changed since, then keeps the notification and email in sync. Safe to call often.
    func runIfNeeded(container: ModelContainer, now: Date = .now, calendar: Calendar = .current) async {
        self.container = container
        let previous = MonthlyReportBuilder.previousMonth(of: now, calendar: calendar)
        let key = MonthlyReportBuilder.monthKey(previous, calendar: calendar)
        // Build last month, and rebuild any stored report from before the
        // v1.4 story (no verdict) so it gets wins / worth a look too.
        var months: [Date] = []
        if !reports.contains(where: { $0.month == key }) || isOutOfDate(key, in: ModelContext(container), calendar: calendar) {
            months.append(previous)
        }
        // Once, so reports saved before "Paid back" existed gain it.
        let paidBackKey = "monthlyReports.rebuiltForPaidBack"
        let rebuildAll = !UserDefaults.standard.bool(forKey: paidBackKey)
        if rebuildAll { UserDefaults.standard.set(true, forKey: paidBackKey) }
        for stale in reports where rebuildAll || stale.verdict == nil || stale.recap == nil {
            if stale.month != key, let date = DayKey.date(from: stale.month + "-15", calendar: calendar) {
                months.append(date)
            }
        }
        if !months.isEmpty {
            let context = ModelContext(container)
            for month in months { rebuild(month, in: context, calendar: calendar) }
        }
        scheduleNotification(now: now, calendar: calendar)
        scheduleBackgroundBuild(now: now, calendar: calendar)
        await submitPendingEmails(now: now, calendar: calendar)
    }

    /// An expense added, changed or synced after its month's report was built belongs in that report.
    func refreshChanged(calendar: Calendar = .current) async {
        guard let container else { return }
        let context = ModelContext(container)
        for month in reports.map(\.month) where isOutOfDate(month, in: context, calendar: calendar) {
            guard let date = DayKey.date(from: month + "-15", calendar: calendar) else { continue }
            rebuild(date, in: context, calendar: calendar)
            await Task.yield()
        }
    }

    private func rebuild(_ month: Date, in context: ModelContext, calendar: Calendar) {
        let report = MonthlyReportBuilder.build(
            month: month,
            context: context,
            noSpendRaw: defaults.string(forKey: "noSpendDaysRaw") ?? "",
            currency: defaults.string(forKey: "primaryCurrencyCode") ?? "INR",
            calendar: calendar,
            privacy: Self.privacyMode
        )
        store(report)
        var sources = defaults.dictionary(forKey: Keys.sources) as? [String: String] ?? [:]
        sources = sources.filter { source in reports.contains { $0.month == source.key } }
        sources[report.month] = Self.source(of: month, in: context, calendar: calendar)
        defaults.set(sources, forKey: Keys.sources)
    }

    private func isOutOfDate(_ month: String, in context: ModelContext, calendar: Calendar) -> Bool {
        guard let date = DayKey.date(from: month + "-15", calendar: calendar) else { return false }
        return (defaults.dictionary(forKey: Keys.sources) as? [String: String])?[month] != Self.source(of: date, in: context, calendar: calendar)
    }

    /// Changes when an expense of the month, or of the one it's compared with, does.
    static func source(of month: Date, in context: ModelContext, calendar: Calendar) -> String {
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let from = calendar.date(byAdding: .month, value: -1, to: interval.start) else { return "" }
        let end = interval.end
        let expenses = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.date >= from && $0.date < end }))) ?? []
        let rows = expenses.map { expense in
            let shares = CategoryShare.split(expense).map { "\($0.categoryID?.uuidString ?? "-")=\($0.amount)" }.sorted()
            return ([expense.id.uuidString, "\(expense.spendAmount)", "\(expense.date.timeIntervalSince1970)", expense.merchant ?? "",
                     expense.category?.name ?? ""] + shares).joined(separator: "|")
        }
        return SHA256.hash(data: Data(rows.sorted().joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Something was marked (un)private or the report option changed:
    /// rebuild every stored report so neither the screens nor a pending
    /// email carry stale private data.
    func privacySettingsChanged(calendar: Calendar = .current) {
        guard let container else { return }
        let context = ModelContext(container)
        for report in reports {
            guard let date = DayKey.date(from: report.month + "-15", calendar: calendar) else { continue }
            rebuild(date, in: context, calendar: calendar)
        }
    }

    private func store(_ report: MonthlyReport) {
        var updated = reports.filter { $0.month != report.month }
        updated.append(report)
        updated.sort { $0.month > $1.month }
        reports = Array(updated.prefix(Self.keepMonths))
        if let data = try? JSONEncoder().encode(reports) {
            defaults.set(data, forKey: Keys.archive)
        }
    }

    // MARK: Notification (1st, 09:00 local)

    func scheduleNotification(now: Date = .now, calendar: Calendar = .current) {
        guard let fireDate = Self.nextNotificationDate(after: now, calendar: calendar) else { return }
        let reportedMonth = MonthlyReportBuilder.previousMonth(of: fireDate, calendar: calendar)
        let key = MonthlyReportBuilder.monthKey(reportedMonth, calendar: calendar)
        let monthName = reportedMonth.formatted(.dateTime.month(.wide))

        let content = UNMutableNotificationContent()
        content.title = "Tula"
        if let report = reports.first(where: { $0.month == key }) {
            if report.transactions == 0 {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
                return
            }
            content.body = Self.notificationBody(report: report, monthName: monthName, calendar: calendar)
        } else {
            content.body = "Your \(monthName) report is ready — see where your money went."
        }
        content.sound = .default
        // The report itself never carries private items, but the total can
        // still be hidden (Notification details › Always hide).
        NotificationPrivacy.apply(to: content, kind: .report)

        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
        center.add(UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: trigger))
    }

    /// The coming 1st at 09:00 (today if it's the 1st before 09:00).
    static func nextNotificationDate(after now: Date, calendar: Calendar) -> Date? {
        guard let monthStart = calendar.dateInterval(of: .month, for: now)?.start,
              let thisFirst = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: monthStart)
        else { return nil }
        if now < thisFirst { return thisFirst }
        guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: monthStart) else { return nil }
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: nextMonth)
    }

    /// "Your December report is ready — ₹45,230 spent, 10% more than November."
    static func notificationBody(report: MonthlyReport, monthName: String, calendar: Calendar) -> String {
        let spent = ReportFormat.money(report.total, currency: report.currency)
        guard let change = report.changePct,
              let monthDate = DayKey.date(from: report.month + "-01", calendar: calendar),
              let previousMonth = calendar.date(byAdding: .month, value: -1, to: monthDate) else {
            return "Your \(monthName) report is ready — \(spent) spent."
        }
        // Mid-month so the name can't slip a month across time zones.
        let midPrevious = calendar.date(byAdding: .day, value: 14, to: previousMonth) ?? previousMonth
        let previousName = midPrevious.formatted(.dateTime.month(.wide))
        let pct = Int(abs(change).rounded())
        if pct == 0 {
            return "Your \(monthName) report is ready — \(spent) spent, about the same as \(previousName)."
        }
        let direction = change > 0 ? "more" : "less"
        return "Your \(monthName) report is ready — \(spent) spent, \(pct)% \(direction) than \(previousName)."
    }

    // MARK: Background build

    func scheduleBackgroundBuild(now: Date = .now, calendar: Calendar = .current) {
        guard let next = Self.nextBackgroundBuild(after: now, calendar: calendar) else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskID)
        request.earliestBeginDate = next
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Just after midnight on the 1st, for the notification, then after 9:00, for the email.
    static func nextBackgroundBuild(after now: Date, calendar: Calendar) -> Date? {
        guard let monthStart = calendar.dateInterval(of: .month, for: now)?.start else { return nil }
        if let morning = emailTime(inMonthOf: now, calendar: calendar), now < morning { return morning.addingTimeInterval(5 * 60) }
        return calendar.date(byAdding: .month, value: 1, to: monthStart)?.addingTimeInterval(5 * 60)
    }

    /// The email goes once and can't be corrected, so the last evening's expenses get the night to be added.
    static func emailTime(inMonthOf now: Date, calendar: Calendar) -> Date? {
        calendar.dateInterval(of: .month, for: now).flatMap { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: $0.start) }
    }

    // MARK: Email (opt-in)

    /// Toggle in Settings › Reports. Returns a user-facing error message.
    /// `getEntitlements.reportEmail` is the source of truth; synced on every
    /// entitlement refresh (also catches unsubscribe-by-link).
    func applyServerEmailSetting(_ status: ReportEmailStatus) {
        if emailEnabled != status.enabled {
            emailEnabled = status.enabled
            defaults.set(status.enabled, forKey: Keys.emailEnabled)
        }
        // Servers from before the PDF don't say.
        if let statement = status.statement, emailsStatement != statement {
            emailsStatement = statement
            defaults.set(statement, forKey: Keys.emailStatement)
        }
    }

    /// `statement`: nil leaves the PDF as it was.
    func setEmail(enabled: Bool, statement: Bool? = nil) async -> String? {
        let backend = AppServices.shared.backend
        guard backend.isConfigured else { return BackendError.notConfigured.errorDescription }
        do {
            try await backend.setReportEmail(enabled: enabled, statement: statement)
            applyServerEmailSetting(ReportEmailStatus(enabled: enabled, email: nil, statement: statement))
            if enabled {
                await submitPendingEmails()
            }
            return nil
        } catch let error as BackendError {
            if error.reason == "no-email" {
                return "Link your Apple account with a verified email first (Settings › Account)."
            }
            return error.errorDescription
        } catch {
            return error.localizedDescription
        }
    }

    /// Sends every stored report the server will still accept (previous
    /// month, up to 2 back) that hasn't been sent. Network failures leave it
    /// for the next launch.
    func submitPendingEmails(now: Date = .now, calendar: Calendar = .current) async {
        guard emailEnabled, !isSubmitting else { return }
        let backend = AppServices.shared.backend
        guard backend.isConfigured else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        let eligible = Self.eligibleMonths(now: now, calendar: calendar)
        var done = Set(defaults.stringArray(forKey: Keys.emailDone) ?? [])
        let lastMonth = MonthlyReportBuilder.monthKey(MonthlyReportBuilder.previousMonth(of: now, calendar: calendar), calendar: calendar)
        let isTooEarly = Self.emailTime(inMonthOf: now, calendar: calendar).map { now < $0 } ?? false
        for report in reports where eligible.contains(report.month) && !done.contains(report.month) && report.transactions > 0 {
            if isTooEarly, report.month == lastMonth { continue }
            // The email supports INR only (CONTRACT.md v1.3); other
            // currencies stay in-app.
            guard report.currency == "INR" else {
                done.insert(report.month)
                continue
            }
            do {
                try await submit(report, to: backend, calendar: calendar)
                done.insert(report.month)
            } catch let error as BackendError {
                switch Self.submissionOutcome(for: error) {
                case .done:
                    done.insert(report.month)
                case .disableEmail:
                    // Unsubscribed by link, or the email went away.
                    emailEnabled = false
                    defaults.set(false, forKey: Keys.emailEnabled)
                case .retryLater:
                    break
                }
            } catch {
                // Unknown: retry next launch.
            }
        }
        defaults.set(Array(done).sorted(), forKey: Keys.emailDone)
    }

    #if DEBUG
    /// Sends last month's email again, and says how it went. The server refuses until its
    /// `reports/{uid}_{month}` record is deleted.
    func resendLastEmail(calendar: Calendar = .current) async -> String {
        guard emailEnabled else { return "Turn on the monthly email first." }
        guard let report = reports.first else { return "There's no report to send yet." }
        do {
            try await submit(report, to: AppServices.shared.backend, calendar: calendar)
            return "It's on its way. It usually arrives within 2 minutes."
        } catch BackendError.alreadyExists(_) {
            return "This month's email was already sent. Delete its record in Firebase (reports) to send it again."
        } catch {
            return (error as? BackendError)?.errorDescription ?? error.localizedDescription
        }
    }
    #endif

    /// With the locked PDF when it's asked for. A server that won't take the file still gets the email.
    private func submit(_ report: MonthlyReport, to backend: TulaBackend, calendar: Calendar) async throws {
        let timeZone = calendar.timeZone.identifier
        if emailsStatement, let statement = statementPDF(for: report, calendar: calendar) {
            do {
                return try await backend.submitMonthlyReport(report, timeZone: timeZone, statement: statement)
            } catch BackendError.invalidArgument {
                // Sent again below, without it.
            }
        }
        try await backend.submitMonthlyReport(report, timeZone: timeZone, statement: nil)
    }

    enum SubmissionOutcome: Equatable {
        case done, disableEmail, retryLater
    }

    /// Contract v1.3 reasons: `already-exists {sent}` → success;
    /// `failed-precondition {email-off | no-email}` → turn the toggle off;
    /// `invalid-argument {month | validation}` → stop retrying that month;
    /// everything else (offline, `unavailable`, `rate`) → retry next launch.
    static func submissionOutcome(for error: BackendError) -> SubmissionOutcome {
        switch error {
        case .alreadyExists: return .done
        case .failedPrecondition: return .disableEmail
        case .invalidArgument: return .done
        default: return .retryLater
        }
    }

    /// The previous calendar month and up to two months before it.
    static func eligibleMonths(now: Date, calendar: Calendar) -> Set<String> {
        let previous = MonthlyReportBuilder.previousMonth(of: now, calendar: calendar)
        return Set((0..<3).compactMap { offset in
            calendar.date(byAdding: .month, value: -offset, to: previous)
                .map { MonthlyReportBuilder.monthKey($0, calendar: calendar) }
        })
    }
}

// MARK: - Formatting

enum ReportFormat {
    /// Paise → whole rupees, "₹45,230" (Indian grouping for INR). The
    /// report never shows paise.
    /// Display only: masked while Hide numbers is on. Story text built into
    /// the report uses `ReportInsights.rupees` (never masked) and is masked
    /// at display time with `PrivacyDisplay.display(_:code:)`.
    static func money(_ paise: Int, currency: String) -> String {
        Currency.format((Double(paise) / 100).rounded(), code: currency)
    }

    /// Pre-built story text (verdict, wins, watch items) with amounts masked
    /// while Hide numbers is on.
    static func text(_ text: String, currency: String) -> String {
        PrivacyDisplay.shared.display(text, code: currency)
    }

    static func monthName(_ monthKey: String, style: Date.FormatStyle = .dateTime.month(.wide).year()) -> String {
        guard let date = DayKey.date(from: monthKey + "-01") else { return monthKey }
        return date.formatted(style)
    }

    static func shortMonthName(_ monthKey: String) -> String {
        monthName(monthKey, style: .dateTime.month(.wide))
    }
}
