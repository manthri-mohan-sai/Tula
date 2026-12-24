import SwiftUI
import SwiftData

// MARK: - Filter Model

/// Composable filter state for the Activity view. Each field is an
/// independent narrowing dimension; they're ANDed in `matches(_:)`.
///
/// Kept as a plain struct (not a SwiftData model) — filter state is purely
/// session-local and doesn't need to persist across launches.
struct ExpenseFilter: Equatable, Hashable {
    var categoryIDs: Set<UUID> = []
    /// "Uncategorised" as a choice next to the categories (ORed with them).
    var includeUncategorized: Bool = false
    var accountIDs: Set<UUID> = []
    var dateRange: DateRange = .anytime
    /// Inclusive bounds; nil = open.
    var minAmount: Double? = nil
    var maxAmount: Double? = nil
    /// Case-insensitive merchant substring match. Set from the filter sheet
    /// (Plus and Pro) and from Stats drill-downs on Top Merchants.
    /// Empty string disables the filter.
    var merchantSubstring: String = ""
    /// How the expense was added (Plus and Pro).
    var addedBy: Set<AddedBy> = []
    /// Only expenses with a receipt photo (Plus and Pro).
    var hasReceipt: Bool = false
    /// From Stats: bills with items in one subcategory (or, with no name, a
    /// category's spending outside its subcategories). Bills match by their
    /// items, wherever the bill itself is filed.
    var subcategory: SubcategoryFilter? = nil
    /// Bills marked as getting money back that hasn't come yet.
    var awaitingReimbursement: Bool = false

    struct SubcategoryFilter: Hashable {
        let categoryID: UUID
        let categoryName: String
        /// nil: the category's "Everything else".
        let name: String?
        /// The category's subcategories when the filter was made, to tell a named one from "everything else".
        let known: [String]

        var label: String { "\(categoryName) › \(name ?? "Everything else")" }

        /// The parts of a bill this filter covers; empty when none.
        func parts(of expense: Expense) -> [CategoryShare] {
            CategoryShare.split(expense).filter { share in
                guard share.categoryID == categoryID else { return false }
                let sub = share.subcategory?.lowercased()
                if let name { return sub == name.lowercased() }
                return sub == nil || !known.contains { $0.lowercased() == sub }
            }
        }
    }

    static let empty = ExpenseFilter()

    /// User-facing grouping of `ExpenseSource`.
    enum AddedBy: String, CaseIterable, Hashable, Identifiable {
        case typed, voice, bankAlert, recurring, watchOrWidget, imported

        var id: String { rawValue }

        var label: String {
            switch self {
            case .typed: return "Typed"
            case .voice: return "Voice & Siri"
            case .bankAlert: return "Bank alerts"
            case .recurring: return "Recurring"
            case .watchOrWidget: return "Watch & widget"
            case .imported: return "Imported"
            }
        }

        var icon: String {
            switch self {
            case .typed: return "keyboard"
            case .voice: return "mic.fill"
            case .bankAlert: return "building.columns.fill"
            case .recurring: return "arrow.clockwise"
            case .watchOrWidget: return "applewatch"
            case .imported: return "square.and.arrow.down"
            }
        }

        init(_ source: ExpenseSource) {
            switch source {
            case .manual, .nlp: self = .typed
            case .smartParsed, .siri: self = .voice
            case .automation: self = .bankAlert
            case .recurring: self = .recurring
            case .watch, .widget: self = .watchOrWidget
            case .imported, .upiPay: self = .imported
            }
        }
    }

    /// True when at least one dimension is narrowing results — used to
    /// decide whether to show the chip bar / pulse the toolbar icon.
    var hasAnyFilter: Bool { self != .empty }

    /// Filters only Plus and Pro can set from the sheet.
    var usesPaidFilters: Bool {
        !merchantSubstring.isEmpty || !addedBy.isEmpty || hasReceipt
    }

