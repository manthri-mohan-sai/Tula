import SwiftUI
import SwiftData
import Charts

// MARK: - Period

/// Time window for stats. Apple Health convention — three meaningful periods
/// that cover the questions users actually ask of their spending data.
enum StatsPeriod: String, CaseIterable, Identifiable {
    case week, month, sixMonths

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .week: return "Week"
        case .month: return "Month"
        case .sixMonths: return "6 Months"
        }
    }
}

// MARK: - View

struct StatsView: View {
    @Environment(\.modelContext) private var context
    /// Every expense, private ones included: totals, charts and heat-maps
    /// are aggregates, so private spend counts there. Anything itemised
    /// (categories, merchants, day details) uses `rangeVisibleExpenses`.
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var queriedAccounts: [Account]
    @Query(sort: \Category.sortOrder) private var allCategories: [Category]
    private let privacy = PrivacySession.shared
    private let index = SpendingIndex.shared
    /// Numbers for the shown period, computed off the main thread from the
    /// spending index (see SpendingIndex). Only used while it matches the
    /// current data and inputs; otherwise the screen shows placeholders.
    @State private var computed: (version: Int, inputs: StatsSnapshot.Inputs, snapshot: StatsSnapshot)?
    /// The period's expenses for item lists (menus, day details), fetched
    /// once per data version and period, never from a view body.
    @State private var rangeCache: (version: Int, range: DateInterval, expenses: [Expense])?
    private var allAccounts: [Account] { privacy.visibleAccounts(queriedAccounts) }
    @PrimaryCurrency private var currencyCode
    @AppStorage("themePresetID") private var themePresetID: String = "saffron"

    @State private var period: StatsPeriod = .month

    /// 0 = current period, -1 = previous, etc. Reset to 0 when period changes.
    @State private var periodOffset: Int = 0

    /// Date the user is dragging on the chart (nil when not interacting).
    @State private var chartSelectedDate: Date?
    @State private var selectedWeekday: String?
    @State private var selectedCalendarDay: Date?

    /// Namespace for the period picker's animated selection pill.
    @Namespace private var pickerNamespace

    // MARK: - Drill-down state
    //
    // Stats cards (Top Category, Biggest Day, etc.) are tappable and
    // push to AllExpensesView with a preset filter applied. The two
    // navigation states map 1:1 to the two cards that have a meaningful
    // drill-down destination — others (Per Day, Transactions) push
    // unfiltered or are informational.
    @State private var navPath = NavigationPath()

    /// Last chart point the user inspected — persists after finger lift so
    /// the user can tap the drill-down pill below the chart.
    @State private var pinnedChartDate: Date?

    /// Drives the staggered fill animation for category proportion bars.
    @State private var categoryBarsAppeared: Bool = false
    /// The By Category card lists subcategories across categories instead (Plus).
    @State private var showsSubcategories = false
    @State private var showingSubcategoryPaywall = false

    /// Day Story — long-press on a chart point to see that day's narrative.
    @State private var dayStoryDate: Date?

    // MARK: - Period Math

    /// Returns the date range for the current period at the current offset.
    private var currentRange: DateInterval {
        rangeFor(period: period, offset: periodOffset)
    }

    private var previousRange: DateInterval {
        rangeFor(period: period, offset: periodOffset - 1)
    }

    private func rangeFor(period: StatsPeriod, offset: Int) -> DateInterval {
        let cal = Calendar.current
        switch period {
        case .week:
            let start = cal.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now
            let shifted = cal.date(byAdding: .weekOfYear, value: offset, to: start) ?? start
            return cal.dateInterval(of: .weekOfYear, for: shifted) ?? DateInterval(start: shifted, end: shifted)
        case .month:
            let start = cal.dateInterval(of: .month, for: .now)?.start ?? .now
            let shifted = cal.date(byAdding: .month, value: offset, to: start) ?? start
            return cal.dateInterval(of: .month, for: shifted) ?? DateInterval(start: shifted, end: shifted)
        case .sixMonths:
            // Use anchored 6-month window — last full 6 months from current.
            let monthStart = cal.dateInterval(of: .month, for: .now)?.start ?? .now
            let shiftedStart = cal.date(byAdding: .month, value: offset * 6 - 5, to: monthStart) ?? monthStart
            let shiftedEnd = cal.date(byAdding: .month, value: 1, to: cal.date(byAdding: .month, value: offset * 6, to: monthStart) ?? monthStart) ?? monthStart
            return DateInterval(start: shiftedStart, end: shiftedEnd)
        }
    }

    private var rangeLabel: String {
        let start = currentRange.start
        let end = currentRange.end.addingTimeInterval(-1)   // inclusive end
        let cal = Calendar.current
        switch period {
        case .week:
            // "May 13 – 19" or "Apr 28 – May 4"
            let sameMonth = cal.isDate(start, equalTo: end, toGranularity: .month)
            if sameMonth {
                let monthDay = start.formatted(.dateTime.month(.abbreviated).day())
                let endDay = end.formatted(.dateTime.day())
                return "\(monthDay) – \(endDay)"
            } else {
                let startStr = start.formatted(.dateTime.month(.abbreviated).day())
                let endStr = end.formatted(.dateTime.month(.abbreviated).day())
                return "\(startStr) – \(endStr)"
            }
        case .month:
            return start.formatted(.dateTime.month(.wide).year())
        case .sixMonths:
            let startStr = start.formatted(.dateTime.month(.abbreviated))
            let endStr = end.formatted(.dateTime.month(.abbreviated).year())
            return "\(startStr) – \(endStr)"
        }
    }

    private var isCurrentPeriod: Bool { periodOffset == 0 }

    // MARK: - Derived Stats

