import Foundation
import os
import SwiftData

/// Generates missed transactions for active RecurringRules at app launch.
///
/// Each rule has a `frequency` (weekly/monthly/yearly):
/// - **weekly**: fires every 7 days starting from startDate
/// - **monthly**: fires on `dayOfMonth` each month (clamped for short months)
/// - **yearly**: fires on the same month + day as startDate every year
///
/// The engine walks forward from `lastGeneratedDate` (or startDate) and
/// creates a transaction for each missed occurrence up to today.
enum RecurringEngine {

    /// One generation pass at a time per store. The launch pass (a background context), the
    /// background refresh, notification actions and several screens each call in with their own
    /// context, and one context can't see another's unsaved inserts: two passes both found no
    /// occurrence for the day and both inserted it, giving two expenses with the same stable id.
    /// Per store, because a running pass can only pick up work saved to its own container.
    /// A key is present while its pass runs; the value is whether to go round again.
    nonisolated private static let generation = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Bool]())

    /// The same pass off the main thread: it goes through every rule and its notifications, which froze
    /// the screen for a second. Save first, so the pass sees what changed.
    nonisolated static func generateMissingInBackground(_ container: ModelContainer) {
        Task.detached(priority: .userInitiated) {
            generateMissing(in: ModelContext(container))
        }
    }

    /// Logs every occurrence that's due. A call made while another pass is running doesn't wait
    /// (it may be on the main thread): it saves its own context, so its changes (a new rule) are in
    /// the store, and the running pass goes round once more to pick them up.
    nonisolated static func generateMissing(in context: ModelContext) {
        let store = ObjectIdentifier(context.container)
        let first = generation.withLock { rerun -> Bool in
            let isRunning = rerun[store] != nil
            rerun[store] = isRunning
            return !isRunning
        }
        guard first else {
            context.safeSave()
            return
        }
        while true {
            generateMissingPass(in: context)
            let again = generation.withLock { rerun -> Bool in
                if rerun[store] == true { rerun[store] = false; return true }
                rerun[store] = nil
                return false
            }
            if !again { break }
        }
        NotificationPlanner.requestPlan()
    }

    nonisolated private static func generateMissingPass(in context: ModelContext) {
        let descriptor = FetchDescriptor<RecurringRule>()
        guard let rules = try? context.fetch(descriptor) else { return }
        applyNotifyDefaultsOnce(rules, in: context)

        let now = Date.now
        let calendar = Calendar.current
        var didGenerateAnything = false

        for rule in rules {
            // Auto-resume: if rule is paused but its `pausedUntil` has
            // elapsed, clear both flags here so downstream logic treats
            // the rule as active again. Done before the isPaused check
            // so the same launch that detects the expiry also picks up
            // any past-due occurrences.
            if rule.isPaused, let until = rule.pausedUntil, until <= now {
                rule.isPaused = false
                rule.pausedUntil = nil
                didGenerateAnything = true   // the notification plan reads the saved rule
            }
            if rule.isPaused { continue }

            if let endDate = rule.endDate, now > endDate { continue }

            // Pause-until: if a future date is set, skip this run. If
            // the date has passed, clear it (the rule auto-resumes).
            if let until = rule.pausedUntil {
                if until > now {
                    continue
                } else {
                    rule.pausedUntil = nil
                    didGenerateAnything = true   // ensure save fires
                }
            }

            // Rules requiring confirmation don't auto-log: the user answers
            // their notification (`upcomingNotices`) or the Home card.
            if rule.confirmationRequired || rule.asksAmount { continue }

            let startFrom = handledUpTo(rule, calendar: calendar)
            var currentTarget = nextOccurrence(
                strictlyAfter: startFrom,
                rule: rule,
                calendar: calendar
            )

            while currentTarget <= now {
                if let endDate = rule.endDate, currentTarget > endDate { break }

                createTransaction(rule: rule, date: currentTarget, in: context)
                rule.lastGeneratedDate = currentTarget
                didGenerateAnything = true

                currentTarget = nextOccurrence(
                    strictlyAfter: currentTarget,
                    rule: rule,
                    calendar: calendar
                )
            }
        }

        if didGenerateAnything {
            context.safeSave()
        }
    }

    /// Rules from before "Notify me" existed keep notifying, except daily
    /// ones (milk, the mess), which start quiet. Runs once per install.
    nonisolated private static func applyNotifyDefaultsOnce(_ rules: [RecurringRule], in context: ModelContext) {
        let key = "recurring.notifyDefaultsApplied"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        var changed = false
        for rule in rules where rule.isDaily && rule.notify {
            rule.notify = false
            changed = true
        }
        if changed { context.safeSave() }
        UserDefaults.standard.set(true, forKey: key)
    }

    /// Whether a rule queues a notification per occurrence: the Log/Skip
    /// question, or an "added for you" note for an auto-logged item. Bills
    /// that auto-log are reminded by BillReminderEngine instead.
    nonisolated static func queuesOccurrenceNotices(_ rule: RecurringRule) -> Bool {
        guard rule.notify else { return false }
        // One reminder is enough to ask for a bill's amount.
        if rule.asksAmount { return !rule.isBill }
        return rule.confirmationRequired || !rule.isBill
    }

    /// Occurrences to plan per item; the plan keeps the soonest that fit.
    nonisolated private static let noticesPerRule = 14

    /// The coming occurrences of every item that notifies, for `NotificationPlanner`.
    nonisolated static func upcomingNotices(in context: ModelContext, now: Date = .now,
                                            calendar: Calendar = .current) -> [RecurringNotice] {
        let rules = (try? context.fetch(FetchDescriptor<RecurringRule>())) ?? []
        let scope = PrivacyScopeStore.load()
        let primaryCode = UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        return rules.flatMap { rule -> [RecurringNotice] in
            guard !rule.isPaused, queuesOccurrenceNotices(rule) else { return [] }
            if let until = rule.pausedUntil, until > now { return [] }
            let code = rule.account?.currencyCode ?? rule.fromAccount?.currencyCode ?? primaryCode
            let amount = rule.asksAmount ? NotificationPlan.amountVaries : Currency.format(rule.amount, code: code)
            let isPrivate = scope.isPrivate(rule)
            return noticeDates(for: rule, now: now, calendar: calendar).enumerated().map { rank, due in
                RecurringNotice(ruleID: rule.id, name: rule.name, amount: amount, due: due, isBill: rule.isBill,
                                isPrivate: isPrivate, autoLogged: !rule.confirmationRequired && !rule.asksAmount,
                                asksAmount: rule.asksAmount, rank: rank)
            }
        }
    }

    /// When the next occurrences notify: at the item's own time, or 9:00.
    nonisolated static func noticeDates(for rule: RecurringRule, now: Date, calendar: Calendar) -> [Date] {
        func noticeTime(_ date: Date) -> Date {
            rule.hasSpecificTime ? date : overrideTime(of: date, hour: 9, minute: 0, calendar: calendar)
        }

        // Never ask about a day that's already handled (paid early, or before the first due date).
        let today = calendar.startOfDay(for: now)
        let anchor = rule.lastGeneratedDate == nil ? today : max(today, handledUpTo(rule, calendar: calendar))
        var next = noticeTime(nextOccurrence(strictlyAfter: anchor, rule: rule, calendar: calendar))
        var dates: [Date] = []
        // Bounded in case a schedule ever fails to move forward.
        for _ in 0..<500 where dates.count < noticesPerRule {
            if let endDate = rule.endDate, next > endDate { break }
            if next > now { dates.append(next) }

            let previous = next
            next = noticeTime(nextOccurrence(strictlyAfter: previous, rule: rule, calendar: calendar))
            // An item created at 10:00 has its next occurrence today at 10:00,
            // which 9:00 pulls back to `previous`: go on from the next day.
            if next <= previous {
                let tomorrow = calendar.date(byAdding: .day, value: 1, to: previous) ?? previous.addingTimeInterval(86_400)
                next = noticeTime(nextOccurrence(strictlyAfter: tomorrow, rule: rule, calendar: calendar))
            }
        }
        return dates
    }

    /// Replaces the hour and minute of a date, preserving year/month/day.
    nonisolated private static func overrideTime(of date: Date, hour: Int, minute: Int, calendar: Calendar) -> Date {
        var comps = calendar.dateComponents([.year, .month, .day], from: date)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return calendar.date(from: comps) ?? date
    }

    /// Returns the next date strictly after `date` that the rule should fire.
    /// Dispatches to the per-frequency helpers below.
    nonisolated private static func nextOccurrence(
        strictlyAfter date: Date,
        rule: RecurringRule,
        calendar: Calendar
    ) -> Date {
        switch rule.frequency {
        case .weekly:
            return nextWeekly(
                strictlyAfter: date,
                anchoredTo: rule.startDate,
                weekdaysMask: rule.weekdaysMask,
                calendar: calendar
            )
        case .monthly:
            return nextMonthly(
                strictlyAfter: date,
                dayOfMonth: rule.isBill && rule.dueDayOfMonth > 0 ? rule.dueDayOfMonth : rule.dayOfMonth,
                anchoredTo: rule.startDate,
                calendar: calendar
            )
        case .yearly:
            return nextYearly(strictlyAfter: date, anchoredTo: rule.startDate, calendar: calendar)
        case .custom:
            return nextCustom(
                strictlyAfter: date,
                anchoredTo: rule.startDate,
                interval: max(1, rule.customInterval),
                unit: rule.customUnit,
                calendar: calendar
            )
        }
    }

    // MARK: - Per-frequency next-occurrence logic

    /// Weekly: anchored to startDate's time of day. Fires on every weekday
    /// whose bit is set in `weekdaysMask`. If `weekdaysMask == 0`, falls
    /// back to firing on startDate's weekday only (legacy single-day mode).
    nonisolated private static func nextWeekly(
        strictlyAfter date: Date,
        anchoredTo anchor: Date,
        weekdaysMask: Int,
        calendar: Calendar
    ) -> Date {
        let hour = calendar.component(.hour, from: anchor)
        let minute = calendar.component(.minute, from: anchor)

        // Build the set of allowed weekdays. Mask 0 means "use anchor's
        // weekday only" — preserves legacy behavior. Otherwise expand
        // the bitmask into a set (bit 0 = Sunday = weekday 1, etc).
        let allowedWeekdays: Set<Int>
        if weekdaysMask == 0 {
            allowedWeekdays = [calendar.component(.weekday, from: anchor)]
        } else {
            var set: Set<Int> = []
            for i in 0..<7 where (weekdaysMask & (1 << i)) != 0 {
                set.insert(i + 1)
            }
            // Safety: if mask was somehow only bits 7+ (shouldn't happen),
            // fall back to anchor's weekday rather than infinite-looping.
            if set.isEmpty {
                allowedWeekdays = [calendar.component(.weekday, from: anchor)]
            } else {
                allowedWeekdays = set
            }
        }

        // Walk forward day-by-day looking for an allowed weekday. Check
        // today FIRST (then tomorrow, then day-after, etc) — previously
        // this loop incremented BEFORE checking, which silently skipped
        // today's slot when called with `date = startOfToday`. Combined
        // with the scheduler anchoring on start-of-today, that made every
        // rule with a specific time queue from tomorrow onward, never
        // today. The `withTime > date` clause inside still filters out
        // candidates whose time-of-day has already passed when `date`
        // includes a non-zero time component, so we don't accidentally
        // schedule past-due notifications.
        var candidate = date
        for _ in 0..<8 {
            if allowedWeekdays.contains(calendar.component(.weekday, from: candidate)) {
                var components = calendar.dateComponents([.year, .month, .day], from: candidate)
                components.hour = hour
                components.minute = minute
                components.second = 0
                if let withTime = calendar.date(from: components), withTime > date {
                    return withTime
                }
            }
            candidate = calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
        }
        return calendar.date(byAdding: .weekOfYear, value: 1, to: date) ?? date
    }

    /// Monthly: fires on `dayOfMonth` (clamped for Feb / 30-day months)
    /// at the time-of-day of `anchor`. Previously hard-coded to 9am
    /// regardless of the rule's specified time — meaning a "1st of the
    /// month at 6pm rent reminder" would fire at 9am, ignoring user
    /// intent. Now respects the anchor's hour/minute.
    nonisolated private static func nextMonthly(
        strictlyAfter date: Date,
        dayOfMonth: Int,
        anchoredTo anchor: Date,
        calendar: Calendar
    ) -> Date {
        let hour = calendar.component(.hour, from: anchor)
        let minute = calendar.component(.minute, from: anchor)

        // Try this month at dayOfMonth (clamped to month length).
        var components = calendar.dateComponents([.year, .month], from: date)
        components.hour = hour
        components.minute = minute
        components.second = 0

        if let monthStart = calendar.date(from: components),
           let range = calendar.range(of: .day, in: .month, for: monthStart) {
            let clampedDay = min(dayOfMonth, range.count)
            components.day = clampedDay
            if let candidate = calendar.date(from: components), candidate > date {
                return candidate
            }
        }

        // Otherwise, next month at dayOfMonth (clamped).
        let nextMonth = calendar.date(byAdding: .month, value: 1, to: date) ?? date
        var nextComponents = calendar.dateComponents([.year, .month], from: nextMonth)
        nextComponents.hour = hour
        nextComponents.minute = minute
        nextComponents.second = 0
        if let nextMonthStart = calendar.date(from: nextComponents),
           let range = calendar.range(of: .day, in: .month, for: nextMonthStart) {
            nextComponents.day = min(dayOfMonth, range.count)
            return calendar.date(from: nextComponents) ?? nextMonth
        }
        return nextMonth
    }

    /// Yearly: fires on the same month + day as the anchor (start date),
    /// every year. Falls back to clamped end-of-month for Feb 29 anchors.
    nonisolated private static func nextYearly(
        strictlyAfter date: Date,
        anchoredTo anchor: Date,
        calendar: Calendar
    ) -> Date {
        let anchorComponents = calendar.dateComponents([.month, .day, .hour, .minute], from: anchor)
        var components = calendar.dateComponents([.year], from: date)
        components.month = anchorComponents.month
        components.day = anchorComponents.day
        components.hour = anchorComponents.hour ?? 9
        components.minute = anchorComponents.minute ?? 0
        components.second = 0

        // Try this year first.
        if let candidate = calendar.date(from: components), candidate > date {
            return candidate
        }

        // Otherwise, next year.
        if let year = components.year {
            components.year = year + 1
            if let candidate = calendar.date(from: components) {
                return candidate
            }
        }
        return calendar.date(byAdding: .year, value: 1, to: date) ?? date
    }

    /// Custom: stride forward from the anchor in fixed-unit jumps until
    /// landing strictly after `date`. Time-of-day is preserved from the
    /// anchor so "every 2 weeks" fires at the same hour each occurrence.
    ///
    /// Walks forward via the calendar component rather than naive seconds
    /// so DST/calendar-month boundaries are handled correctly (months
    /// have varying lengths; date arithmetic on raw intervals would
    /// drift over the year).
    nonisolated private static func nextCustom(
        strictlyAfter date: Date,
        anchoredTo anchor: Date,
        interval: Int,
        unit: CustomIntervalUnit,
        calendar: Calendar
    ) -> Date {
        var candidate = anchor
        // Stride forward in `interval` × unit jumps until we pass `date`.
        // Capped at 10,000 iterations as a safety guard against pathological
        // intervals (e.g. interval=0 would loop forever; we already clamp
        // at the call site but defense-in-depth is cheap).
        var iterations = 0
        while candidate <= date && iterations < 10_000 {
            guard let next = calendar.date(
                byAdding: unit.calendarComponent,
                value: interval,
                to: candidate
            ) else { break }
            candidate = next
            iterations += 1
        }
        return candidate
    }

    // MARK: - Transaction creation

    /// Creates the rule's payload (expense or transfer) and inserts it
    /// into the given context. Marked `internal` (no access level) so the
    /// notification-response handler can call it when the user taps
    /// "Log it" on a confirmation notification.
    /// `scheduled` is the occurrence's due date (defaults to `date`), which
    /// keys its id: two phones generating it before they sync make one record.
    /// Automatic generation skips an occurrence that exists or was deleted; a
    /// `manual` log skips one already logged and re-logs a deleted one under a new id.
    /// The record is never dated in the future: `scheduled` says which occurrence it
    /// covers, `date` when the money moved. Returns its id, or nil when skipped.
    @discardableResult
    nonisolated static func createTransaction(rule: RecurringRule, date: Date, in context: ModelContext, fallbackName: String? = nil,
                                              customAmount: Double? = nil, scheduled: Date? = nil, manual: Bool = false) -> UUID? {
        let isTransfer = rule.kind != .expense
        guard hasAmount(rule, customAmount) else { return nil }
        guard let id = occurrenceID(rule: rule, scheduled: scheduled ?? date, transfer: isTransfer, manual: manual, in: context) else { return nil }
        let date = min(date, .now)
        let effectiveAmount = customAmount ?? rule.amount
        switch rule.kind {
        case .expense:
            var merchantName = (rule.merchant?.trimmingCharacters(in: .whitespaces).isEmpty == false)
                ? rule.merchant! : rule.name
            if merchantName.isEmpty, let fallback = fallbackName, !fallback.isEmpty {
                merchantName = fallback
            }
            let itemName = (rule.note?.trimmingCharacters(in: .whitespaces).isEmpty == false)
                ? rule.note : rule.name
            let expense = Expense(
                amount: effectiveAmount,
                date: date,
                merchant: merchantName,
                note: itemName,
                source: .recurring,
                category: rule.category,
                account: rule.account
            )
            expense.id = id
            expense.recurringRule = rule
            if RecurringRule.emiInstallmentTotal(isEMI: rule.isEMI, installmentTotal: rule.installmentTotal, note: rule.note) > 0 {
                // Stored so emiLabel needn't walk generatedExpenses on every row render.
                // Same count emiLabel used to compute; own row excluded in case the inverse is already linked.
                expense.emiInstallment = rule.generatedExpenses.filter { $0.id != id && $0.date <= date }.count + 1
            }
            context.insert(expense)

        case .transfer, .cardPayment:
            let transferKind: TransferKind = (rule.kind == .cardPayment) ? .cardBillPayment : .generic
            let transfer = Transfer(
                amount: effectiveAmount,
                fromAccount: rule.fromAccount,
                toAccount: rule.toAccount,
                date: date,
                kind: transferKind,
                note: rule.note
            )
            transfer.id = id
            transfer.recurringRule = rule
            context.insert(transfer)
        }
        return id
    }

    /// The one way to log an occurrence by hand: records the payment on `paidOn`,
    /// marks `due` handled, and leaves the caller to save. Returns the record's id,
    /// or nil when that occurrence was already logged, or stays due because no amount was given.
    @discardableResult
    nonisolated static func logOccurrence(rule: RecurringRule, due: Date, paidOn: Date, in context: ModelContext,
                                          fallbackName: String? = nil, customAmount: Double? = nil) -> UUID? {
        guard hasAmount(rule, customAmount) else { return nil }
        let id = createTransaction(rule: rule, date: paidOn, in: context, fallbackName: fallbackName,
                                   customAmount: customAmount, scheduled: due, manual: true)
        if rule.lastGeneratedDate.map({ $0 < due }) ?? true { rule.lastGeneratedDate = due }
        if rule.isBill { rule.lastPaidDate = .now }
        return id
    }

    nonisolated private static func hasAmount(_ rule: RecurringRule, _ entered: Double?) -> Bool {
        entered.map { $0 > 0 } ?? !rule.asksAmount
    }

    /// Payments a new rule already has behind it, oldest first, today's included: every one
    /// since its start date. A monthly rule started today whose day passed in the last two
    /// weeks counts that one too, since the start date was probably just left at today.
    nonisolated static func passedDueDates(forNew rule: RecurringRule, now: Date = .now, calendar: Calendar = .current) -> [Date] {
        func due(since day: Date) -> [Date] {
            var dates: [Date] = []
            var next = nextOccurrence(strictlyAfter: boundaryIncludingStart(day, calendar: calendar), rule: rule, calendar: calendar)
            while next <= endOfDay(now, calendar: calendar), dates.count < 366 {
                if let endDate = rule.endDate, next > endDate { break }
                dates.append(next)
                next = occurrence(after: next, for: rule, calendar: calendar)
            }
            return dates
        }
        let sinceStart = due(since: rule.startDate)
        guard sinceStart.isEmpty, rule.frequency == .monthly, calendar.isDate(rule.startDate, inSameDayAs: now),
              let recently = calendar.date(byAdding: .day, value: -14, to: now) else { return sinceStart }
        return due(since: recently)
    }

    /// A late payment could have been made on its due day or any day since, so the user is
    /// asked. Daily items (milk, lunch) happened on their day.
    nonisolated static func asksPaidDate(for rule: RecurringRule, due: Date, now: Date = .now, calendar: Calendar = .current) -> Bool {
        due < calendar.startOfDay(for: now) && !rule.isDaily
    }

    /// When a payment most likely happened: a bill is marked paid as it's paid, anything
    /// else (lunch, milk) happened on its day. Never in the future.
    nonisolated static func defaultPaidDate(for rule: RecurringRule, due: Date, now: Date = .now) -> Date {
        rule.isBill ? now : min(due, now)
    }

    /// The occurrence's stable id, a fresh one for a deliberate re-log of a
    /// deleted one, or nil to skip. Deletes are hard here, so "deleted" comes
    /// from sync's ledger (which only knows when sync is on).
    nonisolated static func occurrenceID(rule: RecurringRule, scheduled: Date, transfer: Bool, manual: Bool, in context: ModelContext) -> UUID? {
        let stable = StableID.occurrence(ruleID: rule.id, scheduled: scheduled)
        let live: Bool
        if transfer {
            var d = FetchDescriptor<Transfer>(predicate: #Predicate { $0.id == stable })
            d.fetchLimit = 1
            live = ((try? context.fetchCount(d)) ?? 0) > 0
        } else {
            var d = FetchDescriptor<Expense>(predicate: #Predicate { $0.id == stable })
            d.fetchLimit = 1
            live = ((try? context.fetchCount(d)) ?? 0) > 0
        }
        if live { return nil }
        if SyncLedger.load().entries[stable.uuidString.lowercased()]?.deleted == true {
            return manual ? UUID() : nil
        }
        return stable
    }

    // MARK: - Public helpers

    /// Everything up to here is handled. Whole days: a rule fires at most once a day, and
    /// the log paths store different times of day (9 AM alerts, midnight, the rule's own time).
    nonisolated static func handledUpTo(_ rule: RecurringRule, calendar: Calendar = .current) -> Date {
        if let last = rule.lastGeneratedDate { return endOfDay(last, calendar: calendar) }
        if rule.isBill, let paid = rule.lastPaidDate { return max(rule.startDate, endOfDay(paid, calendar: calendar)) }
        return rule.startDate
    }

    /// The `lastGeneratedDate` for a new rule whose start date is itself a due date. Without
    /// it the walk begins strictly after the start date and the first payment never exists.
    nonisolated static func boundaryIncludingStart(_ startDate: Date, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: startDate).addingTimeInterval(-1)
    }

    /// False for a new rule that only has its starting boundary.
    nonisolated static func hasHandledOccurrence(_ rule: RecurringRule, calendar: Calendar = .current) -> Bool {
        guard let last = rule.lastGeneratedDate else { return false }
        return last >= calendar.startOfDay(for: rule.startDate)
    }

    /// The occurrence waiting to be paid: the oldest overdue one, today's, or the next.
    /// The list, badge, reminders and "Paid" all use this, so they can't disagree.
    nonisolated static func pendingDate(for rule: RecurringRule, now: Date = .now, calendar: Calendar = .current) -> Date? {
        if rule.isPaused { return nil }
        if let endDate = rule.endDate, endDate < now { return nil }
        let next = nextOccurrence(strictlyAfter: handledUpTo(rule, calendar: calendar), rule: rule, calendar: calendar)
        if let endDate = rule.endDate, next > endDate { return nil }
        return next
    }

    /// The next unhandled occurrence from today on. Reminders use this rather than
    /// `pendingDate`, so one old unpaid month doesn't silence every later one.
    nonisolated static func reminderDate(for rule: RecurringRule, now: Date = .now, calendar: Calendar = .current) -> Date? {
        if rule.isPaused { return nil }
        let from = max(handledUpTo(rule, calendar: calendar), calendar.startOfDay(for: now).addingTimeInterval(-1))
        let next = nextOccurrence(strictlyAfter: from, rule: rule, calendar: calendar)
        if let endDate = rule.endDate, next > endDate { return nil }
        return next
    }

    /// The occurrence that follows `due`.
    nonisolated static func occurrence(after due: Date, for rule: RecurringRule, calendar: Calendar = .current) -> Date {
        nextOccurrence(strictlyAfter: endOfDay(due, calendar: calendar), rule: rule, calendar: calendar)
    }

    nonisolated private static func endOfDay(_ date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return (calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)).addingTimeInterval(-1)
    }

    /// Returns all past-due, unhandled occurrence dates for a rule.
    /// These are dates between lastGeneratedDate and now where the rule
    /// should have fired but wasn't logged or skipped.
    static func overdueDates(for rule: RecurringRule) -> [Date] {
        if rule.isPaused { return [] }
        if let endDate = rule.endDate, endDate < .now { return [] }
        let calendar = Calendar.current
        let now = Date.now
        var from = handledUpTo(rule, calendar: calendar)
        var overdue: [Date] = []
        var iterations = 0
        while iterations < 366 {
            let next = nextOccurrence(strictlyAfter: from, rule: rule, calendar: calendar)
            if let endDate = rule.endDate, next > endDate { break }
            if next > now { break }
            overdue.append(next)
            from = next
            iterations += 1
        }
        return overdue
    }

    /// Computes the next upcoming due date for a rule. Used by the UI to
    /// display "Next: 5 Jun".
    /// Returns the next due date strictly in the future relative to `now`.
    /// For the home screen this means: today's 1pm lunch won't appear as
    /// "upcoming" at 8pm — we step forward to tomorrow's 1pm instead.
    ///
    /// **Why the loop**: `nextOccurrence` returns the next slot after
    /// `lastGeneratedDate ?? startDate`, which may be in the past if the
    /// rule fires daily and today's slot already passed. We need to walk
    /// forward through occurrences until we find one that hasn't fired
    /// yet. Capped at 366 iterations (one year of daily slots) as a safety
    /// guard — a misconfigured rule shouldn't be able to spin forever.
    nonisolated static func nextDueDate(for rule: RecurringRule) -> Date? {
        if rule.isPaused { return nil }
        if let endDate = rule.endDate, endDate < .now { return nil }
        let calendar = Calendar.current
        let now = Date.now
        var from = handledUpTo(rule, calendar: calendar)
        var iterations = 0
        while iterations < 366 {
            let next = nextOccurrence(strictlyAfter: from, rule: rule, calendar: calendar)
            if let endDate = rule.endDate, next > endDate { return nil }
            // Future occurrence found — return it.
            if next > now { return next }
            // Past-due — advance and try again. For daily rules this
            // converges in one or two iterations; for weekly the worst
            // case is 7 (today's slot already passed, next week's is
            // what we want); for monthly worst case is ~31.
            from = next
            iterations += 1
        }
        return nil
    }

    /// Mark a specific occurrence of a rule as "handled" without creating
    /// an expense. Used when the user taps Skip on a confirmation
    /// notification or the Skip button in the home upcoming row.
    ///
    /// **Semantics.** `lastGeneratedDate` is the field that the engine
    /// uses as the boundary between "already processed" and "still to do."
    /// `nextDueDate` returns the first occurrence strictly after this
    /// field. So bumping it to the skipped date makes the engine treat
    /// the skipped occurrence as resolved — the home screen indicator
    /// disappears, and the next occurrence (tomorrow / next week / etc.)
    /// surfaces in its place.
    ///
    /// The field name says "generated" for backward-compat; the meaning is
    /// closer to "last handled" once skip is taken into account. No new
    /// data column was added — skip uses the same boundary as log.
    static func skipOccurrence(rule: RecurringRule, dueDate: Date) {
        // Only advance the marker; don't go backward. Multiple skip taps
        // for the same date should be idempotent, and we should never
        // backtrack a previously-logged date.
        if let last = rule.lastGeneratedDate, last >= dueDate { return }
        rule.lastGeneratedDate = dueDate
    }
}
