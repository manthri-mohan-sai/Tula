import SwiftUI
import SwiftData

/// Top-level budgets screen. Always shows the OverallBudgetCard pinned at
/// the top (even when no budgets exist), then individual category budgets
/// grouped by period below.
///
/// The pinned card aggregates ALL category budgets by converting each to a
/// monthly equivalent (weekly × 52/12, yearly ÷ 12, monthly × 1) so the
/// total represents a single comparable monthly picture regardless of how
/// individual budgets reset.
struct BudgetsView: View {
    @Environment(\.modelContext) private var context
    @AppStorage("primaryCurrencyCode") private var currencyCode: String = "INR"
    @AppStorage(BudgetAttention.key) private var attentionThreshold: Double = BudgetAttention.defaultValue

    @Query(filter: #Predicate<Budget> { $0.isActive == true },
           sort: \Budget.createdAt, order: .reverse)
    private var queriedBudgets: [Budget]

    /// Budgets on private categories and vault budgets aren't listed here;
    /// private spend still counts against the remaining budgets.
    private var budgets: [Budget] {
        let scope = PrivacySession.shared.scope
        return queriedBudgets.filter { !scope.isPrivate($0) }
    }

    // Every total here comes from `spend`, computed off the main thread;
    // the detail screen loads its own transactions.
    @Query private var planCountedBudgets: [Budget]
    @Query private var categories: [Category]

    private let index = SpendingIndex.shared
    @State private var spendCache: (version: Int, inputs: BudgetSpendSnapshot.Inputs, snapshot: BudgetSpendSnapshot)?

    private var spendInputs: BudgetSpendSnapshot.Inputs {
        let cal = Calendar.current
        let month = cal.dateInterval(of: .month, for: .now) ?? DateInterval(start: .now, duration: 0)
        let previous = cal.date(byAdding: .month, value: -1, to: month.start) ?? month.start
        return BudgetSpendSnapshot.Inputs(
            specs: budgets.map(\.spendSpec),
            month: month,
            lastMonth: cal.dateInterval(of: .month, for: previous) ?? month,
            revealed: PrivacySession.shared.privateRevealed,
            today: cal.dateInterval(of: .day, for: .now),
            week: cal.dateInterval(of: .weekOfYear, for: .now)
        )
    }

    private struct SpendKey: Hashable {
        var version: Int
        var built: Int
        var inputs: BudgetSpendSnapshot.Inputs
    }

    private var spendKey: SpendKey {
        SpendKey(version: index.version, built: index.builtVersion, inputs: spendInputs)
    }

    /// Numbers for exactly this data, or nil while they're computed. Never
    /// an older snapshot: old totals would be wrong totals.
    private var spend: BudgetSpendSnapshot? {
        guard let spendCache, spendCache.version == index.version,
              spendCache.inputs == spendInputs else { return nil }
        return spendCache.snapshot
    }

    /// Same inputs, one save behind: kept on screen until the new numbers
    /// land, so a save animates the figures instead of flashing placeholders.
    private var previousSpend: BudgetSpendSnapshot? {
        guard let spendCache, spendCache.inputs == spendInputs else { return nil }
        return spendCache.snapshot
    }

    private var shownSpend: BudgetSpendSnapshot { spend ?? previousSpend ?? BudgetSpendSnapshot() }

    private func refreshSpend() async {
        // `.task(id:)` restarts on every tab appearance; skip when current.
        guard spend == nil else { return }
        let inputs = spendInputs
        guard let result = await SnapshotRunner.compute({ BudgetSpendSnapshot.make(records: $0, inputs: inputs) })
        else { return }
        spendCache = (result.version, inputs, result.snapshot)
    }

    /// Budgets beyond the Free cap after a downgrade ("Paused · Plus").
    private var pausedBudgetIDs: Set<UUID> {
        EntitlementsStore.shared.pausedIDs(
            .budgets,
            items: planCountedBudgets.map { (id: $0.id, createdAt: $0.createdAt) }
        )
    }

    @State private var showingAddBudget   = false
    @State private var showingOverallEdit = false
    @State private var editingBudget: Budget?

    // MARK: - Derived

    /// The stored Overall budget record, if the user has set one.
    private var overallBudget: Budget? {
        budgets.first { $0.category == nil }
    }

    /// All active category budgets across any period.
    private var allCategoryBudgets: [Budget] {
        budgets.filter { $0.category != nil }
    }

    /// Converts any budget's amount to a monthly equivalent so the
    /// pinned card can aggregate across periods fairly.
    private func monthlyEquivalent(_ budget: Budget) -> Double {
        switch budget.period {
        case .weekly:  return budget.amount * (52.0 / 12.0)
        case .monthly: return budget.amount
        case .yearly:  return budget.amount / 12.0
        }
    }

    /// Sum of all category budgets expressed as monthly equivalents.
    private var categoryMonthlySum: Double {
        allCategoryBudgets.reduce(0) { $0 + monthlyEquivalent($1) }
    }

    /// The number shown as "total" in the pinned card.
    /// Uses the user-set Overall amount when it exceeds the auto-sum;
    /// otherwise falls back to the auto-sum.
    private var overallDisplayTotal: Double {
        max(overallBudget?.amount ?? 0, categoryMonthlySum)
    }

