//
//  DeliveryBook.swift
//  Tula
//
//  Every change to a delivery goes through here, from the app or a
//  notification, so a delivery paid from a Pay Later account keeps one
//  expense per day it came: added, changed and removed with the day's mark.
//  Android's `DeliveryBook`.
//

import SwiftUI
import SwiftData

// MARK: - Rules

extension Supplier {
    /// Only something brought to the door and paid each time: a person's month is still settled as one amount.
    var canLogDaily: Bool { billingKind == .perDelivery && kindValue == .delivery }

    /// Whether `day`'s delivery is its own expense, rather than part of what's settled up.
    func isLogged(_ day: Date) -> Bool {
        loggedFrom.map { DayKey.string(from: day) >= $0 } ?? false
    }

    /// The day before logging began.
    var lastUnloggedDay: Date? {
        loggedFrom.flatMap { DayKey.date(from: $0) }.flatMap { Calendar.current.date(byAdding: .day, value: -1, to: $0) }
    }

    /// Days owed from before logging began, not yet added to the account or dismissed.
    var hasEarlierDue: Bool { loggedFrom != nil && tally().due > 0 }

    /// Those days: the ones it came.
    var earlierDays: [Date] {
        guard let last = lastUnloggedDay else { return [] }
        return DeliveryBook.days(from: periodStart, through: last).filter { quantity(on: $0) > 0 }
    }

    /// What this month has come to so far, for a delivery logged daily. Leaves out days still to be added or dismissed.
    func loggedThisMonth(through today: Date = .now) -> Tally {
        let cal = Calendar.current
        guard let from = loggedFrom.flatMap({ DayKey.date(from: $0) }),
              let month = cal.dateInterval(of: .month, for: today)?.start
        else { return Tally(due: 0, delivered: 0, skipped: 0, extra: 0) }
        let isPending = tally(through: today).due > 0
        return count(from: isPending ? max(from, month) : month, through: cal.startOfDay(for: today))
    }

    /// One day at its own price: the days around it keep theirs.
    func setPrice(_ newPrice: Double, onlyOn day: Date) {
        guard let next = Calendar.current.date(byAdding: .day, value: 1, to: day) else { return }
        let after = price(on: next)
        if priceChanges.isEmpty { priceChanges[DayKey.string(from: startDate)] = price }
        if priceChanges[DayKey.string(from: next)] == nil { priceChanges[DayKey.string(from: next)] = after }
        priceChanges[DayKey.string(from: day)] = newPrice
        updatedAt = .now
    }

    /// The first day a price set on `day` applies to.
    func firstRepriced(_ scope: PriceScope, from day: Date) -> Date {
        scope == .allDays ? Calendar.current.startOfDay(for: startDate) : day
    }

    func setPrice(_ newPrice: Double, on day: Date, scope: PriceScope) {
        if scope == .thisDay {
            setPrice(newPrice, onlyOn: day)
        } else {
            changePrice(to: newPrice, from: firstRepriced(scope, from: day))
        }
    }

    /// Starts today, or after what's already settled. An answer already given today counts.
    func startLogging(today: Date = .now) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: today)
        let from = max(today, periodStart)
        if from == today, isMarked(today) { marks[DayKey.string(from: today)] = quantity(on: today) }
        loggedFrom = DayKey.string(from: from)
        updatedAt = .now
    }

    /// Back to settling up, without owing the logged days a second time.
    func stopLogging(today: Date = .now) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: today)
        guard let from = loggedFrom.flatMap({ DayKey.date(from: $0) }) else { return }
        defer {
            loggedFrom = nil
            updatedAt = .now
        }
        guard from <= today else { return }
        if tally(through: today).due > 0 {
            // Earlier days are still owed, so the period can't close: the logged ones are cleared one by one.
            for day in DeliveryBook.days(from: from, through: today) { marks[DayKey.string(from: day)] = 0 }
            return
        }
        guard let yesterday = cal.date(byAdding: .day, value: -1, to: today),
              let settled = cal.date(byAdding: .day, value: -1, to: periodStart)
        else { return }
        let through = isMarked(today) ? today : yesterday
        // A day nobody answered would otherwise read as came from now on.
        writeAnswers(from: from, through: through)
        settledThrough = max(through, settled)
    }

    /// The account's balance already counted the days before logging began.
    func closeEarlier() {
        guard let last = lastUnloggedDay else { return }
        settledThrough = last
        updatedAt = .now
    }

    /// Logging reaches back over the days not yet paid, each as it stands on the calendar.
    func logEarlier() {
        guard let loggedFrom, let last = lastUnloggedDay else { return }
        writeAnswers(from: periodStart, through: last)
        self.loggedFrom = min(loggedFrom, DayKey.string(from: periodStart))
        updatedAt = .now
    }

    /// Spells out what every due or delivered day in the range stands at.
    private func writeAnswers(from first: Date, through last: Date) {
        for day in DeliveryBook.days(from: first, through: last) {
            let count = quantity(on: day)
            if count > 0 || isScheduled(day) { marks[DayKey.string(from: day)] = count }
        }
    }
}

