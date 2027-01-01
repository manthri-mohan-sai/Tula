//
//  Deliveries.swift
//  Tula
//
//  Deliveries and help: milk, newspaper, water cans, house help. Scheduled days
//  tick themselves; a tap marks a day skipped or extra. One without fixed days
//  counts only the days marked. What's owed builds up
//  until the person settles up, which logs one expense, so Stats show what
//  was actually paid. Paid from a Pay Later account, each day marked as came
//  is logged there instead (DeliveryBook). Android's deliveries follow the same rules.
//

import SwiftUI
import SwiftData

// MARK: - Ledger

extension Supplier {
    var billingKind: SupplierBilling { SupplierBilling(rawValue: billing) ?? .perDelivery }

    private static var calendar: Calendar { .current }

    /// Delivers on this weekday (bit 0 = Sunday).
    func deliversOn(weekday: Int) -> Bool { weekdaysMask & (1 << (weekday - 1)) != 0 }

    /// A delivery is due that day (never while paused).
    func isScheduled(_ day: Date) -> Bool {
        guard !isPaused else { return false }
        let cal = Self.calendar
        guard cal.startOfDay(for: day) >= cal.startOfDay(for: startDate) else { return false }
        return deliversOn(weekday: cal.component(.weekday, from: day))
    }

    /// On no fixed days: only the days someone marks count (a water can taken every week or two).
    var isAsNeeded: Bool { weekdaysMask == 0 && billingKind == .perDelivery }

    /// "Last taken 21 Dec · about every 10 days", from the days marked. Nil before the first.
    func asNeededLine(through today: Date = .now) -> String? {
        let first = DayKey.string(from: startDate), end = DayKey.string(from: today)
        let days = marks.filter { $0.value > 0 && $0.key >= first && $0.key <= end }.keys.sorted().compactMap { DayKey.date(from: $0) }
        guard let last = days.last else { return nil }
        let line = "Last \(isService ? "came" : "taken") \(last.formatted(.dateTime.day().month(.abbreviated)))"
        // Two gaps are the least that can be called a habit.
        guard days.count > 2, let span = Self.calendar.dateComponents([.day], from: days[0], to: last).day else { return line }
        let gap = Int((Double(span) / Double(days.count - 1)).rounded())
        return gap > 1 ? "\(line) · about every \(gap) days" : line
    }