    /// Portion of the overall total not covered by any category budget.
    private var uncategorizedAmount: Double {
        max(0, overallDisplayTotal - categoryMonthlySum)
    }

    /// Actual spending in the current calendar month across all categories.
    private var totalMonthlySpent: Double { shownSpend.monthTotal }

    // MARK: - Sectioning

    /// Over or near their limit, worst first. Overall lives in the header.
    private var attentionBudgets: [Budget] {
        let spend = shownSpend
        return allCategoryBudgets
            .filter { $0.status(spent: spend.spent($0), attention: attentionThreshold) != .healthy }
            .sorted { $0.progress(spent: spend.spent($0)) > $1.progress(spent: spend.spent($1)) }
    }

    private var onTrackBudgets: [Budget] {
        let spend = shownSpend
        return allCategoryBudgets
            .filter { $0.status(spent: spend.spent($0), attention: attentionThreshold) == .healthy }
            .sorted { $0.progress(spent: spend.spent($0)) > $1.progress(spent: spend.spent($1)) }
    }

    // MARK: - Attention banner

    /// One line per budget in trouble, the worst two named.
    private func attentionLine(for budget: Budget) -> String {
        let spent = shownSpend.spent(budget)
        if budget.status(spent: spent) == .overBudget {
            return "\(budget.displayName) over by \(Currency.format(spent - budget.amount, code: currencyCode))"
        }
        if let date = budget.runOutDate(spent: spent) {
            return "\(budget.displayName) runs out ~\(date.formatted(.dateTime.day().month(.abbreviated)))"
        }
        return "\(budget.displayName) near its limit"
    }