/// Which days a price set from the calendar applies to, asked the way calendars ask about a repeating event.
nonisolated enum PriceScope: CaseIterable, Sendable {
    case thisDay, thisAndLater, allDays

    func title(for day: Date) -> String {
        let date = day.formatted(.dateTime.day().month(.abbreviated))
        return switch self {
        case .thisDay: "Only \(date)"
        case .thisAndLater: "\(date) and all days after"
        case .allDays: "All days"
        }
    }
}

// MARK: - Book

@MainActor
enum DeliveryBook {
    /// Applies `edit`, brings the expenses of `days` in line, saves, and re-plans the check-ins.
    static func change(_ supplier: Supplier, days: [Date], in context: ModelContext, edit: (Supplier) -> Void) {
        apply(to: supplier, days: days, in: context, edit: edit)
        Task { await DeliveryCheckIns.rescheduleAll(context: context) }
    }

    static func apply(to supplier: Supplier, days: [Date], in context: ModelContext, edit: (Supplier) -> Void) {
        updateLogging(of: supplier, in: context)
        edit(supplier)
        finish(supplier, days: days, in: context)
    }

    /// Sets the price and corrects what's already logged for those days. An expense deleted by hand stays deleted.
    static func setPrice(_ price: Double, of supplier: Supplier, on day: Date, scope: PriceScope, in context: ModelContext) {
        updateLogging(of: supplier, in: context)
        supplier.setPrice(price, on: day, scope: scope)
        let repriced = scope == .thisDay ? [day] : days(from: supplier.firstRepriced(scope, from: day), through: .now)
        finish(supplier, days: repriced, adds: false, in: context)
    }

    /// A new or edited delivery: its account, price or days may have changed.
    static func saved(_ supplier: Supplier, in context: ModelContext) {
        updateLogging(of: supplier, in: context)
        finish(supplier, days: [.now], in: context)
    }

    /// Turns daily logging on or off where an account's type changed.
    static func refresh(in context: ModelContext) {
        let suppliers = (try? context.fetch(FetchDescriptor<Supplier>())) ?? []
        for supplier in suppliers where updateLogging(of: supplier, in: context) {
            finish(supplier, days: [.now], in: context)
        }
        // Nothing to ask about when the account already has every one of those days.
        for supplier in suppliers where supplier.hasEarlierDue && missingEarlier(supplier, in: context).isEmpty {
            supplier.logEarlier()
            context.safeSave()
        }
    }

    /// The days owed from before logging began: each added on its own date, or left because the account has them already.
    static func closeEarlier(_ supplier: Supplier, add: Bool, in context: ModelContext) {
        let days = supplier.earlierDays
        if add { supplier.logEarlier() } else { supplier.closeEarlier() }
        finish(supplier, days: add ? days : [], in: context)
    }

    /// The earlier days the account has no expense for.
    static func missingEarlier(_ supplier: Supplier, in context: ModelContext) -> [Date] {
        let days = supplier.earlierDays
        guard let first = days.first, let last = days.last else { return [] }
        let recorded = recordedDays(supplier, from: first, through: last, in: context)
        return days.filter { !recorded.contains(DayKey.string(from: $0)) }
    }