    /// Moves between fixed days and as needed. Days before today keep what they stood at, so what's owed doesn't change.
    func changeDays(to mask: Int, today: Date = .now) {
        let cal = Self.calendar, end = cal.startOfDay(for: today)
        var day = cal.startOfDay(for: startDate), stood: [Date: Int] = [:]
        while day < end {
            stood[day] = quantity(on: day)
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        weekdaysMask = mask
        for (day, count) in stood where quantity(on: day) != count { marks[DayKey.string(from: day)] = count }
        updatedAt = .now
    }

    /// The usual quantity on a day: 1 on scheduled days, else 0.
    func usualQuantity(on day: Date) -> Int { isScheduled(day) ? 1 : 0 }

    func quantity(on day: Date) -> Int {
        guard Self.calendar.startOfDay(for: day) >= Self.calendar.startOfDay(for: startDate) else { return 0 }
        return marks[DayKey.string(from: day)] ?? (isLogged(day) ? 0 : usualQuantity(on: day))
    }

    /// The price that applied on a day (a rise counts from its day on).
    func price(on day: Date) -> Double {
        let key = DayKey.string(from: day)
        guard let applied = priceChanges.keys.filter({ $0 <= key }).max() else {
            return priceChanges.keys.min().flatMap { priceChanges[$0] } ?? price
        }
        return priceChanges[applied] ?? price
    }

    /// The first day not yet paid for.
    var periodStart: Date {
        let cal = Self.calendar
        if let settledThrough, let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: settledThrough)) {
            return max(next, cal.startOfDay(for: startDate))
        }
        return cal.startOfDay(for: startDate)
    }

    struct Tally { var due: Double; var delivered: Int; var skipped: Int; var extra: Int }

    /// What's still to settle up, from the period's start through `today`. Days logged to an
    /// account are already spending, so they never count here.
    func tally(through today: Date = .now) -> Tally {
        let cal = Self.calendar
        let end = min(cal.startOfDay(for: today), lastUnloggedDay ?? .distantFuture)
        var day = periodStart
        var tally = Tally(due: 0, delivered: 0, skipped: 0, extra: 0)
        guard day <= end, !(isPaused && billingKind == .monthly) else { return tally }
        switch billingKind {
        case .perDelivery:
            return count(from: day, through: end)
        case .monthly:
            // One month's pay for every month the period has reached, less
            // that month's leaves over the allowance.
            var leavesByMonth: [String: Int] = [:]
            while day <= end {
                let parts = cal.dateComponents([.year, .month], from: day)
                let month = "\(parts.year ?? 0)-\(parts.month ?? 0)"
                let isLeave = isScheduled(day) && quantity(on: day) == 0
                leavesByMonth[month, default: 0] += isLeave ? 1 : 0
                if isLeave { tally.skipped += 1 } else if isScheduled(day) { tally.delivered += 1 }
                guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            tally.due = leavesByMonth.values.reduce(0) { total, leaves in
                total + Self.monthlyDue(pay: price, leaves: leaves, allowed: allowedLeaves, deduction: leaveDeduction)
            }
        }
        tally.due = (tally.due * 100).rounded() / 100
        return tally
    }

    /// Per-delivery days counted one by one, both ends included.
    func count(from first: Date, through last: Date) -> Tally {
        let cal = Self.calendar
        var tally = Tally(due: 0, delivered: 0, skipped: 0, extra: 0)
        var day = first
        while day <= last {
            let q = quantity(on: day)
            let usual = usualQuantity(on: day)
            tally.due += Double(q) * price(on: day)
            tally.delivered += q > 0 ? 1 : 0
            if state(on: day) == .skipped { tally.skipped += 1 }
            if q > usual && usual > 0 { tally.extra += 1 }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        tally.due = (tally.due * 100).rounded() / 100
        return tally
    }

    /// Delivered → extra → skipped → delivered on a scheduled day; 0 → 1 → 2 on others.
    func cycle(_ day: Date) {
        let next: Int = switch quantity(on: day) {
        case 0: 1
        case 1: 2
        default: 0
        }
        setQuantity(next, on: day)
    }

    /// Ticked day by day: paid per delivery and not paused.
    var isTickedDaily: Bool { !isPaused && billingKind == .perDelivery }

    func setQuantity(_ quantity: Int, on day: Date) {
        let wanted = max(0, quantity)
        // A logged day keeps even the usual answer: without one, nobody said it came.
        marks[DayKey.string(from: day)] = wanted == usualQuantity(on: day) && !isLogged(day) ? nil : wanted
        stampMark(on: day)
        updatedAt = .now
    }

    /// Sets every scheduled day from `from` through `to` (both inclusive, capped
    /// at today) to `quantity`: 1 clears the marks back to delivered, 0 marks
    /// them skipped. Unscheduled days are left alone.
    func markRange(from: Date, to: Date, quantity: Int) {
        let cal = Self.calendar
        let end = min(cal.startOfDay(for: to), cal.startOfDay(for: .now))
        var day = max(cal.startOfDay(for: from), cal.startOfDay(for: startDate))
        while day <= end {
            if isScheduled(day) { setQuantity(quantity, on: day) }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
    }

    /// Today's mark keeps the moment it was made ("came 8:04"); a past day
    /// changed later has no true time, so it keeps none.
    private func stampMark(on day: Date) {
        let key = DayKey.string(from: day)
        markTimes[key] = Self.calendar.isDateInToday(day) ? .now : nil
    }

    func changePrice(to newPrice: Double, from day: Date = .now) {
        let key = DayKey.string(from: day)
        if priceChanges.isEmpty { priceChanges[DayKey.string(from: startDate)] = price }
        // A one-day price set ahead of this would otherwise bring the old price back.
        priceChanges = priceChanges.filter { $0.key < key }
        priceChanges[key] = newPrice
        price = newPrice
        updatedAt = .now
    }

    /// Logs one expense for what's owed and closes the period through today
    /// (the month's end for a monthly supplier).
    func settle(amount: Double, on date: Date, accountID: UUID?, in context: ModelContext) {
        let cal = Self.calendar
        let today = cal.startOfDay(for: date)
        let through: Date = billingKind == .monthly
            ? (cal.date(byAdding: DateComponents(month: 1, day: -1), to: cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today) ?? today)
            : today
        if amount > 0 {
            let category = categoryID.flatMap { id in try? context.fetch(FetchDescriptor<Category>(predicate: #Predicate { $0.id == id })).first }
            let account = (accountID ?? self.accountID).flatMap { id in try? context.fetch(FetchDescriptor<Account>(predicate: #Predicate { $0.id == id })).first }
            let span = "\(periodStart.formatted(.dateTime.day().month(.abbreviated))) – \(today.formatted(.dateTime.day().month(.abbreviated)))"
            let expense = Expense(amount: amount, date: date, merchant: name,
                                  note: [item.isEmpty ? nil : item, span].compactMap { $0 }.joined(separator: " · "),
                                  source: .manual, category: category, account: account)
            context.insert(expense)
            if let subcategory, category != nil {
                // One item carrying the subcategory, so subcategory stats count it.
                let line = LineItem(name: item.isEmpty ? name : item, price: amount, quantity: 1)
                line.categoryID = categoryID
                line.subcategory = subcategory
                expense.items = [line]
            }
        }
        settledThrough = through
        // Paid days keep their marks, so the calendar stays true.
        updatedAt = .now
        context.safeSave()
    }
}

// MARK: - Kind, timing and leaves

extension Supplier {
    var kindValue: SupplierKind { SupplierKind(rawValue: kind) ?? .delivery }
    var timingValue: SupplierTiming { SupplierTiming(rawValue: timing) ?? .varies }
    var isService: Bool { kindValue == .service }

    /// Words for a day that came and one that didn't, by kind.
    var cameWord: String { isAsNeeded ? (isService ? "Came" : "Taken") : isService ? "Present" : "Delivered" }
    var missedWord: String { isService ? "On leave" : "Skipped" }

    /// Minutes from midnight it usually starts: the fixed time or the window's
    /// start. Nil comes any time, and sorts last.
    var expectedMinute: Int? {
        switch timingValue {
        case .fixed: fixedTime
        case .window: windowStart
        case .varies: nil
        }
    }

    /// When to ask whether it came: 15 minutes after a fixed time, or the
    /// window's end. Nil when off, or when it varies.
    var checkInMinute: Int? {
        guard checkInEnabled else { return nil }
        switch timingValue {
        case .fixed: return fixedTime.map { min($0 + Self.checkInDelayMinutes, Self.lastMinuteOfDay) }
        case .window: return windowEnd
        case .varies: return nil
        }
    }

    static let checkInDelayMinutes = 15
    static let lastMinuteOfDay = 24 * 60 - 1

    /// Someone said what happened that day (a tap, or a notification answer).
    func isMarked(_ day: Date) -> Bool {
        let key = DayKey.string(from: day)
        return marks[key] != nil || markTimes[key] != nil
    }

    func markTime(on day: Date) -> Date? { markTimes[DayKey.string(from: day)] }

    /// What a monthly supplier is owed for a month: pay, less `deduction` for
    /// each leave over `allowed`, never below zero. No deduction only counts leaves.
    static func monthlyDue(pay: Double, leaves: Int, allowed: Int?, deduction: Double?) -> Double {
        guard let deduction, deduction > 0 else { return pay }
        let over = max(0, leaves - (allowed ?? 0))
        return max(0, pay - Double(over) * deduction)
    }

    struct MonthAttendance: Equatable {
        /// Scheduled days in the whole month (from the start date on).
        var scheduled: Int
        /// Scheduled days so far that came.
        var present: Int
        /// Scheduled days so far marked as not coming.
        var leaves: Int
        var allowed: Int?
        var pay: Double
        var due: Double

        var over: Int { max(0, leaves - (allowed ?? 0)) }
        var cut: Double { max(0, pay - due) }
    }

    /// One month's present days, leaves and pay, counted through `today`.
    func attendance(inMonthOf month: Date, today: Date = .now) -> MonthAttendance {
        let cal = Self.calendar
        let first = cal.date(from: cal.dateComponents([.year, .month], from: month)) ?? month
        let count = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        let end = cal.startOfDay(for: today)
        var result = MonthAttendance(scheduled: 0, present: 0, leaves: 0, allowed: allowedLeaves, pay: price, due: price)
        for offset in 0..<count {
            guard let day = cal.date(byAdding: .day, value: offset, to: first), isScheduled(day) else { continue }
            result.scheduled += 1
            guard day <= end else { continue }
            if quantity(on: day) == 0 { result.leaves += 1 } else { result.present += 1 }
        }
        result.due = Self.monthlyDue(pay: price, leaves: result.leaves, allowed: allowedLeaves, deduction: leaveDeduction)
        return result
    }
}

// MARK: - Deliveries screen

struct DeliveriesView: View {
    @Environment(\.modelContext) private var context
    @Query private var accounts: [Account]
    @Query(sort: \Supplier.createdAt) private var suppliers: [Supplier]
    @Query private var categories: [Category]
    @PrimaryCurrency private var currencyCode
    @State private var adding = false

    /// "₹1,470 owed · 2 due today".
    private var summary: String {
        guard !suppliers.isEmpty else { return "" }
        let owed = DeliveryDues(suppliers, accounts: accounts).total
        let dueToday = suppliers.filter { $0.isScheduled(.now) }.count
        var parts: [String] = []
        if owed > 0 { parts.append("\(Currency.format(owed, code: currencyCode)) owed") }
        if dueToday > 0 { parts.append("\(dueToday) due today") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let dues = DeliveryDues(suppliers, accounts: accounts)
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsMetrics.cardGap) {
                if suppliers.isEmpty {
                    emptyState
                } else {
                    LegacyNavigationSubtitle(text: summary)
                    FeatureIntroCard(intro: .deliveries)
                    ForEach(suppliers.filter(\.hasEarlierDue)) { EarlierDueCard(supplier: $0) }
                    VStack(alignment: .leading, spacing: SettingsMetrics.headerToCard) {
                        SettingsHeader("Today · \(Date.now.formatted(.dateTime.weekday(.abbreviated).day()))")
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, SettingsMetrics.rowHorizontal)
                        DeliveriesTimelineCard(suppliers: suppliers)
                    }
                    // Related cards in one section sit 8 pt apart; sections are 24 pt apart.
                    VStack(alignment: .leading, spacing: SettingsMetrics.headerToCard) {
                        SettingsHeader("This Month")
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, SettingsMetrics.rowHorizontal)
                        ForEach(suppliers) { supplier in
                            NavigationLink {
                                SupplierDetailView(supplier: supplier)
                            } label: {
                                supplierCard(supplier, dues)
                            }
                            .buttonStyle(PressableScaleStyle(scale: 0.98))
                        }
                    }
                    if suppliers.contains(where: { $0.loggedFrom == nil }) {
                        Text("Settled amounts count as spending.")
                            .font(.tula(.footnote))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .adaptiveContentWidth(compactPadding: 0)
            .padding(.vertical, Spacing.sm)
        }
        .countsUse(.deliveries)
        .tulaSettingsPage("Deliveries & Help")
        .tulaNavigationSubtitle(summary)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add delivery or help")
            }
        }
        .sheet(isPresented: $adding) { SupplierFormView(supplier: nil) }
        .onAppear { DeliveryBook.refresh(in: context) }
    }

    private func supplierCard(_ supplier: Supplier, _ dues: DeliveryDues) -> some View {
        let tally = supplier.loggedFrom == nil ? supplier.tally() : supplier.loggedThisMonth()
        let category = categories.first { $0.id == supplier.categoryID }
        let tint = supplier.tint(category: category)
        return SettingsCard(padding: SettingsMetrics.cardPadding) {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.md) {
                    Image(systemName: supplier.symbol(category: category))
                        .symbolVariant(.fill)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tint.opacity(0.16)))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(supplier.name)
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(subtitle(supplier, tally))
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: Spacing.sm)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Currency.format(tally.due, code: currencyCode))
                            .font(.tula(.subheadline, weight: .bold))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                        if tally.due > 0 {
                            Text(dues.label(for: supplier, month: tally.due, code: currencyCode))
                                .font(.tula(.caption))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    SettingsChevron()
                }
                if supplier.billingKind == .perDelivery {
                    MonthStrip(supplier: supplier, tint: tint)
                }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var emptyState: some View {
        FeatureHero(intro: .deliveries, actionTitle: "Add a Delivery", action: { adding = true })
    }

    private func subtitle(_ s: Supplier, _ t: Supplier.Tally) -> String {
        if s.isPaused { return "Paused" }
        var parts = [s.item.isEmpty ? nil : s.item]
        switch s.billingKind {
        case .monthly:
            parts.append("Monthly")
            if t.skipped > 0 { parts.append("\(t.skipped) \(s.isService ? (t.skipped == 1 ? "leave" : "leaves") : "missed")") }
        case .perDelivery:
            parts.append(s.isAsNeeded ? "\(t.delivered) \(s.cameWord.lowercased())" : "\(t.delivered) \(t.delivered == 1 ? "Delivery" : "Deliveries")")
            if t.skipped > 0 { parts.append("\(t.skipped) \(s.missedWord.lowercased())") }
            if t.extra > 0 { parts.append("\(t.extra) extra") }
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

/// The month at a glance: one block per day, delivered, extra, skipped or still to come.
struct MonthStrip: View {
    let supplier: Supplier
    var tint: Color = .tulaBrandFallback

    var body: some View {
        let cal = Calendar.current
        let start = cal.date(from: cal.dateComponents([.year, .month], from: .now)) ?? .now
        let days = cal.range(of: .day, in: .month, for: .now)?.count ?? 30
        let today = cal.startOfDay(for: .now)
        HStack(spacing: 2) {
            ForEach(0..<days, id: \.self) { offset in
                let day = cal.date(byAdding: .day, value: offset, to: start) ?? start
                RoundedRectangle(cornerRadius: 2)
                    .fill(color(day, today: today))
                    .frame(height: 12)
                    .overlay {
                        if day == today { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.primary, lineWidth: 1) }
                    }
            }
        }
        .accessibilityHidden(true)
    }

    private func color(_ day: Date, today: Date) -> Color {
        guard day <= today else { return Color(.quaternarySystemFill) }
        let q = supplier.quantity(on: day)
        let usual = supplier.usualQuantity(on: day)
        if q == 0 { return supplier.state(on: day) == .skipped ? Color.red.opacity(0.45) : Color(.quaternarySystemFill) }
        if q > max(usual, 1) { return tint }
        return tint.opacity(0.4)
    }
}

// MARK: - One supplier

struct SupplierDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Bindable var supplier: Supplier
    @Query private var categories: [Category]
    @Query private var accounts: [Account]
    @Query private var suppliers: [Supplier]
    @PrimaryCurrency private var currencyCode
    @State private var openingAccount: Account?
    @State private var pricedDay: PricedDay?
    @State private var settling = false
    @State private var editing = false
    @State private var monthOffset = 0
    @State private var markingDays = false
    /// Delete was chosen in the edit sheet: pop this screen, then delete once it's gone.
    @State private var deletePending = false

    var body: some View {
        let tally = supplier.tally()
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                if supplier.billingKind == .monthly {
                    SupplierMonthSection(supplier: supplier, tint: supplier.tint(category: categories.first { $0.id == supplier.categoryID }))
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(detailLine)
                            .font(.tula(.subheadline, weight: .medium))
                            .foregroundStyle(.secondary)
                        if supplier.isAsNeeded, let line = supplier.asNeededLine() {
                            Text(line)
                                .font(.tula(.subheadline))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if supplier.loggedFrom != nil {
                        if supplier.hasEarlierDue { EarlierDueCard(supplier: supplier) }
                        loggedCard
                    } else {
                        Card(padding: Spacing.lg, cornerRadius: SettingsMetrics.cardRadius) {
                            VStack(alignment: .leading, spacing: Spacing.md) {
                                HStack(alignment: .bottom) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(periodLabel)
                                            .font(.tula(.caption, weight: .bold))
                                            .foregroundStyle(.secondary)
                                            .textCase(.uppercase)
                                        Text(Currency.format(tally.due, code: currencyCode))
                                            .font(.tulaHeroAmount)
                                            .monospacedDigit()
                                    }
                                    Spacer()
                                    if supplier.billingKind == .perDelivery {
                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text("\(tally.delivered) \(supplier.cameWord.lowercased())")
                                            if tally.skipped > 0 { Text("\(tally.skipped) \(supplier.missedWord.lowercased())") }
                                            if tally.extra > 0 { Text("\(tally.extra) extra") }
                                        }
                                        .font(.tula(.caption))
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                Button { settling = true } label: {
                                    Text("Settle up")
                                        .font(.tula(.subheadline, weight: .bold))
                                        .foregroundStyle(Color.onBrand)
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                        .background(Capsule().fill(Color.tulaBrandFallback))
                                }
                                .buttonStyle(PressableScaleStyle(scale: 0.98))
                                .disabled(tally.due <= 0)
                                .opacity(tally.due <= 0 ? 0.5 : 1)
                            }
                        }
                    }
                }

                if supplier.billingKind == .perDelivery {
                    Card(padding: Spacing.md, cornerRadius: SettingsMetrics.cardRadius) {
                        DeliveryCalendar(supplier: supplier, monthOffset: $monthOffset) { day in
                            Haptics.selection()
                            DeliveryBook.change(supplier, days: [day], in: context) { $0.cycle(day) }
                        } onSet: { day, count in
                            Haptics.impact()
                            DeliveryBook.change(supplier, days: [day], in: context) { $0.setQuantity(count, on: day) }
                        } onPrice: { day in
                            pricedDay = PricedDay(date: day)
                        }
                    }
                }

                if supplier.loggedFrom == nil, let settled = supplier.settledThrough {
                    Label("Paid up to \(settled.formatted(.dateTime.day().month(.abbreviated)))", systemImage: "checkmark.seal")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)
        }
        .background(Color.tulaBackground)
        .navigationTitle(supplier.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = true } }
            // Marks the days something is due, which as needed never is.
            if !supplier.isAsNeeded { ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { markingDays = true } label: { Label("Mark days", systemImage: "calendar.badge.checkmark") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("More")
            } }
        }
        .onAppear { DeliveryBook.refresh(in: context) }
        .navigationDestination(item: $openingAccount) { AccountDetailView(account: $0) }
        .sheet(item: $pricedDay) { priced in
            DayPriceSheet(supplier: supplier, day: priced.date)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $markingDays) {
            MarkDaysSheet(supplier: supplier)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $settling) {
            SettleSupplierSheet(supplier: supplier, suggested: tally.due)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $editing, onDismiss: { if deletePending { dismiss() } }) {
            SupplierFormView(supplier: supplier, onDelete: { deletePending = true })
        }
        .onDisappear {
            guard deletePending else { return }
            deletePending = false
            context.delete(supplier)
            context.safeSave()
            NotificationPlanner.requestPlan()
        }
    }

    /// This month's days in the account, for a delivery logged as it comes. Paying is that account's I Paid.
    private var loggedCard: some View {
        let logged = supplier.loggedThisMonth()
        let account = accounts.first { $0.id == supplier.accountID }
        let tab = DeliveryDues(suppliers, accounts: accounts).tabs.first { $0.id == supplier.accountID }, owed = tab?.owed ?? 0, left = tab?.left ?? 0
        let whole = left >= owed + 0.5 ? " In all, \(Currency.format(left, code: currencyCode)) is left to pay there." : ""
        return Card(padding: Spacing.lg, cornerRadius: SettingsMetrics.cardRadius) {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Date.now.formatted(.dateTime.month(.wide)))
                            .font(.tula(.caption, weight: .bold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        Text(Currency.format(logged.due, code: currencyCode))
                            .font(.tulaHeroAmount)
                            .monospacedDigit()
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(logged.delivered) \(supplier.cameWord.lowercased())")
                        if logged.skipped > 0 { Text("\(logged.skipped) \(supplier.missedWord.lowercased())") }
                        if logged.extra > 0 { Text("\(logged.extra) extra") }
                    }
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                }
                Text(owed > 0 ? "\(Currency.format(owed, code: currencyCode)) left to pay" : "Nothing left to pay")
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                Text("Each day you mark is added to \(account?.name ?? "its account"). When you pay, tap I Paid there.\(whole)")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                if let account {
                    Button { openingAccount = account } label: {
                        Text("Open \(account.name)")
                            .font(.tula(.subheadline, weight: .bold))
                            .foregroundStyle(Color.tulaBrandFallback)
                            .padding(.horizontal, Spacing.lg)
                            .frame(minHeight: 40)
                            .background(Capsule().fill(Color.tulaBrandFallback.opacity(0.13)))
                    }
                    .buttonStyle(PressableScaleStyle(scale: 0.98))
                }
            }
        }
    }

    private var detailLine: String {
        let price = Currency.format(supplier.price, code: currencyCode)
        let what = supplier.item.isEmpty ? "" : "\(supplier.item) · "
        switch supplier.billingKind {
        case .monthly: return "\(what)\(price) a month"
        case .perDelivery: return "\(what)\(price) each · \(SupplierFormView.daysLabel(supplier.weekdaysMask))"
        }
    }

    private var periodLabel: String {
        "Since \(supplier.periodStart.formatted(.dateTime.day().month(.abbreviated)))"
    }
}

