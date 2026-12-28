import SwiftUI
import SwiftData

// MARK: - List View

/// Top-level Recurring screen reached from Settings → Recurring (and the
/// Upcoming section on Home). Lists every rule grouped by active/paused
/// state. Tap a row to edit; "+" toolbar to add a new rule.
struct RecurringRulesView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \RecurringRule.createdAt) private var allRules: [RecurringRule]
    @Query(sort: \Category.sortOrder) private var allCategories: [Category]
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var allAccounts: [Account]
    @PrimaryCurrency private var currencyCode

    /// Rules beyond the Free cap after a downgrade ("Paused · Plus").
    private var pausedRuleIDs: Set<UUID> {
        EntitlementsStore.shared.pausedIDs(
            .recurring,
            items: allRules.map { (id: $0.id, createdAt: $0.createdAt) }
        )
    }

    @State private var showingAdd = false
    @State private var showingAddEMI = false
    @State private var editingRule: RecurringRule?
    @State private var ruleToDelete: RecurringRule?
    @State private var showingDeleteConfirm = false
    @State private var ruleToLog: RecurringRule?
    @State private var logDate: Date?
    @State private var showingVariableAmountSheet = false
    @State private var variableAmount: Double = 0
    @State private var sheetLogDate: Date = .now
    /// For a late payment: nil until the user says when it was paid.
    @State private var paidWhen: PaidWhen?
    /// The payment just logged: named with its date, and open to Undo or a new date.
    @State private var logged: LoggedPayment?
    @State private var redating: LoggedPayment?
    /// A rule just created with "Not yet", which turned on asking.
    @State private var leftDue: LeftDuePayment?

    let showOnlyOverdue: Bool

    init(showOnlyOverdue: Bool = false) {
        self.showOnlyOverdue = showOnlyOverdue
    }

    private var activeRules: [RecurringRule] { allRules.filter { !$0.isPaused && !$0.hasEnded() } }
    private var pausedRules: [RecurringRule] { allRules.filter { $0.isPaused && !$0.hasEnded() } }
    /// Past their end date or fully paid EMIs: kept for history, last in the list.
    private var endedRules: [RecurringRule] {
        allRules.filter { $0.hasEnded() }.sorted { ($0.endDate ?? .distantPast) > ($1.endDate ?? .distantPast) }
    }

    private var monthlySubtitle: String {
        let total = monthlyTotal(for: activeRules)
        guard total > 0 else { return "" }
        return "~\(Currency.format(total.rounded(), code: currencyCode))/month"
    }

    private var overdueRules: [RecurringRule] {
        allRules.filter { rule in
            !rule.isPaused && !RecurringEngine.overdueDates(for: rule).isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if showOnlyOverdue {
                    if overdueRules.isEmpty {
                        ScrollView { emptyState.padding(.horizontal, Spacing.md).padding(.vertical, Spacing.sm) }
                    } else {
                        ruleList(sections: [("Overdue", overdueRules)])
                    }
                } else if allRules.isEmpty {
                    ScrollView { emptyState.padding(.horizontal, Spacing.md).padding(.vertical, Spacing.sm) }
                } else {
                    let groups = MonthGroups(activeRules)
                    ruleList(sections:
                        (groups.due.isEmpty ? [] : [("Due this month", groups.due)])
                        + (groups.paid.isEmpty ? [] : [("Paid this month", groups.paid)])
                        + (groups.later.isEmpty ? [] : [("Later", groups.later)])
                        + (pausedRules.isEmpty ? [] : [("Paused", pausedRules)])
                        + (endedRules.isEmpty ? [] : [("Ended", endedRules)])
                    )
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(showOnlyOverdue ? "Overdue" : "Recurring")
            .tulaNavigationSubtitle(showOnlyOverdue ? "" : monthlySubtitle)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                if !showOnlyOverdue {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                showingAdd = true
                            } label: {
                                Label("Recurring Payment", systemImage: "repeat")
                            }
                            Button {
                                showingAddEMI = true
                            } label: {
                                Label("EMI", systemImage: "calendar.badge.clock")
                            }
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Add")
                    }
                }
            }
            .sheet(isPresented: $showingAdd) {
                RecurringRuleFormView(onLogged: { logged = $0 }, onLeftDue: { leftDue = $0 })
            }
            .sheet(isPresented: $showingAddEMI) {
                EMISetupSheet(
                    accounts: allAccounts.filter { !$0.isArchived },
                    categories: allCategories.filter { !$0.isArchived },
                    currencyCode: currencyCode,
                    title: "New EMI"
                )
            }
            .sheet(item: $editingRule) { rule in
                RecurringRuleFormView(rule: rule)
            }
            .sheet(isPresented: $showingVariableAmountSheet) {
                variableAmountSheet
            }
            .sheet(item: $redating) { payment in
                PaidDateSheet(paidOn: payment.paidOn) { day in
                    payment.move(to: day, in: context)
                    logged = payment.dated(day)
                }
            }
            .overlay(alignment: .bottom) {
                if let logged {
                    LoggedPaymentBanner(
                        payment: logged,
                        currencyCode: currencyCode,
                        onUndo: { undo(logged) },
                        onChangeDate: { redating = logged }
                    )
                    .padding(.horizontal, Spacing.lg)
                    .padding(.bottom, Spacing.md)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    // Held while the date is being changed; restarts for each new payment or date.
                    .task(id: redating == nil ? logged.bannerID : nil) {
                        guard redating == nil else { return }
                        try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning ? 14 : 7))
                        if !Task.isCancelled { self.logged = nil }
                    }
                } else if let leftDue {
                    LeftDueBanner(payment: leftDue)
                        .padding(.horizontal, Spacing.lg)
                        .padding(.bottom, Spacing.md)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .task(id: leftDue.id) {
                            try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning ? 14 : 7))
                            if !Task.isCancelled { self.leftDue = nil }
                        }
                }
            }
            .animation(AppAnimation.adaptive(AppAnimation.snappy), value: logged?.bannerID)
            .animation(AppAnimation.adaptive(AppAnimation.snappy), value: leftDue?.id)
        }
        .presentationDragIndicator(.hidden)
    }

    // MARK: - Native List

    /// Uses a native `List` so `.swipeActions` work perfectly with
    /// scrolling — no gesture conflicts, standard iOS discoverability.
    private func ruleList(sections: [(title: String, rules: [RecurringRule])]) -> some View {
        List {
            ForEach(sections, id: \.title) { section in
                Section {
                    ForEach(section.rules) { rule in
                        Button {
                            Haptics.tap()
                            editingRule = rule
                        } label: {
                            RuleRow(rule: rule)
                                .overlay(alignment: .topTrailing) {
                                    if pausedRuleIDs.contains(rule.id) {
                                        PausedPlanBadge()
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            if !rule.isPaused && !rule.hasEnded() {
                                Button {
                                    markPaid(rule)
                                } label: {
                                    Label("Paid", systemImage: "checkmark.circle.fill")
                                }
                                .tint(.green)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                ruleToDelete = rule
                                showingDeleteConfirm = true
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(.red)

                            if !rule.isPaused && !rule.hasEnded() {
                                Button {
                                    skipNextOccurrence(rule)
                                } label: {
                                    Label("Skip", systemImage: "forward.fill")
                                }
                                .tint(.orange)
                            }
                        }
                        .contextMenu {
                            if rule.hasEnded() {
                                Button { editingRule = rule } label: {
                                    Label("Extend End Date", systemImage: "calendar.badge.plus")
                                }
                            } else if !rule.isPaused {
                                Button { markPaid(rule) } label: {
                                    Label("Mark Paid", systemImage: "checkmark.circle.fill")
                                }
                                Button { skipNextOccurrence(rule) } label: {
                                    Label("Skip Next", systemImage: "forward.fill")
                                }
                                Button { snoozeRule(rule, days: 7) } label: {
                                    Label("Snooze 1 Week", systemImage: "moon.zzz.fill")
                                }
                                Button { snoozeRule(rule, days: 30) } label: {
                                    Label("Snooze 1 Month", systemImage: "calendar.badge.clock")
                                }
                            } else {
                                Button { resumeRule(rule) } label: {
                                    Label("Resume Now", systemImage: "play.fill")
                                }
                            }
                            Divider()
                            Button { Haptics.tap(); editingRule = rule } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                ruleToDelete = rule
                                showingDeleteConfirm = true
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text(section.title)
                        .font(.tula(.subheadline, weight: .medium))
                }
            }
        }
        .listStyle(.insetGrouped)
        // Container-level ALERTS (not per-row confirmationDialogs). Per-row
        // attachment auto-dismissed on list re-renders; a container-level
        // confirmationDialog anchored as a popover on iPad. An alert is centered
        // (no anchoring), idiomatic for a destructive confirm, and stable here.
        .alert(
            "Delete this rule?",
            isPresented: Binding(
                get: { showingDeleteConfirm && ruleToDelete != nil },
                set: { if !$0 { showingDeleteConfirm = false; ruleToDelete = nil } }
            ),
            presenting: ruleToDelete
        ) { rule in
            Button("Delete", role: .destructive) { deleteRule(rule) }
            Button("Cancel", role: .cancel) { }
        } message: { rule in
            Text("“\(rule.name)” will be permanently removed.")
        }
    }

    /// Amount and paid date, for a payment that isn't simply "due today, usual amount":
    /// late, early, or an amount that varies.
    private var variableAmountSheet: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text(ruleToLog?.name ?? "Amount")
                            .foregroundStyle(.secondary)
                        Spacer()
                        FormattedAmountField(
                            value: $variableAmount,
                            currencyCode: currencyCode,
                            placeholder: "0"
                        )
                    }
                } header: {
                    Text("Amount")
                        .font(.tula(.subheadline, weight: .medium))
                } footer: {
                    Group {
                        if let rule = ruleToLog, rule.amount > 0 {
                            Text("Last recorded: \(Currency.format(rule.amount, code: currencyCode))")
                        }
                    }
                    .font(.tula(.footnote))
                }

                Section {
                    if let logDate, asksWhen {
                        PaidWhenRows(due: logDate, when: $paidWhen, other: $sheetLogDate)
                    } else {
                        if let logDate {
                            LabeledContent("Due", value: logDate.formatted(.dateTime.day().month(.abbreviated).year()))
                        }
                        DatePicker("Paid on", selection: $sheetLogDate, in: ...Date.now, displayedComponents: .date)
                        DatePicker("Time", selection: $sheetLogDate, in: ...Date.now, displayedComponents: .hourAndMinute)
                    }
                } header: {
                    Text(asksWhen ? "When did you pay?" : "When")
                        .font(.tula(.subheadline, weight: .medium))
                } footer: {
                    Text(paidSheetFooter)
                        .font(.tula(.footnote))
                }
            }
            .navigationTitle("Log Payment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingVariableAmountSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Log") {
                        guard let rule = ruleToLog, let due = logDate else { return }
                        let paidOn = asksWhen ? paidWhen?.date(due: due, other: sheetLogDate) : sheetLogDate
                        guard let paidOn else { return }
                        logPayment(rule, due: due, paidOn: paidOn, amount: variableAmount)
                        showingVariableAmountSheet = false
                    }
                    .fontWeight(.semibold)
                    .disabled(variableAmount <= 0 || (asksWhen && paidWhen == nil))
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Skips what's waiting: every overdue occurrence, or else the next one. The date is
    /// marked handled, so it can't come back as overdue or be logged later.
    private func skipNextOccurrence(_ rule: RecurringRule) {
        guard let due = RecurringEngine.overdueDates(for: rule).last ?? RecurringEngine.pendingDate(for: rule) else { return }
        withAnimation(AppAnimation.snappy) {
            RecurringEngine.skipOccurrence(rule: rule, dueDate: due)
            context.safeSave()
        }
        if rule.isBill {
            BillReminderEngine.cancelBillNotifications(for: rule.id)
        }
        // Clears the skipped day's alert and queues the ones after it.
        NotificationManager.cancelConfirmations(for: rule.id)
        RecurringEngine.generateMissingInBackground(context.container)
        Haptics.success()
    }

    /// Snoozes the rule for the given number of days from now.
    private func snoozeRule(_ rule: RecurringRule, days: Int) {
        let resumeDate = Calendar.current.date(byAdding: .day, value: days, to: .now) ?? .now
        withAnimation(AppAnimation.snappy) {
            rule.isPaused = true
            rule.pausedUntil = resumeDate
            context.safeSave()
        }
        NotificationManager.cancelConfirmations(for: rule.id)
        Haptics.success()
    }

    /// Immediately resumes a paused rule.
    private func resumeRule(_ rule: RecurringRule) {
        withAnimation(AppAnimation.snappy) {
            rule.isPaused = false
            rule.pausedUntil = nil
            context.safeSave()
        }
        RecurringEngine.generateMissingInBackground(context.container)
        Haptics.success()
    }

    private func deleteRule(_ rule: RecurringRule) {
        withAnimation(AppAnimation.snappy) {
            ModelDeletion.delete(rule, in: context)
            context.safeSave()
            WidgetRefresh.refresh(using: context)
        }
        Haptics.success()
    }

    /// Due today at its usual amount: logged straight away, and the banner names the date.
    /// Late, early or a varying amount: the sheet asks, since the date isn't obvious.
    private func markPaid(_ rule: RecurringRule) {
        guard let due = RecurringEngine.pendingDate(for: rule) else { return }
        if Calendar.current.isDateInToday(due), !rule.isVariable, rule.amount > 0 {
            logPayment(rule, due: due, paidOn: .now)
            return
        }
        ruleToLog = rule
        logDate = due
        variableAmount = rule.isVariable || rule.amount == 0
            ? SmartAmountPredictor.predict(for: rule, on: due).amount
            : rule.amount
        sheetLogDate = RecurringEngine.defaultPaidDate(for: rule, due: due)
        paidWhen = nil
        showingVariableAmountSheet = true
    }

    private func logPayment(_ rule: RecurringRule, due: Date, paidOn: Date, amount: Double? = nil) {
        Haptics.success()
        withAnimation(AppAnimation.snappy) {
            logged = LoggedPayment.log(rule, due: due, paidOn: paidOn, amount: amount, in: context)
        }
    }

    private func undo(_ payment: LoggedPayment) {
        Haptics.warning()
        withAnimation(AppAnimation.snappy) {
            payment.undo(in: context)
            logged = nil
        }
    }

    private var asksWhen: Bool {
        guard let rule = ruleToLog, let due = logDate else { return false }
        return RecurringEngine.asksPaidDate(for: rule, due: due)
    }

    /// Which payment this covers and when the next one is.
    private var paidSheetFooter: String {
        guard let rule = ruleToLog, let due = logDate else { return "" }
        let next = RecurringEngine.occurrence(after: due, for: rule).formatted(.dateTime.day().month(.abbreviated))
        let early = due > .now && !Calendar.current.isDateInToday(due)
        return early ? "You're paying early. Next due \(next)." : "Next due \(next)."
    }

    private func monthlyTotal(for rules: [RecurringRule]) -> Double {
        rules
            .filter { $0.kind == .expense && !$0.isPaused }
            .reduce(0.0) { sum, rule in
                switch rule.frequency {
                case .weekly:
                    return sum + rule.amount * 4.33
                case .monthly:
                    return sum + rule.amount
                case .yearly:
                    return sum + rule.amount / 12.0
                case .custom:
                    switch rule.customUnit {
                    case .day:
                        return sum + rule.amount * (30.0 / Double(max(rule.customInterval, 1)))
                    case .week:
                        return sum + rule.amount * (4.33 / Double(max(rule.customInterval, 1)))
                    case .month:
                        return sum + rule.amount / Double(max(rule.customInterval, 1))
                    case .year:
                        return sum + rule.amount / (12.0 * Double(max(rule.customInterval, 1)))
                    }
                }
            }
    }

    private var emptyState: some View {
        VStack(spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(Color.tulaBrandFallback.opacity(0.10))
                    .frame(width: 64, height: 64)
                Image(systemName: "calendar.badge.clock")
                    .font(.tula(.title))
                    .foregroundStyle(Color.tulaBrandFallback)
            }
            VStack(spacing: 4) {
                Text("No recurring rules yet")
                    .font(.tula(.subheadline, weight: .semibold))
                Text("Add subscriptions, rent, bills or EMIs\nso they auto-log each month")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xxl)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
    }
}

// MARK: - Row

private struct RuleRow: View {
    let rule: RecurringRule
    @PrimaryCurrency private var currencyCode

    private var icon: String {
        switch rule.kind {
        case .expense:     return rule.category?.iconKey ?? "circle.fill"
        case .transfer:    return "arrow.left.arrow.right"
        case .cardPayment: return "creditcard.fill"
        }
    }

    private var color: Color {
        switch rule.kind {
        case .expense:     return Color(hex: rule.category?.colorHex ?? "#888888")
        case .transfer:    return .blue
        case .cardPayment: return Color.tulaBrandFallback
        }
    }

    private var subtitle: String {
        if rule.hasEnded() {
            if rule.isEMI, rule.installmentTotal > 0, rule.installmentsPaid >= rule.installmentTotal {
                return "Paid off · \(rule.installmentTotal) installments"
            }
            if let end = rule.endDate {
                return "Ended \(end.formatted(.dateTime.day().month(.abbreviated).year())) · \(rule.cadenceLabel)"
            }
        }
        if rule.isPaused {
            // Show resume date when set — gives the user context about
            // when the rule will start producing transactions again.
            if let until = rule.pausedUntil, until > .now {
                let untilStr = until.formatted(.dateTime.day().month(.abbreviated))
                return "Paused · resumes \(untilStr)"
            }
            return "Paused"
        }
        if hasOrphanedRelationship {
            switch rule.kind {
            case .expense:     return "Missing category or account"
            case .transfer, .cardPayment: return "Missing linked account"
            }
        }
        if rule.isEMI {
            let left = Currency.format(rule.outstandingAmount, code: currencyCode)
            let progress = "EMI \(rule.installmentsPaid)/\(rule.installmentTotal) paid"
            return rule.outstandingAmount > 0 ? "\(progress) · \(left) left" : "\(progress) · done"
        }
        if rule.isBill {
            // The badge has the countdown; this has the date.
            guard let due = RecurringEngine.pendingDate(for: rule) else { return rule.cadenceLabel.capitalized }
            // Once it's due, say why Tula hasn't logged it.
            let waits = rule.confirmationRequired && (due < .now || Calendar.current.isDateInToday(due))
            return "Due \(due.formatted(.dateTime.day().month(.abbreviated))) · \(waits ? "asks first" : rule.cadenceLabel)"
        }
        if let next = RecurringEngine.pendingDate(for: rule) {
            let nextStr = next.formatted(.dateTime.day().month(.abbreviated))
            if Calendar.current.isDateInToday(next) { return "Due today · \(rule.cadenceLabel)" }
            return "\(next < .now ? "Not logged" : "Next"): \(nextStr) · \(rule.cadenceLabel)"
        }
        return rule.cadenceLabel.capitalized
    }

    /// True when a relationship this rule depends on has been deleted.
    /// Expense rules need a category; transfer rules need from/to accounts.
    /// Only warns for rules that have actually generated transactions
    /// so brand-new rules aren't flagged.
    private var hasOrphanedRelationship: Bool {
        guard RecurringEngine.hasHandledOccurrence(rule) else { return false }
        switch rule.kind {
        case .expense:
            return rule.category == nil || rule.account == nil
        case .transfer, .cardPayment:
            return rule.fromAccount == nil || rule.toAccount == nil
        }
    }

    /// Urgency color for bill countdown — green (>3d), amber (1-3d), red (overdue).
    private var billUrgencyColor: Color? {
        guard rule.isBill, !rule.isPaused, !rule.hasEnded() else { return nil }
        switch BillReminderEngine.countdownColor(for: rule) {
        case .normal: return .green
        case .warning: return .orange
        case .urgent, .overdue: return .red
        }
    }

    var body: some View {
        // A row redraws from its model's deletion before the list drops it; never read a deleted model.
        if rule.isGone {
            EmptyView()
        } else {
            liveBody
        }
    }

    @ViewBuilder private var liveBody: some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.18))
                    .frame(width: 40, height: 40)
                Image(systemName: icon)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(color)
            }
            .overlay(alignment: .topTrailing) {
                if hasOrphanedRelationship {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .offset(x: 4, y: -4)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(rule.name)
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                if rule.isVariable {
                    Text("Varies")
                        .font(.tula(.footnote, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text(Currency.format(rule.amount, code: currencyCode))
                        .font(.tula(.subheadline, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(rule.isPaused ? .tertiary : .primary)
                }

                if let urgency = billUrgencyColor {
                    Text(BillReminderEngine.countdownLabel(for: rule))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(urgency, in: Capsule())
                }
            }
        }
        .padding(.vertical, Spacing.xs)
        .opacity(rule.isPaused || rule.hasEnded() ? 0.6 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(rule.name), \(rule.isVariable ? "variable amount" : Currency.format(rule.amount, code: currencyCode)), \(rule.cadenceLabel)")
    }
}

// MARK: - Form

/// Form for adding or editing a recurring rule.
///
/// Each Section is its own `some View` computed property. The main `body`
/// just stacks them inside a Form. Section bodies are deliberately kept
/// small — when too much logic lives inside one builder closure, the
/// Swift type-checker fails to infer Section's generic Content parameter
/// and emits a cascade of "missing argument label 'content:'" / "cannot
/// convert String to () -> Content" errors.
struct RecurringRuleFormView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode

    @Query(sort: \Category.sortOrder) private var allCategories: [Category]
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var allAccounts: [Account]

    /// Set by Delete; the delete runs once the sheet has gone. Deleting while it's still on screen
    /// lets SwiftUI re-render it (and the presenter's `item:` binding) from a deleted model, which
    /// crashes.
    @State private var deletePending = false

    let existingRule: RecurringRule?
    /// The first payment was logged while creating the rule.
    var onLogged: ((LoggedPayment) -> Void)?
    /// "Not yet" turned on asking for a rule that would have logged itself.
    var onLeftDue: ((LeftDuePayment) -> Void)?
    /// Set while asking about payments that are already due as the rule is created.
    @State private var passedDues: PassedDues?
    /// The sheet's answer, saved once the sheet has closed: the form can't close under it.
    @State private var firstPaymentAnswer: FirstPayment?

    // MARK: State

    @State private var name: String
    @State private var amount: Double
    @State private var kind: RecurringKind
    @State private var frequency: RecurringFrequency
    @State private var dayOfMonth: Int
    /// Weekdays the rule fires on (1=Sun ... 7=Sat). Only used when
    /// frequency == .weekly. Initialized from the rule's mask (or
    /// startDate's weekday for new rules / legacy single-day rules).
    @State private var weekdays: Set<Int>
    @State private var customInterval: Int
    @State private var customUnit: CustomIntervalUnit
    @State private var startDate: Date
    @State private var hasEndDate: Bool
    @State private var endDate: Date
    @State private var category: Category?
    @State private var account: Account?
    @State private var fromAccount: Account?
    @State private var toAccount: Account?
    @State private var merchant: String
    @State private var note: String
    @State private var isPaused: Bool
    @State private var confirmationRequired: Bool
    @State private var hasSpecificTime: Bool
    @State private var hasPauseEnd: Bool
    @State private var pauseUntil: Date
    @State private var isVariable: Bool
    @State private var isBill: Bool
    @State private var billDueDayOfMonth: Int
    @State private var reminderDaysBefore: Int
    @State private var notify: Bool
    @State private var showingDeleteConfirm = false

    init(rule: RecurringRule? = nil, onLogged: ((LoggedPayment) -> Void)? = nil,
         onLeftDue: ((LeftDuePayment) -> Void)? = nil) {
        self.existingRule = rule
        self.onLogged = onLogged
        self.onLeftDue = onLeftDue
        if let r = rule {
            _name = State(initialValue: r.name)
            _amount = State(initialValue: r.amount)
            _kind = State(initialValue: r.kind)
            _frequency = State(initialValue: r.frequency)
            _dayOfMonth = State(initialValue: r.dayOfMonth)
            let initialWeekdays: Set<Int> = {
                if !r.weekdaysSet.isEmpty { return r.weekdaysSet }
                return [Calendar.current.component(.weekday, from: r.startDate)]
            }()
            _weekdays = State(initialValue: initialWeekdays)
            _customInterval = State(initialValue: r.customInterval)
            _customUnit = State(initialValue: r.customUnit)
            _startDate = State(initialValue: r.startDate)
            _hasEndDate = State(initialValue: r.endDate != nil)
            _endDate = State(initialValue: r.endDate ?? .now.addingTimeInterval(60 * 60 * 24 * 365))
            _category = State(initialValue: r.category)
            _account = State(initialValue: r.account)
            _fromAccount = State(initialValue: r.fromAccount)
            _toAccount = State(initialValue: r.toAccount)
            _merchant = State(initialValue: r.merchant ?? "")
            _note = State(initialValue: r.note ?? "")
            _isPaused = State(initialValue: r.isPaused)
            _confirmationRequired = State(initialValue: r.confirmationRequired)
            _hasSpecificTime = State(initialValue: r.hasSpecificTime)
            _hasPauseEnd = State(initialValue: r.pausedUntil != nil)
            _pauseUntil = State(initialValue: r.pausedUntil ?? .now.addingTimeInterval(60 * 60 * 24 * 7))
            _isVariable = State(initialValue: r.isVariable)
            _isBill = State(initialValue: r.isBill)
            _billDueDayOfMonth = State(initialValue: max(r.dueDayOfMonth, 1))
            _reminderDaysBefore = State(initialValue: r.reminderDaysBefore)
            _notify = State(initialValue: r.notify)
        } else {
            _name = State(initialValue: "")
            _amount = State(initialValue: 0)
            _kind = State(initialValue: .expense)
            _frequency = State(initialValue: .monthly)
            _dayOfMonth = State(initialValue: Calendar.current.component(.day, from: .now))
            _weekdays = State(initialValue: Set(1...7))
            _customInterval = State(initialValue: 1)
            _customUnit = State(initialValue: .month)
            _startDate = State(initialValue: .now)
            _hasEndDate = State(initialValue: false)
            _endDate = State(initialValue: .now.addingTimeInterval(60 * 60 * 24 * 365))
            _category = State(initialValue: nil)
            _account = State(initialValue: nil)
            _fromAccount = State(initialValue: nil)
            _toAccount = State(initialValue: nil)
            _merchant = State(initialValue: "")
            _note = State(initialValue: "")
            _isPaused = State(initialValue: false)
            _confirmationRequired = State(initialValue: false)
            _hasSpecificTime = State(initialValue: false)
            _hasPauseEnd = State(initialValue: false)
            _pauseUntil = State(initialValue: .now.addingTimeInterval(60 * 60 * 24 * 7))
            _isVariable = State(initialValue: false)
            _isBill = State(initialValue: false)
            _billDueDayOfMonth = State(initialValue: Calendar.current.component(.day, from: .now))
            _reminderDaysBefore = State(initialValue: 3)
            _notify = State(initialValue: true)
        }
    }

    init(suggestion: RecurringSuggestion) {
        self.existingRule = nil
        _name = State(initialValue: suggestion.merchant)
        _amount = State(initialValue: suggestion.isVariable ? 0 : suggestion.lastAmount)
        _kind = State(initialValue: .expense)
        _frequency = State(initialValue: suggestion.frequency)
        _dayOfMonth = State(initialValue: suggestion.dayOfMonth)
        _weekdays = State(initialValue: suggestion.frequency == .weekly
            ? [Calendar.current.component(.weekday, from: .now)]
            : Set(1...7))
        _customInterval = State(initialValue: 1)
        _customUnit = State(initialValue: .month)
        _startDate = State(initialValue: .now)
        _hasEndDate = State(initialValue: false)
        _endDate = State(initialValue: .now.addingTimeInterval(60 * 60 * 24 * 365))
        _category = State(initialValue: suggestion.category)
        _account = State(initialValue: suggestion.account)
        _fromAccount = State(initialValue: nil)
        _toAccount = State(initialValue: nil)
        _merchant = State(initialValue: suggestion.merchant)
        _note = State(initialValue: "")
        _isPaused = State(initialValue: false)
        _confirmationRequired = State(initialValue: suggestion.isVariable)
        _hasSpecificTime = State(initialValue: false)
        _hasPauseEnd = State(initialValue: false)
        _pauseUntil = State(initialValue: .now.addingTimeInterval(60 * 60 * 24 * 7))
        _isVariable = State(initialValue: suggestion.isVariable)
        _isBill = State(initialValue: false)
        _billDueDayOfMonth = State(initialValue: suggestion.dayOfMonth)
        _reminderDaysBefore = State(initialValue: 3)
        _notify = State(initialValue: true)
    }

    private var isEditing: Bool { existingRule != nil }
    private var activeAccounts: [Account] { allAccounts.filter { !$0.isArchived } }
    private var activeCategories: [Category] { allCategories.filter { !$0.isArchived } }

    private var canSave: Bool {
        let nameOK = !name.trimmingCharacters(in: .whitespaces).isEmpty
        let amountOK = isVariable ? true : amount > 0
        if kind == .expense {
            return nameOK && amountOK && account != nil
        }
        return nameOK && amountOK
            && fromAccount != nil
            && toAccount != nil
            && fromAccount?.id != toAccount?.id
    }

    // MARK: Plan gating

    @Query private var planCountedRules: [RecurringRule]

    /// Beyond the Free cap after a downgrade: read-only, never deleted.
    private var isPausedByPlan: Bool {
        guard let existingRule else { return false }
        return EntitlementsStore.shared
            .pausedIDs(.recurring, items: planCountedRules.map { (id: $0.id, createdAt: $0.createdAt) })
            .contains(existingRule.id)
    }

    // MARK: Body

    var body: some View {
        PlanLimitGate(resource: .recurring, currentCount: planCountedRules.count, isCreating: !isEditing) {
            editor
        }
        .onDisappear(perform: finishPendingDelete)
    }

    private var editor: some View {
        NavigationStack {
            Form {
                if isPausedByPlan {
                    Section {
                        PausedPlanBanner(resource: .recurring)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                detailsSection
                billSection
                routingSection
                scheduleSection
                confirmationSection
                notifySection
                if isEditing {
                    pauseSection
                    deleteSection
                }
            }
            .navigationTitle(isEditing ? "Edit Rule" : (isBill ? "New Bill" : "New Rule"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: saveTapped)
                        .disabled(!canSave || isPausedByPlan)
                        .fontWeight(.semibold)
                }
            }
            .sheet(item: $passedDues, onDismiss: saveFirstPaymentAnswer) { passed in
                FirstPaymentSheet(
                    passed: passed,
                    onPaid: { firstPaymentAnswer = .paidOnTime(passed.dues) },
                    onNotYet: { firstPaymentAnswer = .due(from: passed.dues.first) },
                    onStartNext: { firstPaymentAnswer = .startFrom(passed.next) }
                )
            }
        }
    }

    // MARK: Sections

    private var detailsSection: some View {
        Section {
            TextField("Name (e.g. Rent, Netflix)", text: $name)
                .limitText($name, to: TextLimits.name)
                .textInputAutocapitalization(.words)
            if !isVariable {
                HStack {
                    Text("Amount")
                    Spacer()
                    FormattedAmountField(
                        value: $amount,
                        currencyCode: currencyCode,
                        placeholder: "0"
                    )
                }
            }
            Toggle(isOn: $isVariable.animation(.snappy(duration: 0.25))) {
                Text("Variable amount")
            }
            .onChange(of: isVariable) { _, newValue in
                if newValue {
                    confirmationRequired = true
                    amount = 0
                }
            }
            TextField("Merchant (optional)", text: $merchant)
                .limitText($merchant, to: TextLimits.merchant)
                .textInputAutocapitalization(.words)
            TextField("Note (optional)", text: $note, axis: .vertical)
                .limitText($note, to: TextLimits.note)
                .lineLimit(2...4)
        } header: {
            Text("Details")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Group {
                if isVariable {
                    Text("Amount varies each time (e.g. power bill, fuel). You'll enter the actual amount when logging.")
                } else if !merchant.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("Expenses will be logged under \"\(merchant.trimmingCharacters(in: .whitespaces))\" as merchant.")
                }
            }
            .font(.tula(.footnote))
        }
    }

    @ViewBuilder
    private var billSection: some View {
        Section {
            Toggle(isOn: $isBill.animation(.snappy(duration: 0.25))) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("This is a bill")
                        .font(.tula(.body))
                    Text("Get reminders before the due date")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
            }
            .onChange(of: isBill) { _, newValue in
                if newValue {
                    dayOfMonth = billDueDayOfMonth
                }
            }

            if isBill {
                Stepper(value: $billDueDayOfMonth, in: 1...31) {
                    Text("Due on day \(billDueDayOfMonth)")
                }
                .onChange(of: billDueDayOfMonth) { _, newValue in
                    dayOfMonth = newValue
                }

                Stepper(value: $reminderDaysBefore, in: 1...14) {
                    Text("Remind \(reminderDaysBefore) day\(reminderDaysBefore == 1 ? "" : "s") before")
                }
            }
        } header: {
            Text("Bill")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Group {
                if isBill {
                    Text("You'll receive a notification \(reminderDaysBefore) day\(reminderDaysBefore == 1 ? "" : "s") before day \(billDueDayOfMonth) each period.")
                }
            }
            .font(.tula(.footnote))
        }
    }

    @ViewBuilder
    private var routingSection: some View {
        Section {
            Picker("Type", selection: $kind) {
                Text("Expense").tag(RecurringKind.expense)
                Text("Card Payment").tag(RecurringKind.cardPayment)
                Text("Transfer").tag(RecurringKind.transfer)
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

            if kind == .expense {
                categoryPicker
                accountPicker(selection: $account, label: "Pay from")
            } else {
                accountPicker(selection: $fromAccount, label: "From")
                accountPicker(selection: $toAccount, label: "To")
            }
        } header: {
            Text("Type & Account")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    private var scheduleSection: some View {
        Section {
            frequencyPicker
            frequencyVariantRows
            startDateRow
            endDateToggleRow
            endDateDatePickerRow
        } header: {
            Text("Schedule")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text(scheduleFooter)
                .font(.tula(.footnote))
        }
    }



    /// Ask-before-logging toggle. When on, the rule's occurrences don't
    /// auto-log — instead the app schedules an interactive notification
    /// at each due date with "Log it" and "Skip" buttons. The user
    /// decides per-occurrence. Built for daily patterns that can be
    /// skipped (mess meals, gym fees on rest days, commute on WFH days).
    private var confirmationSection: some View {
        Section {
            Toggle(isOn: $confirmationRequired) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ask before logging")
                        .font(.tula(.body))
                    Text("Get a notification with Log / Skip buttons at each due date")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(isVariable)

            // Time-of-day. The user toggles whether this rule has a
            // specific time. When off, the rule is "general" / all-day —
            // surfaced on home as a stackable card alongside other
            // all-day items. When on, the rule fires at the picked time,
            // shows as the single "nearest scheduled" card on home, and
            // (if confirmationRequired is also on) drives the notification
            // delivery time.
            //
            // Side-effect: flipping `hasSpecificTime` ON also auto-enables
            // `confirmationRequired`. Reasoning: a user setting a
            // specific time is implicitly saying "I want to be reminded
            // at this time" — auto-logging at the specific time without
            // a notification is almost never what they meant. They can
            // turn confirmation back off if they really want silent
            // auto-log at a specific time.
            Toggle("Specific time", isOn: $hasSpecificTime)
                .onChange(of: hasSpecificTime) { _, newValue in
                    if newValue, !confirmationRequired {
                        confirmationRequired = true
                    }
                }
            if hasSpecificTime {
                DatePicker(
                    "Time",
                    selection: $startDate,
                    displayedComponents: .hourAndMinute
                )
            }
        } header: {
            Text("Confirmation")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Group {
                Text(confirmationRequired
                     ? "Notifications fire at the chosen time. Tap \"Log it\" to record the expense, or \"Skip\" to ignore that occurrence."
                     : "Occurrences post automatically based on the schedule.")
            }
            .font(.tula(.footnote))
        }
    }

    /// "Notify me". Off keeps the item on Home on its day, without a
    /// notification; a bill still gets its due-day reminder.
    private var notifySection: some View {
        Section {
            Toggle("Notify me", isOn: $notify)
        } footer: {
            Text(notifyFooter)
                .font(.tula(.footnote))
        }
    }

    private var notifyFooter: String {
        switch (notify, isBill, confirmationRequired) {
        case (true, true, _):
            reminderDaysBefore > 1
                ? "Reminders \(reminderDaysBefore) days before, the day before and on the due day."
                : "Reminders the day before and on the due day."
        case (true, false, true): "A notification at each due time with Log and Skip."
        case (true, false, false): "A notification when it's added for you."
        case (false, true, _): "Only a reminder on the due day, and the card on Home."
        case (false, false, _): "No notifications. It still shows on Home on the day."
        }
    }

    /// Pause controls. Two flavours:
    ///   • Indefinite pause — the rule stays off until manually re-enabled
    ///   • Pause until a date — auto-resumes on that date (e.g. vacation)
    /// When the rule is editing (`isEditing` true) AND already isPaused
    /// with a future pausedUntil, this section also reports when it'll
    /// resume so the user has context before they save.
    private var pauseSection: some View {
        Section {
            Toggle("Paused", isOn: $isPaused.animation(AppAnimation.gentle))

            if isPaused {
                Toggle("Resume on a date", isOn: $hasPauseEnd.animation(AppAnimation.gentle))

                if hasPauseEnd {
                    DatePicker(
                        "Resume on",
                        selection: $pauseUntil,
                        in: Date.now...,
                        displayedComponents: .date
                    )
                }
            }
        } header: {
            Text("Pause")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Group {
                if isPaused && hasPauseEnd {
                    Text("The rule will skip occurrences until \(pauseUntil.formatted(.dateTime.day().month(.wide).year())), then auto-resume.")
                } else if isPaused {
                    Text("The rule is paused indefinitely. Turn this off to resume.")
                } else {
                    Text("Pause to stop generating expenses without deleting the rule.")
                }
            }
            .font(.tula(.footnote))
        }
    }

    private var deleteSection: some View {
        Section {
            Button("Delete Rule", role: .destructive) {
                showingDeleteConfirm = true
            }
            .confirmationDialog(
                "Delete this rule?",
                isPresented: $showingDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { delete() }
                Button("Cancel", role: .cancel) { }
            }
        }
    }

    // MARK: Schedule sub-rows

    private var frequencyPicker: some View {
        Picker("Repeats", selection: $frequency) {
            Text("Weekly").tag(RecurringFrequency.weekly)
            Text("Monthly").tag(RecurringFrequency.monthly)
            Text("Yearly").tag(RecurringFrequency.yearly)
            Text("Custom").tag(RecurringFrequency.custom)
        }
        .pickerStyle(.segmented)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
    }

    @ViewBuilder
    private var frequencyVariantRows: some View {
        if frequency == .weekly {
            weekdayPickerRow
        } else if frequency == .monthly {
            // When isBill, the bill due day drives the schedule — no
            // separate day-of-month picker needed.
            if !isBill {
                monthlyStepperRow
            }
        } else if frequency == .custom {
            customIntervalRow
            customUnitRow
        } else {
            EmptyView()
        }
    }

    /// Apple-Reminders-style weekday selector. Seven circular buttons
    /// labeled S M T W T F S (Sun→Sat). Tap to toggle. Selected days
    /// fill with brand color; unselected show a subtle neutral background.
    ///
    /// Designed so common patterns are achievable with minimum taps:
    /// - Single day (legacy): pre-selected based on startDate
    /// - Weekdays / weekends / every day: a couple of taps
    /// - "Mess meals Mon-Fri": tap S, S to remove from default-all
    ///
    /// At least one day must remain selected — if the user tries to
    /// deselect the last remaining day, we silently keep it (no toast,
    /// matches Reminders' behavior).
    private var weekdayPickerRow: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: 0) {
                ForEach(1...7, id: \.self) { day in
                    let isSelected = weekdays.contains(day)
                    Button {
                        toggleWeekday(day)
                    } label: {
                        Text(weekdayInitial(day))
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(
                                Circle()
                                    .fill(isSelected
                                          ? Color.tulaBrandFallback
                                          : Color.secondary.opacity(0.12))
                                    .frame(width: 36, height: 36)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            // Subtle helper line so users see what they picked summarized
            // in words, without having to mentally read the circles.
            if !weekdays.isEmpty {
                Text(weekdaysHumanSummary)
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
        .padding(.vertical, Spacing.xs)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
    }

    private func weekdayInitial(_ day: Int) -> String {
        // S M T W T F S — the convention every iOS user already reads.
        // Two T's and two S's are inherent to this convention; tooltip-on-tap
        // would over-engineer for the 0.1% who can't infer position.
        switch day {
        case 1: return "S"
        case 2: return "M"
        case 3: return "T"
        case 4: return "W"
        case 5: return "T"
        case 6: return "F"
        case 7: return "S"
        default: return ""
        }
    }

    private func toggleWeekday(_ day: Int) {
        Haptics.tap()
        if weekdays.contains(day) {
            // Don't allow zero days — keep at least one selected, silently.
            guard weekdays.count > 1 else { return }
            weekdays.remove(day)
        } else {
            weekdays.insert(day)
        }
    }

    /// Same logic as RecurringRule.weekdaysSummary but readable from the
    /// form's `weekdays` state directly, before save. Kept in sync with
    /// the model-side version.
    private var weekdaysHumanSummary: String {
        if weekdays == Set(1...7) { return "Every day" }
        if weekdays == [2, 3, 4, 5, 6] { return "Weekdays" }
        if weekdays == [1, 7] { return "Weekends" }
        if weekdays.count == 1, let only = weekdays.first {
            let fullNames = [1: "Sundays", 2: "Mondays", 3: "Tuesdays",
                             4: "Wednesdays", 5: "Thursdays",
                             6: "Fridays", 7: "Saturdays"]
            return fullNames[only] ?? "Custom"
        }
        let names = [1: "Sun", 2: "Mon", 3: "Tue", 4: "Wed",
                     5: "Thu", 6: "Fri", 7: "Sat"]
        return weekdays.sorted().compactMap { names[$0] }.joined(separator: ", ")
    }

    private var monthlyStepperRow: some View {
        let label: String = "Day \(dayOfMonth) of every month"
        return Stepper(value: $dayOfMonth, in: 1...31) {
            Text(label)
        }
    }

    private var customIntervalRow: some View {
        let unitName: String = customUnit.label(for: customInterval)
        let label: String = "Every \(customInterval) \(unitName)"
        return Stepper(value: $customInterval, in: 1...99) {
            Text(label)
        }
    }

    private var customUnitRow: some View {
        Picker("Unit", selection: $customUnit) {
            Text(unitLabel(.day)).tag(CustomIntervalUnit.day)
            Text(unitLabel(.week)).tag(CustomIntervalUnit.week)
            Text(unitLabel(.month)).tag(CustomIntervalUnit.month)
            Text(unitLabel(.year)).tag(CustomIntervalUnit.year)
        }
        .pickerStyle(.segmented)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
    }

    private var startDateRow: some View {
        let label: String = (frequency == .weekly) ? "First date" : "Start date"
        return DatePicker(label, selection: $startDate, displayedComponents: .date)
    }

    private var endDateToggleRow: some View {
        Toggle("Has end date", isOn: $hasEndDate)
    }

    @ViewBuilder
    private var endDateDatePickerRow: some View {
        if hasEndDate {
            DatePicker("End date", selection: $endDate, displayedComponents: .date)
        }
    }

    private func unitLabel(_ unit: CustomIntervalUnit) -> String {
        unit.label(for: customInterval).capitalized
    }

    private var scheduleFooter: String {
        switch frequency {
        case .weekly:
            if weekdays.count == 1, let only = weekdays.first {
                let weekdayName = Calendar.current.weekdaySymbols[only - 1]
                let dateStr = startDate.formatted(.dateTime.day().month())
                return "Fires every \(weekdayName) starting \(dateStr)."
            }
            return "Fires on \(weekdaysHumanSummary.lowercased()), every week."
        case .monthly:
            return "Fires on day \(dayOfMonth) of every month. For short months (Feb, Apr) it's clamped to the last day."
        case .yearly:
            let dateStr = startDate.formatted(.dateTime.day().month(.wide))
            return "Fires once a year on \(dateStr)."
        case .custom:
            let unitName = customUnit.label(for: customInterval)
            let dateStr = startDate.formatted(.dateTime.day().month())
            return "Fires every \(customInterval) \(unitName) starting \(dateStr)."
        }
    }

    // MARK: Pickers

    private var categoryPicker: some View {
        Picker("Category", selection: $category) {
            Text("None").tag(Category?.none)
            ForEach(activeCategories) { cat in
                Text(cat.name).tag(Category?.some(cat))
            }
        }
    }

    private func accountPicker(selection: Binding<Account?>, label: String) -> some View {
        Picker(label, selection: selection) {
            Text("Select").tag(Account?.none)
            ForEach(activeAccounts) { acc in
                Text(acc.name).tag(Account?.some(acc))
            }
        }
    }

    // MARK: Actions

    /// What to do with the payments a new rule starts with.
    private enum FirstPayment {
        /// Each one was paid on its due date.
        case paidOnTime([Date])
        /// Still to pay, from this date (nil: the start date).
        case due(from: Date?)
        /// Leave out everything before this date.
        case startFrom(Date)
        /// An edited rule moved to a past start date: nothing is logged for that day.
        case unchanged
    }

    private func saveTapped() {
        if isEditing {
            save(first: startDate < Calendar.current.startOfDay(for: .now) ? .unchanged : .due(from: nil))
            return
        }
        let dues = RecurringEngine.passedDueDates(forNew: scheduleProbe())
        let onlyToday = dues.count == 1 && Calendar.current.isDateInToday(dues[0])
        guard let last = dues.last, !(onlyToday && isVariable) else {
            save(first: .due(from: nil))
            return
        }
        passedDues = PassedDues(
            dues: dues,
            next: RecurringEngine.occurrence(after: last, for: scheduleProbe()),
            name: name.trimmingCharacters(in: .whitespaces),
            amount: isVariable ? nil : Currency.format(amount, code: currencyCode),
            isBill: isBill,
            asksAlready: confirmationRequired,
            isMonthly: frequency == .monthly
        )
    }

    private func saveFirstPaymentAnswer() {
        guard let answer = firstPaymentAnswer else { return }
        firstPaymentAnswer = nil
        save(first: answer)
    }

    /// Only the schedule, never inserted: linking a category or account would insert it.
    private func scheduleProbe() -> RecurringRule {
        let probe = RecurringRule(name: name, amount: amount, kind: kind, dayOfMonth: dayOfMonth,
                                  frequency: frequency, startDate: startDate)
        if frequency == .weekly { probe.weekdaysSet = weekdays }
        probe.customInterval = customInterval
        probe.customUnit = customUnit
        probe.endDate = hasEndDate ? endDate : nil
        return probe
    }

    private func save(first: FirstPayment) {
        var paid: LoggedPayment?
        var waiting: LeftDuePayment?
        // An unpaid one can only wait if Tula asks: a rule that logs itself would log it at once.
        if case .due(let from?) = first, !confirmationRequired {
            waiting = LeftDuePayment(name: name, due: from)
        }
        if let rule = existingRule {
            let calendar = Calendar.current
            let startMoved = !calendar.isDate(rule.startDate, inSameDayAs: startDate)
            let isNew = !RecurringEngine.hasHandledOccurrence(rule)
            applyChanges(to: rule)
            if startMoved, isNew {
                if case .due = first {
                    rule.lastGeneratedDate = RecurringEngine.boundaryIncludingStart(startDate)
                } else {
                    rule.lastGeneratedDate = nil
                }
            }
        } else {
            let rule = RecurringRule(
                name: name,
                amount: amount,
                kind: kind,
                dayOfMonth: dayOfMonth,
                frequency: frequency,
                startDate: startDate
            )
            applyChanges(to: rule)
            if waiting != nil { rule.confirmationRequired = true }
            context.insert(rule)
            switch first {
            case .paidOnTime(let dues):
                begin(rule, on: dues.first)
                paid = LoggedPayment.logOnTime(rule, dues: dues, in: context)
            case .due(let from):
                begin(rule, on: from)
            case .startFrom(let next):
                rule.startDate = next
                rule.lastGeneratedDate = RecurringEngine.boundaryIncludingStart(next)
            case .unchanged:
                break
            }
        }
        context.safeSave(); WidgetRefresh.refresh(using: context)
        // Re-run the engine so any new confirmation rule starts firing
        // notifications immediately (and any edited rule picks up its
        // new time/amount), instead of waiting for the next app launch.
        // For auto-log rules this also generates any past-due
        // occurrences if startDate is in the past.
        RecurringEngine.generateMissingInBackground(context.container)
        // Reschedule bill reminders if this is a bill rule
        if isBill {
            let bills = (try? context.fetch(FetchDescriptor<RecurringRule>(
                predicate: #Predicate { $0.isBill == true }
            ))) ?? []
            BillReminderEngine.scheduleBillReminders(rules: bills)
        }
        Haptics.success()
        dismiss()
        if let paid { onLogged?(paid) }
        if let waiting { onLeftDue?(waiting) }
    }

    /// Counts the start date as a due date. A first payment from before it (due on the 23rd,
    /// created on the 27th) moves the start date back to that payment.
    private func begin(_ rule: RecurringRule, on firstDue: Date?) {
        if let firstDue, firstDue < Calendar.current.startOfDay(for: rule.startDate) { rule.startDate = firstDue }
        rule.lastGeneratedDate = RecurringEngine.boundaryIncludingStart(rule.startDate)
    }

    /// Copies state into the given rule. Shared between edit (mutate
    /// existing) and create (mutate freshly-built) so the field-mapping
    /// rules apply identically in both paths.
    private func applyChanges(to rule: RecurringRule) {
        rule.name = name
        rule.amount = amount
        rule.kind = kind
        rule.frequency = frequency
        rule.dayOfMonth = dayOfMonth
        // Persist weekday selection only for weekly rules. For other
        // frequencies, zero the mask so a future flip back to weekly
        // starts fresh rather than reusing stale state.
        if frequency == .weekly {
            // If user picked exactly one day AND that day matches startDate's
            // weekday, store mask = 0 (legacy single-day mode). This keeps
            // the data tidy for the common case and avoids a "needless mask"
            // appearing on rules that don't actually need multi-day logic.
            let startWeekday = Calendar.current.component(.weekday, from: startDate)
            if weekdays == [startWeekday] {
                rule.weekdaysMask = 0
            } else {
                rule.weekdaysSet = weekdays
            }
        } else {
            rule.weekdaysMask = 0
        }
        rule.customInterval = customInterval
        rule.customUnit = customUnit
        rule.startDate = startDate
        rule.endDate = hasEndDate ? endDate : nil
        rule.category = (kind == .expense) ? category : nil
        rule.account = (kind == .expense) ? account : nil
        rule.fromAccount = (kind != .expense) ? fromAccount : nil
        rule.toAccount = (kind != .expense) ? toAccount : nil
        rule.merchant = merchant.trimmingCharacters(in: .whitespaces).isEmpty ? nil : merchant.trimmingCharacters(in: .whitespaces)
        rule.note = note.isEmpty ? nil : note
        rule.isPaused = isPaused
        rule.confirmationRequired = confirmationRequired
        rule.isVariable = isVariable
        rule.hasSpecificTime = hasSpecificTime
        // Persist pausedUntil only if user has both paused and chosen a
        // resume date. Otherwise clear it (covers: not paused, or paused
        // indefinitely, or just toggled off the resume-date option).
        rule.pausedUntil = (isPaused && hasPauseEnd) ? pauseUntil : nil

        // Bill fields
        rule.isBill = isBill
        rule.dueDayOfMonth = isBill ? billDueDayOfMonth : 0
        rule.reminderDaysBefore = isBill ? reminderDaysBefore : 3
        rule.notify = notify

        // Always wipe pending confirmations on save. If the user edited
        // the time-of-day, amount, or name, the old notifications carry
        // stale data and the new ones use different identifiers (which
        // include the dueDate epoch) — so without cancelling we'd see
        // duplicates until the old ones expired. The engine reschedules
        // fresh ones immediately after save (see save()).
        NotificationManager.cancelConfirmations(for: rule.id)
    }

    private func delete() {
        Haptics.success()
        deletePending = true
        dismiss()
    }

    private func finishPendingDelete() {
        guard deletePending, let rule = existingRule else { return }
        deletePending = false
        ModelDeletion.delete(rule, in: context)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
    }
}

extension RecurringRule {
    /// Past its end date, or an EMI with every installment paid. Ended rules
    /// generate nothing, drop out of the monthly total and sit under "Ended".
    func hasEnded(asOf now: Date = .now, calendar: Calendar = .current) -> Bool {
        if isEMI, installmentTotal > 0, installmentsPaid >= installmentTotal { return true }
        guard let endDate else { return false }
        return endDate < calendar.startOfDay(for: now)
    }
}

/// Splits active rules by this calendar month: still due (overdue first),
/// already logged with the next one after this month, or not due this month.
private struct MonthGroups {
    var due: [RecurringRule] = []
    var paid: [RecurringRule] = []
    var later: [RecurringRule] = []

    init(_ rules: [RecurringRule], now: Date = .now, calendar: Calendar = .current) {
        guard let month = calendar.dateInterval(of: .month, for: now) else {
            due = rules
            return
        }
        var dueWithDate: [(RecurringRule, Date)] = []
        for rule in rules {
            let next = RecurringEngine.pendingDate(for: rule, now: now, calendar: calendar)
            let handled = RecurringEngine.hasHandledOccurrence(rule, calendar: calendar) ? rule.lastGeneratedDate : nil
            let loggedThisMonth = [handled, rule.lastPaidDate]
                .compactMap { $0 }
                .contains { month.contains($0) }
            if let next, next < month.end {
                dueWithDate.append((rule, next))
            } else if loggedThisMonth {
                paid.append(rule)
            } else {
                later.append(rule)
            }
        }
        due = dueWithDate.sorted { $0.1 < $1.1 }.map(\.0)
        later.sort { (RecurringEngine.pendingDate(for: $0) ?? .distantFuture) < (RecurringEngine.pendingDate(for: $1) ?? .distantFuture) }
    }
}
