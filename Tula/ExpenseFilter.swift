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
    var accountIDs: Set<UUID> = []
    var dateRange: DateRange = .anytime
    /// Case-insensitive merchant substring match. Used by Stats drill-downs
    /// from the Top Merchants section — tapping a merchant row pushes a
    /// filter narrowed to expenses whose `merchant` contains this string.
    /// Empty string disables the filter.
    var merchantSubstring: String = ""

    static let empty = ExpenseFilter()

    /// True when at least one dimension is narrowing results — used to
    /// decide whether to show the chip bar / pulse the toolbar icon.
    var hasAnyFilter: Bool {
        !categoryIDs.isEmpty || !accountIDs.isEmpty
            || dateRange != .anytime || !merchantSubstring.isEmpty
    }

    /// Returns true if the expense passes every active filter.
    func matches(_ expense: Expense) -> Bool {
        if !categoryIDs.isEmpty {
            guard let cat = expense.category, categoryIDs.contains(cat.id) else {
                return false
            }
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
        if !merchantSubstring.isEmpty {
            let needle = merchantSubstring.lowercased()
            guard let m = expense.merchant?.lowercased(),
                  m.contains(needle) else { return false }
        }
        return true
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

/// Modal sheet for setting filters. Three sections — categories, accounts,
/// date range. Multi-select rows with checkmarks; date range is single-select.
struct FilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: ExpenseFilter
    let categories: [Category]
    let accounts: [Account]

    /// Draft state — we mutate this freely and only commit on "Apply".
    /// Avoids the chip bar flickering as the user toggles inside the sheet.
    @State private var draft: ExpenseFilter = .empty
    @State private var showingCustomRangePicker = false
    @State private var customStart: Date = .now
    @State private var customEnd: Date = .now
    @State private var didHydrate = false

    var body: some View {
        NavigationStack {
            Form {
                categorySection
                accountSection
                dateRangeSection
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset") {
                        Haptics.tap()
                        draft = .empty
                    }
                    .disabled(!draft.hasAnyFilter)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Apply") {
                        Haptics.tap()
                        filter = draft
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                // Hydrate once — re-running after the custom-range push pops
                // would discard the draft the user has been building.
                guard !didHydrate else { return }
                didHydrate = true
                draft = filter
                if case .custom(let s, let e) = filter.dateRange {
                    customStart = s
                    customEnd = e
                } else {
                    customStart = Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now
                    customEnd = .now
                }
            }
            // Pushed inside this sheet's own stack rather than a second
            // sheet stacked on top of the first.
            .navigationDestination(isPresented: $showingCustomRangePicker) {
                customRangePicker
            }
        }
    }

    // MARK: - Category Section

    private var categorySection: some View {
        Section("Categories") {
            if categories.isEmpty {
                Text("No categories yet").foregroundStyle(.secondary)
            } else {
                ForEach(categories) { cat in
                    FilterOptionRow(
                        label: cat.name,
                        icon: cat.iconKey,
                        color: Color(hex: cat.colorHex),
                        isSelected: draft.categoryIDs.contains(cat.id)
                    ) {
                        toggle(categoryID: cat.id)
                    }
                }
            }
        }
    }

    private func toggle(categoryID: UUID) {
        if draft.categoryIDs.contains(categoryID) {
            draft.categoryIDs.remove(categoryID)
        } else {
            draft.categoryIDs.insert(categoryID)
        }
        Haptics.selection()
    }

    // MARK: - Account Section

    private var accountSection: some View {
        Section("Accounts") {
            if accounts.isEmpty {
                Text("No accounts yet").foregroundStyle(.secondary)
            } else {
                ForEach(accounts) { acc in
                    FilterOptionRow(
                        label: acc.name,
                        icon: acc.iconKey,
                        color: Color(hex: acc.colorHex),
                        isSelected: draft.accountIDs.contains(acc.id)
                    ) {
                        toggle(accountID: acc.id)
                    }
                }
            }
        }
    }

    private func toggle(accountID: UUID) {
        if draft.accountIDs.contains(accountID) {
            draft.accountIDs.remove(accountID)
        } else {
            draft.accountIDs.insert(accountID)
        }
        Haptics.selection()
    }

    // MARK: - Date Range Section

    private var dateRangeSection: some View {
        Section("Date") {
            ForEach(DateRange.presets, id: \.self) { range in
                let isSelected = draft.dateRange == range
                Button {
                    Haptics.selection()
                    draft.dateRange = range
                } label: {
                    HStack {
                        Text(range.label)
                            .foregroundStyle(.primary)
                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.tulaBrandFallback)
                                .font(.body.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }

            // Custom range row — pushes the date picker
            let customSelected: Bool = {
                if case .custom = draft.dateRange { return true }
                return false
            }()
            Button {
                Haptics.tap()
                showingCustomRangePicker = true
            } label: {
                HStack {
                    Text(customSelected ? draft.dateRange.label : "Custom…")
                        .foregroundStyle(.primary)
                    Spacer()
                    if customSelected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Color.tulaBrandFallback)
                            .font(.body.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.secondary)
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Custom range")
            .accessibilityValue(customSelected ? draft.dateRange.label : "")
            .accessibilityHint("Opens a start and end date picker")
            .accessibilityAddTraits(customSelected ? [.isSelected] : [])
        }
    }

    // MARK: - Custom range picker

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

// MARK: - Filter Option Row (in-sheet)

/// Multi-select row used inside the filter sheet for categories and
/// accounts. Tinted glyph badge + name, trailing checkmark when selected.
/// Rows replace the old horizontal chip strip so every option is visible
/// and the row grows with Dynamic Type.
private struct FilterOptionRow: View {
    let label: String
    let icon: String
    let color: Color
    let isSelected: Bool
    let onTap: () -> Void

    @ScaledMetric(relativeTo: .body) private var badgeSize: CGFloat = 30

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: Spacing.md) {
                Image(systemName: icon)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(color.cardified())
                    .frame(width: badgeSize, height: badgeSize)
                    .background(color.opacity(0.18), in: Circle())
                    .accessibilityHidden(true)
                Text(label)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.tulaBrandFallback)
                        .font(.body.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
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
                            .font(.caption.weight(.semibold))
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
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(color)
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.heavy))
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