    nonisolated static func days(from first: Date, through last: Date) -> [Date] {
        let cal = Calendar.current
        let end = min(cal.startOfDay(for: last), cal.startOfDay(for: .now))
        var days: [Date] = []
        var day = cal.startOfDay(for: first)
        while day <= end {
            days.append(day)
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return days
    }

    // MARK: Internals

    @discardableResult
    private static func updateLogging(of supplier: Supplier, in context: ModelContext) -> Bool {
        let logs = supplier.canLogDaily && account(of: supplier, in: context)?.type == .payLater
        guard logs != (supplier.loggedFrom != nil) else { return false }
        if logs { supplier.startLogging() } else { supplier.stopLogging() }
        return true
    }

    private static func finish(_ supplier: Supplier, days: [Date], adds: Bool = true, in context: ModelContext) {
        if supplier.loggedFrom != nil, let first = days.min(), let last = days.max() {
            let recorded = adds ? recordedDays(supplier, from: first, through: last, in: context) : []
            for day in days { log(supplier, on: day, adds: adds && !recorded.contains(DayKey.string(from: day)), in: context) }
        }
        context.safeSave()
        if supplier.loggedFrom != nil { WidgetRefresh.refresh(using: context) }
    }

    /// Days (`DayKey`) the account already has an expense for, added by hand or by a recurring rule, so they aren't
    /// logged twice. Twice the day's cost or more is a payment for several days, not that day's delivery.
    private static func recordedDays(_ supplier: Supplier, from first: Date, through last: Date, in context: ModelContext) -> Set<String> {
        let cal = Calendar.current
        let start = cal.startOfDay(for: first)
        guard let accountID = supplier.accountID,
              let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: last))
        else { return [] }
        let name = supplier.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let window = FetchDescriptor<Expense>(predicate: #Predicate { $0.date >= start && $0.date < end })
        var recorded: Set<String> = []
        for expense in (try? context.fetch(window)) ?? [] {
            guard expense.account?.id == accountID,
                  let merchant = expense.merchant?.trimmingCharacters(in: .whitespacesAndNewlines),
                  merchant.caseInsensitiveCompare(name) == .orderedSame
            else { continue }
            let cost = supplier.price(on: expense.date) * Double(max(1, supplier.quantity(on: expense.date)))
            if expense.amount < cost * 2 { recorded.insert(DayKey.string(from: expense.date)) }
        }
        return recorded
    }