    /// Returns true if the expense passes every active filter.
    func matches(_ expense: Expense) -> Bool {
        if !categoryIDs.isEmpty || includeUncategorized {
            let inCategory = expense.category.map { categoryIDs.contains($0.id) } ?? false
            let uncategorized = includeUncategorized && expense.category == nil
            guard inCategory || uncategorized else { return false }
        }
        if !accountIDs.isEmpty {
            guard let acc = expense.account, accountIDs.contains(acc.id) else {
                return false
            }
        }
        if dateRange != .anytime {
            let (start, end) = dateRange.interval()
            guard expense.date >= start && expense.date < end else { return false }
        }
        if let minAmount, expense.amount < minAmount { return false }
        if let maxAmount, expense.amount > maxAmount { return false }
        if !merchantSubstring.isEmpty {
            let needle = merchantSubstring.lowercased()
            guard let m = expense.merchant?.lowercased(),
                  m.contains(needle) else { return false }
        }
        if !addedBy.isEmpty, !addedBy.contains(AddedBy(expense.source)) { return false }
        if hasReceipt, expense.receiptImageData == nil { return false }
        if let subcategory, subcategory.parts(of: expense).isEmpty { return false }
        if awaitingReimbursement, !expense.isAwaitingReimbursement { return false }
        return true
    }

    /// What a bill counts for under this filter: with a subcategory, just its
    /// items' share (matching what Stats showed); otherwise the whole amount.
    func amount(of expense: Expense) -> Double {
        // Totals match Stats: money coming back for a bill isn't spending.
        guard let subcategory else { return expense.spendAmount }
        return subcategory.parts(of: expense).reduce(0) { $0 + $1.amount }
    }

    /// "₹500–₹2,000", "₹500 or more", "Up to ₹2,000".
    func amountLabel(currencyCode: String) -> String? {
        switch (minAmount, maxAmount) {
        case let (lo?, hi?): return "\(Currency.format(lo, code: currencyCode))–\(Currency.format(hi, code: currencyCode))"
        case let (lo?, nil): return "\(Currency.format(lo, code: currencyCode)) or more"
        case let (nil, hi?): return "Up to \(Currency.format(hi, code: currencyCode))"
        default: return nil
        }
    }
}

// MARK: - Date Range

/// Preset windows for filtering. We use presets rather than a free-form
/// range picker because expense triage is almost always "recent" — week,
/// month, last month. "Custom" is the escape hatch for the rare arbitrary
/// range needs.
enum DateRange: Equatable, Hashable {
    case anytime
    case thisWeek
    case thisMonth
    case lastMonth
    case last30Days
    case last90Days
    case thisYear
    case custom(start: Date, end: Date)

    var label: String {
        switch self {
        case .anytime:     return "Anytime"
        case .thisWeek:    return "This week"
        case .thisMonth:   return "This month"
        case .lastMonth:   return "Last month"
        case .last30Days:  return "Last 30 days"
        case .last90Days:  return "Last 90 days"
        case .thisYear:    return "This year"
        case .custom(let s, let e):
            let style = Date.FormatStyle.dateTime.day().month(.abbreviated)
            return "\(s.formatted(style)) – \(e.formatted(style))"
        }
    }

