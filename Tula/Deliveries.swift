//
//  Deliveries.swift
//  Tula
//
//  Daily deliveries: milk, newspaper, water cans, house help. Scheduled days
//  tick themselves; a tap marks a day skipped or extra. What's owed builds up
//  until the person settles up, which logs one expense, so Stats show what
//  was actually paid. Android's deliveries follow the same rules.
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

    /// The usual quantity on a day: 1 on scheduled days, else 0.
    func usualQuantity(on day: Date) -> Int { isScheduled(day) ? 1 : 0 }

    func quantity(on day: Date) -> Int {
        guard Self.calendar.startOfDay(for: day) >= Self.calendar.startOfDay(for: startDate) else { return 0 }
        return marks[DayKey.string(from: day)] ?? usualQuantity(on: day)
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

    /// What's owed from the period's start through `today`.
    func tally(through today: Date = .now) -> Tally {
        let cal = Self.calendar
        let end = cal.startOfDay(for: today)
        var day = periodStart
        var tally = Tally(due: 0, delivered: 0, skipped: 0, extra: 0)
        guard day <= end, !(isPaused && billingKind == .monthly) else { return tally }
        switch billingKind {
        case .perDelivery:
            while day <= end {
                let q = quantity(on: day)
                tally.due += Double(q) * price(on: day)
                tally.delivered += q > 0 ? 1 : 0
                if q == 0 && usualQuantity(on: day) > 0 { tally.skipped += 1 }
                if q > usualQuantity(on: day) && usualQuantity(on: day) > 0 { tally.extra += 1 }
                guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        case .monthly:
            // One month's price for every month the period has reached.
            var months = Set<String>()
            while day <= end {
                let parts = cal.dateComponents([.year, .month], from: day)
                months.insert("\(parts.year ?? 0)-\(parts.month ?? 0)")
                guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            tally.due = Double(months.count) * price
        }
        tally.due = (tally.due * 100).rounded() / 100
        return tally
    }

    /// Delivered → extra → skipped → delivered on a scheduled day; 0 → 1 → 2 on others.
    func cycle(_ day: Date) {
        let key = DayKey.string(from: day)
        let usual = usualQuantity(on: day)
        let current = quantity(on: day)
        let next: Int = switch current {
        case 0: 1
        case 1: 2
        default: 0
        }
        marks[key] = next == usual ? nil : next
        updatedAt = .now
    }

    func setDelivered(_ delivered: Bool, on day: Date) {
        let key = DayKey.string(from: day)
        let wanted = delivered ? max(1, quantity(on: day)) : 0
        marks[key] = wanted == usualQuantity(on: day) ? nil : wanted
        updatedAt = .now
    }

    func changePrice(to newPrice: Double, from day: Date = .now) {
        guard abs(newPrice - price) > 0.004 else { return }
        if priceChanges.isEmpty { priceChanges[DayKey.string(from: startDate)] = price }
        priceChanges[DayKey.string(from: day)] = newPrice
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
        let lastKey = DayKey.string(from: through)
        marks = marks.filter { $0.key > lastKey }
        updatedAt = .now
        context.safeSave()
    }
}

// MARK: - Deliveries screen

struct DeliveriesView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Supplier.createdAt) private var suppliers: [Supplier]
    @PrimaryCurrency private var currencyCode
    @State private var adding = false

    private var today: Date { .now }
    private var dueToday: [Supplier] {
        suppliers.filter { !$0.isPaused && $0.billingKind == .perDelivery && $0.isScheduled(today) }
    }

    var body: some View {
        let total = suppliers.reduce(0) { $0 + $1.tally().due }
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(Date.now.formatted(.dateTime.month(.wide))) · \(Currency.format(total, code: currencyCode)) due")
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 0))
            }

            if suppliers.isEmpty {
                ContentUnavailableView {
                    Label("No deliveries yet", systemImage: "shippingbox")
                } description: {
                    Text("Add the milkman, newspaper or house help. Tula ticks each day and tells you what you owe.")
                } actions: {
                    Button("Add a delivery") { adding = true }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.tulaBrandFallback)
                }
            }

            if !dueToday.isEmpty {
                Section {
                    ForEach(dueToday) { supplier in todayRow(supplier) }
                } header: {
                    HStack {
                        Text("Today · \(Date.now.formatted(.dateTime.weekday(.abbreviated).day()))")
                        Spacer()
                        Text("Ticked for you").textCase(nil)
                    }
                } footer: {
                    Text("Didn't come? Tap to untick.")
                }
            }

            if !suppliers.isEmpty {
                Section("This month") {
                    ForEach(suppliers) { supplier in
                        NavigationLink {
                            SupplierDetailView(supplier: supplier)
                        } label: {
                            monthRow(supplier)
                        }
                    }
                }
                Section {
                    Text("Deliveries aren't counted as spending until you settle up, so Stats show what you actually paid.")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle("Deliveries")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add a delivery")
            }
        }
        .sheet(isPresented: $adding) { SupplierFormView(supplier: nil) }
    }

    private func todayRow(_ supplier: Supplier) -> some View {
        let done = supplier.quantity(on: today) > 0
        return Button {
            Haptics.selection()
            supplier.setDelivered(!done, on: today)
            context.safeSave()
        } label: {
            HStack(spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(supplier.name).font(.tula(.subheadline, weight: .semibold)).foregroundStyle(.primary)
                    if !supplier.item.isEmpty {
                        Text(supplier.item).font(.tula(.caption)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(Currency.format(supplier.price(on: today) * Double(max(supplier.quantity(on: today), 1)), code: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(done ? .primary : .secondary)
                    .monospacedDigit()
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 24))
                    .foregroundStyle(done ? Color.tulaBrandFallback : Color(.tertiaryLabel))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(supplier.name), \(done ? "delivered" : "not delivered") today")
        .accessibilityHint("Double-tap to change")
    }

    private func monthRow(_ supplier: Supplier) -> some View {
        let tally = supplier.tally()
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(supplier.name).font(.tula(.subheadline, weight: .semibold))
                    Text(subtitle(supplier, tally)).font(.tula(.caption)).foregroundStyle(.secondary)
                }
                Spacer()
                Text(Currency.format(tally.due, code: currencyCode))
                    .font(.tula(.subheadline, weight: .bold))
                    .monospacedDigit()
            }
            if supplier.billingKind == .perDelivery { MonthStrip(supplier: supplier) }
        }
        .padding(.vertical, 2)
    }

    private func subtitle(_ s: Supplier, _ t: Supplier.Tally) -> String {
        if s.isPaused { return "Paused" }
        var parts = [s.item.isEmpty ? nil : s.item]
        switch s.billingKind {
        case .monthly: parts.append("monthly")
        case .perDelivery:
            parts.append("\(t.delivered) \(t.delivered == 1 ? "day" : "days")")
            if t.skipped > 0 { parts.append("\(t.skipped) skipped") }
            if t.extra > 0 { parts.append("\(t.extra) extra") }
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

/// The month at a glance: one block per day, delivered, extra, skipped or still to come.
struct MonthStrip: View {
    let supplier: Supplier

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
            }
        }
        .accessibilityHidden(true)
    }

    private func color(_ day: Date, today: Date) -> Color {
        guard day <= today else { return Color(.quaternarySystemFill) }
        let q = supplier.quantity(on: day)
        let usual = supplier.usualQuantity(on: day)
        if q == 0 { return usual > 0 ? Color.red.opacity(0.45) : Color(.quaternarySystemFill) }
        if q > max(usual, 1) { return Color.tulaBrandFallback }
        return Color.tulaBrandFallback.opacity(0.35)
    }
}