    /// Only a day someone said came has an expense. Its id comes from the day, so two phones can't log it twice.
    private static func log(_ supplier: Supplier, on date: Date, adds: Bool, in context: ModelContext) {
        let cal = Calendar.current
        let day = cal.startOfDay(for: date)
        guard supplier.isLogged(day), day <= cal.startOfDay(for: .now) else { return }
        let id = StableID.delivery(supplierID: supplier.id, day: DayKey.string(from: day))
        let count = supplier.quantity(on: day)
        let amount = (Double(count) * supplier.price(on: day) * 100).rounded() / 100
        let detail = count > 1 ? "×\(count)" : nil
        let existing = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id })))?.first
        guard amount > 0 else {
            if let existing { context.delete(existing) }
            return
        }
        guard let logged = existing else {
            guard adds else { return }
            let time = cal.isDateInToday(day) ? Date.now : cal.date(byAdding: .hour, value: 12, to: day) ?? day
            insertExpense(for: supplier, amount: amount, date: time, detail: detail, id: id, in: context)
            return
        }
        guard abs(logged.amount - amount) >= 0.01 else { return }
        logged.amount = amount
        logged.note = note(for: supplier, detail: detail)
        // The one item only carries the subcategory; it costs whatever the day did.
        if logged.items.count == 1 { logged.items[0].price = amount }
    }

    private static func insertExpense(for supplier: Supplier, amount: Double, date: Date, detail: String?,
                                      id: UUID = UUID(), in context: ModelContext) {
        let categoryID = supplier.categoryID
        let category = categoryID.flatMap { id in
            try? context.fetch(FetchDescriptor<Category>(predicate: #Predicate { $0.id == id })).first
        }
        let expense = Expense(amount: amount, date: date, merchant: supplier.name, note: note(for: supplier, detail: detail),
                              source: .recurring, category: category, account: account(of: supplier, in: context))
        expense.id = id
        context.insert(expense)
        if let subcategory = supplier.subcategory, category != nil {
            // One item carrying the subcategory, so subcategory stats count it.
            let line = LineItem(name: supplier.item.isEmpty ? supplier.name : supplier.item, price: amount, quantity: 1)
            line.categoryID = categoryID
            line.subcategory = subcategory
            expense.items = [line]
        }
    }

    private static func note(for supplier: Supplier, detail: String?) -> String? {
        let parts = [supplier.item.isEmpty ? nil : supplier.item, detail].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func account(of supplier: Supplier, in context: ModelContext) -> Account? {
        guard let id = supplier.accountID else { return nil }
        return try? context.fetch(FetchDescriptor<Account>(predicate: #Predicate { $0.id == id })).first
    }
}

// MARK: - Days owed from before logging began

/// "Add ₹875 already due to Milk?" Asked once, about the days the account doesn't have yet.
struct EarlierDueCard: View {
    let supplier: Supplier
    @Environment(\.modelContext) private var context
    @Query private var accounts: [Account]
    @PrimaryCurrency private var currencyCode

    var body: some View {
        let missing = DeliveryBook.missingEarlier(supplier, in: context)
        let total = missing.reduce(0) { $0 + Double(supplier.quantity(on: $1)) * supplier.price(on: $1) }
        let due = Currency.format(total, code: currencyCode)
        let account = accounts.first { $0.id == supplier.accountID }?.name ?? "its account"
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("Add \(due) already due to \(account)?")
                .font(.tula(.subheadline, weight: .bold))
            Text("For \(describe(missing)). Skip it if \u{201C}Left to pay\u{201D} already includes it.")
                .font(.tula(.footnote))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.sm) {
                button("Add \(due)", ink: .onBrand, fill: .tulaBrandFallback, add: true)
                button("Already included", ink: .primary, fill: Color(.tertiarySystemFill), add: false)
            }
            .padding(.top, Spacing.xs)
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.tulaBrandFallback.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
    }

    /// "9 deliveries, 9 Dec – 21 Dec".
    private func describe(_ days: [Date]) -> String {
        guard let first = days.first, let last = days.last else { return "" }
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated)
        guard days.count > 1 else { return "1 delivery, \(first.formatted(style))" }
        return "\(days.count) deliveries, \(first.formatted(style)) – \(last.formatted(style))"
    }

    private func button(_ title: String, ink: Color, fill: Color, add: Bool) -> some View {
        Button {
            Haptics.success()
            DeliveryBook.closeEarlier(supplier, add: add, in: context)
        } label: {
            Text(title)
                .font(.tula(.footnote, weight: .bold))
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 14)
                .frame(minHeight: 38)
                .background(Capsule().fill(fill))
        }
        .buttonStyle(PressableScaleStyle(scale: 0.96))
    }
}

// MARK: - One day's price

struct PricedDay: Identifiable {
    let date: Date
    var id: Date { date }
}

/// "Price on 12 Dec", then which days it's for.
struct DayPriceSheet: View {
    let supplier: Supplier
    let day: Date
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode
    @State private var price: Double
    @State private var choosingDays = false

    init(supplier: Supplier, day: Date) {
        self.supplier = supplier
        self.day = day
        _price = State(initialValue: supplier.price(on: day))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Each") {
                        FormattedAmountField(value: $price, currencyCode: currencyCode, placeholder: "0")
                    }
                }
            }
            .navigationTitle("Price on \(day.formatted(.dateTime.day().month(.abbreviated)))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { choosingDays = true }
                        .fontWeight(.semibold)
                        .disabled(!AmountLimits.isAcceptable(price))
                        .confirmationDialog(
                            "Use \(Currency.format(price, code: currencyCode)) for",
                            isPresented: $choosingDays,
                            titleVisibility: .visible
                        ) {
                            ForEach(PriceScope.allCases, id: \.self) { scope in
                                Button(scope.title(for: day)) { save(scope) }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            if supplier.settledThrough != nil {
                                Text("For days already settled up, only the calendar and month total change.")
                            }
                        }
                }
            }
        }
    }

    private func save(_ scope: PriceScope) {
        DeliveryBook.setPrice(price, of: supplier, on: day, scope: scope, in: context)
        Haptics.success()
        dismiss()
    }
}