    /// Half-open interval `[start, end)` matching the preset, relative to now.
    func interval(now: Date = .now, calendar: Calendar = .current) -> (start: Date, end: Date) {
        switch self {
        case .anytime:
            return (.distantPast, .distantFuture)
        case .thisWeek:
            let i = calendar.dateInterval(of: .weekOfYear, for: now)
                ?? DateInterval(start: now, duration: 0)
            return (i.start, i.end)
        case .thisMonth:
            let i = calendar.dateInterval(of: .month, for: now)
                ?? DateInterval(start: now, duration: 0)
            return (i.start, i.end)
        case .lastMonth:
            guard let prev = calendar.date(byAdding: .month, value: -1, to: now),
                  let i = calendar.dateInterval(of: .month, for: prev) else {
                return (now, now)
            }
            return (i.start, i.end)
        case .last30Days:
            // Anchor to the start of the day so the window doesn't drift
            // with the time of day the filter happens to be applied.
            let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -30, to: now) ?? now)
            return (start, now)
        case .last90Days:
            let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -90, to: now) ?? now)
            return (start, now)
        case .thisYear:
            let i = calendar.dateInterval(of: .year, for: now)
                ?? DateInterval(start: now, duration: 0)
            return (i.start, i.end)
        case .custom(let s, let e):
            // End is inclusive in the picker; bump by 1 second so the
            // half-open `< end` matches "through end of day".
            let endExclusive = calendar.date(byAdding: .second, value: 1, to: e) ?? e
            return (s, endExclusive)
        }
    }

    /// Presets shown in the sheet. Custom is excluded from this list since
    /// it's accessed via a dedicated "Custom" entry below.
    static let presets: [DateRange] = [
        .anytime, .thisWeek, .thisMonth, .lastMonth,
        .last30Days, .last90Days, .thisYear
    ]
}

// MARK: - Filter Sheet

