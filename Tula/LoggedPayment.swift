import SwiftData
import SwiftUI

/// One or more payments of a rule that were just logged by hand, with what's needed to undo them.
@MainActor
struct LoggedPayment: Identifiable {
    let id = UUID()
    let rule: RecurringRule
    let name: String
    let amount: Double
    let due: Date
    private(set) var paidOn: Date
    let nextDue: Date
    /// Empty when the occurrence was already logged, so nothing was added.
    let recordIDs: [UUID]
    private let previousGenerated: Date?
    private let previousPaid: Date?

    /// Changes with the payment and with its date, so the banner's timer restarts.
    var bannerID: String { "\(id)-\(paidOn.timeIntervalSince1970)" }

    static func log(_ rule: RecurringRule, due: Date, paidOn: Date, amount: Double?, in context: ModelContext) -> LoggedPayment {
        log(rule, payments: [(due, paidOn)], amount: amount, in: context)
    }

    /// Each payment was made on its due date.
    static func logOnTime(_ rule: RecurringRule, dues: [Date], in context: ModelContext) -> LoggedPayment {
        log(rule, payments: dues.map { ($0, min($0, .now)) }, amount: nil, in: context)
    }

    private static func log(_ rule: RecurringRule, payments: [(due: Date, paidOn: Date)], amount: Double?, in context: ModelContext) -> LoggedPayment {
        let generated = rule.lastGeneratedDate
        let paid = rule.lastPaidDate
        let recordIDs = payments.compactMap {
            RecurringEngine.logOccurrence(rule: rule, due: $0.due, paidOn: $0.paidOn, in: context, customAmount: amount)
        }
        context.safeSave()
        WidgetRefresh.refresh(using: context, upcomingRecurrings: buildUpcomingRecurrings(in: context))
        for payment in payments { NotificationManager.cancelConfirmation(ruleID: rule.id, dueDate: payment.due) }
        rescheduleBills(in: context)
        let last = payments.last ?? (due: .now, paidOn: .now)
        return LoggedPayment(
            rule: rule, name: rule.name, amount: amount ?? rule.amount, due: last.due, paidOn: last.paidOn,
            nextDue: RecurringEngine.occurrence(after: last.due, for: rule), recordIDs: recordIDs,
            previousGenerated: generated, previousPaid: paid
        )
    }

    func dated(_ day: Date) -> LoggedPayment {
        var copy = self
        copy.paidOn = day
        return copy
    }

    /// Moves the payment to another day; which bill it covers doesn't change.
    func move(to day: Date, in context: ModelContext) {
        for id in recordIDs {
            expense(id, in: context)?.date = day
            transfer(id, in: context)?.date = day
        }
        finish(in: context)
    }

    func undo(in context: ModelContext) {
        for id in recordIDs {
            if let expense = expense(id, in: context) { context.delete(expense) }
            if let transfer = transfer(id, in: context) { context.delete(transfer) }
        }
        if !rule.isGone {
            rule.lastGeneratedDate = previousGenerated
            rule.lastPaidDate = previousPaid
        }
        finish(in: context)
    }

    private func finish(in context: ModelContext) {
        context.safeSave()
        WidgetRefresh.refresh(using: context, upcomingRecurrings: buildUpcomingRecurrings(in: context))
        Self.rescheduleBills(in: context)
    }

    private func expense(_ recordID: UUID, in context: ModelContext) -> Expense? {
        try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.id == recordID })).first
    }

    private func transfer(_ recordID: UUID, in context: ModelContext) -> Transfer? {
        try? context.fetch(FetchDescriptor<Transfer>(predicate: #Predicate { $0.id == recordID })).first
    }

    /// Drops the paid bill's leftover reminders and queues the next one's.
    private static func rescheduleBills(in context: ModelContext) {
        let bills = (try? context.fetch(FetchDescriptor<RecurringRule>(predicate: #Predicate { $0.isBill == true }))) ?? []
        BillReminderEngine.scheduleBillReminders(rules: bills)
    }
}

/// "₹250 logged for today, 27 Dec. Next due 27 Jan" with Undo and Change Date.
struct LoggedPaymentBanner: View {
    let payment: LoggedPayment
    let currencyCode: String
    let onUndo: () -> Void
    let onChangeDate: () -> Void

    private var title: String {
        let day = payment.paidOn.formatted(.dateTime.day().month(.abbreviated))
        if payment.recordIDs.count > 1 { return "\(payment.recordIDs.count) payments logged on their due dates" }
        guard !payment.recordIDs.isEmpty else {
            return "\(payment.name) was already logged for \(payment.due.formatted(.dateTime.day().month(.abbreviated)))"
        }
        let when = Calendar.current.isDateInToday(payment.paidOn) ? "today, \(day)" : day
        return "\(Currency.format(payment.amount, code: currencyCode)) logged for \(when)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(alignment: .top, spacing: Spacing.sm) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.tula(.subheadline, weight: .semibold))
                    Text("\(payment.name) · Next due \(payment.nextDue.formatted(.dateTime.day().month(.abbreviated)))")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            if !payment.recordIDs.isEmpty {
                HStack(spacing: Spacing.lg) {
                    if payment.recordIDs.count == 1 { Button("Change Date", action: onChangeDate) }
                    Button("Undo", action: onUndo)
                    Spacer(minLength: 0)
                }
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .buttonStyle(.plain)
                .padding(.leading, 28)
            }
        }
        .padding(Spacing.lg)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
    }
}

/// The answer to "When did you pay?" for a late payment.
enum PaidWhen: Hashable {
    case dueDay, today, other

    func date(due: Date, other: Date) -> Date {
        switch self {
        case .dueDay: due
        case .today: .now
        case .other: other
        }
    }
}

/// Due day, Today or Pick a Date. Nothing is chosen at first: a guess would log the wrong day.
struct PaidWhenRows: View {
    let due: Date
    @Binding var when: PaidWhen?
    @Binding var other: Date

    var body: some View {
        row(due.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)), detail: "Due date", .dueDay)
        row("Today", detail: nil, .today)
        row("Pick a Date", detail: nil, .other)
        if when == .other {
            DatePicker("Paid on", selection: $other, in: ...Date.now, displayedComponents: .date)
        }
    }

    private func row(_ title: String, detail: String?, _ value: PaidWhen) -> some View {
        Button {
            Haptics.tap()
            when = value
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                if let detail { Text(detail).foregroundStyle(.secondary) }
                Spacer()
                if when == value {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.tulaBrandFallback)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(when == value ? .isSelected : [])
    }
}

/// Picks the day a payment was made; never a future one.
struct PaidDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var day: Date
    let onSave: (Date) -> Void

    init(paidOn: Date, onSave: @escaping (Date) -> Void) {
        _day = State(initialValue: paidOn)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Paid on", selection: $day, in: ...Date.now, displayedComponents: .date)
                    .datePickerStyle(.graphical)
            }
            .navigationTitle("Paid On")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(day)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