// MARK: - One supplier

struct SupplierDetailView: View {
    @Environment(\.modelContext) private var context
    @Bindable var supplier: Supplier
    @PrimaryCurrency private var currencyCode
    @State private var settling = false
    @State private var editing = false
    @State private var monthOffset = 0

    var body: some View {
        let tally = supplier.tally()
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(detailLine)
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Card(padding: Spacing.lg, cornerRadius: CornerRadius.large) {
                    VStack(alignment: .leading, spacing: Spacing.md) {
                        HStack(alignment: .bottom) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(periodLabel)
                                    .font(.tula(.caption, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .textCase(.uppercase)
                                Text(Currency.format(tally.due, code: currencyCode))
                                    .font(.tulaSystem(size: 34, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                            }
                            Spacer()
                            if supplier.billingKind == .perDelivery {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("\(tally.delivered) delivered")
                                    if tally.skipped > 0 { Text("\(tally.skipped) skipped") }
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

                if supplier.billingKind == .perDelivery {
                    Card(padding: Spacing.md, cornerRadius: CornerRadius.large) {
                        DeliveryCalendar(supplier: supplier, monthOffset: $monthOffset) { day in
                            Haptics.selection()
                            supplier.cycle(day)
                            context.safeSave()
                        }
                    }
                }

                if let settled = supplier.settledThrough {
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
        }
        .sheet(isPresented: $settling) {
            SettleSupplierSheet(supplier: supplier, suggested: tally.due)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $editing) { SupplierFormView(supplier: supplier) }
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

/// A month of deliveries; tap a past day to change it.
struct DeliveryCalendar: View {
    let supplier: Supplier
    @Binding var monthOffset: Int
    let onTap: (Date) -> Void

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
                legend(Color.tulaBrandFallback.opacity(0.3), "Delivered")
                legend(Color.tulaBrandFallback, "Extra")
                legend(Color.red.opacity(0.45), "Skipped")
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
        let fill: Color = !past ? Color(.quaternarySystemFill)
            : q == 0 ? (usual > 0 ? Color.red.opacity(0.14) : Color(.quaternarySystemFill))
            : q > max(usual, 1) ? Color.tulaBrandFallback : Color.tulaBrandFallback.opacity(0.3)
        let mark = !past ? "" : q == 0 && usual > 0 ? "skip" : q > 1 ? "×\(q)" : ""
        return Button { if past { onTap(day) } } label: {
            VStack(spacing: 0) {
                Text("\(number)").font(.tula(.footnote, weight: .bold))
                Text(mark).font(.system(size: 9, weight: .heavy))
            }
            .foregroundStyle(q > max(usual, 1) && past ? Color.onBrand : (past ? Color.primary : Color.secondary))
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
            .overlay {
                if isToday { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary, lineWidth: 1.5) }
            }
        }
        .buttonStyle(.plain)
        .disabled(!past)
        .accessibilityLabel("\(day.formatted(.dateTime.day().month())), \(q == 0 ? (usual > 0 ? "skipped" : "no delivery") : q > 1 ? "\(q) deliveries" : "delivered")")
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
            Text(text)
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
    @State private var name = ""
    @State private var item = ""
    @State private var priceText = ""
    @State private var billing: SupplierBilling = .perDelivery
    @State private var mask = 127
    @State private var startDate = Date.now
    @State private var categoryID: UUID?
    @State private var subcategory: String?
    @State private var accountID: UUID?
    @State private var paused = false
    @State private var confirmDelete = false
    @FocusState private var focused: Field?

    private enum Field { case name, item, price }

    private var subcategoryNames: [String] {
        categories.first { $0.id == categoryID }?.subcategoryNames ?? []
    }

    static func daysLabel(_ mask: Int) -> String {
        if mask == 127 { return "every day" }
        if mask == 0b0111110 { return "weekdays" }
        let names = Calendar.current.shortWeekdaySymbols
        return (0..<7).filter { mask & (1 << $0) != 0 }.map { names[$0] }.joined(separator: ", ")
    }

    private var price: Double { Double(priceText.replacingOccurrences(of: ",", with: "")) ?? 0 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name, e.g. Veera Raju", text: $name)
                        .textInputAutocapitalization(.words)
                        .limitText($name, to: TextLimits.name)
                        .focused($focused, equals: .name)
                        .submitLabel(.next)
                        .onSubmit { focused = .item }
                    TextField("What, e.g. Milk · 1 L", text: $item)
                        .limitText($item, to: TextLimits.name)
                        .focused($focused, equals: .item)
                        .submitLabel(.next)
                        .onSubmit { focused = .price }
                }
                Section {
                    HStack {
                        Text(billing == .monthly ? "A month" : "Each delivery")
                        Spacer()
                        Text(Currency.symbol(for: currencyCode)).foregroundStyle(.secondary)
                        TextField("0", text: $priceText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 120)
                            .focused($focused, equals: .price)
                    }
                    if billing == .perDelivery {
                        weekdayPicker
                    }
                    DatePicker("Started", selection: $startDate, displayedComponents: .date)
                } header: {
                    // The billing switch heads its own section instead of sitting between cards.
                    Picker("Paid", selection: $billing) {
                        Text("Per delivery").tag(SupplierBilling.perDelivery)
                        Text("Monthly").tag(SupplierBilling.monthly)
                    }
                    .pickerStyle(.segmented)
                    .textCase(nil)
                    .padding(.bottom, Spacing.sm)
                } footer: {
                    if supplier != nil, billing == .perDelivery {
                        Text("A new price counts from today; earlier days keep the old one.")
                    }
                }
                Section {
                    Picker("Category", selection: $categoryID) {
                        Text("None").tag(UUID?.none)
                        ForEach(categories) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .onChange(of: categoryID) { _, _ in
                        if let subcategory, !subcategoryNames.contains(subcategory) { self.subcategory = nil }
                    }
                    if !subcategoryNames.isEmpty {
                        Picker("Subcategory", selection: $subcategory) {
                            Text("None").tag(String?.none)
                            ForEach(subcategoryNames, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                    }
                    Picker("Usually paid from", selection: $accountID) {
                        Text("Choose when settling").tag(UUID?.none)
                        ForEach(accounts) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                if supplier != nil {
                    Section {
                        Toggle("Paused", isOn: $paused)
                    } footer: {
                        Text("Away for a while? Nothing ticks while paused.")
                    }
                    Section {
                        Button("Delete", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(supplier == nil ? "New delivery" : "Edit delivery")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = nil }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || price <= 0 || (billing == .perDelivery && mask == 0))
                        .font(.tula(.subheadline, weight: .semibold))
                }
            }
            .confirmationDialog("Delete \(name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let supplier { context.delete(supplier); context.safeSave() }
                    dismiss()
                }
            } message: {
                Text("What's owed isn't saved as spending. Expenses already settled stay.")
            }
            .onAppear(perform: load)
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
                    mask ^= (1 << bit)
                } label: {
                    // Tinted when on, neutral when off: seven solid circles read too heavy.
                    Text(cal.veryShortStandaloneWeekdaySymbols[bit])
                        .font(.tula(.footnote, weight: on ? .bold : .medium))
                        .foregroundStyle(on ? Color.tulaBrandFallback : Color.secondary)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(on ? Color.tulaBrandFallback.opacity(0.2) : Color(.tertiarySystemFill)))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(cal.standaloneWeekdaySymbols[bit])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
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
        priceText = supplier.price.rounded() == supplier.price ? String(Int(supplier.price)) : String(supplier.price)
        billing = supplier.billingKind
        mask = supplier.weekdaysMask
        startDate = supplier.startDate
        categoryID = supplier.categoryID
        subcategory = supplier.subcategory
        accountID = supplier.accountID
        paused = supplier.isPaused
    }

    private func save() {
        let target = supplier ?? Supplier(name: name, price: price)
        if supplier == nil { context.insert(target) }
        target.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        target.item = item.trimmingCharacters(in: .whitespacesAndNewlines)
        if supplier != nil, target.billingKind == .perDelivery, billing == .perDelivery {
            target.changePrice(to: price)
        } else {
            target.price = price
        }
        target.billing = billing.rawValue
        target.weekdaysMask = billing == .monthly ? 127 : mask
        target.startDate = Calendar.current.startOfDay(for: startDate)
        target.categoryID = categoryID
        target.subcategory = subcategory.flatMap { subcategoryNames.contains($0) ? $0 : nil }
        target.accountID = accountID
        target.isPaused = paused
        target.updatedAt = .now
        context.safeSave()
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

// MARK: - Home

/// On Home once there's a delivery: what's owed this month and today's count.
struct DeliveriesHomeCard: View {
    @Query(sort: \Supplier.createdAt) private var suppliers: [Supplier]
    @PrimaryCurrency private var currencyCode
    @State private var open = false

    var body: some View {
        if !suppliers.isEmpty {
            let due = suppliers.reduce(0) { $0 + $1.tally().due }
            let today = suppliers.filter { !$0.isPaused && $0.billingKind == .perDelivery && $0.quantity(on: .now) > 0 }.count
            Button { open = true } label: {
                HStack(spacing: Spacing.md) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.tulaBrandFallback)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Deliveries · \(Currency.format(due, code: currencyCode)) owed")
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(today == 0 ? "Nothing today" : "\(today) ticked for today")
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(Spacing.lg)
                .background(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous).fill(Color.tulaCardSurface))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $open) {
                NavigationStack { DeliveriesView() }
            }
        }
    }
}