    /// Minute-granular so the key is stable across renders yet "today" moves.
    private var statsInputs: StatsSnapshot.Inputs {
        let minute = (Date.now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60
        return StatsSnapshot.Inputs(
            range: currentRange,
            previousRange: previousRange,
            isCurrentPeriod: isCurrentPeriod,
            monthlyBuckets: period == .sixMonths,
            revealed: privacy.privateRevealed,
            now: Date(timeIntervalSinceReferenceDate: minute)
        )
    }

    private struct StatsKey: Hashable {
        var version: Int
        var built: Int
        var inputs: StatsSnapshot.Inputs
    }

    private var statsKey: StatsKey {
        StatsKey(version: index.version, built: index.builtVersion, inputs: statsInputs)
    }

    /// The snapshot for exactly this data and period, or nil while it is
    /// being computed. Never an older one: old totals would be wrong totals.
    private var stats: StatsSnapshot? {
        guard let computed, computed.version == index.version, computed.inputs == statsInputs else { return nil }
        return computed.snapshot
    }

    /// Same period, one save behind: kept on screen until the new numbers
    /// land. A different period has no previous snapshot and shows the
    /// placeholder instead.
    private var previousStats: StatsSnapshot? {
        guard let computed, computed.inputs == statsInputs else { return nil }
        return computed.snapshot
    }

    private var current: StatsSnapshot { stats ?? previousStats ?? StatsSnapshot() }

    private func refreshStats() async {
        // `.task(id:)` restarts on every tab appearance; recomputing an
        // unchanged snapshot re-renders the whole screen mid-transition.
        guard stats == nil else { return }
        let inputs = statsInputs
        guard let result = await SnapshotRunner.compute({ StatsSnapshot.make(records: $0, inputs: inputs) }) else { return }
        computed = (result.version, inputs, result.snapshot)
        let range = DateInterval(start: currentRange.start, end: currentRange.end)
        if rangeCache?.version != result.version || rangeCache?.range != range {
            rangeCache = (result.version, range, fetchExpenses(from: range.start, to: range.end))
        }
    }

    /// Item lists (day details, drill-downs) read the models on demand,
    /// fetched for just the dates they show.
    private func fetchExpenses(from start: Date, to end: Date) -> [Expense] {
        let descriptor = FetchDescriptor<Expense>(
            predicate: #Predicate { $0.date >= start && $0.date < end },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Cached by `refreshStats`. Deleted rows drop out until the next
    /// refresh replaces the list.
    private var rangeExpenses: [Expense] {
        guard let rangeCache, rangeCache.version == index.version,
              rangeCache.range.start == currentRange.start,
              rangeCache.range.end == currentRange.end else { return [] }
        return rangeCache.expenses.filter { !$0.isDeleted && $0.modelContext != nil }
    }

    /// Expenses in [start, end): from the cached period when it covers the
    /// span, otherwise one fetch (a day outside the period, rarely).
    private func expenses(from start: Date, to end: Date) -> [Expense] {
        if let rangeCache, rangeCache.version == index.version,
           start >= rangeCache.range.start, end <= rangeCache.range.end {
            return rangeExpenses.filter { $0.date >= start && $0.date < end }
        }
        return fetchExpenses(from: start, to: end)
    }

    private var rangeVisibleExpenses: [Expense] { privacy.visible(rangeExpenses) }

    private var totalThisPeriod: Double { current.total }

    private var totalPreviousPeriod: Double { current.previousTotal }

    /// Fair like-for-like comparison: only count previous period up to the
    /// same elapsed fraction. Avoids "we're behind!" panic on day 2 of a month.
    private var trendVsPrevious: Double? {
        let comparable = current.comparablePreviousTotal
        guard comparable > 0 else { return nil }
        return (totalThisPeriod - comparable) / comparable
    }

    private var transactionCount: Int { current.count }

    private var averagePerDay: Double {
        totalThisPeriod / Double(max(current.elapsedDays, 1))
    }

    private var topCategoryItem: (category: Category, amount: Double)? {
        categoryBreakdown.first
    }

    private var biggestDay: (date: Date, amount: Double)? { current.biggestDay }

    /// Private spend is one "Private" row (`PrivateSlice.category`).
    private var categoryBreakdown: [(category: Category, amount: Double)] {
        let byID = Dictionary(allCategories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var rows = current.categoryTotals.compactMap { item -> (category: Category, amount: Double)? in
            byID[item.id].map { (category: $0, amount: item.amount) }
        }
        if current.hiddenTotal > 0 {
            rows.append((category: PrivateSlice.category, amount: current.hiddenTotal))
            rows.sort { $0.amount > $1.amount }
        }
        return rows
    }

    private var topMerchants: [(name: String, count: Int, amount: Double)] {
        current.topMerchants.map { (name: $0.name, count: $0.count, amount: $0.amount) }
    }

    /// Chart data — granularity adapts to period.
    private var chartData: [(label: Date, total: Double)] { current.chart }

    private var hasAnySpend: Bool { totalThisPeriod > 0 }

    /// Single most interesting pattern from the data — shown as a pill
    /// between the insight grid and the chart. Returns nil when nothing
    /// noteworthy is detected (avoids a "meh" callout).
    private var insightCallout: String? {
        guard hasAnySpend else { return nil }

        // 1. No-spend streak (day-level periods only, past days only)
        if period != .sixMonths {
            let today = Calendar.current.startOfDay(for: .now)
            let cutoff = Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
            let zeroCount = chartData.filter { $0.total == 0 && $0.label < cutoff }.count
            let periodWord = period == .week ? "week" : "month"
            if zeroCount >= 3 {
                return "\(zeroCount) no-spend days this \(periodWord)"
            }
        }

        // 2. Weekend vs weekday ratio
        if !weekdayData.isEmpty {
            let weekendIDs: Set<Int> = [1, 7]  // Sun=1, Sat=7
            let weekendTotal = weekdayData.filter { weekendIDs.contains($0.weekday) }.reduce(0.0) { $0 + $1.total }
            let weekdayTotal = weekdayData.filter { !weekendIDs.contains($0.weekday) }.reduce(0.0) { $0 + $1.total }
            if weekdayTotal > 0 {
                let ratio = (weekendTotal / 2) / (weekdayTotal / 5)
                if ratio >= 1.8 {
                    return "Weekends cost \(String(format: "%.1f", ratio))x more per day"
                } else if ratio <= 0.5 {
                    return "Weekdays cost \(String(format: "%.1f", 1 / ratio))x more per day"
                }
            }
        }

        // 3. Spending pace vs previous period
        if let trend = trendVsPrevious, isCurrentPeriod {
            let label = formatDeltaPercent(trend)
            let periodWord = period == .week ? "week" : "month"
            if trend > 0.15 {
                return "Spending \(label) faster than last \(periodWord)"
            } else if trend < -0.15 {
                return "\(label) under last \(periodWord)'s pace"
            }
        }

        return nil
    }

    // MARK: - Body

    /// Shown for the moment a period's numbers are being worked out, so an
    /// old total never stands in for the new one.
    private var statsLoadingPlaceholder: some View {
        VStack(spacing: Spacing.lg) {
            ForEach(0..<2, id: \.self) { _ in
                RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                    .fill(Color.secondary.opacity(0.08))
                    .frame(height: 140)
            }
        }
        .accessibilityLabel("Loading stats")
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                VStack(spacing: Spacing.lg) {
                    periodPicker
                    heroCard
                        .redacted(reason: stats == nil && previousStats == nil ? .placeholder : [])
                    // Free keeps the current + previous 2 months; older
                    // periods are a blurred preview with an upgrade card.
                    VStack(spacing: Spacing.lg) {
                        if stats == nil && previousStats == nil {
                            statsLoadingPlaceholder
                        } else if hasAnySpend {
                            insightGrid
                            if period != .month { insightCalloutPill }
                            if period != .month { chartCard }
                            if period == .month { spendingCalendarCard }
                            if period != .month && !weekdayData.isEmpty { weekdayChartCard }
                            if !categoryBreakdown.isEmpty { categoryBreakdownCard }
                            if !topMerchants.isEmpty { topMerchantsCard }
                        } else {
                            emptyState
                        }
                    }
                    .planPreviewLock(
                        EntitlementsStore.shared.statsAccess(periodStart: currentRange.start),
                        title: "See your full history with Plus",
                        message: "Free shows this month and the two before it. Your older data is safe — Plus unlocks every month."
                    )
                }
                .adaptiveContentWidth(compactPadding: Spacing.md)
                .padding(.top, Spacing.md)
                .padding(.bottom, Spacing.lg)
            }
            .background {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.tulaBrandFallback.opacity(0.12), Color.tulaBrandFallback.opacity(0.05), Color.tulaBackground],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 400)
                    Color.tulaBackground
                }
                .ignoresSafeArea()
            }
            .navigationTitle("Stats")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        MonthlyReportsListView()
                    } label: {
                        Label("Reports", systemImage: "calendar.badge.checkmark")
                    }
                }
            }
            .navigationBarTitleDisplayMode(.large)
            .task(id: statsKey) { await refreshStats() }
            .navigationDestination(for: ExpenseFilter.self) { filter in
                AllExpensesView(presetFilter: filter)
            }
            .onChange(of: period) { _, _ in
                Haptics.selection()
                withAnimation(AppAnimation.gentle) {
                    periodOffset = 0
                    pinnedChartDate = nil
                    selectedCalendarDay = nil
                }
            }
            .onChange(of: periodOffset) { _, _ in
                // Reset chart/category state whenever the period window
                // moves — keeps stale data from lingering across windows.
                // Wrapped in withAnimation so removals are smooth.
                withAnimation(AppAnimation.snappy) {
                    pinnedChartDate = nil
                    selectedCalendarDay = nil
                }
            }
            .onChange(of: chartSelectedDate) { old, new in
                // When the user lifts their finger, persist the last
                // selected point so the drill-down pill stays visible.
                if new == nil, let old {
                    withAnimation(AppAnimation.snappy) {
                        pinnedChartDate = old
                    }
                }
            }
            .sheet(isPresented: Binding(
                get: { dayStoryDate != nil },
                set: { if !$0 { dayStoryDate = nil } }
            )) {
                if let date = dayStoryDate {
                    dayStorySheet(for: date)
                }
            }
        }
    }

    // MARK: - Day Story

    /// Long-press on a chart point to see that day's narrative — a
    /// mini-summary of what happened that day.
    private func dayStorySheet(for date: Date) -> some View {
        let cal = Calendar.current
        let isMonthly = period == .sixMonths
        let start = isMonthly ? cal.dateInterval(of: .month, for: date)?.start ?? date : cal.startOfDay(for: date)
        let end = isMonthly
            ? (cal.date(byAdding: .month, value: 1, to: start) ?? start)
            : (cal.date(byAdding: .day, value: 1, to: start) ?? start)
        let dayAll = expenses(from: start, to: end)
        let dayExpenses = privacy.visible(dayAll).sorted { $0.amount > $1.amount }
        let total = dayAll.reduce(0) { $0 + $1.spendAmount }
        let biggest = dayExpenses.first

        let dateLabel: String = isMonthly
            ? date.formatted(.dateTime.month(.wide).year())
            : date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
        let narrative: String = {
            let count = dayExpenses.count
            if count == 0 { return "No spending recorded." }
            var text = "\(count) expense\(count == 1 ? "" : "s")"
            if let big = biggest, count > 1 {
                text += ", biggest was \(Currency.format(big.amount, code: currencyCode))"
                if let merchant = big.merchant, !merchant.isEmpty {
                    text += " at \(merchant)"
                }
            }
            return text
        }()

        return NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        Text(narrative)
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                        HStack {
                            Text("Total")
                                .font(.tula(.subheadline, weight: .medium))
                            Spacer()
                            Text(Currency.format(total, code: currencyCode))
                                .font(.tula(.title3, weight: .bold))
                                .foregroundStyle(Color.tulaBrandFallback)
                        }
                    }
                }
                Section("Top Expenses") {
                    ForEach(dayExpenses.prefix(5)) { expense in
                        HStack(spacing: Spacing.md) {
                            let catColor = Color(hex: expense.category?.colorHex ?? "#888888")
                            ZStack {
                                Circle()
                                    .fill(catColor.opacity(0.18))
                                    .frame(width: 32, height: 32)
                                Image(systemName: expense.category?.iconKey ?? "questionmark.circle")
                                    .font(.tula(.caption, weight: .medium))
                                    .foregroundStyle(catColor)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(expense.merchant ?? expense.category?.name ?? "Expense")
                                    .font(.tula(.subheadline, weight: .medium))
                                    .lineLimit(1)
                                if let cat = expense.category {
                                    Text(cat.name)
                                        .font(.tula(.caption))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(Currency.format(expense.amount, code: currencyCode))
                                .font(.tula(.subheadline, weight: .semibold))
                                .monospacedDigit()
                        }
                    }
                    if dayExpenses.isEmpty {
                        Text("No expenses")
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(dateLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dayStoryDate = nil }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Period Picker

    /// Native segmented Picker. The hand-rolled glass-on-solid pill
    /// version had a visual clash — `.glassEffect` on the container with
    /// an opaque `systemBackground` pill inside read as two competing
    /// materials. Apple's stock segmented picker handles iOS 26's
    /// material treatment correctly without custom layering.
    private var periodPicker: some View {
        Picker("Period", selection: $period) {
            ForEach(StatsPeriod.allCases) { p in
                Text(p.shortLabel).tag(p)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityHint("Switch between weekly, monthly, and six-month views")
    }

    // MARK: - Hero

    /// Hero card. Lays out the period date navigator at the top (was a
    /// separate row in the header), then the spent total + per-day
    /// average. The date is the period's context, the amount is the
    /// answer — pairing them in one card removes redundant vertical
    /// chrome and lets the amount land harder.
    private var heroCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            heroDateNav

            // The per-day average is its own card below.
            HeroAmountText(amount: totalThisPeriod, currencyCode: currencyCode, size: 36)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.lg)
        .compositingGroup()
        .tulaHeroSurface(cornerRadius: CornerRadius.large)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 40)
                .onEnded { value in
                    let h = value.translation.width
                    let v = value.translation.height
                    guard abs(h) > abs(v) * 1.5 else { return }
                    if h < 0 {
                        guard !isCurrentPeriod else { return }
                        Haptics.tap()
                        withAnimation(AppAnimation.gentle) {
                            periodOffset += 1
                            pinnedChartDate = nil
                            categoryBarsAppeared = false
                        }
                    } else {
                        Haptics.tap()
                        withAnimation(AppAnimation.gentle) {
                            periodOffset -= 1
                            pinnedChartDate = nil
                            categoryBarsAppeared = false
                        }
                    }
                }
        )
    }

    /// Date navigator inline at the top of the hero. Lightweight chevrons
    /// flanking the date label, with the trend badge floated right. No
    /// heavy circle backgrounds like the old standalone navigator had —
    /// inside the hero card those felt over-styled.
    private var heroDateNav: some View {
        HStack(spacing: Spacing.sm) {
            Button {
                Haptics.tap()
                withAnimation(AppAnimation.gentle) {
                    periodOffset -= 1
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(rangeLabel)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(.primary)
                .contentTransition(.numericText())
                .frame(maxWidth: .infinity)

            Button {
                guard !isCurrentPeriod else { return }
                Haptics.tap()
                withAnimation(AppAnimation.gentle) {
                    periodOffset += 1
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(isCurrentPeriod ? Color(uiColor: .tertiaryLabel) : .primary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isCurrentPeriod)

            if let trend = trendVsPrevious {
                trendBadge(trend)
            } else if !isCurrentPeriod {
                Button {
                    Haptics.tap()
                    withAnimation(AppAnimation.gentle) {
                        periodOffset = 0
                    }
                } label: {
                    Image(systemName: "arrow.uturn.left")
                        .font(.tula(.caption, weight: .bold))
                        .foregroundStyle(Color.tulaBrandFallback)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reset to current period")
            }
        }
    }

    private func trendBadge(_ trend: Double) -> some View {
        let isUp = trend > 0
        let color: Color = isUp ? .red : .green
        let label = formatDeltaPercent(trend)
        return HStack(spacing: 2) {
            Image(systemName: isUp ? "arrow.up.right" : "arrow.down.right")
                .font(.tula(.caption2, weight: .bold))
            Text(label)
                .font(.tula(.caption2, weight: .semibold))
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, 4)
        .background(color.opacity(0.15))
        .foregroundStyle(color)
        .clipShape(Capsule())
    }

    // MARK: - Insight Grid (2x2)
    //
    // Three of the four cards drill down to AllExpensesView with the
    // matching filter preset. "Per Day" is informational only — no
    // deep-link since "all expenses across an average day" isn't a
    // meaningful subset to scroll through.

    private var insightGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: Spacing.md),
            GridItem(.flexible(), spacing: Spacing.md),
        ]
        return LazyVGrid(columns: columns, spacing: Spacing.md) {
            insightCardButton(
                label: "Top Category",
                value: topCategoryItem?.category.name ?? "—",
                detail: topCategoryItem.map { Currency.format($0.amount, code: currencyCode) } ?? "",
                icon: topCategoryItem?.category.iconKey ?? "circle.dashed",
                color: topCategoryItem.map { Color(hex: $0.category.colorHex) } ?? .gray,
                drillDown: topCategoryItem.map { topCategoryFilter(for: $0.category) }
            )
            insightCardButton(
                label: "Biggest Day",
                value: biggestDay.map { Currency.format($0.amount, code: currencyCode) } ?? "—",
                detail: biggestDay.map { $0.date.formatted(.dateTime.day().month(.abbreviated)) } ?? "",
                icon: "flame.fill",
                color: .orange,
                drillDown: biggestDay.map { biggestDayFilter(for: $0.date) }
            )
            insightCardButton(
                label: "Per Day",
                value: Currency.format(averagePerDay, code: currencyCode),
                detail: isCurrentPeriod ? "so far" : "average",
                icon: "calendar",
                color: .blue,
                drillDown: periodRangeFilter
            )
            insightCardButton(
                label: "Transactions",
                value: "\(transactionCount)",
                detail: "logged",
                icon: "list.bullet",
                color: .purple,
                drillDown: periodRangeFilter
            )
        }
    }

    /// Tappable wrapper around `insightCard`. When `drillDown` is non-nil,
    /// the whole card becomes a Button that pushes AllExpensesView via
    /// `navPath`. When nil, the card renders as a plain (non-interactive)
    /// surface — visually distinct via reduced opacity on the trailing
    /// chevron (absent for non-interactive, present for interactive).
    @ViewBuilder
    private func insightCardButton(label: String, value: String, detail: String,
                                     icon: String, color: Color,
                                     drillDown: ExpenseFilter?) -> some View {
        let isInteractive = drillDown != nil
        if let filter = drillDown {
            Button {
                Haptics.tap()
                navPath.append(filter)
            } label: {
                insightCard(label: label, value: value, detail: detail,
                            icon: icon, color: color,
                            isInteractive: isInteractive)
            }
            .buttonStyle(InsightCardButtonStyle())
            .contextMenu {
                insightContextMenuItems(for: filter)
            }
        } else {
            insightCard(label: label, value: value, detail: detail,
                        icon: icon, color: color,
                        isInteractive: isInteractive)
        }
    }

    // MARK: - Drill-down filter builders

    /// Filter for "Top Category" — single category, current period.
    private func topCategoryFilter(for category: Category) -> ExpenseFilter {
        var f = periodRangeFilter
        f.categoryIDs = [category.id]
        return f
    }

    /// Filter for "Biggest Day" — narrow the range to that single calendar day.
    private func biggestDayFilter(for date: Date) -> ExpenseFilter {
        let cal = Calendar.current
        let start = cal.startOfDay(for: date)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start
        var f = ExpenseFilter.empty
        f.dateRange = .custom(start: start, end: end)
        return f
    }

    /// Filter for a chart data point — day for week/month, or full month
    /// for 6M view.
    private func chartDateFilter(for date: Date) -> ExpenseFilter {
        let cal = Calendar.current
        if period == .sixMonths {
            let monthStart = cal.dateInterval(of: .month, for: date)?.start ?? date
            let monthEnd = cal.date(byAdding: .month, value: 1, to: monthStart) ?? monthStart
            var f = ExpenseFilter.empty
            f.dateRange = .custom(start: monthStart, end: monthEnd)
            return f
        } else {
            return biggestDayFilter(for: date)
        }
    }

    /// Human-readable label for a chart data point date.
    private func chartDateLabel(_ date: Date) -> String {
        if period == .sixMonths {
            return date.formatted(.dateTime.month(.abbreviated))
        } else {
            return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        }
    }

    /// Top expenses matching a filter — used for context menu previews on
    /// insight tiles so the user can peek before committing to drill-down.
    private func topExpenses(for filter: ExpenseFilter, limit: Int = 3) -> [Expense] {
        Array(
            rangeVisibleExpenses
                .filter { filter.matches($0) }
                .sorted { $0.amount > $1.amount }
                .prefix(limit)
        )
    }

    /// Context menu content for insight tiles — shows top expenses as a
    /// quick preview, plus a "View all" action.
    @ViewBuilder
    private func insightContextMenuItems(for filter: ExpenseFilter) -> some View {
        let top = topExpenses(for: filter, limit: 3)
        if !top.isEmpty {
            Section {
                ForEach(Array(top.enumerated()), id: \.offset) { _, expense in
                    let title = expense.merchant ?? expense.note ?? "—"
                    let amount = Currency.format(expense.amount, code: currencyCode)
                    let icon = expense.category?.iconKey ?? "circle"
                    Label("\(title) · \(amount)", systemImage: icon)
                }
            }
        }
        Button {
            navPath.append(filter)
        } label: {
            Label("View all expenses", systemImage: "list.bullet")
        }
    }

    /// Filter matching the currently-selected stats period — used as the
    /// base for category/merchant drill-downs and for the "Transactions"
    /// card so tapping it shows the same expenses the stats summarize.
    private var periodRangeFilter: ExpenseFilter {
        var f = ExpenseFilter.empty
        f.dateRange = .custom(start: currentRange.start, end: currentRange.end)
        return f
    }

    private func insightCard(label: String, value: String, detail: String,
                             icon: String, color: Color,
                             isInteractive: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack {
                Text(label)
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.5)
                Spacer()
                Image(systemName: icon)
                    .font(.tula(.caption, weight: .medium))
                    .foregroundStyle(color)
                    .frame(width: 18, height: 18)
            }

            Text(value)
                .font(.tulaSystem(size: 19, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.top, 2)
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.35), value: value)

            HStack(spacing: 4) {
                Text(detail)
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.35), value: detail)
                Spacer()
                // Tappable cue: small chevron in the detail row. Shows
                // only on interactive cards. .tertiary keeps it quiet —
                // it should signal "yes you can tap" without competing
                // with the value or category color above.
                if isInteractive {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.md)
        .frame(minHeight: 84)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value), \(detail)")
        .accessibilityAddTraits(isInteractive ? .isButton : [])
    }

    // MARK: - Insight Callout

    @ViewBuilder
    private var insightCalloutPill: some View {
        if let insight = insightCallout {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb.fill")
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(.yellow)
                Text(insight)
                    .font(.tula(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                    .fill(Color.yellow.opacity(0.08))
            )
        }
    }

    // MARK: - Chart

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SectionHeader(title: chartSectionTitle)

            Card(padding: Spacing.md, cornerRadius: CornerRadius.medium) {
                VStack(spacing: Spacing.sm) {
                    if period == .sixMonths {
                        barChart
                    } else {
                        areaChart
                    }

                    // Persistent drill-down pill — appears after the user
                    // inspects a chart point and lifts their finger.
                    if let pinned = pinnedChartDate,
                       let point = nearestPoint(to: pinned) {
                        Button {
                            Haptics.tap()
                            navPath.append(chartDateFilter(for: point.label))
                            pinnedChartDate = nil
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.right.circle.fill")
                                    .font(.tula(.caption))
                                Text("View \(chartDateLabel(point.label)) expenses")
                                    .font(.tula(.caption, weight: .medium))
                                Spacer()
                                Text(Currency.format(point.total, code: currencyCode))
                                    .font(.tula(.caption, weight: .semibold))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(Color.tulaBrandFallback)
                            .padding(.horizontal, Spacing.sm)
                            .padding(.vertical, Spacing.sm)
                            .background(
                                RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                                    .fill(Color.tulaBrandFallback.opacity(0.08))
                            )
                        }
                        .buttonStyle(.plain)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .onLongPressGesture(minimumDuration: 0.5) {
                            Haptics.impact()
                            dayStoryDate = point.label
                        }
                    }
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Spending chart")
            .accessibilityValue({
                let total = chartData.reduce(0) { $0 + $1.total }
                let peak = chartData.max(by: { $0.total < $1.total })
                let avg = chartData.isEmpty ? 0 : total / Double(chartData.count)
                var summary = "Total \(Currency.format(total, code: currencyCode)), average \(Currency.format(avg, code: currencyCode))"
                if let peak {
                    summary += ", peak \(Currency.format(peak.total, code: currencyCode))"
                }
                return summary
            }())
        }
    }

    private var chartSectionTitle: String {
        switch period {
        case .week: return "Daily Trend"
        case .month: return "Daily Trend"
        case .sixMonths: return "Monthly Trend"
        }
    }

    private var areaChart: some View {
        Chart {
            ForEach(chartData, id: \.label) { item in
                AreaMark(
                    x: .value("Day", item.label, unit: .day),
                    y: .value("Spent", item.total)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.tulaBrandFallback.opacity(0.55),
                                 Color.tulaBrandFallback.opacity(0.04)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .interpolationMethod(.monotone)

                LineMark(
                    x: .value("Day", item.label, unit: .day),
                    y: .value("Spent", item.total)
                )
                .foregroundStyle(Color.tulaBrandFallback)
                .lineStyle(StrokeStyle(lineWidth: 3.0, lineCap: .round))
                .interpolationMethod(.monotone)

                // Zero-spend day marker — small dot on the axis so
                // "no data" and "zero spend" are visually distinct.
                // Only show for past/today — future days aren't "no-spend."
                if item.total == 0 && item.label <= Date.now {
                    PointMark(
                        x: .value("Day", item.label, unit: .day),
                        y: .value("Spent", 0)
                    )
                    .foregroundStyle(Color.gray.opacity(0.35))
                    .symbolSize(18)
                }
            }

            // Selection indicators — only when user is actively touching.
            if let selected = chartSelectedDate,
               let point = nearestPoint(to: selected) {
                RuleMark(x: .value("Day", point.label, unit: .day))
                    .foregroundStyle(Color.tulaBrandFallback.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))

                PointMark(
                    x: .value("Day", point.label, unit: .day),
                    y: .value("Spent", point.total)
                )
                .foregroundStyle(Color.tulaBrandFallback)
                .symbolSize(90)
                .annotation(
                    position: .top,
                    alignment: .center,
                    spacing: 8,
                    overflowResolution: .init(x: .fit, y: .disabled)
                ) {
                    chartAnnotation(date: point.label, amount: point.total)
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: period == .week ? 7 : 4)) { _ in
                AxisGridLine().foregroundStyle(Color.gray.opacity(0.12))
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                    .font(.tula(.caption2, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.gray.opacity(0.12))
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(Currency.compact(v, code: currencyCode))
                            .font(.tula(.caption2, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        // Native iOS 17+ selection — no custom DragGesture. iOS handles
        // gesture priority correctly with the parent ScrollView, so the
        // chart never blocks vertical scrolling.
        .chartXSelection(value: $chartSelectedDate)
        // Clamp Y range to actual data + 15% headroom. Without this,
        // Charts auto-picks a "nice" max (often ₹10K when data peaks at
        // ₹5K) and we burn half the chart on empty space.
        .chartYScale(domain: 0...chartYMax)
        .frame(height: 220)
        .shadow(color: Color.tulaBrandFallback.opacity(0.25), radius: 6, y: 3)
        .animation(AppAnimation.gentle, value: periodOffset)
    }

    /// Y-axis upper bound. 15% headroom above the data peak so the line
    /// has room to breathe; minimum of 100 so an empty/sparse period
    /// doesn't render a degenerate 0-range axis.
    private var chartYMax: Double {
        let peak = chartData.map(\.total).max() ?? 0
        return max(peak * 1.15, 100)
    }

    /// Annotation popover. Uses a solid system-background surface (not
    /// `.regularMaterial`) so it never picks up tint from the colored
    /// area fill below it — translucent backgrounds were rendering
    /// amber-washed on top of the amber chart fill, which made the
    /// numbers hard to read against. Solid background + subtle stroke +
    /// stronger shadow gives a card that always reads as "on top of."
    private func chartAnnotation(date: Date, amount: Double) -> some View {
        let isMonthly = period == .sixMonths
        let label = isMonthly ? "MONTHLY TOTAL" : "DAILY SPENDING"
        let dateFormat: Date.FormatStyle = isMonthly
            ? .dateTime.month(.wide).year()
            : .dateTime.weekday(.abbreviated).day().month(.abbreviated)

        return VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(.secondary)
                .kerning(0.3)

            Text(Currency.format(amount, code: currencyCode))
                .font(.tula(.title3, weight: .bold))
                .foregroundStyle(Color.tulaBrandFallback)

            Text(date, format: dateFormat)
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(Color.tulaBrandFallback)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.20), radius: 10, y: 4)
    }

    private func pointForDate(_ date: Date) -> (label: Date, total: Double)? {
        chartData.first { Calendar.current.isDate($0.label, equalTo: date, toGranularity: .day) }
    }

    private func nearestPoint(to date: Date) -> (label: Date, total: Double)? {
        guard !chartData.isEmpty else { return nil }
        return chartData.min(by: { abs($0.label.timeIntervalSince(date)) < abs($1.label.timeIntervalSince(date)) })
    }

    /// Top-spending category color for each bar chart data point (6-month view).
    /// Finds the category with the highest total in each month's date range.
    private func barColorForDate(_ date: Date) -> Color {
        guard let top = current.topCategoryByMonth[date] else { return Color.tulaBrandFallback }
        guard let id = top else { return Color(hex: "#888888") }
        return allCategories.first { $0.id == id }.map { Color(hex: $0.colorHex) } ?? Color(hex: "#888888")
    }

    private var barChart: some View {
        Chart {
            ForEach(chartData, id: \.label) { item in
                let catColor = barColorForDate(item.label)
                BarMark(
                    x: .value("Month", item.label, unit: .month),
                    y: .value("Spent", item.total),
                    width: .ratio(0.6)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [catColor, catColor.opacity(0.6)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .cornerRadius(6)
            }

            // Selection indicator on bars too — same pattern, no scroll conflict.
            if let selected = chartSelectedDate,
               let point = nearestPoint(to: selected) {
                RuleMark(x: .value("Month", point.label, unit: .month))
                    .foregroundStyle(Color.tulaBrandFallback.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .annotation(
                        position: .top,
                        alignment: .center,
                        spacing: 8,
                        overflowResolution: .init(x: .fit, y: .disabled)
                    ) {
                        chartAnnotation(date: point.label, amount: point.total)
                    }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated))
                    .font(.tula(.caption2, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.gray.opacity(0.12))
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(Currency.compact(v, code: currencyCode))
                            .font(.tula(.caption2, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .chartXSelection(value: $chartSelectedDate)
        .chartYScale(domain: 0...chartYMax)
        .frame(height: 220)
        .animation(AppAnimation.gentle, value: periodOffset)
    }

    // MARK: - Spending Calendar

    /// Daily spending totals keyed by start-of-day date. Powers the
    /// calendar heat-map — each cell's fill intensity is proportional
    /// to how much was spent that day.
    private var dailySpending: [Date: Double] { current.daily }

    /// Maximum single-day spend in the current month. The heat-map
    /// ceiling — days at this amount render at full intensity.
    private var maxDailySpend: Double {
        dailySpending.values.max() ?? 1
    }

    /// Flat list of optional dates for the current month calendar grid.
    /// `nil` entries pad the first/last positions where the month
    /// doesn't fill a complete week.
    private var calendarSlots: [Date?] {
        let cal = Calendar.current
        let monthStart = currentRange.start
        let daysInMonth = cal.range(of: .day, in: .month, for: monthStart)?.count ?? 30

        let firstWeekday = cal.component(.weekday, from: monthStart)
        var leadingBlanks = firstWeekday - cal.firstWeekday
        if leadingBlanks < 0 { leadingBlanks += 7 }

        var slots: [Date?] = Array(repeating: nil, count: leadingBlanks)
        for dayOffset in 0..<daysInMonth {
            if let date = cal.date(byAdding: .day, value: dayOffset, to: monthStart) {
                slots.append(cal.startOfDay(for: date))
            }
        }
        while slots.count % 7 != 0 { slots.append(nil) }
        return slots
    }

    /// Count of past/current days with zero spending this period.
    private var noSpendDayCount: Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let monthStart = currentRange.start
        let daysInMonth = cal.range(of: .day, in: .month, for: monthStart)?.count ?? 30

        var count = 0
        for dayOffset in 0..<daysInMonth {
            guard let date = cal.date(byAdding: .day, value: dayOffset, to: monthStart) else { continue }
            let day = cal.startOfDay(for: date)
            guard day <= today else { break }
            if (dailySpending[day] ?? 0) == 0 { count += 1 }
        }
        return count
    }

    /// 7-column layout for the calendar grid. Defined once, shared by
    /// the weekday headers and the day cells so columns align perfectly.
    private var calendarColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
    }

    // MARK: Spending Calendar — Card

    private var spendingCalendarCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SectionHeader(title: "Spending Calendar")

            Card(padding: Spacing.lg, cornerRadius: CornerRadius.medium) {
                VStack(spacing: Spacing.md) {
                    calendarWeekdayHeaders
                    calendarGridView
                    calendarLegend

                    if let selected = selectedCalendarDay {
                        calendarDayDetail(for: selected)
                    }
                }
            }
        }
    }

    // MARK: Spending Calendar — Headers

    /// S M T W T F S row aligned with the grid via the same column spec.
    private var calendarWeekdayHeaders: some View {
        let cal = Calendar.current
        let symbols = cal.veryShortWeekdaySymbols
        let start = cal.firstWeekday - 1
        let ordered = Array(symbols[start...]) + Array(symbols[..<start])

        return LazyVGrid(columns: calendarColumns, spacing: 4) {
            ForEach(Array(ordered.enumerated()), id: \.offset) { _, sym in
                Text(sym)
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.bottom, 2)
    }

    // MARK: Spending Calendar — Grid

    private var calendarGridView: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)

        return LazyVGrid(columns: calendarColumns, spacing: 4) {
            ForEach(Array(calendarSlots.enumerated()), id: \.offset) { _, slot in
                if let date = slot {
                    calendarDayCell(date: date, isToday: date == today)
                } else {
                    Color.clear.aspectRatio(1, contentMode: .fill)
                }
            }
        }
    }

    // MARK: Spending Calendar — Day Cell

    private func calendarDayCell(date: Date, isToday: Bool) -> some View {
        let cal = Calendar.current
        let dayNum = cal.component(.day, from: date)
        let spend = dailySpending[date] ?? 0
        let isFuture = date > cal.startOfDay(for: .now)
        let isSelected = selectedCalendarDay.map {
            cal.isDate($0, inSameDayAs: date)
        } ?? false
        // sqrt scale — keeps low-spend days visible instead of washing
        // them out under a linear ramp.
        let intensity = spend > 0 ? sqrt(min(spend / maxDailySpend, 1.0)) : 0

        return ZStack {
            // Heat-map fill — brand color at varying opacity.
            // Selected cells use .primary fill (not brand) so the
            // selection doesn't look like a high-spend indicator.
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isSelected
                        ? Color.primary.opacity(0.85)
                        : (spend > 0 && !isFuture
                            ? Color.tulaBrandFallback.opacity(0.10 + intensity * 0.50)
                            : Color.clear)
                )

            // Today ring (only when not selected — the solid fill
            // already distinguishes the selected state).
            if !isSelected && isToday {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.35), lineWidth: 2)
            }

            Text("\(dayNum)")
                .font(.tulaSystem(size: 14, weight: isToday || isSelected ? .bold : .medium, design: .rounded))
                .foregroundStyle(
                    isFuture ? Color(uiColor: .quaternaryLabel)
                        : isSelected ? Color(uiColor: .systemBackground)
                        : intensity > 0.5 ? Color.white
                        : spend > 0 ? Color.primary
                        : Color.secondary
                )
        }
        .aspectRatio(1, contentMode: .fill)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .opacity(isFuture ? 0.35 : 1)
        .onTapGesture {
            guard !isFuture else { return }
            Haptics.selection()
            withAnimation(AppAnimation.snappy) {
                selectedCalendarDay = isSelected ? nil : date
            }
        }
        .accessibilityLabel("\(date.formatted(.dateTime.day().month(.abbreviated)))")
        .accessibilityValue(spend > 0 ? Currency.format(spend, code: currencyCode) : "No spending")
        .accessibilityAddTraits(isFuture ? [] : .isButton)
    }

    // MARK: Spending Calendar — Legend

    /// Split legend: stat counts on the left, GitHub-style gradient on the right.
    private var calendarLegend: some View {
        let spendDays = dailySpending.filter { $0.value > 0 }.count
        let steps: [Double] = [0, 0.15, 0.30, 0.45, 0.60]

        return HStack {
            // Left: descriptive stats
            HStack(spacing: Spacing.md) {
                HStack(spacing: 3) {
                    Circle()
                        .fill(Color.tulaBrandFallback.opacity(0.35))
                        .frame(width: 6, height: 6)
                    Text("\(spendDays) spent")
                        .font(.tula(.caption2, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 3) {
                    Circle()
                        .strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1)
                        .frame(width: 6, height: 6)
                    Text("\(noSpendDayCount) no-spend")
                        .font(.tula(.caption2, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            // Right: GitHub-style gradient
            HStack(spacing: 3) {
                Text("Less")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.tertiary)
                ForEach(steps, id: \.self) { opacity in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(opacity > 0
                            ? Color.tulaBrandFallback.opacity(opacity)
                            : Color(uiColor: .tertiarySystemFill))
                        .frame(width: 10, height: 10)
                }
                Text("More")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: Spending Calendar — Day Detail

    /// Inline detail for the selected calendar day.
    @ViewBuilder
    private func calendarDayDetail(for date: Date) -> some View {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: date)
        let dayExpenses = privacy.visible(
            expenses(from: dayStart, to: cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart)
        )
        .sorted { $0.amount > $1.amount }
        let dayTotal = dayExpenses.reduce(0) { $0 + $1.spendAmount }

        Divider()

        VStack(spacing: Spacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(date, format: .dateTime.weekday(.wide).day().month(.abbreviated))
                        .font(.tula(.subheadline, weight: .semibold))
                    if dayTotal > 0 {
                        Text(Currency.format(dayTotal, code: currencyCode))
                            .font(.tula(.caption, weight: .semibold))
                            .foregroundStyle(Color.tulaBrandFallback)
                            .monospacedDigit()
                    }
                }

                Spacer()

                if dayTotal > 0 {
                    Button {
                        Haptics.tap()
                        navPath.append(biggestDayFilter(for: date))
                    } label: {
                        HStack(spacing: 4) {
                            Text("View all")
                                .font(.tula(.caption, weight: .semibold))
                            Image(systemName: "chevron.right")
                                .font(.tula(.caption2, weight: .bold))
                        }
                        .foregroundStyle(Color.tulaBrandFallback)
                    }
                    .buttonStyle(.plain)
                }
            }

            if dayExpenses.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "leaf.fill")
                        .font(.tula(.caption))
                        .foregroundStyle(.green.opacity(0.6))
                    Text("No expenses — a no-spend day!")
                        .font(.tula(.caption))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Spacing.xs)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(dayExpenses.prefix(4).enumerated()), id: \.element.id) { index, expense in
                        HStack(spacing: Spacing.sm) {
                            if let cat = expense.category {
                                ZStack {
                                    Circle()
                                        .fill(Color(hex: cat.colorHex).opacity(0.15))
                                        .frame(width: 24, height: 24)
                                    Image(systemName: cat.iconKey)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Color(hex: cat.colorHex))
                                }
                            } else {
                                ZStack {
                                    Circle()
                                        .fill(Color.gray.opacity(0.15))
                                        .frame(width: 24, height: 24)
                                    Image(systemName: "circle.dashed")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Text(expense.merchant ?? expense.category?.name ?? "Expense")
                                .font(.tula(.caption))
                                .lineLimit(1)

                            Spacer()

                            Text(Currency.format(expense.amount, code: currencyCode))
                                .font(.tula(.caption, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5)

                        if index < min(dayExpenses.count, 4) - 1 {
                            Divider().padding(.leading, 32)
                        }
                    }

                    if dayExpenses.count > 4 {
                        Text("and \(dayExpenses.count - 4) more")
                            .font(.tula(.caption2))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                            .padding(.leading, 32)
                    }
                }
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: - Weekday Pattern

    /// "When do you spend most?" — a 7-bar chart showing average spend by
    /// day of week across the current period. Surfaces patterns the linear
    /// trend chart hides: people often spend more on weekends, or on a
    /// particular weekday like Friday. Actionable insight in one glance.
    private var weekdayData: [(weekday: Int, name: String, total: Double, count: Int)] {
        let cal = Calendar.current
        let symbols = cal.shortWeekdaySymbols  // ["Sun","Mon",...] for en_US

        let totals = current.weekdayTotals
        let counts = current.weekdayCounts

        // Only return if there's enough data to reveal a pattern.
        let totalDays = totals.keys.count
        guard totalDays >= 3 else { return [] }

        return (1...7).map { weekday in
            (
                weekday: weekday,
                name: symbols[weekday - 1],
                total: totals[weekday] ?? 0,
                count: counts[weekday] ?? 0
            )
        }
    }

    private var weekdayChartCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SectionHeader(title: "By Weekday")

            Card(padding: Spacing.lg, cornerRadius: CornerRadius.medium) {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    if let peak = weekdayData.max(by: { $0.total < $1.total }), peak.total > 0 {
                        Text("Peak day: ")
                            .font(.tula(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                        + Text(peakDayName(peak.weekday))
                            .font(.tula(.caption, weight: .bold))
                            .foregroundStyle(.primary)
                        + Text(" · \(Currency.format(peak.total, code: currencyCode))")
                            .font(.tula(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    Chart(weekdayData, id: \.weekday) { item in
                        BarMark(
                            x: .value("Day", item.name),
                            y: .value("Spent", item.total),
                            width: .ratio(0.55)
                        )
                        .foregroundStyle(Color.tulaBrandFallback.gradient)
                        .cornerRadius(4)

                        if let selected = selectedWeekday, selected == item.name {
                            RuleMark(x: .value("Day", item.name))
                                .foregroundStyle(Color.tulaBrandFallback.opacity(0.35))
                                .lineStyle(StrokeStyle(lineWidth: 1.5))
                                .annotation(
                                    position: .top,
                                    alignment: .center,
                                    spacing: 8,
                                    overflowResolution: .init(x: .fit, y: .disabled)
                                ) {
                                    weekdayAnnotation(item: item)
                                }
                        }
                    }
                    .chartXSelection(value: $selectedWeekday)
                    .chartXAxis {
                        AxisMarks { _ in
                            AxisValueLabel()
                                .font(.tula(.caption2, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .chartYAxis(.hidden)
                    .frame(height: 120)
                }
            }
        }
    }

    private func peakDayName(_ weekday: Int) -> String {
        let cal = Calendar.current
        return cal.weekdaySymbols[weekday - 1]   // full name like "Saturday"
    }

    private func weekdayAnnotation(item: (weekday: Int, name: String, total: Double, count: Int)) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("TOTAL SPENT")
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(.secondary)
                .kerning(0.3)

            Text(Currency.format(item.total, code: currencyCode))
                .font(.tula(.title3, weight: .bold))
                .foregroundStyle(Color.tulaBrandFallback)

            Text(peakDayName(item.weekday))
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(Color.tulaBrandFallback)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.20), radius: 10, y: 4)
    }

    // MARK: - Category Breakdown

    /// Subcategory spending comes from receipt items: a Plus feature.
    private var subcategoriesUnlocked: Bool { EntitlementsStore.shared.access(.receiptItems).isGranted }

    private var categoryBreakdownCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack {
                SectionHeader(title: showsSubcategories ? "By Subcategory" : "By Category")
                Spacer()
                breakdownPicker
            }

            if showsSubcategories {
                subcategoryBreakdownCard
            } else {
            Card(padding: 0, cornerRadius: CornerRadius.medium) {
                VStack(spacing: 0) {
                    categoryDonutHeader
                        .padding(.horizontal, Spacing.md)
                        .padding(.top, Spacing.md)
                        .padding(.bottom, Spacing.md + 4)

                    Divider()

                    ForEach(Array(categoryBreakdown.enumerated()), id: \.element.category.id) { index, item in
                        Button {
                            Haptics.tap()
                            if item.category.id == PrivateAggregate.sliceID {
                                Task { await privacy.setPrivateRevealed(true) }
                                return
                            }
                            var f = periodRangeFilter
                            f.categoryIDs = [item.category.id]
                            navPath.append(f)
                        } label: {
                            categoryRow(item.category, amount: item.amount, index: index)
                        }
                        .buttonStyle(InsightRowButtonStyle())
                        // Outside the row's button, so each subcategory line opens its own bills.
                        if subcategoriesUnlocked { subcategoryLines(item.category) }
                        if index != categoryBreakdown.count - 1 {
                            Divider().padding(.leading, 60)
                        }
                    }
                }
            }
            }
        }
        .paywallSheet(isPresented: $showingSubcategoryPaywall, highlight: .plus)
        .onAppear {
            guard !categoryBarsAppeared else { return }
            withAnimation(.spring(response: 0.6, dampingFraction: 0.8).delay(0.15)) {
                categoryBarsAppeared = true
            }
        }
    }

    // MARK: - Donut

    /// Donut chart of category proportions for the current period, with
    /// the period total in the center. Limits to top 5 distinct slices
    /// + an "Other" bucket so the donut stays readable; the full list
    /// is still visible in the rows below.
    private var categoryDonutHeader: some View {
        HStack(alignment: .center, spacing: Spacing.lg) {
            ZStack {
                CategoryDonut(slices: donutSlices)
                    .frame(width: 120, height: 120)

                VStack(spacing: 2) {
                    Text("Total")
                        .font(.tula(.caption2, weight: .medium))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .kerning(0.5)
                    Text(Currency.compact(totalThisPeriod, code: currencyCode))
                        .font(.tula(.title3, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .contentTransition(.numericText(value: totalThisPeriod))
                        .animation(.snappy(duration: 0.35), value: totalThisPeriod)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(donutSlices.prefix(4)) { slice in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(slice.color)
                            .frame(width: 8, height: 8)
                        Text(slice.name)
                            .font(.tula(.caption, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(Int((slice.fraction * 100).rounded()))%")
                            .font(.tula(.caption2, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(.numericText(value: slice.fraction))
                            .animation(.snappy(duration: 0.35), value: slice.fraction)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Top 5 categories as donut slices, with "Other" rolling up the rest.
    /// Each slice carries its display name, color, and fractional share.
    private var donutSlices: [DonutSlice] {
        guard totalThisPeriod > 0 else { return [] }
        let sorted = categoryBreakdown
        let topN = 5
        let head = sorted.prefix(topN)
        let tail = sorted.dropFirst(topN)

        var slices: [DonutSlice] = head.map { item in
            DonutSlice(
                name: item.category.name,
                color: Color(hex: item.category.colorHex),
                amount: item.amount,
                fraction: item.amount / totalThisPeriod
            )
        }

        let tailTotal = tail.reduce(0) { $0 + $1.amount }
        if tailTotal > 0 {
            slices.append(DonutSlice(
                name: "Other",
                color: .gray.opacity(0.6),
                amount: tailTotal,
                fraction: tailTotal / totalThisPeriod
            ))
        }

        return slices
    }

    /// Wider, more readable category row — the subtle bar runs as a background
    /// fill on the left fraction of the row, so the proportion is visible
    /// without sacrificing space for the data.
    private func categoryRow(_ category: Category, amount: Double, index: Int = 0) -> some View {
        let color = Color(hex: category.colorHex)
        let fraction = totalThisPeriod > 0 ? amount / totalThisPeriod : 0
        let percent = Int((fraction * 100).rounded())
        let animatedFraction = categoryBarsAppeared ? fraction : 0

        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                UnevenRoundedRectangle()
                    .fill(color.opacity(0.08))
                    .frame(width: geo.size.width * animatedFraction)
                    .animation(
                        .spring(response: 0.6, dampingFraction: 0.8)
                            .delay(Double(index) * 0.06),
                        value: categoryBarsAppeared
                    )

                HStack(spacing: Spacing.md) {
                    ZStack {
                        Circle()
                            .fill(color.opacity(0.18))
                            .frame(width: 32, height: 32)
                        Image(systemName: category.iconKey)
                            .font(.tula(.subheadline, weight: .medium))
                            .foregroundStyle(color)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(category.name)
                            .font(.tula(.subheadline, weight: .semibold))
                        Text("\(percent)% of total")
                            .font(.tula(.caption2))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text(Currency.format(amount, code: currencyCode))
                        .font(.tula(.subheadline, weight: .semibold))
                        .monospacedDigit()

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, Spacing.md)
            }
        }
        .frame(height: 52)
        .contentShape(Rectangle())
    }

    /// A category's subcategories under its row: Dairy & Eggs ₹640, Oils &
    /// Ghee ₹420…, from the items on its bills. Four at most, the rest summed.
    /// A category's parts by its current subcategories: a name since deleted
    /// counts as Other.
    private func subcategoryParts(_ category: Category) -> [(name: String?, amount: Double)] {
        guard let raw = current.subcategoryTotals[category.id] else { return [] }
        let names = Set(category.subcategoryNames)
        var merged: [String?: Double] = [:]
        for part in raw { merged[part.name.flatMap { names.contains($0) ? $0 : nil }, default: 0] += part.amount }
        guard merged.keys.contains(where: { $0 != nil }) else { return [] }
        return merged.map { (name: $0.key, amount: $0.value) }
            .sorted { ($0.name == nil ? 1 : 0, -$0.amount) < ($1.name == nil ? 1 : 0, -$1.amount) }
    }

    /// Categories, or every subcategory across them (Plus).
    private var breakdownPicker: some View {
        Picker("Breakdown", selection: Binding(
            get: { showsSubcategories },
            set: { wants in
                if wants && !subcategoriesUnlocked { showingSubcategoryPaywall = true; return }
                Haptics.selection()
                withAnimation(AppAnimation.gentle) { showsSubcategories = wants }
            }
        )) {
            Text("Categories").tag(false)
            Text("Subcategories").tag(true)
        }
        .pickerStyle(.segmented)
        .fixedSize()
    }

    /// Every named subcategory this period, largest first, with its category;
    /// what isn't sorted into one is the last row.
    private var subcategoryRanking: [(name: String, category: Category?, amount: Double)] {
        var rows: [(name: String, category: Category?, amount: Double)] = []
        var unsorted = 0.0
        for item in categoryBreakdown where item.category.id != PrivateAggregate.sliceID {
            let parts = subcategoryParts(item.category)
            if parts.isEmpty { unsorted += item.amount; continue }
            for part in parts {
                if let name = part.name { rows.append((name, item.category, part.amount)) } else { unsorted += part.amount }
            }
        }
        rows.sort { $0.amount > $1.amount }
        if unsorted > 0 { rows.append(("Everything else", nil, unsorted)) }
        return rows
    }

    private var subcategoryBreakdownCard: some View {
        let ranking = subcategoryRanking
        let named = ranking.filter { $0.category != nil }
        let unsorted = ranking.first { $0.category == nil }?.amount ?? 0
        // Bars compare subcategories with each other; spending outside them is usually far larger and gets no bar.
        let top = max(named.map(\.amount).max() ?? 1, 0.01)
        return Card(padding: 0, cornerRadius: CornerRadius.medium) {
            VStack(spacing: 0) {
                if named.isEmpty {
                    Text("Add items to your bills, or scan receipts, to see spending by subcategory.")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Spacing.md)
                } else {
                    Text("Where your bill items went, across categories.")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Spacing.md)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                    ForEach(Array(named.enumerated()), id: \.offset) { index, row in
                        Button {
                            if let category = row.category { openSubcategory(category, row.name) }
                        } label: {
                            subcategoryRankRow(row, fraction: min(row.amount / top, 1))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(InsightRowButtonStyle())
                        if index != named.count - 1 { Divider().padding(.leading, Spacing.md) }
                    }
                    if unsorted > 0 {
                        Divider()
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Everything else")
                                    .font(.tula(.footnote, weight: .medium))
                                Text("Bills without items, or items not sorted")
                                    .font(.tula(.caption2))
                            }
                            Spacer()
                            Text(Currency.format(unsorted, code: currencyCode))
                                .font(.tula(.footnote, weight: .medium))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, Spacing.md)
                        .padding(.vertical, 12)
                        .background(Color.primary.opacity(0.025))
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private func subcategoryRankRow(_ row: (name: String, category: Category?, amount: Double), fraction: Double) -> some View {
        let color = row.category.map { Color(hex: $0.colorHex) } ?? .secondary
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name)
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(row.category == nil ? .secondary : .primary)
                    if let category = row.category {
                        Text(category.name)
                            .font(.tula(.caption2))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(Currency.format(row.amount, code: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
            }
            GeometryReader { geo in
                Capsule().fill(color.opacity(0.18))
                    .overlay(alignment: .leading) {
                        Capsule().fill(color.opacity(0.75)).frame(width: geo.size.width * min(max(fraction, 0), 1))
                    }
            }
            .frame(height: 4)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    /// Up to three subcategories, the rest summed, and what isn't in one, each with the colour its
    /// segment has in the split bar (the category's colour, lighter down the list).
    /// `key`: the subcategory to open, nil for "everything else", "" for the summed rest (opens the category).
    private func subcategorySlices(_ category: Category) -> [(name: String, amount: Double, color: Color, muted: Bool, key: String?)] {
        let parts = subcategoryParts(category)
        guard !parts.isEmpty else { return [] }
        let base = Color(hex: category.colorHex)
        let named = parts.filter { $0.name != nil }
        let unsorted = parts.filter { $0.name == nil }.reduce(0) { $0 + $1.amount }
        let opacities: [Double] = [0.95, 0.65, 0.42]
        var slices = named.prefix(3).enumerated().map { index, part in
            (name: part.name ?? "", amount: part.amount, color: base.opacity(opacities[index]), muted: false, key: part.name)
        }
        let more = named.dropFirst(3).reduce(0) { $0 + $1.amount }
        if more > 0 { slices.append((name: "\(named.count - 3) more", amount: more, color: base.opacity(0.25), muted: false, key: "")) }
        if unsorted > 0 { slices.append((name: "Everything else", amount: unsorted, color: Color.secondary.opacity(0.22), muted: true, key: nil)) }
        return slices
    }

    /// Under a category row: how its spending splits across subcategories.
    @ViewBuilder
    private func subcategoryLines(_ category: Category) -> some View {
        let slices = subcategorySlices(category)
        if !slices.isEmpty {
            let total = max(slices.reduce(0) { $0 + $1.amount }, 0.01)
            let sorted = slices.filter { !$0.muted }.reduce(0) { $0 + $1.amount }
            VStack(alignment: .leading, spacing: 8) {
                // Subcategories come from the items on bills; most bills have none, so say how much is covered.
                HStack(spacing: 4) {
                    Text("From bill items")
                        .font(.tula(.caption2, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: Spacing.sm)
                    Text("\(Currency.format(sorted, code: currencyCode)) of \(Currency.format(total, code: currencyCode))")
                        .font(.tula(.caption2))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                GeometryReader { geo in
                    let gaps = CGFloat(slices.count - 1) * 2
                    HStack(spacing: 2) {
                        ForEach(Array(slices.enumerated()), id: \.offset) { _, slice in
                            Rectangle()
                                .fill(slice.color)
                                .frame(width: max(2, (geo.size.width - gaps) * slice.amount / total))
                        }
                    }
                    .frame(width: geo.size.width, alignment: .leading)
                    .clipShape(Capsule())
                    .scaleEffect(x: categoryBarsAppeared ? 1 : 0, anchor: .leading)
                    .animation(.spring(response: 0.6, dampingFraction: 0.85), value: categoryBarsAppeared)
                }
                .frame(height: 6)

                ForEach(Array(slices.enumerated()), id: \.offset) { _, slice in
                    Button {
                        if slice.key == "" { openCategory(category) } else { openSubcategory(category, slice.key) }
                    } label: {
                        subcategoryLine(slice.name, amount: slice.amount, share: slice.amount / total, color: slice.color, muted: slice.muted)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows these bills")
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: category.colorHex).opacity(0.05)))
            // Lined up with the category's name and amount above.
            .padding(.leading, Spacing.md + 32 + Spacing.md - 10)
            .padding(.trailing, Spacing.md + 7 + Spacing.md - 10)
            .padding(.bottom, Spacing.md)
        }
    }

    /// Activity for this period: bills with items in the subcategory (nil: the category's everything else).
    private func openSubcategory(_ category: Category, _ name: String?) {
        Haptics.tap()
        var f = periodRangeFilter
        f.subcategory = .init(categoryID: category.id, categoryName: category.name, name: name, known: category.subcategoryNames)
        navPath.append(f)
    }

    private func openCategory(_ category: Category) {
        Haptics.tap()
        var f = periodRangeFilter
        f.categoryIDs = [category.id]
        navPath.append(f)
    }

    private func subcategoryLine(_ name: String, amount: Double, share: Double, color: Color, muted: Bool) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(name)
                .font(.tula(.caption, weight: muted ? .regular : .medium))
                .foregroundStyle(muted ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: Spacing.sm)
            Text(Currency.format(amount, code: currencyCode))
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(muted ? .secondary : .primary)
                .monospacedDigit()
            Text("\(Int((share * 100).rounded()))%")
                .font(.tula(.caption2))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 32, alignment: .trailing)
        }
    }

    // MARK: - Top Merchants

    private var topMerchantsCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SectionHeader(title: "Top Merchants")

            Card(padding: 0, cornerRadius: CornerRadius.medium) {
                VStack(spacing: 0) {
                    ForEach(Array(topMerchants.enumerated()), id: \.offset) { index, item in
                        Button {
                            Haptics.tap()
                            var f = periodRangeFilter
                            f.merchantSubstring = item.name
                            navPath.append(f)
                        } label: {
                            merchantRow(rank: index + 1, name: item.name,
                                        count: item.count, amount: item.amount)
                        }
                        .buttonStyle(InsightRowButtonStyle())
                        if index != topMerchants.count - 1 {
                            Divider().padding(.leading, 52)
                        }
                    }
                }
            }
        }
    }

    private func merchantRow(rank: Int, name: String, count: Int, amount: Double) -> some View {
        HStack(spacing: Spacing.md) {
            Text("\(rank)")
                .font(.tula(.subheadline, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .center)
                .monospacedDigit()

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.tula(.subheadline, weight: .semibold))
                    .lineLimit(1)
                Text("\(count) transaction\(count == 1 ? "" : "s")")
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(Currency.format(amount, code: currencyCode))
                .font(.tula(.subheadline, weight: .semibold))
                .monospacedDigit()

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm + 2)
        .contentShape(Rectangle())
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: Spacing.md) {
            TulaBalanceView(tilt: 0, breathing: true, scale: 0.7)
                .frame(height: 60)
            VStack(spacing: 4) {
                Text("Nothing to show yet")
                    .font(.tula(.subheadline, weight: .semibold))
                Text("No expenses logged in this period")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xxl * 2)
    }
}

// MARK: - Insight Card Button Style

/// Subtle press affordance for tappable insight cards. Scales down 2%
/// and fades 5% on press — same feel Apple uses for icon grids in
/// Settings / Photos. Reads as "this is interactive" without adding
/// a chevron or any visual ornament to the card itself.
private struct InsightCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .opacity(configuration.isPressed ? 0.95 : 1.0)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

/// Press style for full-width tappable rows inside cards (category +
/// merchant rows). Uses an opacity dim on press rather than a scale —
/// rows are wider than tiles and a scale-down looks awkward at row width.
/// The opacity dim mimics Apple's stock list-row tap response.
private struct InsightRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed
                    ? Color.primary.opacity(0.05)
                    : Color.clear
            )
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

// MARK: - Donut Components

/// One slice of the category donut. `fraction` is the proportion of the
/// total (0...1); slices sum to 1.0 if there are any expenses.
struct DonutSlice: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let color: Color
    let amount: Double
    let fraction: Double
}

/// SectorMark-based donut chart matching the style used in BudgetsView/OverallBudgetCard.
/// Slices are expected to sum to 1.0; the "Other" bucket in the caller handles
/// any remainder so no background ring is needed.
struct CategoryDonut: View {
    let slices: [DonutSlice]

    var body: some View {
        Chart(slices) { slice in
            SectorMark(
                angle:        .value("Amount", slice.fraction),
                innerRadius:  .ratio(0.70),
                angularInset: 1.5
            )
            .foregroundStyle(slice.color)
            .cornerRadius(3)
        }
        .chartLegend(.hidden)
    }
}