    @ViewBuilder
    private var attentionBanner: some View {
        let troubled = attentionBudgets
        if troubled.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.tula(.title3))
                    .foregroundStyle(.green)
                Text("All budgets on track")
                    .font(.tula(.subheadline, weight: .semibold))
                Spacer()
            }
            .padding(14)
            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            let anyOver = troubled.contains { $0.status(spent: shownSpend.spent($0)) == .overBudget }
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark")
                    .font(.tula(.subheadline, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(anyOver ? Color.red : Color.orange, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("^[\(troubled.count) budget](inflect: true) \(troubled.count == 1 ? "needs" : "need") attention")
                        .font(.tula(.subheadline, weight: .semibold))
                    Text(troubled.prefix(2).map(attentionLine).joined(separator: " · "))
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(
                LinearGradient(
                    colors: [(anyOver ? Color.red : Color.orange).opacity(0.13), Color.orange.opacity(0.08)],
                    startPoint: .leading, endPoint: .trailing
                ),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Sections

    private func budgetSection(_ title: String, tint: Color, budgets: [Budget]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)

            ForEach(budgets) { budget in
                NavigationLink {
                    BudgetTransactionsScreen(budget: budget, currencyCode: currencyCode)
                } label: {
                    BudgetCard(budget: budget,
                               spent: shownSpend.spent(budget),
                               currencyCode: currencyCode,
                               waiting: shownSpend.waiting(budget))
                        .overlay(alignment: .topTrailing) {
                            if pausedBudgetIDs.contains(budget.id) {
                                PausedPlanBadge()
                                    .padding(Spacing.sm)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                if overallBudget == nil && allCategoryBudgets.isEmpty {
                    FeatureHero(
                        intro: .budgets,
                        actionTitle: "Set a monthly budget",
                        hint: "Add limits for groceries, transport or any category from +.",
                        action: { showingOverallEdit = true }
                    )
                } else {
                // Overall summary — always visible as the hero card
                OverallBudgetCard(
                    categoryBudgets:   allCategoryBudgets,
                    overallBudget:     overallBudget,
                    monthlyEquivalent: monthlyEquivalent,
                    displayTotal:      overallDisplayTotal,
                    uncategorized:     uncategorizedAmount,
                    totalMonthlySpent: totalMonthlySpent,
                    spend:             shownSpend,
                    weekStart:         Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now,
                    categoriesByID:    Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                    currencyCode:      currencyCode
                ) {
                    showingOverallEdit = true
                }

                // Category budgets
                if allCategoryBudgets.isEmpty {
                    categoryEmptyPrompt
                } else {
                    attentionRow
                    attentionBanner

                    let troubled = attentionBudgets
                    if !troubled.isEmpty {
                        budgetSection("Needs attention", tint: .red, budgets: troubled)
                    }
                    let onTrack = onTrackBudgets
                    if !onTrack.isEmpty {
                        budgetSection("On track", tint: .secondary, budgets: onTrack)
                    }
                }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, Spacing.sm)
            .padding(.bottom, Spacing.lg)
        }
        .scrollsToTopOnReselect(.budgets)
        .background {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.tulaBrandFallback.opacity(0.18), Color.tulaBrandFallback.opacity(0.07), Color.tulaBackground],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 400)
                Color.tulaBackground
            }
            .ignoresSafeArea()
        }
        .redacted(reason: spend == nil && previousSpend == nil ? .placeholder : [])
        .task(id: spendKey) { await refreshSpend() }
        .countsUse(.budgets, isTab: true)
        .navigationTitle("Budgets")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.tap()
                    showingAddBudget = true
                } label: {
                    Image(systemName: "plus")
                        .font(.tula(.body, weight: .semibold))
                }
                .tint(.primary)
                .accessibilityLabel("Add Budget")
                .accessibilityHint("Creates a new spending budget")
            }
        }
        .sheet(isPresented: $showingAddBudget) {
            BudgetFormView(categoryAutoTotal: categoryMonthlySum)
        }
        .sheet(isPresented: $showingOverallEdit) {
            BudgetFormView(existingBudget: overallBudget,
                           categoryAutoTotal: categoryMonthlySum,
                           lockedScope: true,
                           initialScope: .overall)
        }
        .sheet(item: $editingBudget) { b in
            BudgetFormView(existingBudget: b,
                           categoryAutoTotal: categoryMonthlySum)
        }
    }

    /// "Category budgets" with the threshold as a pill: when a budget moves to "Needs attention"
    /// and the warning alert fires.
    private var attentionRow: some View {
        HStack {
            Text("Category budgets")
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Spacing.sm)
            Menu {
                Picker(selection: $attentionThreshold) {
                    ForEach(BudgetAttention.choices, id: \.self) { value in
                        Text("\(BudgetAttention.label(value)) used").tag(value)
                    }
                } label: {
                    Text("A budget needs attention, and Tula warns you, once this much is spent.")
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 4) {
                    Text("Warn at \(BudgetAttention.label(attentionThreshold))")
                        .monospacedDigit()
                    Image(systemName: "chevron.down")
                        .font(.tula(.caption2, weight: .bold))
                        .accessibilityHidden(true)
                }
                .modifier(TulaLinkLook())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Warn at \(BudgetAttention.label(attentionThreshold)) used")
        }
        .padding(.horizontal, 4)
        .onChange(of: attentionThreshold) { Haptics.selection() }
    }

    // MARK: - Category empty prompt

    private var categoryEmptyPrompt: some View {
        VStack(spacing: 14) {
            Image(systemName: "plus.circle.dashed")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.tertiary)

            VStack(spacing: 6) {
                Text("No Category Budgets")
                    .font(.tula(.subheadline, weight: .semibold))
                Text("Add caps for Groceries, Transport, or any\ncategory — they roll up into the card above.")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button {
                Haptics.tap()
                showingAddBudget = true
            } label: {
                Label("Add Budget", systemImage: "plus")
                    .font(.tula(.subheadline, weight: .semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(Color.tulaBrandFallback, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 24)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
    }

    // MARK: - Delete

    private func delete(_ budget: Budget) {
        Haptics.warning()
        context.delete(budget)
        context.safeSave()
    }
}

// MARK: - Overall Budget Card

/// Pinned summary card at the top of BudgetsView.
///
/// Aggregates all category budgets by converting each to a monthly
/// equivalent (weekly × 52/12, yearly ÷ 12, monthly × 1). The donut
/// chart on the right shows how the monthly total is split across
/// categories; the left column shows the portion not allocated to any
/// specific category ("Uncategorized"). A progress bar tracks actual
/// monthly spending vs the total.
struct OverallBudgetCard: View {
    // Not private, so the memberwise initializer stays internal.
    @AppStorage(BudgetAttention.key) var attentionThreshold: Double = BudgetAttention.defaultValue
    let categoryBudgets:   [Budget]
    let overallBudget:     Budget?
    let monthlyEquivalent: (Budget) -> Double
    let displayTotal:      Double
    let uncategorized:     Double
    let totalMonthlySpent: Double
    let spend:             BudgetSpendSnapshot
    let weekStart:         Date
    let categoriesByID:    [UUID: Category]
    let currencyCode:      String
    let onEdit:            () -> Void

    private var progress: Double {
        guard displayTotal > 0 else { return 0 }
        return totalMonthlySpent / displayTotal
    }

    private var isOverBudget: Bool { progress > 1.0 }

    private var daysElapsedThisMonth: Int {
        let cal = Calendar.current
        guard let start = cal.dateInterval(of: .month, for: .now)?.start else { return 1 }
        let days = cal.dateComponents([.day], from: start, to: cal.startOfDay(for: .now)).day ?? 0
        return max(1, days + 1)
    }

    private var daysRemainingThisMonth: Int {
        let cal = Calendar.current
        guard let end = cal.dateInterval(of: .month, for: .now)?.end else { return 0 }
        return max(0, cal.dateComponents([.day], from: .now, to: end).day ?? 0)
    }

    private var dailyAvgSpend: Double {
        totalMonthlySpent / Double(daysElapsedThisMonth)
    }

    private var dailyAllowance: Double? {
        let remaining = displayTotal - totalMonthlySpent
        guard remaining > 0, daysRemainingThisMonth > 0 else { return nil }
        return remaining / Double(daysRemainingThisMonth)
    }

    private var lastMonthSpent: Double { spend.lastMonthTotal }

    private var vsLastMonth: (pct: Int, isUp: Bool)? {
        guard lastMonthSpent > 0 else { return nil }
        let change = ((totalMonthlySpent - lastMonthSpent) / lastMonthSpent) * 100
        let pct = Int(abs(change))
        guard pct > 0 else { return nil }
        return (pct, change >= 0)
    }

    private var topCategory: (name: String, amount: Double, color: Color)? {
        guard let top = spend.top else { return nil }
        switch top.key {
        case .hidden:
            return (PrivateAggregate.label, top.amount, Color(hex: PrivateAggregate.colorHex))
        case .uncategorized:
            return ("Uncategorized", top.amount, Color(hex: "#D97706"))
        case .category(let id):
            let category = categoriesByID[id]
            return (category?.name ?? "Uncategorized", top.amount,
                    Color(hex: category?.colorHex ?? "#D97706"))
        }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerRow
            if displayTotal > 0 {
                heroRow
                overallStatBoxes
            } else {
                Divider()
                amountRow
            }
            if categoryBudgets.isEmpty {
                Text("Add category budgets below to start allocating your spending.")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            } else {
                legendRows
            }
            if displayTotal > 0, spend.weekTotals.count == 7 {
                weekStrip
            }
            if let comparison = vsLastMonth {
                comparisonRow(comparison)
            }
        }
        .padding(18)
        .compositingGroup()
        .tulaHeroSurface(cornerRadius: 22)
        // A warm lift so the summary reads as the page's anchor.
        .shadow(color: Color.tulaBrandFallback.opacity(0.14), radius: 18, y: 8)
    }

    // MARK: - Hero: month ring + safe to spend today

    private var calendar: Calendar { .current }

    private var daysInMonth: Int {
        calendar.range(of: .day, in: .month, for: .now)?.count ?? 30
    }

    private var dayOfMonth: Int { calendar.component(.day, from: .now) }

    /// Share of the month gone, counting today: where spending "should" be.
    private var monthElapsed: Double { Double(dayOfMonth) / Double(daysInMonth) }

    /// What can still go out today without falling behind: the money left
    /// at the start of today, spread over the days left (today included),
    /// minus what today has already spent.
    private var safeToSpendToday: Double {
        let spentBeforeToday = totalMonthlySpent - spend.todayTotal
        let daysLeftIncludingToday = Double(max(1, daysInMonth - dayOfMonth + 1))
        let allowance = (displayTotal - spentBeforeToday) / daysLeftIncludingToday
        return max(0, allowance - spend.todayTotal)
    }

    /// Positive when spending is behind the month's pace (good).
    private var underPaceBy: Double { displayTotal * monthElapsed - totalMonthlySpent }

    private var heroColor: Color {
        if isOverBudget { return .red }
        if progress >= attentionThreshold { return .orange }
        return Color.tulaBrandFallback
    }

    private var heroRow: some View {
        HStack(alignment: .center, spacing: 18) {
            monthRing
            VStack(alignment: .leading, spacing: 4) {
                Text(isOverBudget ? "Over this month's budget" : "Safe to spend today")
                    .font(.tula(.footnote, weight: .semibold))
                    .foregroundStyle(isOverBudget ? Color.red : Color.tulaBrandFallback)
                Text(Currency.format(isOverBudget ? totalMonthlySpent - displayTotal : safeToSpendToday, code: currencyCode))
                    .font(.tulaHeroAmount)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                Text("\(Currency.format(max(0, displayTotal - totalMonthlySpent), code: currencyCode)) left of \(Currency.format(displayTotal, code: currencyCode))")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if !isOverBudget {
                    pacePill
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var monthRing: some View {
        let size: CGFloat = 108
        let line: CGFloat = 12
        return ZStack {
            ActivityRingView(progress: progress, ringColor: heroColor, lineWidth: line)
            // Where spending should be today: a tick at the month's
            // elapsed share, so ahead/behind reads without numbers.
            Capsule()
                .fill(Color.primary.opacity(0.75))
                .frame(width: 3, height: line + 6)
                .offset(y: -(size - line) / 2)
                .rotationEffect(.degrees(360 * monthElapsed))
            VStack(spacing: 0) {
                Text("\(Int((min(progress, 9.99) * 100).rounded()))%")
                    .font(.tulaSystem(size: 22, weight: .bold, design: .rounded))
                Text("spent")
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("\(Int((progress * 100).rounded())) percent spent, \(Int((monthElapsed * 100).rounded())) percent of the month gone")
    }

    @ViewBuilder
    private var pacePill: some View {
        let gap = underPaceBy
        if abs(gap) >= 1 {
            let ahead = gap > 0
            Text("\(Currency.format(abs(gap), code: currencyCode)) \(ahead ? "under" : "over") pace")
                .font(.tula(.caption, weight: .semibold))
                .monospacedDigit()
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .foregroundStyle(ahead ? Color.green : Color.orange)
                .background((ahead ? Color.green : Color.orange).opacity(0.14), in: Capsule())
        }
    }

    // MARK: - Week strip

    /// This week day by day: green under the daily budget, red over it,
    /// today outlined, days to come greyed.
    private var weekStrip: some View {
        let dailyBudget = displayTotal / Double(daysInMonth)
        let today = calendar.startOfDay(for: .now)
        return HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { offset in
                let day = calendar.date(byAdding: .day, value: offset, to: weekStart) ?? weekStart
                let total = spend.weekTotals[offset]
                let isToday = day == today
                let isFuture = day > today
                let isOver = !isFuture && total > dailyBudget
                VStack(spacing: 4) {
                    Text(day, format: .dateTime.weekday(.narrow))
                        .font(.tula(.caption2, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(day, format: .dateTime.day())
                        .font(.tula(.caption, weight: .semibold))
                        .monospacedDigit()
                        .frame(width: 32, height: 32)
                        .foregroundStyle(isFuture ? Color.secondary : (isToday ? Color.tulaBrandFallback : (isOver ? Color.red : Color.green)))
                        .background(
                            Circle().fill(isFuture ? Color(uiColor: .tertiarySystemFill)
                                          : isToday ? Color.clear
                                          : (isOver ? Color.red : Color.green).opacity(0.14))
                        )
                        .overlay(Circle().strokeBorder(Color.tulaBrandFallback, lineWidth: isToday ? 2 : 0))
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(day.formatted(.dateTime.weekday(.wide))): \(isFuture ? "upcoming" : Currency.format(total, code: currencyCode))\(isOver ? ", over the daily budget" : "")")
            }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack {
            Text("\(Date.now.formatted(.dateTime.month(.wide))) overview")
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                Haptics.tap()
                onEdit()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "pencil")
                        .font(.tula(.caption2, weight: .bold))
                    Text("Edit")
                        .font(.tula(.caption, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.tulaBrandFallback.opacity(0.12), in: Capsule())
                .foregroundStyle(Color.tulaBrandFallback)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Amount Row

    private var amountRow: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Currency.format(displayTotal, code: currencyCode))
                    .font(.tula(.title2, weight: .bold))
                    .foregroundStyle(displayTotal > 0 ? .primary : .secondary)
                    .contentTransition(.numericText(value: displayTotal))
                    .animation(AppAnimation.snappy, value: displayTotal)

                Text("Total Budget")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if displayTotal > 0 {
                VStack(alignment: .trailing) {
                    if isOverBudget {
                        Text(Currency.format(totalMonthlySpent - displayTotal, code: currencyCode))
                            .font(.tula(.title3, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.red)
                        Text("Over budget")
                            .font(.tula(.caption))
                            .foregroundStyle(.red)
                    } else {
                        let remaining = displayTotal - totalMonthlySpent
                        Text(Currency.format(remaining, code: currencyCode))
                            .font(.tula(.title3, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(progress >= attentionThreshold ? Color.orange : Color.primary)
                        Text("Remaining")
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Stat Boxes

    private var overallStatBoxes: some View {
        HStack(spacing: 10) {
            overallStatBox(
                value: Currency.format(dailyAvgSpend, code: currencyCode),
                label: "Daily Avg",
                color: .primary
            )

            if let allowance = dailyAllowance {
                overallStatBox(
                    value: Currency.format(allowance, code: currencyCode),
                    label: "Per Day Left",
                    color: progress >= attentionThreshold ? .orange : .primary
                )
            } else if isOverBudget {
                overallStatBox(
                    value: "—",
                    label: "Over Budget",
                    color: .red
                )
            }

            overallStatBox(
                value: daysRemainingThisMonth == 0 ? "Last Day" : "\(daysRemainingThisMonth)",
                label: daysRemainingThisMonth == 1 ? "Day Left" : "Days Left",
                color: .primary
            )
        }
    }

    private func overallStatBox(value: String, label: String, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.tulaSystem(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(label)
                .font(.tula(.caption2, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color(uiColor: .tertiarySystemFill).opacity(0.5),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
    }

    // MARK: - Comparison Row

    private func comparisonRow(_ comparison: (pct: Int, isUp: Bool)) -> some View {
        HStack(spacing: 6) {
            Image(systemName: comparison.isUp ? "arrow.up.right" : "arrow.down.right")
                .font(.tula(.caption2, weight: .bold))
                .foregroundStyle(comparison.isUp ? .red : .green)
            Text("\(comparison.pct)% \(comparison.isUp ? "more" : "less") than last month")
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(.secondary)

            if let top = topCategory {
                Spacer()
                HStack(spacing: 4) {
                    Circle()
                        .fill(top.color)
                        .frame(width: 6, height: 6)
                    Text("Top: \(top.name)")
                        .font(.tula(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: - Stacked Bar + Legend (iCloud-style)

    private var spentSortedBudgets: [Budget] {
        categoryBudgets
            .filter { spend.spent($0) > 0 }
            .sorted { spend.spent($0) > spend.spent($1) }
    }

    private var legendRows: some View {
        // Spent vs total is in the hero line above; the bar shows the split.
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                HStack(spacing: 1.5) {
                    ForEach(spentSortedBudgets) { budget in
                        let spent = spend.spent(budget)
                        let fraction = displayTotal > 0 ? min(spent / displayTotal, 1.0) : 0
                        let catColor = Color(hex: budget.category?.colorHex ?? "#D97706")

                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(catColor)
                            .frame(width: max(2, geo.size.width * fraction))
                    }
                }
                // Segments ease to new widths when figures land or change, rather than jumping.
                .animation(.smooth(duration: 0.45), value: spentSortedBudgets.map { spend.spent($0) })
            }
            .frame(height: 12)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
            )
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityLabel("Spending split by category: \(Currency.format(totalMonthlySpent, code: currencyCode)) of \(Currency.format(displayTotal, code: currencyCode))")
            // The per-category legend grid that used to sit here was dropped:
            // the cards below already name every category and its progress, so
            // repeating the split as text just added clutter. The colored bar
            // keeps the at-a-glance visual; the cards carry the detail.
        }
    }
}

// MARK: - Budget detail loader

/// Holds the expense query only while the detail screen is on the stack,
/// so the Budgets list itself never observes the whole table.
private struct BudgetTransactionsScreen: View {
    let budget: Budget
    let currencyCode: String
    @Query private var expenses: [Expense]

    var body: some View {
        BudgetTransactionsView(budget: budget, expenses: expenses, currencyCode: currencyCode)
    }
}

// MARK: - Budget Card

/// Compact, glanceable budget row — every category budget on the screen
/// renders this. Shows only what's needed to triage at a glance: icon, name,
/// percent used, spent/cap, a progress ring, and a single status line. Over-
/// and near-limit budgets carry a soft status-colored outline so problems
/// pop visually. The full breakdown ("where it went") lives one tap deeper on
/// the detail screen — keeping the list scannable even with many budgets.
struct BudgetCard: View {
    @AppStorage(BudgetAttention.key) var attentionThreshold: Double = BudgetAttention.defaultValue
    let budget: Budget
    let spent: Double
    let currencyCode: String
    /// Waiting to be paid back; still counts toward the budget.
    var waiting: Double = 0

    private var progressValue: Double { budget.progress(spent: spent) }
    private var remaining: Double { budget.amount - spent }
    private var status: Budget.Status { budget.status(spent: spent, attention: attentionThreshold) }
    private var pace: BudgetPace { budget.pace(spent: spent) }
    private var daysLeft: Int { budget.daysRemaining() }

    private var iconColor: Color {
        if let cat = budget.category {
            return Color(hex: cat.colorHex)
        }
        return Color.tulaBrandFallback
    }

    private var iconKey: String {
        budget.category?.iconKey ?? "infinity"
    }

    private var paceColor: Color {
        switch pace {
        case .underPace, .onTrack: return .secondary
        case .overPace:             return Color.tulaBrandFallback
        case .overBudget:           return .red
        }
    }

    private var percentText: String {
        if progressValue >= 2.0 {
            return "\(Int(progressValue))x"
        }
        return "\(Int((progressValue * 100).rounded()))%"
    }

    private var ringColor: Color {
        if status == .overBudget { return .red }
        if status == .warning { return .orange }
        return iconColor
    }

    // MARK: - Body

    /// Cards in trouble carry their status colour; healthy ones their
    /// category's, so the list reads by colour before any number.
    private var tint: Color {
        status == .healthy ? iconColor : ringColor
    }

    /// The one fact that matters for a card in trouble.
    private var badgeText: String? {
        switch status {
        case .overBudget:
            return "Over \(Currency.format(-remaining, code: currencyCode))"
        case .warning:
            if let date = budget.runOutDate(spent: spent) {
                return "Runs out ~\(date.formatted(.dateTime.day().month(.abbreviated)))"
            }
            return "Near limit"
        case .healthy:
            return nil
        }
    }

    private var periodLabel: String? {
        switch budget.period {
        case .monthly: return nil
        case .weekly:  return "Weekly"
        case .yearly:  return "Yearly"
        }
    }

    var body: some View {
        // A row redraws from its model's deletion before the list drops it; never read a deleted model.
        if budget.isGone {
            EmptyView()
        } else {
            liveBody
        }
    }

    @ViewBuilder private var liveBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: iconKey)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tint, in: Circle())
                VStack(alignment: .leading, spacing: 0) {
                    Text(budget.displayName)
                        .font(.tula(.body, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let periodLabel {
                        Text(periodLabel)
                            .font(.tula(.footnote))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if let badgeText {
                    Text(badgeText)
                        .font(.tula(.caption, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(ringColor, in: Capsule())
                        .lineLimit(1)
                }
            }

            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(percentText)
                        .font(.tulaCardAmount)
                        .foregroundStyle(ringColor)
                        .contentTransition(.numericText(value: progressValue))
                        .animation(AppAnimation.snappy, value: progressValue)
                    Text("\(Currency.format(spent, code: currencyCode)) of \(Currency.format(budget.amount, code: currencyCode))")
                        .font(.tula(.footnote, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if waiting > 0 {
                        Text("Includes \(Currency.format(waiting, code: currencyCode)) waiting to be paid back")
                            .font(.tula(.footnote))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                budgetRing
            }

            footerRow
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.tulaCardSurface)
                // Only the card shape casts the shadow. On the whole card it re-rendered every text run
                // and the ring offscreen for each visible card while scrolling.
                .shadow(color: tint.opacity(0.08), radius: 10, y: 4)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(colors: [tint.opacity(0.10), tint.opacity(0.0)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(tint.opacity(status == .healthy ? 0.12 : 0.35), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(budget.displayName) budget: \(Currency.format(spent, code: currencyCode)) of \(Currency.format(budget.amount, code: currencyCode)), \(percentText) used\(badgeText.map { ", \($0)" } ?? "")")
    }

    // MARK: - Ring

    private var budgetRing: some View {
        let size: CGFloat = 56
        let line: CGFloat = 12
        return ZStack {
            ActivityRingView(progress: progressValue, ringColor: ringColor, lineWidth: line)
            // Where "Needs attention" starts. Light over the fill so it stays visible once spending passes it.
            if attentionThreshold > 0, attentionThreshold < 1 {
                Capsule()
                    .fill(progressValue >= attentionThreshold ? Color.white.opacity(0.7) : Color.secondary.opacity(0.6))
                    .frame(width: 2, height: line)
                    .offset(y: -(size - line) / 2)
                    .rotationEffect(.degrees(360 * attentionThreshold))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true) // Card uses .combine; ring info is in card label
    }

    // MARK: - Footer

    /// One concise line per card. We only show the pace chip when it carries
    /// real signal (spending fast / over) — an "On track" chip on every card
    /// is just noise. The status line states the single most useful fact:
    /// how far over, or how much is left and for how long.
    private var footerRow: some View {
        HStack(spacing: 6) {
            // Cards in trouble say it in the badge; a healthy card spending
            // ahead of pace gets the early warning here.
            if status == .healthy && pace == .overPace {
                Text(pace.label)
                    .font(.tula(.caption2, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(paceColor.opacity(0.12), in: Capsule())
                    .foregroundStyle(paceColor)
            }

            Text(statusLine)
                .font(.tula(.footnote, weight: .medium))
                .foregroundStyle(statusLineColor)
                .monospacedDigit()
                .lineLimit(1)

            Spacer(minLength: 0)
        }
    }

    private var statusLine: String {
        if status == .overBudget {
            return "Over by \(Currency.format(abs(remaining), code: currencyCode)) · \(daysLeftLabel)"
        }
        if remaining <= 0 {
            return "Fully used · \(daysLeftLabel)"
        }
        if daysLeft > 0 {
            let daily = remaining / Double(daysLeft)
            return "\(Currency.format(daily, code: currencyCode))/day · \(daysLeftLabel)"
        }
        return "\(Currency.format(remaining, code: currencyCode)) left · \(daysLeftLabel)"
    }

    private var statusLineColor: Color {
        switch status {
        case .overBudget: return .red
        case .warning:    return .orange
        case .healthy:    return .secondary
        }
    }

    private var daysLeftLabel: String {
        if daysLeft == 0 { return "period ending" }
        if daysLeft == 1 { return "1 day left" }
        return "\(daysLeft) days left"
    }
}

// MARK: - Progress Bar

/// Thin pill-shaped progress bar. Fill is brand amber by default,
/// switches to red when over budget. Over-budget bars are visually
/// full (the overflow indicator is the red badge in the row above).
struct BudgetProgressBar: UIViewRepresentable {
    let progress: Double
    let isOverBudget: Bool
    var height: CGFloat = 6

    func makeUIView(context: Context) -> BudgetProgressUIView {
        BudgetProgressUIView(barHeight: height)
    }

    func updateUIView(_ view: BudgetProgressUIView, context: Context) {
        view.update(
            progress: min(max(progress, 0), 1.0),
            fillColor: UIColor(isOverBudget ? .red : Color.tulaBrandFallback)
        )
    }
}

final class BudgetProgressUIView: UIView {
    private let trackView = UIView()
    private let fillView = UIView()
    private let barHeight: CGFloat
    private var targetProgress: Double = 0
    private var hasAppeared = false

    init(barHeight: CGFloat) {
        self.barHeight = barHeight
        super.init(frame: .zero)
        trackView.backgroundColor = .tertiarySystemFill
        trackView.clipsToBounds = true
        addSubview(trackView)
        trackView.addSubview(fillView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: barHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }

        let r = barHeight / 2
        trackView.frame = bounds
        trackView.layer.cornerRadius = r
        fillView.layer.cornerRadius = r

        if !hasAppeared {
            hasAppeared = true
            fillView.frame = CGRect(x: 0, y: 0, width: 0, height: bounds.height)
            UIView.animate(withDuration: 0.4, delay: 0.1, options: .curveEaseOut) {
                self.fillView.frame = CGRect(
                    x: 0, y: 0,
                    width: self.bounds.width * self.targetProgress,
                    height: self.bounds.height
                )
            }
        }
    }

    func update(progress: Double, fillColor: UIColor) {
        let changed = targetProgress != progress
        targetProgress = progress
        fillView.backgroundColor = fillColor

        if hasAppeared && changed {
            UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseInOut) {
                self.fillView.frame = CGRect(
                    x: 0, y: 0,
                    width: self.bounds.width * progress,
                    height: self.bounds.height
                )
            }
        } else if !hasAppeared {
            setNeedsLayout()
        }
    }
}


// MARK: - Budget Transactions View

struct BudgetTransactionsView: View {
    @Environment(\.modelContext) private var context
    let budget: Budget
    let expenses: [Expense]
    let currencyCode: String

    @State private var showingEdit = false
    @State private var editingExpense: Expense?
    @State private var rowHeights: [PersistentIdentifier: CGFloat] = [:]
    @State private var expenseToDelete: Expense?


    private var periodExpenses: [Expense] {
        let window = budget.currentPeriodWindow()
        return expenses
            .filter { $0.date >= window.start && $0.date < window.end }
            .filter { exp in
                guard let cat = budget.category else { return true }
                return exp.category?.id == cat.id
            }
            // Private spend counts in `spent` but isn't listed (a vault
            // budget's list comes from the vault, already unlocked).
            .filter { budget.isVault || !PrivacySession.shared.isHiddenFromMainViews($0) }
            .sorted { $0.date > $1.date }
    }

    private var spent: Double { budget.spent(in: expenses) }
    private var rem: Double { budget.remaining(in: expenses) }
    private var progressValue: Double { budget.progress(in: expenses) }
    private var isOverBudget: Bool { budget.status(in: expenses) == .overBudget }

    private var iconColor: Color {
        if let cat = budget.category {
            return Color(hex: cat.colorHex)
        }
        return Color.tulaBrandFallback
    }

    private var iconKey: String {
        budget.category?.iconKey ?? "infinity"
    }

    private var percentText: String {
        if progressValue >= 2.0 {
            return "\(Int(progressValue))x"
        }
        return "\(Int((progressValue * 100).rounded()))%"
    }

    private var status: Budget.Status { budget.status(in: expenses) }

    private var ringColor: Color {
        if status == .overBudget { return .red }
        if status == .warning { return .orange }
        return iconColor
    }
    private var daysLeft: Int { budget.daysRemaining() }

    private var dailyAllowance: Double? {
        guard daysLeft > 0, rem > 0 else { return nil }
        return rem / Double(daysLeft)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                heroHeader
                transactionsSection
                    .padding(.top, 20)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
            }
        }
        .background {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [ringColor.opacity(0.10), ringColor.opacity(0.04), Color.tulaBackground],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 420)
                Color.tulaBackground
            }
            .ignoresSafeArea()
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationTitle(budget.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.tap()
                    showingEdit = true
                } label: {
                    Text("Edit")
                        .font(.tula(.subheadline, weight: .medium))
                }
            }
        }
        .sheet(isPresented: $showingEdit) {
            BudgetFormView(existingBudget: budget)
        }
        .sheet(item: $editingExpense) { expense in
            AddExpenseView(existingExpense: expense)
        }
        .alert("Delete Expense?",
               isPresented: Binding(
                   get: { expenseToDelete != nil },
                   set: { if !$0 { expenseToDelete = nil } }
               )
        ) {
            Button("Cancel", role: .cancel) { expenseToDelete = nil }
            Button("Delete", role: .destructive) {
                if let expense = expenseToDelete {
                    deleteExpense(expense)
                    expenseToDelete = nil
                }
            }
        } message: {
            if let expense = expenseToDelete {
                Text("This will permanently remove \(Currency.format(expense.amount, code: currencyCode)) from \(expense.merchant ?? "this expense").")
            }
        }
    }

    // MARK: - Hero Header

    private var heroHeader: some View {
        return VStack(spacing: 20) {
            ZStack {
                ActivityRingView(progress: progressValue, ringColor: ringColor,
                                 lineWidth: 18, trackOpacity: 0.15)

                Image(systemName: iconKey)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(ringColor)
            }
            .frame(width: 110, height: 110)
            .accessibilityElement()
            .accessibilityLabel("Budget progress: \(percentText) used")

            VStack(spacing: 4) {
                Text(Currency.format(spent, code: currencyCode))
                    .font(.tulaHeroAmount)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText(value: spent))

                Text("of \(Currency.format(budget.amount, code: currencyCode)) \(budget.period.shortLabel)")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
            }

            statBoxes

            if isOverBudget {
                Text("Over by \(Currency.format(abs(rem), code: currencyCode))")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.1), in: Capsule())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 28)
        .padding(.bottom, 6)
        .padding(.horizontal, 16)

    }

    // MARK: - Stat Boxes

    private var statBoxes: some View {
        HStack(spacing: 12) {
            if let allowance = dailyAllowance {
                statBox(
                    title: Currency.format(allowance, code: currencyCode),
                    subtitle: "Per Day Left",
                    color: .primary
                )
            } else if isOverBudget {
                statBox(
                    title: percentText,
                    subtitle: "Budget Used",
                    color: .red
                )
            } else {
                statBox(
                    title: Currency.format(rem, code: currencyCode),
                    subtitle: "Remaining",
                    color: .primary
                )
            }

            statBox(
                title: daysLeft == 0 ? "Last Day" : "\(daysLeft)",
                subtitle: daysLeft == 0 ? "" : daysLeft == 1 ? "Day Left" : "Days Left",
                color: .primary
            )
        }
    }

    private func statBox(title: String, subtitle: String, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(title)
                .font(.tulaSystem(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.tula(.caption2, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Transactions Section

    private var transactionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(periodExpenses.count) transaction\(periodExpenses.count == 1 ? "" : "s") \(budget.period.shortLabel)")
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .kerning(0.3)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            if periodExpenses.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("No spending \(budget.period.shortLabel)")
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            } else {
                List {
                    ForEach(Array(periodExpenses.enumerated()), id: \.element.id) { idx, expense in
                        Button {
                            Haptics.tap()
                            editingExpense = expense
                        } label: {
                            ExpenseRow(expense: expense)
                                .padding(.horizontal, 14)
                        }
                        .buttonStyle(.plain)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            rowHeights[expense.persistentModelID] = height
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.tulaCardSurface)
                        .listRowSeparator(idx == periodExpenses.count - 1 ? .hidden : .visible, edges: .bottom)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 64 }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                expenseToDelete = expense
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .labelStyle(.iconOnly)

                            Button {
                                editingExpense = expense
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            .tint(.blue)
                            .labelStyle(.iconOnly)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                // The list doesn't scroll inside the page, so it's sized to its
                // rows as measured (they change with Dynamic Type and long names).
                .frame(height: periodExpenses.reduce(0) { $0 + (rowHeights[$1.persistentModelID] ?? 64) })
                .background(Color.tulaCardSurface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    // MARK: - Delete

    private func deleteExpense(_ expense: Expense) {
        Haptics.warning()
        withAnimation(.easeInOut(duration: 0.3)) {
            context.delete(expense)
            context.safeSave()
        }
    }
}