/// A month of deliveries; tap a past day to change it, hold it for a count or its own price.
struct DeliveryCalendar: View {
    let supplier: Supplier
    @Binding var monthOffset: Int
    let onTap: (Date) -> Void
    let onSet: (Date, Int) -> Void
    let onPrice: (Date) -> Void
    @PrimaryCurrency private var currencyCode

    var body: some View {
        let cal = Calendar.current
        let thisMonth = cal.date(from: cal.dateComponents([.year, .month], from: .now)) ?? .now
        let month = cal.date(byAdding: .month, value: monthOffset, to: thisMonth) ?? thisMonth
        let days = cal.range(of: .day, in: .month, for: month)?.count ?? 30
        let lead = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        let today = cal.startOfDay(for: .now)
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(cal.firstWeekday - 1)...] + symbols[..<(cal.firstWeekday - 1)])
        VStack(spacing: 10) {
            HStack {
                Button { monthOffset -= 1 } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Previous month")
                Spacer()
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .font(.tula(.subheadline, weight: .semibold))
                Spacer()
                Button { monthOffset += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(monthOffset >= 0)
                    .accessibilityLabel("Next month")
            }
            .buttonStyle(.borderless)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                // One id space for the whole grid: headers -7…-1, blanks -100…, days 1…31.
                ForEach(-7 ... -1, id: \.self) { i in
                    Text(ordered[i + 7]).font(.tula(.caption2, weight: .bold)).foregroundStyle(.secondary)
                }
                ForEach((0..<lead).map { -100 - $0 }, id: \.self) { _ in Color.clear.frame(height: 40) }
                ForEach(1...days, id: \.self) { number in
                    let day = cal.date(byAdding: .day, value: number - 1, to: month) ?? month
                    dayCell(day, number: number, today: today)
                }
            }
            HStack(spacing: Spacing.md) {
                DeliveryLegendItem(text: supplier.cameWord, fill: .tulaBrandFallback)
                DeliveryLegendItem(text: "Extra", fill: .tulaBrandFallback, badge: "×2")
                DeliveryLegendItem(text: supplier.missedWord, showsCross: true)
            }
            .font(.tula(.caption2))
            .foregroundStyle(.secondary)
        }
    }

    private func dayCell(_ day: Date, number: Int, today: Date) -> some View {
        let past = day <= today && day >= Calendar.current.startOfDay(for: supplier.startDate)
        let q = supplier.quantity(on: day)
        let usual = supplier.usualQuantity(on: day)
        let isToday = Calendar.current.isDate(day, inSameDayAs: today)
        // Delivered days are the loud ones; a missed day stays quiet with a small coral ×.
        let came = past && q > 0
        let state = supplier.state(on: day)
        let missed = past && state == .skipped
        return Button { onTap(day) } label: {
            VStack(spacing: 1) {
                Text("\(number)")
                    .font(.tula(.footnote, weight: came ? .bold : .semibold))
                    .foregroundStyle(came ? Color.onBrand : missed ? Color.secondary : Color(.tertiaryLabel))
                if missed {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.deliveryMissed)
                } else if came && q > max(usual, 1) {
                    Text("×\(q)")
                        .font(.tula(.caption2, weight: .heavy))
                        .foregroundStyle(Color.onBrand)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(came ? Color.tulaBrandFallback : Color(.quaternarySystemFill)))
            .overlay {
                if isToday { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary, lineWidth: 1.5) }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if past {
                ForEach(CountMenu.choices) { choice in
                    Button(choice.title) { onSet(day, choice.count) }
                }
                Button("Didn't come", role: .destructive) { onSet(day, 0) }
                Divider()
                Button("Price that day: \(Currency.format(supplier.price(on: day), code: currencyCode))") { onPrice(day) }
            }
        }
        .disabled(!past)
        .accessibilityLabel("\(day.formatted(.dateTime.day().month())), \(label(state))")
    }
}