/// Every filter on one screen: date, amount and accounts as compact chips,
/// categories collapsed to the most used (all of them one tap away, with
/// search), then the Plus/Pro filters. Nothing important is below a long
/// list, so it's obvious there is more than categories to filter by.
struct FilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: ExpenseFilter
    let categories: [Category]
    let accounts: [Account]
    var currencyCode: String = "INR"

    /// Draft state — we mutate this freely and only commit on "Apply".
    /// Avoids the chip bar flickering as the user toggles inside the sheet.
    @State private var draft: ExpenseFilter = .empty
    @State private var showingCustomRangePicker = false
    @State private var customStart: Date = .now
    @State private var customEnd: Date = .now
    @State private var didHydrate = false
    @State private var showingAllCategories = false
    @State private var categorySearch = ""
    @State private var minText = ""
    @State private var maxText = ""
    @State private var showingPaywall = false

    /// Categories shown before "All categories".
    static let collapsedCategoryCount = 6

    private var paidFiltersUnlocked: Bool { EntitlementsStore.shared.current.plan >= .plus }

    var body: some View {
        NavigationStack {
            Form {
                dateSection
                amountSection
                if !accounts.isEmpty { accountSection }
                categorySection
                reimbursementSection
                moreSection
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset") {
                        Haptics.tap()
                        draft = .empty
                        minText = ""
                        maxText = ""
                    }
                    .disabled(!draft.hasAnyFilter)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Apply") {
                        Haptics.tap()
                        commitAmounts()
                        filter = draft
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear(perform: hydrate)
            // Pushed inside this sheet's own stack rather than a second
            // sheet stacked on top of the first.
            .navigationDestination(isPresented: $showingCustomRangePicker) {
                customRangePicker
            }
            .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
        }
    }

    private func hydrate() {
        // Hydrate once — re-running after the custom-range push pops
        // would discard the draft the user has been building.
        guard !didHydrate else { return }
        didHydrate = true
        draft = filter
        minText = filter.minAmount.map(Self.plain) ?? ""
        maxText = filter.maxAmount.map(Self.plain) ?? ""
        if case .custom(let s, let e) = filter.dateRange {
            customStart = s
            customEnd = e
        } else {
            customStart = Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now
            customEnd = .now
        }
        // Keep a selected category visible even if it isn't a top one.
        showingAllCategories = !draft.categoryIDs.isSubset(of: Set(collapsedCategories.map(\.id)))
    }

    private static func plain(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
    }

    /// Typed bounds become numbers; an empty or invalid field means open.
    /// Swapped bounds are put right rather than rejected.
    private func commitAmounts() {
        let lo = Double(minText.replacingOccurrences(of: ",", with: ""))
        let hi = Double(maxText.replacingOccurrences(of: ",", with: ""))
        if let lo, let hi, lo > hi {
            draft.minAmount = hi
            draft.maxAmount = lo
        } else {
            draft.minAmount = lo.flatMap { $0 > 0 ? $0 : nil }
            draft.maxAmount = hi.flatMap { $0 > 0 ? $0 : nil }
        }
    }

    // MARK: Date

    private var dateSection: some View {
        Section("Date") {
            WrapLayout(spacing: Spacing.sm, alignment: .leading) {
                ForEach(DateRange.presets, id: \.self) { range in
                    FilterChip(label: range.label, isSelected: draft.dateRange == range) {
                        draft.dateRange = range
                    }
                }
                FilterChip(label: customLabel, icon: "calendar", isSelected: isCustomRange) {
                    showingCustomRangePicker = true
                }
                .accessibilityHint("Opens a start and end date picker")
            }
            .padding(.vertical, Spacing.xs)
        }
    }

    private var isCustomRange: Bool {
        if case .custom = draft.dateRange { return true }
        return false
    }

    private var customLabel: String { isCustomRange ? draft.dateRange.label : "Custom…" }

    // MARK: Amount

    private var amountSection: some View {
        Section("Amount") {
            HStack(spacing: Spacing.md) {
                amountField("Min", text: $minText)
                Text("to").foregroundStyle(.secondary)
                amountField("Max", text: $maxText)
            }
        }
    }

    private func amountField(_ title: String, text: Binding<String>) -> some View {
        HStack(spacing: 4) {
            Text(Currency.symbol(for: currencyCode)).foregroundStyle(.secondary)
            TextField(title, text: text)
                .keyboardType(.decimalPad)
                .onChange(of: text.wrappedValue) { _, _ in commitAmounts() }
        }
        .padding(.horizontal, Spacing.md)
        .frame(minHeight: 44)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) amount")
    }

    // MARK: Accounts

    private var accountSection: some View {
        Section("Accounts") {
            WrapLayout(spacing: Spacing.sm, alignment: .leading) {
                ForEach(accounts) { acc in
                    FilterChip(label: acc.name, icon: acc.iconKey, color: Color(hex: acc.colorHex),
                               isSelected: draft.accountIDs.contains(acc.id)) {
                        draft.accountIDs.formSymmetricDifference([acc.id])
                    }
                }
            }
            .padding(.vertical, Spacing.xs)
        }
    }

    // MARK: Categories

    /// Most used first, so the six shown are the ones people filter by.
    private var rankedCategories: [Category] {
        categories.sorted { $0.expenses.count > $1.expenses.count }
    }

    private var collapsedCategories: [Category] {
        Array(rankedCategories.prefix(Self.collapsedCategoryCount))
    }

    private var visibleCategories: [Category] {
        guard showingAllCategories else { return collapsedCategories }
        let query = categorySearch.trimmingCharacters(in: .whitespaces)
        let all = categories.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return query.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var categorySection: some View {
        Section {
            if showingAllCategories && categories.count > 12 {
                TextField("Search categories", text: $categorySearch)
                    .textInputAutocapitalization(.never)
            }
            WrapLayout(spacing: Spacing.sm, alignment: .leading) {
                ForEach(visibleCategories) { cat in
                    FilterChip(label: cat.name, icon: cat.iconKey, color: Color(hex: cat.colorHex),
                               isSelected: draft.categoryIDs.contains(cat.id)) {
                        draft.categoryIDs.formSymmetricDifference([cat.id])
                    }
                }
                FilterChip(label: "Uncategorised", icon: "tag.slash", isSelected: draft.includeUncategorized) {
                    draft.includeUncategorized.toggle()
                }
            }
            .padding(.vertical, Spacing.xs)
            if categories.count > Self.collapsedCategoryCount {
                Button(showingAllCategories ? "Show fewer" : "All \(categories.count) categories") {
                    Haptics.tap()
                    withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
                        showingAllCategories.toggle()
                        categorySearch = ""
                    }
                }
                .font(.tula(.subheadline, weight: .medium))
            }
        } header: {
            Text("Categories")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    private var reimbursementSection: some View {
        Section {
            Toggle("Waiting to be paid back", isOn: $draft.awaitingReimbursement)
        }
    }

    // MARK: Plus and Pro

    private var moreSection: some View {
        Section {
            HStack {
                Image(systemName: "storefront").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Merchant contains", text: $draft.merchantSubstring)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .frame(minHeight: 44)
            .disabled(!paidFiltersUnlocked)
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Text("Added by").font(.tula(.subheadline)).foregroundStyle(.secondary)
                WrapLayout(spacing: Spacing.sm, alignment: .leading) {
                    ForEach(ExpenseFilter.AddedBy.allCases) { kind in
                        FilterChip(label: kind.label, icon: kind.icon, isSelected: draft.addedBy.contains(kind)) {
                            draft.addedBy.formSymmetricDifference([kind])
                        }
                    }
                }
            }
            .padding(.vertical, Spacing.xs)
            .disabled(!paidFiltersUnlocked)
            Toggle("Has a receipt photo", isOn: $draft.hasReceipt)
                .disabled(!paidFiltersUnlocked)
        } header: {
            Group {
                HStack {
                    Text("More filters")
                    Spacer()
                    if !paidFiltersUnlocked { LockedPlanPill(plan: .plus) }
                }
            }
            .font(.tula(.subheadline, weight: .medium))
        } footer: {
            if !paidFiltersUnlocked {
                Button("Merchant, how it was added and receipts are on Plus and Pro. See plans") {
                    showingPaywall = true
                }
                .font(.tula(.footnote))
            }
        }
    }

    // MARK: Custom range picker

    private var customRangePicker: some View {
        Form {
            DatePicker("From", selection: $customStart, displayedComponents: .date)
            DatePicker("To", selection: $customEnd,
                       in: customStart...,
                       displayedComponents: .date)
        }
        .navigationTitle("Custom Range")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Set") {
                    let start = Calendar.current.startOfDay(for: customStart)
                    let end = endOfDay(customEnd)
                    draft.dateRange = .custom(start: start, end: end)
                    showingCustomRangePicker = false
                }
                .fontWeight(.semibold)
            }
        }
    }

    private func endOfDay(_ date: Date) -> Date {
        Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: date) ?? date
    }
}

