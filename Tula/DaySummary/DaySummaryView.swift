import SwiftUI
import SwiftData

extension Notification.Name {
    /// Posted when a daily summary notification is tapped.
    static let tulaOpenDaySummary = Notification.Name("tula.openDaySummary")
}

/// Hands a tapped summary notification to Home. Keeps the day until Home
/// takes it, because on a cold launch the tap arrives before Home exists.
@MainActor
enum DaySummaryRouter {
    private static var pendingDay: Date?

    static func open(day: Date) {
        pendingDay = day
        NotificationCenter.default.post(name: .tulaOpenDaySummary, object: nil)
    }

    static func consume() -> Date? {
        defer { pendingDay = nil }
        return pendingDay
    }
}

/// Identity for presenting the summary as a sheet.
struct DaySummaryTarget: Identifiable {
    let day: Date
    var id: Date { day }
}

/// One day at a glance, computed live when opened — the notification only
/// says it's ready, so the numbers here are always current.
struct DaySummaryView: View {
    let day: Date

    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode

    /// The day itself plus the seven before it, for "your usual day".
    @Query private var window: [Expense]
    @Query private var debtEntries: [DebtEntry]

    @State private var editingExpense: Expense?
    @State private var addingExpense = false
    @State private var markedNoSpend = false

    private static let averageDays = 7

    init(day: Date) {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        let windowStart = calendar.date(byAdding: .day, value: -Self.averageDays, to: start) ?? start
        self.day = start
        _window = Query(filter: #Predicate<Expense> { $0.date >= windowStart && $0.date < end },
                        sort: \Expense.date, order: .reverse)
        _debtEntries = Query(filter: #Predicate<DebtEntry> { $0.date >= start && $0.date < end },
                             sort: \DebtEntry.date, order: .reverse)
    }

    // MARK: - Figures

    private var dayExpenses: [Expense] {
        window.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
    }

    /// Itemised rows leave out private and vault spending; totals keep it.
    private var visibleExpenses: [Expense] { PrivacySession.shared.visible(dayExpenses) }

    private var total: Double { dayExpenses.reduce(0) { $0 + $1.spendAmount } }

    private var hiddenTotal: Double {
        total - visibleExpenses.reduce(0) { $0 + $1.spendAmount }
    }

    /// Average of the seven days before, counting empty days as zero.
    private var usualDay: Double? {
        let before = window.filter { $0.date < day }
        guard !before.isEmpty else { return nil }
        return before.reduce(0) { $0 + $1.spendAmount } / Double(Self.averageDays)
    }

    private struct CategorySlice: Identifiable {
        let id: UUID?
        let name: String
        let icon: String
        let color: Color
        let amount: Double
    }

    private var categories: [CategorySlice] {
        Dictionary(grouping: visibleExpenses) { $0.category?.id }
            .map { id, items in
                let category = items.first?.category
                return CategorySlice(
                    id: id,
                    name: category?.name ?? "Uncategorised",
                    icon: category?.iconKey ?? "questionmark.circle",
                    color: category.map { Color(hex: $0.colorHex) } ?? .secondary,
                    amount: items.reduce(0) { $0 + $1.spendAmount }
                )
            }
            .sorted { $0.amount > $1.amount }
    }

    private var visibleDebtEntries: [DebtEntry] {
        debtEntries.filter { $0.debt != nil && $0.account?.isVault != true }
    }

    private var dayTitle: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            List {
                Section {
                    header
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                if dayExpenses.isEmpty {
                    emptySection
                } else {
                    if !categories.isEmpty || hiddenTotal >= 0.005 {
                        Section("Where it went") { categoryRows }
                    }
                    if !visibleExpenses.isEmpty {
                        Section("Expenses") {
                            ForEach(visibleExpenses) { expense in
                                Button {
                                    editingExpense = expense
                                } label: {
                                    ExpenseRow(expense: expense, showTimeOnly: true)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if !visibleDebtEntries.isEmpty {
                    Section {
                        ForEach(visibleDebtEntries, id: \.id) { entry in
                            DebtEntryRow(entry: entry, showsPerson: true)
                        }
                    } header: {
                        Text("Lend & borrow")
                            .font(.tula(.subheadline, weight: .medium))
                    } footer: {
                        Text("Moved money between you and others. Not counted as spending.")
                            .font(.tula(.footnote))
                    }
                }

                Section {
                    Button {
                        addingExpense = true
                    } label: {
                        Label("Add a missed expense", systemImage: "plus.circle.fill")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.tulaBackground)
            .navigationTitle(dayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $editingExpense) { expense in
                AddExpenseView(existingExpense: expense)
            }
            .sheet(isPresented: $addingExpense) {
                AddExpenseView()
            }
        }
    }

    // MARK: - Pieces

    private var header: some View {
        VStack(spacing: Spacing.xs) {
            Text(Currency.format(total, code: currencyCode))
                .font(.tulaSystem(size: 40, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(String(inflecting: "^[\(dayExpenses.count) expense](inflect: true)"))
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
            if let usual = usualDay, usual > 0, total > 0 {
                comparison(total: total, usual: usual)
                    .padding(.top, Spacing.xs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.lg)
    }

    private func comparison(total: Double, usual: Double) -> some View {
        let difference = total - usual
        let isClose = abs(difference) < usual * 0.15
        let text: String
        let color: Color
        if isClose {
            text = "About your usual \(Currency.format(usual, code: currencyCode)) a day"
            color = .secondary
        } else if difference > 0 {
            text = "\(Currency.format(difference, code: currencyCode)) more than your usual day"
            color = .orange
        } else {
            text = "\(Currency.format(-difference, code: currencyCode)) less than your usual day"
            color = .green
        }
        return Text(text)
            .font(.tula(.caption, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, 6)
            .background(color.opacity(0.12), in: Capsule())
    }

    @ViewBuilder
    private var categoryRows: some View {
        let largest = max(categories.first?.amount ?? 0, hiddenTotal, 1)
        ForEach(categories) { item in
            barRow(name: item.name, icon: item.icon, color: item.color,
                   amount: item.amount, fraction: item.amount / largest)
        }
        if hiddenTotal >= 0.005 {
            barRow(name: "Private", icon: "eye.slash.fill", color: .secondary,
                   amount: hiddenTotal, fraction: hiddenTotal / largest)
        }
    }

    private func barRow(name: String, icon: String, color: Color,
                        amount: Double, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(name, systemImage: icon)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(Currency.format(amount, code: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
            }
            GeometryReader { proxy in
                Capsule()
                    .fill(color.opacity(0.85))
                    .frame(width: max(6, proxy.size.width * fraction))
            }
            .frame(height: 6)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var emptySection: some View {
        Section {
            VStack(spacing: Spacing.sm) {
                Image(systemName: markedNoSpend ? "checkmark.circle.fill" : "moon.zzz.fill")
                    .font(.tula(.largeTitle))
                    .foregroundStyle(markedNoSpend ? Color.green : Color.secondary)
                Text(markedNoSpend ? "Marked as a no-spend day" : "Nothing logged")
                    .font(.tula(.headline))
                if !markedNoSpend {
                    Text("Spent something? Add it below. If not, mark the day so reminders leave it alone.")
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Spacing.md)

            if Calendar.current.isDateInToday(day) && !markedNoSpend {
                Button {
                    QuickLogNotificationHandler.markNoSpendToday()
                    Haptics.success()
                    withAnimation { markedNoSpend = true }
                } label: {
                    Label("Nothing spent today", systemImage: "checkmark")
                }
            }
        }
    }
}