extension DeliveryCalendar {
    private func label(_ state: DeliveryDayState) -> String {
        switch state {
        case .came(let count): count > 1 ? "\(count) times" : supplier.cameWord.lowercased()
        case .skipped: supplier.missedWord.lowercased()
        case .unanswered: "not marked"
        case .notToday: "not due"
        }
    }
}

/// The calendar legend: a filled swatch, or a quiet swatch with a coral ×.
struct DeliveryLegendItem: View {
    let text: String
    var fill: Color = Color(.quaternarySystemFill)
    var showsCross = false
    var badge: String?

    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(fill)
                .frame(width: 12, height: 12)
                .overlay {
                    if showsCross {
                        Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(Color.deliveryMissed)
                    } else if let badge {
                        Text(badge).font(.system(size: 6, weight: .heavy)).foregroundStyle(Color.onBrand)
                    }
                }
            Text(text)
        }
    }
}

/// Sets a run of days to delivered or skipped in one go, for catching up
/// after a holiday or a week away from the app.
struct MarkDaysSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let supplier: Supplier
    @State private var from: Date
    @State private var to: Date
    @State private var skipped = true

    init(supplier: Supplier) {
        self.supplier = supplier
        let today = Calendar.current.startOfDay(for: .now)
        let weekAgo = Calendar.current.date(byAdding: .day, value: -6, to: today) ?? today
        _from = State(initialValue: min(today, max(weekAgo, Calendar.current.startOfDay(for: supplier.startDate))))
        _to = State(initialValue: today)
    }

    var body: some View {
        let today = Calendar.current.startOfDay(for: .now)
        // A start in the future would make an empty range, which traps.
        let start = min(Calendar.current.startOfDay(for: supplier.startDate), today)
        NavigationStack {
            Form {
                Section {
                    DatePicker("From", selection: $from, in: start...today, displayedComponents: .date)
                    DatePicker("To", selection: $to, in: from...today, displayedComponents: .date)
                    TulaSegmented(options: [false, true], selection: skipped,
                                  label: { $0 ? supplier.missedWord : supplier.cameWord },
                                  onSelect: { skipped = $0 })
                } footer: {
                    Text("Only days \(supplier.name) is due are changed.")
                        .font(.tula(.footnote))
                }
            }
            .navigationTitle("Mark days")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: from) { _, newFrom in if to < newFrom { to = newFrom } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        DeliveryBook.change(supplier, days: DeliveryBook.days(from: from, through: to), in: context) {
                            $0.markRange(from: from, to: to, quantity: skipped ? 0 : 1)
                        }
                        Haptics.success()
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Logs what's owed as one expense and closes the period.
struct SettleSupplierSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode
    @Query(filter: #Predicate<Account> { !$0.isArchived }, sort: \Account.sortOrder) private var accounts: [Account]
    let supplier: Supplier
    let suggested: Double
    @State private var amountText = ""
    @State private var accountID: UUID?
    @FocusState private var amountFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("Paying")
                        Spacer()
                        Text(Currency.symbol(for: currencyCode)).foregroundStyle(.secondary)
                        TextField("0", text: $amountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 140)
                            .focused($amountFocused)
                    }
                    Picker("From", selection: $accountID) {
                        Text("No account").tag(UUID?.none)
                        ForEach(accounts) { Text($0.name).tag(Optional($0.id)) }
                    }
                } footer: {
                    Text("Saved as one expense to \(supplier.name). Change the amount if you rounded off or paid part.")
                        .font(.tula(.footnote))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Settle up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { amountFocused = false }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let amount = Double(amountText.replacingOccurrences(of: ",", with: "")) ?? 0
                        supplier.settle(amount: amount, on: .now, accountID: accountID, in: context)
                        Haptics.success()
                        dismiss()
                    }
                    .font(.tula(.subheadline, weight: .semibold))
                }
            }
            .onAppear {
                amountText = suggested.rounded() == suggested ? String(Int(suggested)) : String(format: "%.2f", suggested)
                accountID = supplier.accountID
            }
        }
    }
}