// MARK: - Filter chip (in-sheet)

/// Selectable pill used throughout the filter sheet. 44pt tall hit area,
/// checkmark plus tint when selected so selection doesn't rely on colour.
private struct FilterChip: View {
    let label: String
    var icon: String? = nil
    var color: Color = .secondary
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: 6) {
                if isSelected {
                    Image(systemName: "checkmark").font(.tula(.caption2, weight: .bold))
                } else if let icon {
                    Image(systemName: icon).font(.tula(.caption2, weight: .semibold)).foregroundStyle(color)
                }
                Text(label).font(.tula(.subheadline, weight: isSelected ? .semibold : .regular)).lineLimit(1)
            }
            .foregroundStyle(isSelected ? Color.onBrand : .primary)
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)
            .background(
                Capsule().fill(isSelected ? Color.tulaBrandFallback : Color.secondary.opacity(0.12))
            )
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

// MARK: - Active Filter Chip Bar (above the list)

/// Compact horizontal bar above the list summarising active filters with
/// individual remove-buttons on each chip, plus a "Clear all" affordance.
struct ActiveFilterChipBar: View {
    @Binding var filter: ExpenseFilter
    let currencyCode: String
    /// Supplied by the presenter (which already queries both) so this bar
    /// doesn't run its own duplicate `@Query`s.
    let allCategories: [Category]
    let allAccounts: [Account]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedCategories: [Category] {
        allCategories.filter { filter.categoryIDs.contains($0.id) }
    }