// MARK: - Add and edit

struct SupplierFormView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Category> { !$0.isArchived }, sort: \Category.sortOrder) private var categories: [Category]
    @Query(filter: #Predicate<Account> { !$0.isArchived }, sort: \Account.sortOrder) private var accounts: [Account]
    @PrimaryCurrency private var currencyCode

    let supplier: Supplier?
    /// Edit only. A screen still showing the supplier passes this and deletes
    /// it once it has left the screen itself; deleting from here would
    /// re-render that screen from a deleted model.
    var onDelete: (() -> Void)? = nil

    @State private var name = ""
    @State private var item = ""
    @State private var price: Double = 0
    @State private var billing: SupplierBilling = .perDelivery
    @State private var mask = 127
    @State private var asNeeded = false
    @State private var startDate = Date.now
    /// Days before today that the start date adds: skipped, or left as delivered.
    @State private var backfillSkipped = false
    @State private var categoryID: UUID?
    @State private var subcategory: String?
    @State private var accountID: UUID?
    @State private var paused = false
    @State private var iconKey: String?
    @State private var colorHex: String?
    @State private var kind: SupplierKind = .delivery
    @State private var timing: SupplierTiming = .fixed
    @State private var fixedTime = SupplierFormView.defaultFixedTime
    @State private var windowStart = SupplierFormView.defaultWindowStart
    @State private var windowEnd = SupplierFormView.defaultWindowEnd
    @State private var checkIn = true
    @State private var editingFixedTime = false
    @State private var allowedLeaves = 0
    @State private var leaveDeduction: Double = 0
    @State private var confirmDelete = false
    @State private var deletePending = false
    @FocusState private var focused: Field?

    private enum Field { case name, item, price, deduction }

    static let defaultFixedTime = 8 * 60
    static let defaultWindowStart = 9 * 60
    static let defaultWindowEnd = 10 * 60
    static let maxLeavesAllowed = 31

    private var subcategoryNames: [String] {
        categories.first { $0.id == categoryID }?.subcategoryNames ?? []
    }

    static func daysLabel(_ mask: Int) -> String {
        if mask == 0 { return "as needed" }
        if mask == 127 { return "every day" }
        if mask == 0b0111110 { return "weekdays" }
        let names = Calendar.current.shortWeekdaySymbols
        return (0..<7).filter { mask & (1 << $0) != 0 }.map { names[$0] }.joined(separator: ", ")
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedItem: String { item.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What's missing before Save turns on, nil when nothing is.
    private var saveHint: String? {
        if trimmedName.isEmpty { return "Add who it comes from to save." }
        if price <= 0 { return "Add a price to save." }
        if mask == 0 && !asNeeded { return "Pick at least one day." }
        if !asNeeded && timing == .window && windowEnd <= windowStart { return "End the window after it starts." }
        return nil
    }

    /// "₹32 each · weekdays · about ₹700 a month", following the fields.
    private var summaryLine: String {
        guard price > 0 else { return "Milk, newspaper, water cans, house help" }
        let each = Currency.format(price, code: currencyCode)
        guard billing == .perDelivery else { return "\(each) a month" }
        if asNeeded { return "\(each) each · as needed" }
        guard mask != 0 else { return "\(each) each" }
        let perWeek = Double((0..<7).filter { mask & (1 << $0) != 0 }.count)
        let monthly = (price * perWeek / 7 * 30 / 10).rounded() * 10
        return "\(each) each · \(Self.daysLabel(mask)) · about \(Currency.format(monthly, code: currencyCode)) a month"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Spacing.xl) {
                    TulaFormHero(icon: heroIcon, tint: heroTint, title: trimmedItem.isEmpty ? trimmedName : trimmedItem,
                                 placeholder: "Milk, 1 L", subtitle: summaryLine)
                        .symbolVariant(.fill)
                    VStack(spacing: Spacing.md) {
                        iconPicker
                        colorPicker
                    }
                    TulaSegmented(options: SupplierKind.allCases, selection: kind,
                                  label: { $0 == .service ? "Service" : "Delivery" },
                                  onSelect: { kind = $0 },
                                  icon: { $0 == .service ? "person.fill" : "shippingbox.fill" })
                    TulaFormCard {
                        TulaFormTextRow(icon: "person", label: kind == .service ? "Who" : "From",
                                        placeholder: kind == .service ? "e.g. Lakshmi" : "e.g. Milk dairy",
                                        text: $name, capitalization: .words)
                            .focused($focused, equals: .name)
                            .submitLabel(.next)
                            .onSubmit { focused = .item }
                        TulaFormDivider()
                        TulaFormTextRow(icon: kind == .service ? "sparkles" : "shippingbox", label: "What",
                                        placeholder: kind == .service ? "e.g. Cleaning, cooking" : "e.g. Milk, 1 L", text: $item)
                            .focused($focused, equals: .item)
                            .submitLabel(.next)
                            .onSubmit { focused = .price }
                    }
                    scheduleSection
                    paySection
                    bookkeepingCard
                    if let saveHint { TulaFormHint(text: saveHint) }
                    if supplier != nil { editActions }
                }
                .padding(.horizontal, Spacing.lg)
                .padding(.top, Spacing.sm)
                .padding(.bottom, Spacing.xxl)
                .animation(AppAnimation.adaptive(AppAnimation.gentle), value: billing)
                .animation(AppAnimation.adaptive(AppAnimation.gentle), value: timing)
                .animation(AppAnimation.adaptive(AppAnimation.gentle), value: kind)
                .animation(AppAnimation.adaptive(AppAnimation.gentle), value: asNeeded)
            }
            .background(Color.tulaBackground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("\(supplier == nil ? "New" : "Edit") \(kind == .service ? "service" : "delivery")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = nil }
                        .font(.tula(.subheadline, weight: .semibold))
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(saveHint != nil)
                        .font(.tula(.subheadline, weight: .semibold))
                }
            }
            .confirmationDialog("Delete \(name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let onDelete { onDelete() } else { deletePending = true }
                    dismiss()
                }
            } message: {
                Text("What's owed isn't spending until you settle up.")
            }
            .onAppear(perform: load)
            .onDisappear(perform: finishPendingDelete)
        }
    }

    private var heroIcon: String {
        iconKey ?? categories.first { $0.id == categoryID }?.iconKey ?? "shippingbox"
    }

    /// Bleeds to the sheet's edges so the row scrolls under them.
    private var heroTint: Color {
        (colorHex ?? categories.first { $0.id == categoryID }?.colorHex).map { Color(hex: $0) } ?? .tulaBrandFallback
    }

    private var colorPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.xs) {
                ForEach(Supplier.colorChoices, id: \.self) { hex in
                    let on = hex == colorHex
                    Button {
                        Haptics.selection()
                        // A second tap goes back to the category's colour.
                        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { colorHex = on ? nil : hex }
                    } label: {
                        Circle().fill(Color(hex: hex))
                            .frame(width: 26, height: 26)
                            .padding(4)
                            .overlay(Circle().strokeBorder(on ? Color(hex: hex) : Color.clear, lineWidth: 2))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Colour \(hex)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, Spacing.lg)
        }
        .padding(.horizontal, -Spacing.lg)
        .accessibilityLabel("Icon colour")
    }

    private var iconPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.sm) {
                ForEach(Supplier.iconChoices, id: \.self) { symbol in
                    let on = symbol == heroIcon
                    Button {
                        Haptics.selection()
                        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { iconKey = symbol }
                    } label: {
                        Image(systemName: symbol)
                            .symbolVariant(.fill)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(on ? heroTint : Color.secondary)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(on ? heroTint.opacity(0.2) : Color.tulaCardSurface))
                            .overlay(Circle().strokeBorder(on ? heroTint : Color.clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(symbol.replacingOccurrences(of: ".", with: " "))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, Spacing.lg)
        }
        .padding(.horizontal, -Spacing.lg)
        .accessibilityLabel("Icon")
    }

    private var paySection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "You pay")
            if !asNeeded {
                TulaSegmented(options: SupplierBilling.allCases, selection: billing,
                              label: { $0 == .monthly ? "Monthly" : "Per delivery" },
                              onSelect: { billing = $0 })
            }
            TulaFormCard {
                TulaFormRow(icon: "banknote", label: asNeeded ? "Each time" : billing == .monthly ? "A month" : "Each delivery") {
                    FormattedAmountField(value: $price, currencyCode: currencyCode, placeholder: "0",
                                         font: .tula(.title3, weight: .bold), accessibilityLabel: "Price")
                        .frame(minHeight: 44)
                        .focused($focused, equals: .price)
                }
                if billing == .monthly && kind == .service {
                    TulaFormDivider()
                    TulaFormRow(icon: "figure.walk.departure", label: "Leaves allowed") {
                        Stepper(value: $allowedLeaves, in: 0...Self.maxLeavesAllowed) {
                            Text("\(allowedLeaves) a month")
                                .font(.tula(.subheadline, weight: .semibold))
                                .monospacedDigit()
                        }
                        .accessibilityLabel("Leaves allowed a month")
                        .accessibilityValue("\(allowedLeaves)")
                    }
                    TulaFormDivider()
                    TulaFormRow(icon: "minus.circle", label: "Per extra leave") {
                        FormattedAmountField(value: $leaveDeduction, currencyCode: currencyCode, placeholder: "Count only",
                                             font: .tula(.subheadline, weight: .semibold), accessibilityLabel: "Cut per extra leave")
                            .frame(minHeight: 44)
                            .focused($focused, equals: .deduction)
                    }
                }
                TulaFormDivider()
                TulaFormRow(icon: "calendar", label: "Started") {
                    DatePicker("Started", selection: $startDate, displayedComponents: .date)
                        .labelsHidden()
                }
                if backfillRange != nil {
                    TulaFormDivider()
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        TulaFormRow(icon: "calendar.badge.clock", label: "Days until today") { EmptyView() }
                        TulaSegmented(options: [false, true], selection: backfillSkipped,
                                      label: { skipped in
                                          kind == .service ? (skipped ? "On leave" : "Present") : (skipped ? "Skipped" : "Delivered")
                                      },
                                      onSelect: { backfillSkipped = $0 })
                            .padding(.horizontal, Spacing.lg)
                            .padding(.bottom, Spacing.md)
                    }
                }
            }
            if supplier != nil, billing == .perDelivery {
                TulaFormHint(text: "A new price counts from today; earlier days keep the old one.")
            }
            if billing == .monthly && kind == .service {
                TulaFormHint(text: leaveDeduction > 0
                             ? "Each leave past \(allowedLeaves) in a month takes \(Currency.format(leaveDeduction, code: currencyCode)) off."
                             : "Leaves are counted; leave the cut blank to pay the full month.")
            }
        }
    }

    // MARK: Days and time

    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "How often")
            TulaSegmented(options: [false, true], selection: asNeeded,
                          label: { $0 ? "As needed" : "Fixed days" },
                          onSelect: {
                              asNeeded = $0
                              if asNeeded { billing = .perDelivery }
                          })
            if asNeeded {
                TulaFormHint(text: kind == .service ? "Tap it on the days they come. Other days cost nothing."
                                                    : "Tap it on the days you take it. Other days cost nothing.")
            } else {
                fixedDays
            }
        }
    }

    private var fixedDays: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            TulaFormCard {
                weekdayPicker
                    .padding(.horizontal, Spacing.sm)
                    .padding(.vertical, Spacing.sm)
            }
            SectionHeader(title: "When it comes")
                .padding(.top, Spacing.sm)
            TulaSegmented(options: SupplierTiming.allCases, selection: timing,
                          label: Self.timingLabel,
                          onSelect: { timing = $0 })
            TulaFormCard {
                switch timing {
                case .fixed: fixedTimeRows
                case .window: windowRows
                case .varies:
                    Text(kind == .service ? "Mark them present when they come." : "Tap it in when it comes.")
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Spacing.lg)
                }
                if timing != .varies {
                    TulaFormDivider()
                    TulaFormRow(icon: "bell", label: checkInLabel) {
                        Toggle(checkInLabel, isOn: $checkIn)
                            .labelsHidden()
                            .tint(Color.tulaBrandFallback)
                    }
                }
            }
        }
    }

    static func timingLabel(_ timing: SupplierTiming) -> String {
        switch timing {
        case .fixed: "Fixed time"
        case .window: "Window"
        case .varies: "Varies"
        }
    }

    private var fixedTimeRows: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text(DeliveryCheckIns.clock(fixedTime))
                    .font(.tulaDisplay(size: 40, relativeTo: .largeTitle))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Spacer()
                Button(editingFixedTime ? "Done" : "Change") {
                    withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { editingFixedTime.toggle() }
                }
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .frame(minHeight: 44)
            }
            if editingFixedTime {
                DatePicker("Time", selection: minutesBinding($fixedTime), displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
            }
            DayTimeStrip(start: fixedTime, end: nil, tint: heroTint)
        }
        .padding(Spacing.lg)
        .accessibilityElement(children: .contain)
    }

    private var windowRows: some View {
        VStack(spacing: 0) {
            TulaFormRow(icon: "clock", label: "From") {
                DatePicker("From", selection: minutesBinding($windowStart), displayedComponents: .hourAndMinute)
                    .labelsHidden()
            }
            TulaFormDivider()
            TulaFormRow(icon: "clock.badge.checkmark", label: "To") {
                DatePicker("To", selection: minutesBinding($windowEnd), displayedComponents: .hourAndMinute)
                    .labelsHidden()
            }
            DayTimeStrip(start: windowStart, end: windowEnd, tint: heroTint)
                .padding(Spacing.lg)
        }
    }

    /// "Ask me at 8:15 AM if it came": 15 minutes after a fixed time, at a window's end.
    private var checkInLabel: String {
        let minute = timing == .window ? windowEnd : min(fixedTime + Supplier.checkInDelayMinutes, Supplier.lastMinuteOfDay)
        return "Ask me at \(DeliveryCheckIns.clock(minute)) if \(kind == .service ? "they came" : "it came")"
    }

    /// A time of day as minutes from midnight, for a `DatePicker`.
    private func minutesBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding {
            Calendar.current.date(byAdding: .minute, value: minutes.wrappedValue, to: Calendar.current.startOfDay(for: .now)) ?? .now
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
    }

    private var bookkeepingCard: some View {
        TulaFormCard {
            TulaFormRow(icon: "tag", label: "Category") {
                Menu {
                    Picker("Category", selection: $categoryID) {
                        Text("None").tag(UUID?.none)
                        ForEach(categories) { Text($0.name).tag(Optional($0.id)) }
                    }
                } label: {
                    TulaMenuValue(text: categories.first { $0.id == categoryID }?.name ?? "None")
                }
            }
            .onChange(of: categoryID) { _, _ in
                if let subcategory, !subcategoryNames.contains(subcategory) { self.subcategory = nil }
            }
            if !subcategoryNames.isEmpty {
                TulaFormDivider()
                TulaFormRow(icon: "list.bullet.indent", label: "Subcategory") {
                    Menu {
                        Picker("Subcategory", selection: $subcategory) {
                            Text("None").tag(String?.none)
                            ForEach(subcategoryNames, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                    } label: {
                        TulaMenuValue(text: subcategory ?? "None")
                    }
                }
            }
            TulaFormDivider()
            TulaFormRow(icon: "creditcard", label: "Paid from") {
                Menu {
                    Picker("Paid from", selection: $accountID) {
                        Text("Ask when settling").tag(UUID?.none)
                        ForEach(accounts) { Text($0.name).tag(Optional($0.id)) }
                    }
                } label: {
                    TulaMenuValue(text: accounts.first { $0.id == accountID }?.name ?? "Ask when settling")
                }
            }
            if billing == .perDelivery, kind == .delivery,
               let account = accounts.first(where: { $0.id == accountID }), account.type == .payLater {
                TulaFormHint(text: "Each day you mark as came is logged to \(account.name). Nothing is logged for a day you don't mark.")
                    .padding(.horizontal, Spacing.lg)
                    .padding(.bottom, Spacing.md)
            }
        }
    }

    private var editActions: some View {
        VStack(spacing: Spacing.sm) {
            TulaFormCard {
                TulaFormRow(icon: "pause.circle", label: "Paused") {
                    Toggle("Paused", isOn: $paused)
                        .labelsHidden()
                        .tint(Color.tulaBrandFallback)
                }
            }
            TulaFormHint(text: "Away for a while? Nothing ticks while paused.")
            Button("Delete", role: .destructive) { confirmDelete = true }
                .font(.tula(.subheadline, weight: .semibold))
                .frame(minHeight: 44)
        }
    }

    private var weekdayPicker: some View {
        let cal = Calendar.current
        let order = (0..<7).map { ($0 + cal.firstWeekday - 1) % 7 }
        return HStack(spacing: 0) {
            ForEach(order, id: \.self) { bit in
                let on = mask & (1 << bit) != 0
                Button {
                    Haptics.selection()
                    withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { mask ^= (1 << bit) }
                } label: {
                    // Tinted when on, neutral when off: seven solid circles read too heavy.
                    Text(cal.veryShortStandaloneWeekdaySymbols[bit])
                        .font(.tula(.footnote, weight: on ? .bold : .medium))
                        .foregroundStyle(on ? heroTint : Color.secondary)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(on ? heroTint.opacity(0.2) : Color(.tertiarySystemFill)))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(cal.standaloneWeekdaySymbols[bit])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func load() {
        guard let supplier, name.isEmpty else {
            if supplier == nil, categoryID == nil {
                categoryID = categories.first { $0.name.caseInsensitiveCompare("Groceries") == .orderedSame }?.id
            }
            return
        }
        name = supplier.name
        item = supplier.item
        price = supplier.price
        billing = supplier.billingKind
        asNeeded = supplier.isAsNeeded
        mask = asNeeded ? 127 : supplier.weekdaysMask
        startDate = supplier.startDate
        categoryID = supplier.categoryID
        subcategory = supplier.subcategory
        accountID = supplier.accountID
        paused = supplier.isPaused
        iconKey = supplier.iconKey
        colorHex = supplier.colorHex
        kind = supplier.kindValue
        timing = supplier.timingValue
        fixedTime = supplier.fixedTime ?? Self.defaultFixedTime
        windowStart = supplier.windowStart ?? Self.defaultWindowStart
        windowEnd = supplier.windowEnd ?? Self.defaultWindowEnd
        checkIn = supplier.checkInEnabled
        allowedLeaves = supplier.allowedLeaves ?? 0
        leaveDeduction = supplier.leaveDeduction ?? 0
    }

    private func finishPendingDelete() {
        guard deletePending, let supplier else { return }
        deletePending = false
        context.delete(supplier)
        context.safeSave()
        NotificationPlanner.requestPlan()
    }

    /// The past days the start date brings in, up to yesterday: all of them for
    /// a new supplier, only the newly added ones when the start moves earlier.
    private var backfillRange: (from: Date, to: Date)? {
        guard !asNeeded else { return nil }
        let cal = Calendar.current
        let from = cal.startOfDay(for: startDate)
        guard let yesterday = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: .now)) else { return nil }
        var to = yesterday
        if let supplier {
            guard let beforeOld = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: supplier.startDate)) else { return nil }
            to = min(to, beforeOld)
        }
        return from <= to ? (from, to) : nil
    }

    private func save() {
        let target = supplier ?? Supplier(name: name, price: price)
        let days = asNeeded ? 0 : mask, timing = asNeeded ? SupplierTiming.varies : self.timing
        // A month's pay isn't a price per day, so its days are not carried over.
        if supplier != nil, target.isAsNeeded != asNeeded, target.billingKind == .perDelivery, billing == .perDelivery {
            target.changeDays(to: days)
        }
        if supplier == nil { context.insert(target) }
        target.name = trimmedName
        target.item = trimmedItem
        if supplier != nil, target.billingKind == .perDelivery, billing == .perDelivery {
            if abs(target.price - price) > 0.004 { target.changePrice(to: price) }
        } else {
            target.price = price
        }
        target.billing = billing.rawValue
        // Monthly pay keeps its days too: a scheduled day marked off is a leave.
        target.weekdaysMask = days
        let backfill = backfillRange
        target.startDate = Calendar.current.startOfDay(for: startDate)
        target.categoryID = categoryID
        target.subcategory = subcategory.flatMap { subcategoryNames.contains($0) ? $0 : nil }
        target.accountID = accountID
        target.isPaused = paused
        target.iconKey = iconKey
        target.colorHex = colorHex
        target.kind = kind.rawValue
        target.timing = timing.rawValue
        target.fixedTime = timing == .fixed ? fixedTime : nil
        target.windowStart = timing == .window ? windowStart : nil
        target.windowEnd = timing == .window ? windowEnd : nil
        target.checkInEnabled = checkIn
        let countsLeaves = billing == .monthly && kind == .service
        target.allowedLeaves = countsLeaves ? allowedLeaves : nil
        target.leaveDeduction = countsLeaves && leaveDeduction > 0 ? leaveDeduction : nil
        target.updatedAt = .now
        if backfillSkipped, let backfill { target.markRange(from: backfill.from, to: backfill.to, quantity: 0) }
        DeliveryBook.saved(target, in: context)
        let asks = checkIn && timing != .varies
        Task {
            // Only prompts the first time; otherwise the current answer stands.
            if asks { _ = await NotificationManager.requestAuthorization() }
            NotificationPlanner.requestPlan()
        }
        Haptics.success()
        dismiss()
    }
}

// MARK: - Keyboard

extension View {
    /// Scrolling dismisses the keyboard, and a Done key sits above it, for
    /// forms with number pads (which have no return key). App target only:
    /// it reaches `UIApplication`.
    func tulaKeyboardDismissal() -> some View {
        scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .font(.tula(.subheadline, weight: .semibold))
                }
            }
    }
}