    private var selectedAccounts: [Account] {
        allAccounts.filter { filter.accountIDs.contains($0.id) }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if filter.dateRange != .anytime {
                    chip(
                        label: filter.dateRange.label,
                        icon: "calendar",
                        color: .secondary
                    ) {
                        filter.dateRange = .anytime
                    }
                }

                if let amount = filter.amountLabel(currencyCode: currencyCode) {
                    chip(label: amount, icon: "indianrupeesign", color: .secondary) {
                        filter.minAmount = nil
                        filter.maxAmount = nil
                    }
                }

                if filter.includeUncategorized {
                    chip(label: "Uncategorised", icon: "tag.slash", color: .secondary) {
                        filter.includeUncategorized = false
                    }
                }

                ForEach(ExpenseFilter.AddedBy.allCases.filter { filter.addedBy.contains($0) }) { kind in
                    chip(label: kind.label, icon: kind.icon, color: .secondary) {
                        filter.addedBy.remove(kind)
                    }
                }

                if filter.awaitingReimbursement {
                    chip(label: "Waiting to be paid back", icon: "clock.arrow.circlepath", color: .orange) {
                        filter.awaitingReimbursement = false
                    }
                }

                if filter.hasReceipt {
                    chip(label: "Has receipt", icon: "doc.text.viewfinder", color: .secondary) {
                        filter.hasReceipt = false
                    }
                }

                // Merchant substring filter — shown as a quoted chip so
                // the user knows this is a fuzzy match, not an exact one.
                if !filter.merchantSubstring.isEmpty {
                    chip(
                        label: "\u{201C}\(filter.merchantSubstring)\u{201D}",
                        icon: "tag.fill",
                        color: .secondary
                    ) {
                        filter.merchantSubstring = ""
                    }
                }

                if let sub = filter.subcategory {
                    let cat = allCategories.first { $0.id == sub.categoryID }
                    chip(
                        label: sub.label,
                        icon: cat?.iconKey ?? "square.grid.2x2",
                        color: cat.map { Color(hex: $0.colorHex) } ?? .secondary
                    ) {
                        filter.subcategory = nil
                    }
                }

                ForEach(selectedCategories) { cat in
                    chip(
                        label: cat.name,
                        icon: cat.iconKey,
                        color: Color(hex: cat.colorHex)
                    ) {
                        filter.categoryIDs.remove(cat.id)
                    }
                }

                ForEach(selectedAccounts) { acc in
                    chip(
                        label: acc.name,
                        icon: acc.iconKey,
                        color: Color(hex: acc.colorHex)
                    ) {
                        filter.accountIDs.remove(acc.id)
                    }
                }

                // Clear-all — only shown when 2+ chips present
                if filterChipCount >= 2 {
                    Button {
                        Haptics.tap()
                        filter = .empty
                    } label: {
                        Text("Clear all")
                            .font(.tula(.caption, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear all filters")
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var filterChipCount: Int {
        (filter.dateRange != .anytime ? 1 : 0)
            + (filter.merchantSubstring.isEmpty ? 0 : 1)
            + (filter.minAmount != nil || filter.maxAmount != nil ? 1 : 0)
            + (filter.includeUncategorized ? 1 : 0)
            + filter.addedBy.count
            + (filter.hasReceipt ? 1 : 0)
            + (filter.awaitingReimbursement ? 1 : 0)
            + (filter.subcategory == nil ? 0 : 1)
            + selectedCategories.count
            + selectedAccounts.count
    }

    /// The whole chip is the remove button: a 9pt "×" alone was a ~15pt
    /// target with no label. The pill keeps its compact look; the hit area
    /// is padded out to 44pt and VoiceOver hears "Remove <filter>".
    private func chip(label: String, icon: String, color: Color,
                      onRemove: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                onRemove()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(color)
                Text(label)
                    .font(.tula(.caption, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.tula(.caption2, weight: .heavy))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            // Opacity bumped 0.13 → 0.18 so the capsule reads as a defined
            // pill rather than a wash of color. Particularly noticeable for
            // .secondary-tinted chips (date range, clear-all) where 0.13
            // was nearly invisible on the system grouped background.
            .background(color.opacity(0.18), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(label) filter")
    }
}
