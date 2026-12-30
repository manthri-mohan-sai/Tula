import SwiftData
import SwiftUI

// MARK: - Navigation

/// Destinations reachable from the Home screen via path-based navigation.
/// Using a single value-based destination (instead of multiple
/// `.navigationDestination(isPresented:)` bool modifiers) avoids a SwiftUI
/// bug where stacked boolean destinations cause the push transition to hang.
enum HomeDestination: Hashable {
    case reviewQueue
    case allExpenses(filter: ExpenseFilter?, searchFocused: Bool)
    case deliveries
}

/// Data needed to present the "Log recurring expense" sheet.
/// All display properties are eagerly captured at creation time so
/// SwiftData's lazy relationship faulting cannot produce stale/nil
/// values on the sheet's first render.
struct LogConfirmationItem: Identifiable {
    let id = UUID()
    let rule: RecurringRule
    let date: Date
    // Eagerly captured display data — avoids lazy-load misses
    let ruleName: String
    let iconName: String
    let iconColor: Color
    let cadenceLabel: String
    let amount: Double
    let isVariable: Bool
    let categoryName: String?
    let categoryIcon: String?
    let categoryColor: Color?
    let accountName: String?
    let accountIcon: String?
    let accountColor: Color?
    /// Predicted amount from SmartAmountPredictor (may differ from rule.amount).
    let predictionHint: String

    init(
        rule: RecurringRule,
        date: Date,
        prediction: SmartAmountPredictor.Prediction? = nil
    ) {
        self.rule = rule
        self.date = date
        self.ruleName = rule.name
        self.iconName = rule.category?.iconKey ?? "arrow.clockwise"
        self.iconColor = Color(hex: rule.category?.colorHex ?? "#D97706")
        self.cadenceLabel = rule.cadenceLabel
        self.amount = prediction?.amount ?? rule.amount
        self.isVariable = rule.isVariable
        self.categoryName = rule.category?.name
        self.categoryIcon = rule.category?.iconKey
        self.categoryColor = rule.category.map { Color(hex: $0.colorHex) }
        self.accountName = rule.account?.name
        self.accountIcon = rule.account?.iconKey
        self.accountColor = rule.account.map { Color(hex: $0.colorHex) }
        self.predictionHint = prediction?.hint(ruleAmount: rule.amount) ?? ""
    }
}

struct HomeView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var queriedAccounts: [Account]
    @Query(sort: \Category.sortOrder) private var queriedCategories: [Category]
    @Query private var allMerchantRules: [MerchantRule]
    @Query private var allItemRules: [ItemRule]
    @Query private var queriedRecurringRules: [RecurringRule]
    @Query(filter: #Predicate<Budget> { $0.isActive == true }) private
        var queriedBudgets: [Budget]
    private let privacy = PrivacySession.shared

    // Home never holds the expense table: every number and list comes from
    // `HomeSnapshot`, computed off the main thread from the spending index.
    // Event-driven work (tips, catch-up, alerts) fetches when it runs.
    private let index = SpendingIndex.shared
    @State private var homeCache: (version: Int, inputs: HomeSnapshot.Inputs, snapshot: HomeSnapshot)?
    /// The few expenses the Recent list shows, fetched by ID.
    @State private var recentRows: [Expense] = []

    // Privacy-filtered views of the store: what may be itemised on Home.
    // Private expenses appear only as the "Private" line until revealed;
    // the vault never appears here.
    private var allAccounts: [Account] { privacy.visibleAccounts(queriedAccounts) }
    private var allCategories: [Category] { privacy.visibleCategories(queriedCategories) }
    private var allRecurringRules: [RecurringRule] {
        privacy.privateRevealed
            ? queriedRecurringRules.filter { !privacy.scope.isVaultRule($0) }
            : queriedRecurringRules.filter { !privacy.scope.isPrivate($0) }
    }
    private var activeBudgets: [Budget] { queriedBudgets.filter { !privacy.scope.isPrivate($0) } }
    @PrimaryCurrency private var currencyCode
    @AppStorage("themePresetID") private var themePresetID: String = "saffron"
    @AppStorage("launchAnimationEnabled") private var launchAnimationEnabled:
        Bool = true

    @State private var editingExpense: Expense?
    @State private var showingVoiceOverlay = false
    @State private var expenseToDelete: Expense?
    @State private var emiConvertExpense: Expense?
    /// Replaced by an EMI; deleted once the form showing it has closed.
    @State private var emiReplacedExpense: Expense?
    @State private var showingSettings = false
    @State private var showingRecurring = false
    @State private var showingOverdueOnly = false
    @State private var logConfirmation: LogConfirmationItem?
    /// The recurring occurrence awaiting skip confirmation. One
    /// `item:`-driven dialog at the context-stack level replaces the
    /// previous per-card dialogs.
    @State private var pendingSkip: SkipTarget?
    @State private var navPath = NavigationPath()
    @State private var showingLendPaywall = false
    @State private var daySummary: DaySummaryTarget?
    @State private var toastMessage: String?
    @State private var toastToken: UUID = UUID()
    @State private var toastUndoAction: (() -> Void)?
    @State private var savePulse: Bool = false
    /// Number of in-flight Foundation Models enrichment calls. When > 0,
    /// the home view shows a subtle "Smart parsing..." pill so the user
    /// sees that on-device AI is doing work. Decrements on completion.
    /// Counter (not bool) handles concurrent multi-entry parses correctly.
    @State private var smartParseInFlight: Int = 0
    @State private var heroTapPulse: Bool = false
    /// `yyyy-MM-dd` of the day a tip was closed; no tips for the rest of it.
    @AppStorage("insightsSnoozedDay") private var insightsSnoozedDay: String = ""
    @AppStorage("dismissedInsightIDs") private var dismissedInsightIDsRaw:
        String = ""
    /// Upcoming cards closed with X, as `ruleID_dueEpoch` joined by commas.
    /// Saved so a dismissed occurrence stays gone after relaunch; the next
    /// occurrence has a new key and shows as usual. Pruned after a week.
    @AppStorage("dismissedUpcomingKeys") private var dismissedUpcomingRaw: String = ""
    private var dismissedUpcomingKeys: Set<String> {
        Set(dismissedUpcomingRaw.split(separator: ",").map(String.init))
    }
    @State private var recurringSuggestionToCreate: RecurringSuggestion?
    @State private var merchantRuleConfirmInsight: Insight?
    @State private var appeared = false
    @Query(sort: \Supplier.createdAt) private var deliverySuppliers: [Supplier]
    /// Content has scrolled under the header, so it gets a background.
    @State private var showingAPIKeyPrompt = false
    /// Explicit state-driven accent color for the glow. Updated via
    /// withAnimation so SwiftUI interpolates the RGB values smoothly.
    @State private var glowColor: Color = .tulaBrandFallback
    /// Brief brightness pulse during color transitions — glow "breathes"
    /// as it shifts, then settles.
    @State private var glowPulse: Bool = false
    /// Time-of-day color temperature — warm mornings, cool evenings.
    @State private var ambientTint: TimeAmbience.Tint = TimeAmbience.current()

    @State private var expandedStacks: Set<String> = []
    /// Natural (measured) heights of the context cards, keyed by
    /// `HomeContext.identifier`. Replaces UIKit text measurement: cards
    /// size themselves, and the stack reads back what they needed.
    @State private var contextCardHeights: [String: CGFloat] = [:]
    /// Measured heights of the Recent rows so the scroll-disabled `List`
    /// is exactly as tall as its content at any Dynamic Type size.
    @State private var recentRowHeights: [UUID: CGFloat] = [:]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// Caches for RecurringEngine results. `nextDueDate` and `overdueDates`
    /// loop through date sequences (up to 366 iterations per rule). As raw
    /// computed properties they ran on EVERY body evaluation, causing jank
    /// with many rules. These caches hold the engine output; cheap filtering
    /// (isPaused, isRuleFulfilled, dismissedKeys) still runs per-render.
    @State private var cachedNextDueDates: [UUID: Date] = [:]
    @State private var cachedOverdueDates: [UUID: [Date]] = [:]
    @State private var cachedPredictions:
        [UUID: SmartAmountPredictor.Prediction] = [:]

    /// What the user missed while away. Recomputed from stored data on every
    /// foreground rather than accumulated, so it can never drift.
    @State private var catchUpState: CatchUpState = .clear
    @State private var showingCatchUp = false
    /// Days the user explicitly closed as "nothing spent". Comma-joined
    /// `yyyy-MM-dd`, same shape as `dismissedInsightIDs`.
    @AppStorage("noSpendDaysRaw") private var noSpendDaysRaw: String = ""
    /// Timestamp of the newest unlogged day the user dismissed. Stored as a
    /// watermark rather than a flag so a *new* gap re-surfaces the card
    /// automatically.
    @AppStorage("catchUpDismissedThrough") private var catchUpDismissedThrough:
        Double = 0
    /// Floor set by dismissing the "older days" row.
    @AppStorage("catchUpHorizon") private var catchUpHorizon: Double = 0

    private var networkMonitor = NetworkMonitor.shared

    @AppStorage("lastUsedAccountID") private var lastUsedAccountID: String = ""
    @AppStorage("budgetAlertsEnabled") private var budgetAlertsEnabled: Bool =
        false
    @AppStorage("smartParsingEnabled") private var smartParsingEnabled: Bool =
        true
    @AppStorage("lastAPIKeyPromptDate") private var lastAPIKeyPromptDate:
        Double = 0

    /// A recurring occurrence the user asked to skip; drives the single
    /// skip confirmation dialog.
    struct SkipTarget: Identifiable {
        let rule: RecurringRule
        let date: Date
        var id: String { "\(rule.id.uuidString)-\(Int(date.timeIntervalSince1970))" }
    }

    // MARK: - Derived

    private var homeInputs: HomeSnapshot.Inputs {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let month = cal.dateInterval(of: .month, for: .now) ?? DateInterval(start: today, duration: 0)
        var comparable: DateInterval?
        // Last month up to the same day-of-month, so the comparison is
        // like-for-like rather than a partial month vs a full one.
        if let lastStart = cal.date(byAdding: .month, value: -1, to: month.start),
           let point = cal.date(byAdding: .day, value: cal.component(.day, from: .now), to: lastStart) {
            comparable = DateInterval(start: lastStart, end: max(lastStart, min(point, month.start)))
        }
        return HomeSnapshot.Inputs(
            today: today,
            month: month,
            lastMonthComparable: comparable,
            revealed: privacy.privateRevealed,
            noSpendDays: noSpendDays
        )
    }

    private struct HomeKey: Hashable {
        var version: Int
        var built: Int
        var inputs: HomeSnapshot.Inputs
    }

    private var homeKey: HomeKey {
        HomeKey(version: index.version, built: index.builtVersion, inputs: homeInputs)
    }

    /// Numbers for exactly this data, or nil while they're computed. Never
    /// an older snapshot: old totals would be wrong totals.
    private var home: HomeSnapshot? {
        guard let homeCache, homeCache.version == index.version,
              homeCache.inputs == homeInputs else { return nil }
        return homeCache.snapshot
    }

    /// The last snapshot for these same inputs: after a save it's one
    /// change behind for the few milliseconds until the new one lands, and
    /// keeping it on screen lets the numbers animate instead of the whole
    /// hero dropping to placeholders and redrawing.
    private var previousHome: HomeSnapshot? {
        guard let homeCache, homeCache.inputs == homeInputs else { return nil }
        return homeCache.snapshot
    }

    private var shownHome: HomeSnapshot { home ?? previousHome ?? HomeSnapshot() }

    private func refreshHome() async {
        // `.task(id:)` restarts on every tab appearance; skip when current.
        guard home == nil else { return }
        let inputs = homeInputs
        guard let result = await SnapshotRunner.compute({ HomeSnapshot.make(records: $0, inputs: inputs) })
        else { return }
        homeCache = (result.version, inputs, result.snapshot)
    }

    private func refreshRecentRows(_ ids: [UUID]) {
        guard !ids.isEmpty else {
            recentRows = []
            return
        }
        let descriptor = FetchDescriptor<Expense>(predicate: #Predicate { ids.contains($0.id) })
        let fetched = (try? context.fetch(descriptor)) ?? []
        let order = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        recentRows = fetched.sorted { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) }
    }

    /// The whole table, for event-driven work only (tips, catch-up, budget
    /// alerts). Never call from a view body.
    private func fetchAllExpenses() -> [Expense] {
        let descriptor = FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Includes private spend (spec: private counts in monthly totals), but
    /// Home never itemises it: no "Private" row, so nothing draws the eye.
    private var totalThisMonth: Double { shownHome.totalThisMonth }

    private var totalToday: Double { shownHome.totalToday }

    /// Drift speed multiplier — heavy spending days feel energetic (faster
    /// glow drift), quiet days feel calmer (slower drift).
    private var driftSpeedMultiplier: Double {
        let dayOfMonth = max(
            1,
            Double(Calendar.current.component(.day, from: .now))
        )
        let avgPerDay = totalThisMonth / dayOfMonth
        return SpendingVelocity.driftMultiplier(
            todayTotal: totalToday,
            monthAvgPerDay: avgPerDay
        )
    }

    /// Accent color for the page gradient — top-spending category this month,
    /// falling back to brand color when there's no spending yet.
    private var pageAccentColor: Color {
        let hex = topCategoryHex
        return hex.isEmpty ? Color.tulaBrandFallback : Color(hex: hex)
    }

    /// Hex string of the top-spending category. Used as an animation value
    /// so SwiftUI can detect color changes and crossfade the glow smoothly.
    /// Filters out uncategorized expenses — they must not dominate the
    /// accent color, otherwise it always falls back to brand amber.
    private var topCategoryHex: String {
        guard let id = shownHome.topCategoryID else { return "" }
        return queriedCategories.first { $0.id == id }?.colorHex ?? ""
    }

    /// Persisted set of insight IDs the user has dismissed. Stored as a
    /// comma-separated string in @AppStorage so dismissals survive app
    /// restarts. Insight IDs are deterministic (same data → same IDs),
    /// so dismissed insights stay gone until the underlying data changes
    /// and the InsightEngine produces fresh IDs.
    private var dismissedInsightIDs: Set<String> {
        guard !dismissedInsightIDsRaw.isEmpty else { return [] }
        return Set(
            dismissedInsightIDsRaw.split(separator: ",").map(String.init)
        )
    }

    /// Closing a tip also quiets tips until tomorrow, so another one
    /// doesn't pop up in its place.
    private func dismissInsight(_ id: String) {
        var ids = dismissedInsightIDs
        ids.insert(id)
        dismissedInsightIDsRaw = ids.joined(separator: ",")
        insightsSnoozedDay = InsightPolicy.dayKey(for: .now)
    }

    /// Pattern tips wait for real history: the first expense at least
    /// `InsightPolicy.historyDays` ago.
    private var hasInsightHistory: Bool {
        guard let first = shownHome.firstVisibleDate else { return false }
        return InsightPolicy.hasHistory(firstExpense: first, now: .now)
    }

    /// Count of expenses missing a category — the Quick Log voice flow can
    /// land here when the parser can't infer the category. Surfaced as a
    /// banner above Recent so the user can triage in one tap.
    private var reviewCount: Int { shownHome.reviewCount }

    /// Upcoming recurring rules due in the next 7 days. Each row pairs a
    /// Pairs each non-paused, non-yet-handled recurring rule with its next
    /// due date. "Not yet handled" means: not already logged today (by the
    /// auto-detect rules below), not skipped, not auto-logged. The window
    /// is capped at 7 days from now.
    ///
    /// **Already-logged detection** is best-effort matching, not strict
    /// equality. A rule is considered fulfilled for today when an
    /// expense exists with same calendar day AND same category AND same
    /// account AND title/merchant contains the rule's name (case-insensitive).
    /// User manually logging "lunch at office canteen" with the canteen's
    /// food category fulfills the "Lunch" recurring rule even though the
    /// expense was manual. Conservative — any one mismatch (different
    /// category, different account, or rule name not in merchant string)
    /// leaves the rule visible so the user isn't accidentally dropped.
    ///
    /// Returns ALL matches in the window (no cap here); the consuming view
    /// applies its own grouping/cap (see `groupedUpcoming`).
    private var upcomingRecurring: [(rule: RecurringRule, date: Date)] {
        let calendar = Calendar.current
        let now = Date.now
        let today = calendar.startOfDay(for: now)
        // Today and tomorrow; daily items only on the day, or they'd be
        // "due tomorrow" on every launch.
        let tomorrow = calendar.date(byAdding: .day, value: 2, to: today) ?? now
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: today) ?? now

        return
            allRecurringRules
            // Zero-amount rules are skipped — prompting "₹0 · Did you
            // have this?" is noise, not a reminder.
            .filter { !$0.isPaused && $0.amount > 0 }
            .compactMap { rule -> (RecurringRule, Date)? in
                guard let next = cachedNextDueDates[rule.id],
                    next < (rule.isDaily ? endOfToday : tomorrow)
                else { return nil }
                if isRuleFulfilled(rule, forDueDate: next, calendar: calendar) {
                    return nil
                }
                let key = "\(rule.id)_\(Int(next.timeIntervalSince1970))"
                if dismissedUpcomingKeys.contains(key) { return nil }
                return (rule, next)
            }
            .sorted { $0.1 < $1.1 }
    }

    private func dismissUpcoming(_ key: String) {
        let weekAgo = Date.now.addingTimeInterval(-7 * 24 * 3600).timeIntervalSince1970
        let kept = dismissedUpcomingKeys.filter { existing in
            guard let epoch = existing.split(separator: "_").last.flatMap({ Double($0) }) else { return false }
            return epoch >= weekAgo
        }
        dismissedUpcomingRaw = (kept.union([key])).sorted().joined(separator: ",")
    }

    /// Overdue recurring items — past-due occurrences that were never
    /// logged or skipped. Only surfaces items for confirmation-required
    /// rules (auto-generate rules handle themselves). Capped at 5 to
    /// avoid flooding the home screen if a rule was ignored for weeks.
    private var overdueRecurring: [(rule: RecurringRule, date: Date)] {
        let calendar = Calendar.current
        let yesterday =
            calendar.date(
                byAdding: .day,
                value: -1,
                to: calendar.startOfDay(for: .now)
            ) ?? .now
        var result: [(RecurringRule, Date)] = []
        for rule in allRecurringRules
        where !rule.isPaused && rule.kind == .expense && rule.amount > 0 {
            let dates = cachedOverdueDates[rule.id] ?? []
            for date in dates {
                guard date >= yesterday else { continue }
                if !isRuleFulfilled(rule, forDueDate: date, calendar: calendar)
                {
                    result.append((rule, date))
                }
            }
        }
        return result.sorted { $0.1 < $1.1 }
    }

    /// Checks whether the user has already logged an expense that fulfills
    /// this recurring rule for the given due date. Match criteria (ALL must
    /// be true):
    /// - Same calendar day
    /// - Same category
    /// - Same account
    /// - Expense merchant/note contains the rule's name (case-insensitive)
    ///
    /// The last criterion is the soft heuristic — matches "Mess Breakfast"
    /// against rule named "Breakfast", or "Office Lunch" against "Lunch".
    /// Conservative: better to leave an item visible (annoying nudge) than
    /// hide a real upcoming (missed expense).
    private func isRuleFulfilled(
        _ rule: RecurringRule,
        forDueDate dueDate: Date,
        calendar: Calendar
    ) -> Bool {
        guard let dayInterval = calendar.dateInterval(of: .day, for: dueDate)
        else {
            return false
        }
        let ruleName = rule.name.lowercased()
        let ruleCategoryID = rule.category?.id
        let ruleAccountID = rule.account?.id

        return shownHome.nearRecords.contains { expense in
            // Same day
            guard expense.date >= dayInterval.start,
                expense.date < dayInterval.end
            else { return false }
            // Same category
            guard expense.categoryID == ruleCategoryID else { return false }
            // Same account
            guard expense.accountID == ruleAccountID else { return false }
            // Rule name appears in merchant or note
            let merchantMatch = (expense.merchant ?? "")
                .lowercased().contains(ruleName)
            let noteMatch = (expense.note ?? "")
                .lowercased().contains(ruleName)
            return merchantMatch || noteMatch
        }
    }

    /// Grouped upcoming items ready for the home screen.
    ///
    /// **Grouping logic** matches user intent:
    /// - Time-scheduled items (rule.hasSpecificTime == true) are sorted
    ///   by their actual time; only the NEAREST one is surfaced. The
    ///   others stay queued — they'll show up after the nearest is
    ///   logged/skipped (which removes it from `upcomingRecurring`).
    /// - General items (hasSpecificTime == false) all show, stacked
    ///   below the scheduled one. There's no inherent ordering — they're
    ///   sorted by their notion of "due date" but visually grouped.
    ///
    /// **Cap**: total at 3 rows so the home screen doesn't get crowded.
    /// One scheduled (the nearest), up to 2 general. If there are 5
    /// general all due today, we show 2 and note in the UI that there
    /// are more (via a "+N more" pill at the bottom).
    private var groupedUpcoming: GroupedUpcoming {
        let all = upcomingRecurring
        let scheduled = all.filter { $0.rule.hasSpecificTime }
        let general = all.filter { !$0.rule.hasSpecificTime }

        // Nearest scheduled = first after sort by date (the sort already
        // happened in upcomingRecurring).
        let nearestScheduled = scheduled.first

        // General items: take up to 2 for display, count rest as overflow.
        let visibleGeneral = Array(general.prefix(2))
        let overflowCount = max(0, general.count - visibleGeneral.count)

        return GroupedUpcoming(
            scheduled: nearestScheduled,
            general: visibleGeneral,
            overflowCount: overflowCount
        )
    }

    /// Display structure for the home upcoming section. One nearest
    /// time-scheduled item, plus a stack of general items, plus an
    /// optional overflow count for the "+N more" affordance.
    struct GroupedUpcoming {
        let scheduled: (rule: RecurringRule, date: Date)?
        let general: [(rule: RecurringRule, date: Date)]
        let overflowCount: Int

        /// True when there's nothing to render — saves the view layer
        /// from having to check three fields.
        var isEmpty: Bool {
            scheduled == nil && general.isEmpty
        }
    }

    /// Daily budget pace from the overall (non-category-scoped) monthly budget.
    /// Returns nil when no overall budget is set.
    private var dailyBudget: Double? {
        guard let overall = activeBudgets.first(where: { $0.category == nil }),
            overall.amount > 0
        else { return nil }
        let daysInMonth = Double(
            Calendar.current.range(of: .day, in: .month, for: .now)?.count ?? 30
        )
        return overall.amount / daysInMonth
    }

    /// Tips for the current data version. The engine scans every expense,
    /// so it runs once per data change (`.task(id:)` below), not on every
    /// Home render; a tip computed for older data is never shown.
    @State private var insightCache: (key: InsightsKey, insights: [Insight])?

    /// Everything the tips read besides expenses: budgets, recurring rules,
    /// accounts (card due dates) and no-spend days.
    private struct InsightsKey: Hashable {
        var version: Int
        var budgets: [String]
        var rules: [String]
        var accounts: [String]
        var noSpendDays: Int
        var day: Date
    }

    private var insightsKey: InsightsKey {
        InsightsKey(
            version: SpendingIndex.shared.version,
            budgets: activeBudgets.map { "\($0.id)-\($0.amount)-\($0.period)" },
            rules: allRecurringRules.map { "\($0.id)-\($0.amount)-\($0.isPaused)" },
            accounts: allAccounts.map { "\($0.id)-\($0.isArchived)" },
            noSpendDays: noSpendDays.count,
            day: Calendar.current.startOfDay(for: .now)
        )
    }

    /// The cached tips, kept on screen while a newer set computes so a save
    /// doesn't make the tip vanish and pop back. Tips from an earlier day
    /// are dropped: "today" wording would be wrong.
    private var insights: [Insight] {
        guard let insightCache, insightCache.key.day == insightsKey.day else { return [] }
        return insightCache.insights
    }

    /// Tips read about three months: enough for every pattern they look for
    /// (the 90-day average, month-over-month, three monthly repeats for a
    /// recurring suggestion) while costing the same after years of history.
    private static let insightHistoryDays = 100

    private func computeInsights() -> [Insight] {
        let since = Calendar.current.date(byAdding: .day, value: -Self.insightHistoryDays, to: .now) ?? .distantPast
        let recent = (try? context.fetch(FetchDescriptor<Expense>(
            predicate: #Predicate { $0.date >= since },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        ))) ?? []
        var all = InsightEngine.generate(
            expenses: privacy.visible(recent),
            accounts: allAccounts,
            currencyCode: currencyCode,
            recurringRules: allRecurringRules,
            dailyBudget: dailyBudget,
            noSpendDays: noSpendDays
        )

        // Merge budget pacing insights. Private spend counts in budgets.
        let budgetInsights = InsightEngine.budgetPacingInsights(
            budgets: activeBudgets,
            expenses: NotificationManager.expensesInBudgetWindows(activeBudgets, context: context),
            currencyCode: currencyCode
        )
        all.append(contentsOf: budgetInsights)

        // Home shows at most one tip on every plan, so no per-plan cap here.
        return all.sorted { $0.priority > $1.priority }
    }

    private var monthOverMonthChange: Double? {
        let lastTotal = shownHome.lastMonthComparableTotal
        guard lastTotal > 0 else { return nil }
        return (totalThisMonth - lastTotal) / lastTotal
    }

    /// Plain-language comparison with the same point last month, naming the
    /// category that drove most of the change ("₹7K more than this time in
    /// September, mostly Food"). Nil without last-month history.
    private var heroInsight: HeroInsight? {
        let lastTotal = shownHome.lastMonthComparableTotal
        guard lastTotal > 0, let window = homeCache?.inputs.lastMonthComparable else { return nil }
        return comparisonInsight(
            lastTotal: lastTotal,
            monthName: window.start.formatted(.dateTime.month(.wide))
        )
    }

    private func comparisonInsight(
        lastTotal: Double,
        monthName: String
    ) -> HeroInsight {
        let diff = totalThisMonth - lastTotal
        // Within 5% reads as "the same" — a ₹40 swing isn't news.
        guard abs(diff) >= lastTotal * 0.05 else {
            return HeroInsight(
                text: String(localized: "About the same as this time in \(monthName)"),
                symbol: "equal.circle.fill",
                tint: .secondary
            )
        }

        let isUp = diff > 0
        let amount = Currency.compact(abs(diff), code: currencyCode)

        // Category whose own change accounts for at least half of the total
        // change in the same direction — that's what "mostly" means.
        let now = shownHome.monthByCategory
        let before = shownHome.lastMonthByCategory
        let deltas = Set(now.keys).union(before.keys).map {
            ($0, (now[$0] ?? 0) - (before[$0] ?? 0))
        }
        let driverID = (isUp ? deltas.max { $0.1 < $1.1 } : deltas.min { $0.1 < $1.1 })
            .flatMap { abs($0.1) >= abs(diff) * 0.5 && ($0.1 > 0) == isUp ? $0.0 : nil }
        let driver = driverID.flatMap { id in allCategories.first { $0.id == id } }

        let text: String
        switch (isUp, driver) {
        case (true, let c?):
            text = String(localized: "\(amount) more than this time in \(monthName), mostly \(c.name)")
        case (true, nil):
            text = String(localized: "\(amount) more than this time in \(monthName)")
        case (false, let c?):
            text = String(localized: "\(amount) less than this time in \(monthName), mostly \(c.name)")
        case (false, nil):
            text = String(localized: "\(amount) less than this time in \(monthName)")
        }
        return HeroInsight(
            text: text,
            symbol: driver?.iconKey ?? (isUp ? "arrow.up.right" : "arrow.down.right"),
            tint: driver.map { Color(hex: $0.colorHex) } ?? .secondary
        )
    }

    /// Live rows for the snapshot's recent IDs. A row deleted a moment ago
    /// drops out before the next snapshot lands, so it's never touched.
    private var recentExpenses: [Expense] {
        recentRows.filter { !$0.isDeleted && $0.modelContext != nil }
    }

    /// Spend wave data: 7 trailing days ending today, oldest first. Today is
    /// always the last point — a quiet day shows as a bead on the baseline,
    /// so there is no gap to hide.
    private var last7DaysData: [(day: Date, total: Double)] {
        shownHome.last7Days.map { ($0.day, $0.total) }
    }

    private var defaultAccount: Account? {
        if !lastUsedAccountID.isEmpty,
            let uuid = UUID(uuidString: lastUsedAccountID),
            let match = allAccounts.first(where: {
                $0.id == uuid && !$0.isArchived
            })
        {
            return match
        }
        return allAccounts.first(where: { !$0.isArchived })
    }

    /// Top merchant names by frequency, passed to QuickLogBar for speech
    /// recognition vocabulary hints. Computing here avoids giving the bar
    /// a ModelContext dependency. Capped at 50 to leave room in the 100-
    /// phrase contextualStrings budget for accounts, categories, etc.
    private var frequentMerchantNames: [String] { shownHome.frequentMerchants }

    // MARK: - Body

    private var scrollBackground: some View {
        // Mostly-flat canvas with a *very* subtle warm tint at the very top that
        // fades into the background within the header — a whisper of depth, not
        // a wash.
        LinearGradient(
            colors: [
                Color.tulaBrandFallback.opacity(0.18),
                Color.tulaBrandFallback.opacity(0.06),
                Color.tulaBackground
            ],
            startPoint: .top,
            endPoint: UnitPoint(x: 0.5, y: 0.45)
        )
        .background(Color.tulaBackground)
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .onTapGesture { hideKeyboard() }
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            mainScrollView
        }
        // On the stack rather than the page so the toast sits just under the
        // status bar instead of below the navigation bar.
        .overlay(alignment: .top) {
            if let toast = toastMessage {
                Toast(
                    message: toast,
                    onUndo: toastUndoAction != nil ? { performUndo() } : nil
                )
                .padding(.top, Spacing.lg)
                .padding(.horizontal, Spacing.lg)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    private var mainScrollView: some View {
        mainScrollViewCore
            .onReceive(
                NotificationCenter.default.publisher(for: .tulaExpenseSaved)
            ) { _ in
                showToast("Expense saved")
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .tulaOpenReview)
            ) { _ in
                navPath.append(HomeDestination.reviewQueue)
            }
            .paywallSheet(isPresented: $showingLendPaywall, highlight: .plus)
            .onReceive(
                NotificationCenter.default.publisher(for: .tulaOpenDaySummary)
            ) { _ in
                if let day = DaySummaryRouter.consume() { daySummary = DaySummaryTarget(day: day) }
            }
            // A cold launch from the notification delivers the tap before
            // this view subscribes; the router holds it until now.
            .task {
                if let day = DaySummaryRouter.consume() { daySummary = DaySummaryTarget(day: day) }
            }
            .sheet(item: $daySummary) { target in
                DaySummaryView(day: target.day)
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .tulaOpenCatchUp)
            ) { _ in
                // Recompute first: the notification was composed when it was
                // scheduled, so the gap may already have been filled since.
                refreshCatchUpState()
                if catchUpState.unloggedCount > 0 {
                    showingCatchUp = true
                }
            }
            // No `.sensoryFeedback(trigger: editingExpense)` here: every
            // path that sets `editingExpense` already fires its own haptic,
            // and a value-triggered feedback also fired when the sheet
            // closed (nil), producing a double tap.
            .sheet(item: $editingExpense) { expense in
                AddExpenseView(existingExpense: expense)
            }
            .fullScreenCover(isPresented: $showingVoiceOverlay) {
                // The stack only hosts the keyboard toolbar (the amount pad's Done);
                // its bar stays hidden.
                NavigationStack {
                    VoiceInputOverlay(
                        accounts: allAccounts.filter { !$0.isArchived },
                        categories: allCategories.filter { !$0.isArchived },
                        merchantRules: allMerchantRules,
                        itemRules: allItemRules,
                        defaultAccount: defaultAccount,
                        currencyCode: currencyCode,
                        topMerchants: frequentMerchantNames,
                        onSave: { expense in
                            ExpenseWriter.commit(
                                built: [expense],
                                in: context,
                                budgets: Array(activeBudgets)
                            )
                            if let acct = expense.account {
                                lastUsedAccountID = acct.id.uuidString
                            }
                            Haptics.success()
                            triggerSavePulse()
                            showToast("Expense saved · Voice")
                        },
                        onEdit: { expense in
                            context.insert(expense)
                            context.safeSave()
                            // Slight delay so fullScreenCover dismisses before
                            // the edit sheet appears — avoids SwiftUI sheet
                            // conflicts.
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(0.3))
                                editingExpense = expense
                            }
                        },
                        onSaveMany: { expenses in
                            guard !expenses.isEmpty else { return }
                            ExpenseWriter.commit(
                                built: expenses,
                                in: context,
                                budgets: Array(activeBudgets)
                            )
                            if let last = expenses.last?.account {
                                lastUsedAccountID = last.id.uuidString
                            }
                            Haptics.success()
                            triggerSavePulse()
                            showToast("\(expenses.count) expenses saved · Voice")
                        },
                        onDismiss: {}
                    )
                    .toolbar(.hidden, for: .navigationBar)
                }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showingRecurring) {
                RecurringRulesView()
            }
            .sheet(item: $recurringSuggestionToCreate) { suggestion in
                RecurringRuleFormView(suggestion: suggestion)
            }
            .sheet(isPresented: $showingOverdueOnly) {
                RecurringRulesView(showOnlyOverdue: true)
            }
            .sheet(isPresented: $showingCatchUp) {
                CatchUpSheet(
                    state: catchUpState,
                    accounts: allAccounts,
                    categories: allCategories,
                    merchantRules: allMerchantRules,
                    itemRules: allItemRules,
                    defaultAccount: defaultAccount,
                    currencyCode: currencyCode,
                    onCommitDrafts: commitCatchUp,
                    onSetNoSpend: setNoSpend,
                    onConfirmRecurring: confirmCatchUpRecurring,
                    onDismissOlder: dismissOlderCatchUpDays
                )
            }
            .sheet(item: $emiConvertExpense, onDismiss: deleteEMIReplacedExpense) { expense in
                EMISetupSheet(
                    accounts: allAccounts.filter { !$0.isArchived },
                    categories: allCategories.filter { !$0.isArchived },
                    initialAmount: expense.amount,
                    initialDescription: expense.merchant ?? expense.note ?? "",
                    initialCategory: expense.category,
                    initialAccount: expense.account,
                    currencyCode: currencyCode
                ) {
                    // Replace the one-off expense with the installment plan.
                    emiReplacedExpense = expense
                }
            }
            .sheet(isPresented: $showingShareSheet) {
                if let image = shareableImage {
                    ShareSheet(items: [image])
                }
            }
            .sheet(item: $logConfirmation) { item in
                LogAmountSheetView(
                    item: item,
                    currencyCode: currencyCode,
                    onLog: { rule, date, paidOn, amount in
                        logUpcoming(
                            rule: rule,
                            date: date,
                            paidOn: paidOn,
                            customAmount: amount
                        )
                    },
                    onMarkPaid: { rule, date in
                        markAlreadyPaid(rule: rule, date: date)
                    }
                )
            }
            .alert(
                "Enhance with AI",
                isPresented: $showingAPIKeyPrompt
            ) {
                Button("Set Up Now") {
                    showingSettings = true
                }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text(
                    "Tula works without AI. To have categories suggested and receipts read, add a free Google Gemini key in Settings › AI › Your own AI key."
                )
            }
            .sheet(item: $merchantRuleConfirmInsight) { insight in
                MerchantRuleConfirmSheet(
                    insight: insight,
                    categories: allCategories,
                    accounts: allAccounts,
                    onConfirm: { applyMerchantAutoRule(insight) },
                    onDismiss: { merchantRuleConfirmInsight = nil }
                )
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
            .onChange(of: toastMessage) { _, newValue in
                if let message = newValue {
                    AccessibilityNotification.Announcement(message).post()
                }
            }
    }

    private var mainScrollViewCore: some View {
        ScrollView {
            scrollContent
        }
        .pausesDecorativeMotionWhileScrolling()
        .scrollsToTopOnReselect(.home)
        .background { scrollBackground }
        .scrollDismissesKeyboard(.immediately)
        .refreshable {
            refreshRecurringCaches()
            try? await Task.sleep(for: .seconds(0.6))
        }
        .onAppear {
            guard !appeared else { return }
            refreshRecurringCaches()
            let delay: Double = launchAnimationEnabled ? 2.0 : 0.3
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                withAnimation(AppAnimation.adaptive(AppAnimation.gentle)) {
                    appeared = true
                }
            }
            checkAPIKeyPrompt()
        }
        .onChange(of: allRecurringRules.count) { _, _ in
            refreshRecurringCaches(newRulesOnly: true)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refreshRecurringCaches()
                // Refresh ambient tint — warm mornings, cool evenings
                let newTint = TimeAmbience.current()
                withAnimation(.easeInOut(duration: 2.0)) {
                    ambientTint = newTint
                    glowColor = TimeAmbience.apply(newTint, to: pageAccentColor)
                }
            }
        }
        // The greeting at the top of the page is Home's title.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { homeToolbarContent }
        .task(id: homeKey) { await refreshHome() }
        .task(id: scenePhase) {
            if scenePhase == .active { RestoreCatchUp.shared.resumeIfNeeded(container: context.container) }
        }
        .task(id: home?.recentIDs) {
            // Nil while a new snapshot computes: keep the rows on screen.
            if let ids = home?.recentIDs { refreshRecentRows(ids) }
        }
        .task(id: insightsKey) {
            // Restarts on every tab appearance; only recompute on change.
            let key = insightsKey
            guard insightCache?.key != key else { return }
            // Let a save's animation finish first; a newer change cancels
            // this task and starts again.
            if insightCache != nil {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
            }
            insightCache = (key, computeInsights())
        }
        .navigationDestination(for: HomeDestination.self) { dest in
            destinationView(for: dest)
        }
    }

    /// Search on the left; today's deliveries (once one is set up) and
    /// settings together on the right. Real bar items, so the system draws
    /// their glass and opens the deliveries popover out of its button.
    /// Transfer and receipts live in Add and Settings; Hide numbers is a long
    /// press on the hero, a shake, or Settings › Privacy.
    @ToolbarContentBuilder
    private var homeToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                Haptics.tap()
                navPath.append(HomeDestination.allExpenses(filter: nil, searchFocused: true))
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
            }
            .tint(.primary)
            .accessibilityLabel("Search expenses")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !deliverySuppliers.isEmpty {
                // Pushed, not presented: a sheet would have to wait for the
                // popover's dismissal to finish.
                DeliveriesToolbarButton { navPath.append(HomeDestination.deliveries) }
            }
            Button {
                Haptics.tap()
                showingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .medium))
            }
            .tint(.primary)
            .accessibilityLabel("Settings")
        }
    }

    /// Showing amounts again asks for unlock while App lock is on.
    private func toggleHideNumbers() {
        Haptics.tap()
        HideNumbersToggle.toggle { WidgetRefresh.refresh(using: context) }
    }

    private var scrollContent: some View {
        VStack(alignment: .leading, spacing: Spacing.xxl) {
            HomeGreeting()
                .padding(.bottom, -Spacing.md)
            heroSection
                // Until this data's snapshot lands: no stale or zero totals.
                .redacted(reason: home == nil && previousHome == nil ? .placeholder : [])
                // Neutral drop shadow only — the category-colored glow was
                // mixing with the top background gradient.
                .shadow(color: .black.opacity(0.08), radius: 12, y: 6)
            if RestoreCatchUp.shared.state != .idle { RestoreCatchUpBar() }
            if !networkMonitor.isConnected {
                offlineBanner
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if catchUpState.unloggedCount > 0, !catchUpDismissed {
                CatchUpCard(
                    state: catchUpState,
                    streak: loggingStreakDays,
                    action: {
                        Haptics.tap()
                        showingCatchUp = true
                    },
                    onDismiss: dismissCatchUp
                )
                .modifier(EntranceReveal(appeared: appeared, delay: 0.04))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            quickLogSection
                .modifier(EntranceReveal(appeared: appeared, delay: 0.05))
            if index.isCurrent && index.records.isEmpty {
                firstExpensePrompt
                    .modifier(EntranceReveal(appeared: appeared, delay: 0.08))
            }
            if smartParseInFlight > 0 {
                smartParsingPill
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .top)
                                .combined(with: .opacity),
                            removal: .opacity
                        )
                    )
            }
            MonthlyReportHomeCard()
                .modifier(EntranceReveal(appeared: appeared, delay: 0.08))
            AwaitingReimbursementCard()
                .modifier(EntranceReveal(appeared: appeared, delay: 0.09))
            RenewalsHomeCard()
                .modifier(EntranceReveal(appeared: appeared, delay: 0.09))
            contextSections
                .modifier(EntranceReveal(appeared: appeared, delay: 0.10))
            recentSection
                .modifier(EntranceReveal(appeared: appeared, delay: 0.15))
        }
        .adaptiveContentWidth()
        .padding(.top, Spacing.xs)
        .padding(.bottom, Spacing.lg)
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: smartParseInFlight)
    }

    // MARK: - Smart parsing pill

    /// In-flight indicator for Foundation Models enrichment. Appears
    /// only when at least one FM parse is running, sits between the
    /// Quick Log row and the rest of the home view, fades out the
    /// moment all parses complete.
    ///
    /// **Why it's here.** Users submit "spent 350 on lunch with team",
    /// the rules parser doesn't categorize it, FM kicks in async. Without
    /// this pill, the user sees nothing happen for 200-500ms and then
    /// suddenly the category appears in the list. The pill makes it
    /// visible: "yes, on-device AI is working on this."
    @State private var showOfflineInfo = false

    private var offlineBanner: some View {
        VStack(spacing: Spacing.sm) {
            // The whole pill toggles the explanation, so the target is the
            // full capsule (≥ 44pt tall) rather than a 12pt glyph.
            Button {
                withAnimation(AppAnimation.adaptive(.snappy(duration: 0.25))) {
                    showOfflineInfo.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "wifi.slash")
                        .font(.tula(.caption, weight: .semibold))
                        .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                        .accessibilityHidden(true)
                    Text("Offline")
                        .font(.tula(.caption, weight: .semibold))
                    Image(systemName: "info.circle.fill")
                        .font(.tula(.footnote, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, Spacing.md)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(Color(.systemGray6))
                )
                .overlay(
                    Capsule().strokeBorder(
                        Color.secondary.opacity(0.2),
                        lineWidth: 0.5
                    )
                )
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Offline")
            .accessibilityHint(showOfflineInfo ? "Hides details" : "Shows what works offline")

            if showOfflineInfo {
                Text(
                    "Reading entries needs internet. Typing and scanning still work offline."
                )
                .font(.tula(.caption2))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var smartParsingPill: some View {
        HStack(spacing: 8) {
            // The official SF Symbol for Apple Intelligence on iOS 26.
            // Falls back to `sparkles` if running on a pre-26 build —
            // shouldn't happen given our deployment target, but defensive.
            Image(systemName: SFSymbols.appleIntelligence)
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(Color.tulaBrandFallback)
                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                .accessibilityHidden(true)

            Text(
                smartParseInFlight == 1
                    ? "Reading your entry…"
                    : "Reading \(smartParseInFlight) entries…"
            )
            .font(.tula(.subheadline, weight: .medium))
            .foregroundStyle(.primary)

            Spacer()

            // Small spinner for the "something is computing" cue. A
            // pulsing icon alone reads as decorative; the ProgressView
            // confirms work is genuinely happening.
            ProgressView()
                .controlSize(.small)
                .tint(.secondary)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.xs + 2)
        .background(
            Capsule()
                .fill(Color.tulaBrandFallback.opacity(0.10))
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    Color.tulaBrandFallback.opacity(0.22),
                    lineWidth: 0.5
                )
        )
        .accessibilityLabel("Apple Intelligence is parsing your entry")
    }

    // MARK: - Navigation Destinations

    @ViewBuilder
    private func destinationView(for dest: HomeDestination) -> some View {
        switch dest {
        case .reviewQueue: ReviewQueueView()
        case .allExpenses(let filter, let searchFocused):
            AllExpensesView(
                presetFilter: filter,
                startSearchFocused: searchFocused
            )
        case .deliveries: DeliveriesView()
        }
    }

    // MARK: - Hero

    /// Hero card with full gradient and the prominent mark watermark
    /// to the right side. The 7-day spend wave lives at the bottom. Tappable
    /// to drill into Stats — pulses on tap as a visual handshake before
    /// the tab transition.
    private var heroSection: some View {
        // Computed once per render and shared by the guard, the chart and
        // the accessibility value (previously evaluated three times).
        let week = last7DaysData
        let hasWeekData = !week.allSatisfy { $0.total == 0 }

        return Button(action: tapHero) {
            ZStack(alignment: .topTrailing) {
                TulaMark(style: .mono(Color.tulaBrandFallback.opacity(0.10)))
                    .frame(height: 110)
                    .offset(x: 24, y: -18)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 0) {
                    // Three bands: label + amount, the comparison lines, then
                    // the week's wave with room to breathe.
                    VStack(alignment: .leading, spacing: 0) {
                        // The greeting above carries today's date; the month is implied.
                        HStack(spacing: 0) {
                            Text("Spent this month")
                                .font(.tula(.caption, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if loggingStreakDays >= 2 {
                                streakPill
                            }
                            if let change = monthOverMonthChange {
                                deltaBadge(change)
                            }
                        }

                        VStack(alignment: .leading, spacing: 0) {
                            HeroAmountText(
                                amount: totalThisMonth,
                                currencyCode: currencyCode,
                                size: 36
                            )
                            .scaleEffect(savePulse && !reduceMotion ? 1.04 : 1.0)
                            .animation(reduceMotion ? nil : AppAnimation.bouncy, value: savePulse)
                        }
                    }

                    if heroInsight != nil || totalToday > 0 {
                        VStack(alignment: .leading, spacing: 5) {
                            if let insight = heroInsight {
                                heroInsightLine(insight)
                            }
                            if totalToday > 0 {
                                todayInline
                            }
                        }
                        .padding(.top, 2)
                    }

                    if hasWeekData {
                        TulaSpendWave(days: week, tint: Color.tulaBrandFallback)
                            .padding(.top, Spacing.lg + 2)
                            // The hero's accessibility value already narrates
                            // the 7-day total and peak.
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, Spacing.lg)
                .padding(.top, Spacing.md + 2)
                .padding(.bottom, Spacing.lg)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .compositingGroup()
            .tulaHeroSurface(cornerRadius: CornerRadius.large)
            .clipShape(
                RoundedRectangle(
                    cornerRadius: CornerRadius.large,
                    style: .continuous
                )
            )
            .scaleEffect(heroTapPulse && !reduceMotion ? 1.02 : 1.0)
            .animation(
                reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.6),
                value: heroTapPulse
            )
            .foregroundStyle(.primary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Spending this month")
            .accessibilityValue(heroAccessibilityValue(week: week, hasWeekData: hasWeekData))
            .accessibilityHint("Double tap to see this month's expenses")
        }
        .buttonStyle(.plain)
        .contextMenu {
            let hidden = PrivacyDisplay.shared.hideNumbers
            Button(action: toggleHideNumbers) {
                Label(hidden ? "Show amounts" : "Hide amounts", systemImage: hidden ? "eye" : "eye.slash")
            }
        }
        .accessibilityAction(named: PrivacyDisplay.shared.hideNumbers ? "Show amounts" : "Hide amounts", toggleHideNumbers)
    }

    /// Everything the sighted user reads on the hero, in one VoiceOver
    /// value: month, total, month-over-month comparison, today's line,
    /// logging streak and the 7-day wave summary.
    private func heroAccessibilityValue(
        week: [(day: Date, total: Double)],
        hasWeekData: Bool
    ) -> String {
        var parts: [String] = []
        parts.append(Date.now.formatted(.dateTime.month(.wide).year()))
        parts.append("spent \(Currency.format(totalThisMonth, code: currencyCode))")
        if let insight = heroInsight {
            parts.append(insight.text)
        } else if let change = monthOverMonthChange {
            let direction = change > 0 ? "up" : "down"
            parts.append("\(direction) \(formatDeltaPercent(change)) versus last month")
        }
        if totalToday > 0 {
            parts.append(
                "today \(Currency.format(totalToday, code: currencyCode)) across "
                    + String(inflecting: "^[\(shownHome.todayVisibleCount) transaction](inflect: true)")
            )
        }
        if loggingStreakDays >= 2 {
            parts.append("\(loggingStreakDays) day logging streak")
        }
        if hasWeekData {
            let total = week.reduce(0) { $0 + $1.total }
            let peak = week.max(by: { $0.total < $1.total })?.total ?? 0
            parts.append(
                "last 7 days \(Currency.format(total, code: currencyCode)), peak day \(Currency.format(peak, code: currencyCode))"
            )
        }
        return parts.joined(separator: ", ")
    }

    /// The hero's plain-language comparison with last month — gives the
    /// % badge its context ("₹7K more than this time in September, mostly
    /// Food"), led by the driving category's icon when there is one.
    private func heroInsightLine(_ insight: HeroInsight) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: insight.symbol)
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(insight.tint)
                .frame(width: 14)
            Text(insight.text)
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Compact logging-streak pill that sits beside the % badge.
    ///
    /// Counts days in a row the user closed the books, which is the habit the
    /// app depends on — deliberately not the under-budget streak, which
    /// measures spending level and so resets on a legitimately expensive day.
    /// Hidden below two days: a "1-day streak" is noise, not encouragement.
    private var streakPill: some View {
        HStack(spacing: 2) {
            Image(systemName: "flame.fill")
                .font(.tula(.caption2, weight: .bold))
            Text("\(loggingStreakDays)")
                .font(.tula(.caption, weight: .semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, 3)
        .background(Color.orange.opacity(0.14))
        .foregroundStyle(.orange)
        .clipShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(loggingStreakDays) day logging streak")
    }

    /// The hero's card face — a soft warm brand gradient over the card surface.
    /// This is where the app's "life" lives: one deliberate, premium, branded
    /// surface, while the page canvas stays calm and flat. Consistent (brand,
    /// not category) so it looks intentional on every screen.
    private func tapHero() {
        Haptics.tap()
        heroTapPulse = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.45))
            heroTapPulse = false
        }
        // Navigate to all expenses for this month
        let filter = ExpenseFilter(dateRange: .thisMonth)
        navPath.append(
            HomeDestination.allExpenses(filter: filter, searchFocused: false)
        )
    }

    private func deltaBadge(_ change: Double) -> some View {
        let isUp = change > 0
        let symbol = isUp ? "arrow.up.right" : "arrow.down.right"
        let color: Color = isUp ? .red : .green
        let label = formatDeltaPercent(change)
        return HStack(spacing: 3) {
            Image(systemName: symbol).font(.tula(.caption2, weight: .bold))
            Text(label).font(.tula(.caption, weight: .semibold))
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, 3)
        .background(color.opacity(0.12))
        .foregroundStyle(color)
        .clipShape(Capsule())
    }

    /// Inline "today" summary that sits below the month total: a small
    /// brand-tinted "Today" tag, the amount, and the transaction count as
    /// quiet secondary text.
    private var todayInline: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Today")
                .font(.tula(.caption2, weight: .bold))
                .textCase(.uppercase)
                .tracking(0.5)
                .foregroundStyle(Color.tulaBrandFallback)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.tulaBrandFallback.opacity(0.14)))

            Text(Currency.format(totalToday, code: currencyCode))
                .font(.tula(.subheadline, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .contentTransition(.numericText(value: totalToday))
                .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: totalToday)

            Text("· ^[\(shownHome.todayVisibleCount) transaction](inflect: true)")
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(.secondary)
                .contentTransition(
                    .numericText(value: Double(shownHome.todayVisibleCount))
                )
                .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: shownHome.todayVisibleCount)
        }
    }

    // MARK: - Quick Log

    private var quickLogSection: some View {
        QuickLogBar(
            accounts: allAccounts,
            categories: allCategories,
            merchantRules: allMerchantRules,
            itemRules: allItemRules,
            defaultAccount: defaultAccount,
            currencyCode: currencyCode,
            onSaveDrafts: { expenses in
                guard !expenses.isEmpty else { return }
                ExpenseWriter.commit(
                    built: expenses,
                    in: context,
                    budgets: Array(activeBudgets)
                )
                if let last = expenses.last?.account {
                    lastUsedAccountID = last.id.uuidString
                }
                Haptics.success()
                triggerSavePulse()
                showToast(
                    String(inflecting: "^[\(expenses.count) expense](inflect: true) saved")
                )
            },
            onSaveDebt: { phrase, account, rawInput in
                do {
                    let message = try DebtLedger.record(phrase, account: account,
                                                        rawInput: rawInput, in: context)
                    if let account { lastUsedAccountID = account.id.uuidString }
                    Haptics.success()
                    triggerSavePulse()
                    showToast(message)
                } catch DebtLedger.LedgerError.requiresPlus {
                    showingLendPaywall = true
                } catch {
                    Haptics.error()
                    showToast(error.localizedDescription)
                }
            },
            isSmartParsing: smartParseInFlight > 0,
            onMicTap: { showingVoiceOverlay = true }
        )
    }

    /// Fires Foundation Models in the background to fill in categories
    /// the rule-based parser missed. No-op on unsupported devices, when
    /// the toggle is off, or when nothing needs enrichment. Updates
    /// happen silently — no toast, no spinner. The user just sees the
    /// category appear a beat later.
    private func enrichWithSmartParser(_ expenses: [Expense]) {
        guard smartParsingEnabled,
            SmartExpenseParser.isAvailable
        else { return }

        // Only enrich expenses where category is missing AND raw input
        // looks complex enough to benefit (rules already handled the
        // simple cases). "Complex enough" is a soft heuristic: more
        // than two whitespace-separated tokens, or longer than 18 chars.
        // For "ola 250" we skip — rules clearly saw it and decided.
        let candidates = expenses.filter { expense in
            expense.category == nil
                && (expense.rawInput?.count ?? 0) > 8
                && shouldAskLLM(expense.rawInput ?? "")
        }
        guard !candidates.isEmpty else { return }

        let usableCategories = allCategories.filter { !$0.isArchived }
        let categoryEntries = usableCategories.map {
            CategoryEntry(name: $0.name, iconKey: $0.iconKey)
        }

        // Capture the data we need from the SwiftData models on the
        // main actor BEFORE spawning the detached task. Reading model
        // properties from off-main can trigger SwiftData warnings;
        // pairing each id with its raw input lets us do the async
        // FM work cleanly and apply results back on main.
        let workItems: [(expense: Expense, rawInput: String)] =
            candidates
            .compactMap { exp in
                guard let input = exp.rawInput else { return nil }
                return (exp, input)
            }

        // Bump the in-flight counter so the "Smart parsing..." pill
        // appears. We bump by workItems.count up-front (one for each
        // expense being enriched) and decrement individually as each
        // FM call completes — so the pill shows during the entire
        // batch and disappears the moment the last one resolves.
        smartParseInFlight += workItems.count
        // Record the start time so each decrement can enforce a
        // minimum-visibility window. A bare FM call can complete in
        // 100-200ms, which is faster than the human eye reliably
        // registers — without this floor, the pill would flicker
        // and the user wouldn't know AI ran at all.
        let pillStartedAt = Date()
        let minPillVisible: TimeInterval = 1.2

        Task(priority: .userInitiated) { @MainActor in
            for item in workItems {
                let result = await SmartExpenseParser.parse(
                    item.rawInput,
                    categories: categoryEntries
                )

                if let result {
                    // Category: MerchantRuleResolver first (deterministic),
                    // then FM suggestion with fuzzy name resolution.
                    let enrichedCategory =
                        MerchantRuleResolver.category(
                            for: result.merchant ?? item.expense.merchant,
                            in: context
                        ) ?? resolveCategory(named: result.category)
                    if let enrichedCategory {
                        item.expense.category = enrichedCategory
                    }
                    // Improve merchant if rules left it nil and FM
                    // identified one (don't overwrite — rules might
                    // have caught the precise merchant the user typed).
                    if item.expense.merchant == nil,
                        let m = result.merchant,
                        !m.isEmpty
                    {
                        item.expense.merchant = m
                    }
                    context.safeSave()
                    WidgetRefresh.refresh(using: context)
                }

                // Enforce minimum pill visibility before decrementing.
                // If FM was fast, we wait out the remainder of the
                // visibility window; if it was slow, this is a no-op.
                let elapsed = Date().timeIntervalSince(pillStartedAt)
                let remaining = minPillVisible - elapsed
                if remaining > 0 {
                    try? await Task.sleep(for: .seconds(remaining))
                }

                // Always decrement, whether parse succeeded or
                // not — otherwise a failed parse would leave the
                // pill stuck visible forever.
                smartParseInFlight = max(0, smartParseInFlight - 1)
            }
        }
    }

    /// Soft heuristic for whether an input is "complex" enough to warrant
    /// LLM invocation. Avoids firing FM for inputs the rules clearly
    /// understood; saves battery and latency. Returns true when:
    /// - The text contains 3+ tokens, OR
    /// - It contains a verb-like word ("spent", "paid", "bought", etc.)
    private func shouldAskLLM(_ input: String) -> Bool {
        let lower = input.lowercased()
        let tokens =
            lower
            .split(whereSeparator: { $0.isWhitespace })
            .count
        if tokens >= 3 { return true }
        let verbs = [
            "spent", "paid", "bought", "got", "ate", "had",
            "ordered", "rode", "took", "drank", "purchased",
        ]
        return verbs.contains { lower.contains($0) }
    }

    /// Resolve a category name (e.g. from FM output) to one of the user's
    /// active categories. Two-pass: exact case-insensitive match first,
    /// then substring overlap so "Food" matches "Food & Drinks" and
    /// "Transport" matches "Travel & Transport". Mirrors the same logic
    /// in AddExpenseView.resolveCategory(named:).
    private func resolveCategory(named name: String?) -> Category? {
        guard let name, !name.isEmpty else { return nil }
        let target = name.lowercased().trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let active = allCategories.filter { !$0.isArchived }

        // Pass 1: exact case-insensitive match
        if let exact = active.first(where: { $0.name.lowercased() == target }) {
            return exact
        }
        // Pass 2: substring overlap — "Food" ↔ "Food & Drinks"
        let overlaps =
            active
            .filter { cat in
                let catLower = cat.name.lowercased()
                return target.contains(catLower) || catLower.contains(target)
            }
            .sorted { $0.name.count < $1.name.count }
        return overlaps.first
    }

    /// Evaluates whether any budget crossed a notification threshold after
    /// the most recent save. Cheap — just walks budgets + summed expenses
    /// and posts a notification per crossing. No-op when the user has
    /// disabled budget alerts.
    private func evaluateBudgetAlerts() {
        guard budgetAlertsEnabled else { return }
        let budgetFetch = FetchDescriptor<Budget>(
            predicate: #Predicate<Budget> { $0.isActive == true }
        )
        let budgets = (try? context.fetch(budgetFetch)) ?? []
        NotificationManager.evaluateBudgetThresholds(
            budgets: budgets,
            expenses: NotificationManager.expensesInBudgetWindows(budgets, context: context)
        )
    }

    /// Shows a once-per-day prompt when Gemini is selected but API key
    /// isn't configured. Skipped if Apple FM is available (the user has
    /// a working on-device alternative) or if the user has explicitly
    /// disabled smart parsing (they don't want AI — respect that).
    private func checkAPIKeyPrompt() {
        // Skip if the user explicitly turned off smart parsing — they
        // don't want AI features, so nagging about an API key is wrong.
        guard smartParsingEnabled else { return }

        // Own keys are a Plus feature, and Pro has Tula AI — only nudge
        // Plus users who could use a key but haven't added one.
        let plans = EntitlementsStore.shared
        guard plans.access(.byok).isGranted, !plans.access(.tulaAi).isGranted else { return }

        // Skip if Apple FM is available — user has on-device AI.
        if AIProvider.appleFM.isReady { return }

        // Only prompt when Gemini is the selected provider.
        let provider = AIProviderStorage.selected
        guard provider == .gemini else { return }

        // Skip if already configured.
        guard !provider.isReady else { return }

        // Throttle to once per day.
        let lastPrompt = Date(timeIntervalSince1970: lastAPIKeyPromptDate)
        guard !Calendar.current.isDateInToday(lastPrompt) else { return }

        // Show after a short delay so the home screen settles first.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            lastAPIKeyPromptDate = Date.now.timeIntervalSince1970
            showingAPIKeyPrompt = true
        }
    }

    private func triggerSavePulse() {
        savePulse = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.25))
            savePulse = false
        }
    }

    private func showToast(_ message: String, undoAction: (() -> Void)? = nil) {
        let token = UUID()
        toastToken = token
        toastUndoAction = undoAction
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { toastMessage = message }
        // Toasts with an Undo stay longer; VoiceOver users get longer still
        // so the announcement and the action are both reachable.
        let base: Double = undoAction != nil ? 4.0 : 2.2
        let duration = UIAccessibility.isVoiceOverRunning ? base * 2 : base
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            guard toastToken == token else { return }
            withAnimation(AppAnimation.adaptive(AppAnimation.gentle)) {
                toastMessage = nil
                toastUndoAction = nil
            }
        }
    }

    private func performUndo() {
        toastUndoAction?()
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
            toastMessage = nil
            toastUndoAction = nil
        }
    }

    // MARK: - Context Row
    //
    // Single, compact row that surfaces whatever needs attention right
    // now — review queue, an imminent recurring bill, or the top
    // insight. Only one shows at a time (highest priority wins) so the
    // home screen doesn't pile three different banners on top of each
    // other competing for the eye.

    /// Possible attention items in priority order. Reviews come first
    /// because they're an explicit user task. Imminent recurring bills
    /// next — they need acknowledgement before they fire. Insights last,
    /// since they're nice-to-have observations.
    private enum HomeContext {
        case review(count: Int)
        case upcoming(rule: RecurringRule, date: Date)
        case overdue(rule: RecurringRule, date: Date)
        /// "+N more recurring due today" — compact summary line shown
        /// when the user has more than 2 general recurring items due,
        /// so we don't clutter the home with every one. Tap to expand
        /// (drills into the recurring rules sheet).
        case recurringOverflow(count: Int)
        case overdueOverflow(count: Int)
        case insight(Insight)

        /// Stable `ForEach` identity. Counts are deliberately *not* part of
        /// the id — a review/overflow card whose count changes must keep
        /// its identity so the stack animates the update rather than
        /// tearing the card down and rebuilding it.
        var identifier: String {
            switch self {
            case .review:
                return "review"
            case .upcoming(let rule, let date):
                return
                    "upcoming-\(rule.id.uuidString)-\(Int(date.timeIntervalSince1970))"
            case .overdue(let rule, let date):
                return
                    "overdue-\(rule.id.uuidString)-\(Int(date.timeIntervalSince1970))"
            case .recurringOverflow:
                return "overflow"
            case .overdueOverflow:
                return "overdue-overflow"
            case .insight(let insight):
                return "insight-\(insight.id)"
            }
        }

        var isOverdue: Bool {
            switch self {
            case .overdue, .overdueOverflow: return true
            default: return false
            }
        }
    }

    // MARK: - Context Card Stack (Notification Center style)
    //
    // Key design decisions:
    //
    // 1. ALL card types go through `contextRowBody` directly — no wrapper
    //    differences (SwipeableContextRow vs Button) that could cause
    //    different view-tree structures and break animation propagation.
    //
    // 2. Card positioning uses `CardSlideEffect` (a GeometryEffect with
    //    explicit `animatableData`) instead of `.offset(y:)`. This
    //    guarantees SwiftUI interpolates the y position during animation.
    //
    // 3. `withAnimation` in the tap handlers drives expand/collapse. The
    //    only `.animation(value:)` is keyed on measured heights, so it
    //    animates the post-expand re-measure and nothing else.
    //
    // 4. Cards size themselves. Each reports its natural height through
    //    `onGeometryChange` into `contextCardHeights`; the stack uses those
    //    to place cards when expanded and to size the collapsed peek. No
    //    UIKit text measurement, no `UIScreen.main`, no fixed 64pt clip —
    //    Dynamic Type and iPad content widths are handled by layout.

    /// Height assumed for a card until it reports its measured size.
    private var contextCardFallbackHeight: CGFloat { 64 }

    private func contextCardHeight(_ context: HomeContext) -> CGFloat {
        contextCardHeights[context.identifier] ?? contextCardFallbackHeight
    }

    @ViewBuilder
    private var contextSections: some View {
        let all = overdueContexts + upcomingContexts + otherContexts
        let isExpanded = expandedStacks.contains("contexts")
        let shouldStack = all.count > 1
        let gap: CGFloat = Spacing.md
        let peekGap: CGFloat = 14
        let stackSpring = AppAnimation.adaptive(
            .spring(response: 0.42, dampingFraction: 0.72)
        )

        let useCompact = shouldStack && !isExpanded
        let heights = all.map(contextCardHeight)
        let expandedTotal =
            heights.reduce(0, +) + CGFloat(max(all.count - 1, 0)) * gap
        // Collapsed: the top card at its natural height, plus the peeks of
        // up to two cards tucked behind it.
        let peekCount = shouldStack ? min(all.count, 3) - 1 : 0
        let collapsedHeight =
            (heights.first ?? contextCardFallbackHeight) + CGFloat(peekCount) * peekGap
        let cardShape = RoundedRectangle(
            cornerRadius: CornerRadius.medium,
            style: .continuous
        )

        if !all.isEmpty {
            VStack(spacing: 0) {
                if shouldStack && isExpanded {
                    collapseStackButton(animation: stackSpring)
                }

                // Card stack
                ZStack(alignment: .top) {
                    ForEach(
                        Array(all.enumerated()).reversed(),
                        id: \.element.identifier
                    ) { index, context in
                        let yExpanded =
                            heights.prefix(index).reduce(0, +) + CGFloat(index)
                            * gap
                        let yCollapsed = CGFloat(min(index, 2)) * peekGap
                        let isBehind = useCompact && index > 0

                        contextRow(for: context, compactMode: useCompact)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.height
                            } action: { height in
                                contextCardHeights[context.identifier] = height
                            }
                            // Cards peeking from behind are trimmed to the
                            // top card's height so a taller card behind
                            // never pokes out below the stack. The top card
                            // and every expanded card keep their natural size.
                            .frame(
                                height: isBehind ? heights[0] : nil,
                                alignment: .top
                            )
                            // A shorter card stretched to the top card's
                            // height needs a surface, or its peek is see-through.
                            .background(cardShape.fill(Color.tulaCardSurface))
                            .clipShape(cardShape)
                            .shadow(
                                color: Color(.label).opacity(
                                    isExpanded ? 0 : 0.06
                                ),
                                radius: 4,
                                y: 2
                            )
                            .modifier(
                                CardSlideEffect(
                                    yOffset: isExpanded ? yExpanded : yCollapsed
                                )
                            )
                            .scaleEffect(
                                isExpanded || reduceMotion
                                    ? 1.0
                                    : max(1.0 - CGFloat(index) * 0.025, 0.93),
                                anchor: .top
                            )
                            .opacity(
                                isExpanded ? 1.0 : (index <= 2 ? 1.0 : 0.0)
                            )
                            .zIndex(Double(all.count - index))
                            .allowsHitTesting(isExpanded || !shouldStack)
                            // While collapsed the stack is one "expand"
                            // control (below); the cards themselves are not
                            // individually reachable, so hide them from the
                            // accessibility tree too.
                            .accessibilityHidden(useCompact)
                    }
                }
                // Explicit height because the ZStack's children are
                // translated, not laid out, into their slots.
                .frame(
                    height: isExpanded ? expandedTotal : collapsedHeight,
                    alignment: .top
                )
                // Expanded cards show more text than compact ones, so their
                // heights are re-measured after expanding. Animate that
                // correction so cards settle instead of jumping.
                .animation(stackSpring, value: heights)
                .overlay(alignment: .topTrailing) {
                    if shouldStack && !isExpanded {
                        stackCountBadge(count: all.count, isOverdue: all[0].isOverdue)
                    }
                }
                .overlay {
                    if shouldStack && !isExpanded {
                        // A real Button (not a bare tap gesture on
                        // `Color.clear`) so VoiceOver and Switch Control
                        // can expand the stack.
                        Button {
                            Haptics.tap()
                            withAnimation(stackSpring) {
                                _ = expandedStacks.insert("contexts")
                            }
                        } label: {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Show ^[\(all.count) item](inflect: true)")
                        .accessibilityValue(contextTitle(for: all[0]))
                        .accessibilityHint("Expands the stack of reminders and insights")
                    }
                }
            }
            // One skip-confirmation dialog for every upcoming/overdue card,
            // driven by `pendingSkip`, instead of a dialog per card.
            .confirmationDialog(
                Text("Skip \(pendingSkip?.rule.name ?? "")?"),
                isPresented: Binding(
                    get: { pendingSkip != nil },
                    set: { if !$0 { pendingSkip = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingSkip
            ) { target in
                Button("Skip", role: .destructive) {
                    skipUpcoming(rule: target.rule, date: target.date)
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This occurrence will be marked as skipped.")
            }
        }
    }

    private func collapseStackButton(animation: Animation) -> some View {
        Button {
            withAnimation(animation) {
                _ = expandedStacks.remove("contexts")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.up")
                    .font(.tula(.caption2, weight: .bold))
                    .accessibilityHidden(true)
                Text("Show less")
                    .font(.tula(.caption, weight: .semibold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, 6)
            .background {
                Capsule()
                    .fill(.thinMaterial)
                    .background(
                        Capsule().fill(
                            Color(.systemBackground).opacity(0.4)
                        )
                    )
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                .primary.opacity(0.15),
                                lineWidth: 0.75
                            )
                    }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .buttonStyle(.plain)
        .padding(.bottom, Spacing.sm)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// Count badge on the collapsed stack. Decorative for VoiceOver — the
    /// expand button's label already says "Show N items".
    private func stackCountBadge(count: Int, isOverdue: Bool) -> some View {
        let fill: Color = isOverdue ? .red : Color.tulaBrandFallback
        return Text("\(count)")
            .font(.tula(.caption2, weight: .bold).monospacedDigit())
            // White clears 4.5:1 on system red; on the brand fill use the
            // theme-aware foreground (white in light, near-black in dark).
            .foregroundStyle(isOverdue ? Color.white : Color.onBrand)
            .frame(width: 22, height: 22, alignment: .center)
            .multilineTextAlignment(.center)
            .padding(.bottom, 1)
            .background(
                Circle()
                    .fill(fill)
                    .overlay(
                        Circle().strokeBorder(
                            Color.tulaCardSurface,
                            lineWidth: 1
                        )
                    )
                    .shadow(color: fill.opacity(0.2), radius: 2, y: 1)
            )
            .offset(x: 6, y: -6)
            .transition(.scale.combined(with: .opacity))
            .accessibilityHidden(true)
    }

    private var overdueContexts: [HomeContext] {
        let overdue = overdueRecurring
        var contexts: [HomeContext] = []
        for item in overdue.prefix(3) {
            contexts.append(.overdue(rule: item.rule, date: item.date))
        }
        if overdue.count > 3 {
            contexts.append(.overdueOverflow(count: overdue.count - 3))
        }
        return contexts
    }

    private var upcomingContexts: [HomeContext] {
        let grouped = groupedUpcoming
        var contexts: [HomeContext] = []
        if let scheduled = grouped.scheduled {
            contexts.append(
                .upcoming(rule: scheduled.rule, date: scheduled.date)
            )
        }
        for item in grouped.general {
            contexts.append(.upcoming(rule: item.rule, date: item.date))
        }
        if grouped.overflowCount > 0 {
            contexts.append(.recurringOverflow(count: grouped.overflowCount))
        }
        return contexts
    }

    private var otherContexts: [HomeContext] {
        var contexts: [HomeContext] = []
        if reviewCount > 0 {
            contexts.append(.review(count: reviewCount))
        }
        if insightsSnoozedDay != InsightPolicy.dayKey(for: .now),
           let topInsight = insights.first(where: {
               $0.isActionableOnHome
                   && !dismissedInsightIDs.contains($0.id)
                   && (!$0.needsHistory || hasInsightHistory)
           }) {
            contexts.append(.insight(topInsight))
        }
        return contexts
    }

    /// Renders the active context as a row. Pattern follows iOS Wallet/
    /// Health "callout" cells — icon disc on left, title + subtitle
    /// stacked.
    ///
    /// **Layout variants** by context type:
    /// - `.upcoming`: wrapped in `SwipeableContextRow` for native-feeling
    ///   swipe gestures — swipe right to log (brand amber), swipe left to
    ///   skip (secondary gray). Same pattern as iOS Mail / Reminders.
    ///   A long swipe past threshold fires the action immediately; a
    ///   short swipe just reveals the button under the moving card.
    ///   Tapping the row body still drills into the recurring sheet.
    /// - `.review` / `.insight`: a single tap target with chevron. No
    ///   swipe actions because there isn't a one-click resolution.
    @ViewBuilder
    private func contextRow(for context: HomeContext, compactMode: Bool = false)
        -> some View
    {
        switch context {
        case .upcoming(let rule, let date):
            SwipeableContextRow(
                leadingLabel: "Log",
                leadingIcon: "checkmark.circle.fill",
                leadingColor: Color.tulaBrandFallback,
                leadingAction: { confirmLog(rule: rule, date: date) },
                trailingLabel: "Skip",
                trailingIcon: "forward.fill",
                trailingColor: Color.secondary,
                trailingAction: { confirmSkip(rule: rule, date: date) },
                onTap: {
                    Haptics.tap()
                    confirmLog(rule: rule, date: date)
                }
            ) {
                contextRowBody(
                    for: context,
                    showHint: true,
                    compactMode: compactMode,
                    onDismiss: {
                        Haptics.tap()
                        let key =
                            "\(rule.id)_\(Int(date.timeIntervalSince1970))"
                        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
                            dismissUpcoming(key)
                        }
                    }
                )
            }
        case .overdue(let rule, let date):
            SwipeableContextRow(
                leadingLabel: "Log",
                leadingIcon: "checkmark.circle.fill",
                leadingColor: Color.tulaBrandFallback,
                leadingAction: { confirmLog(rule: rule, date: date) },
                trailingLabel: "Skip",
                trailingIcon: "forward.fill",
                trailingColor: Color.secondary,
                trailingAction: { confirmSkip(rule: rule, date: date) },
                onTap: {
                    Haptics.tap()
                    confirmLog(rule: rule, date: date)
                }
            ) {
                contextRowBody(
                    for: context,
                    showHint: true,
                    compactMode: compactMode
                )
            }
        case .insight(let insight):
            Button {
                Haptics.tap()
                handleContextTap(context)
            } label: {
                contextRowBody(
                    for: context,
                    showHint: false,
                    compactMode: compactMode,
                    onDismiss: {
                        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
                            dismissInsight(insight.id)
                        }
                        Haptics.tap()
                    }
                )
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            .accessibilityHint("Opens the related expenses")
        case .review, .recurringOverflow, .overdueOverflow:
            Button {
                Haptics.tap()
                handleContextTap(context)
            } label: {
                contextRowBody(
                    for: context,
                    showHint: false,
                    compactMode: compactMode
                )
            }
            .buttonStyle(.plain)
        }
    }

    /// Common visual content for any context row — icon + title + subtitle.
    /// `showHint` adds a faint "swipe" affordance on the trailing edge to
    /// hint that the row is swipeable (since swipe is non-discoverable by
    /// default). For non-swipeable contexts, shows a chevron instead.
    private func contextRowBody(
        for context: HomeContext,
        showHint: Bool,
        compactMode: Bool = false,
        onDismiss: (() -> Void)? = nil,
        onTap: (() -> Void)? = nil
    ) -> some View {
        let icon = contextIcon(for: context)
        let color = contextColor(for: context)
        let title = contextTitle(for: context)
        let detail = contextDetail(for: context)
        let isInsight: Bool
        if case .insight = context {
            isInsight = true
        } else {
            isInsight = false
        }
        let expandedInsight = isInsight && !compactMode

        return HStack(spacing: Spacing.md) {
            HStack(spacing: Spacing.md) {
                ZStack {
                    Circle()
                        .fill(color.opacity(0.15))
                        .frame(width: 38, height: 38)
                    Image(systemName: icon)
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(color)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(expandedInsight ? 2 : 1)
                    Text(detail)
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(expandedInsight ? 4 : 2)
                }
                .fixedSize(horizontal: false, vertical: expandedInsight)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard let onTap else { return }
                onTap()
            }
            .allowsHitTesting(onTap != nil)

            // Trailing affordances. Glyphs are `.secondary` (≥ 3:1 for UI
            // components; `.tertiary` was ~1.75:1) and hidden from VoiceOver
            // because the row's own traits/hints convey interactivity.
            if isInsight {
                // Insights: show chevron (tap affordance) + dismiss button
                // so the card clearly looks interactive, not just dismissable.
                Image(systemName: "chevron.right")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                if let onDismiss {
                    contextDismissButton(action: onDismiss)
                }
            } else if let onDismiss {
                contextDismissButton(action: onDismiss)
            } else if showHint {
                HStack(spacing: 1) {
                    Image(systemName: "chevron.left")
                    Image(systemName: "chevron.right")
                }
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            } else {
                Image(systemName: "chevron.right")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.md)
        .frame(minHeight: 64, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
    }

    /// 44pt dismiss control for context cards; the visible disc stays 28pt.
    private func contextDismissButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.secondary.opacity(0.1)))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                // Give the extra hit area back to layout so cards with an X
                // stay the same height as cards without one.
                .padding(-8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
    }

    /// Recomputes the cached RecurringEngine results. Called once on
    /// appear and again after actions that change rule state (log, skip,
    /// rule add/delete). Cheap filtering (paused, fulfilled, dismissed)
    /// still runs per-render via the computed properties above.
    private func deleteEMIReplacedExpense() {
        guard let expense = emiReplacedExpense else { return }
        emiReplacedExpense = nil
        context.delete(expense)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
    }

    /// `newRulesOnly` keeps what's known about the other rules: a prediction reads a rule's whole history.
    private func refreshRecurringCaches(newRulesOnly: Bool = false) {
        var nextDates: [UUID: Date] = [:]
        var overdueDates: [UUID: [Date]] = [:]
        var predictions: [UUID: SmartAmountPredictor.Prediction] = [:]
        for rule in allRecurringRules where !rule.isPaused {
            if newRulesOnly, let next = cachedNextDueDates[rule.id] {
                nextDates[rule.id] = next
                overdueDates[rule.id] = cachedOverdueDates[rule.id]
                predictions[rule.id] = cachedPredictions[rule.id]
                continue
            }
            if let next = RecurringEngine.nextDueDate(for: rule) {
                nextDates[rule.id] = next
                predictions[rule.id] = SmartAmountPredictor.predict(
                    for: rule,
                    on: next
                )
            }
            if rule.kind == .expense {
                overdueDates[rule.id] = RecurringEngine.overdueDates(for: rule)
            }
        }
        cachedNextDueDates = nextDates
        cachedOverdueDates = overdueDates
        cachedPredictions = predictions
        // Pass the dictionary directly rather than reading `cachedOverdueDates`
        // back: catch-up detection depends on it, and relying on a @State
        // write being visible to a read in the same call is a bug waiting to
        // happen.
        refreshCatchUpState(overdueDates: overdueDates)
    }

    // MARK: - Catch-up

    private var noSpendDays: Set<String> {
        NoSpendDayStore(raw: noSpendDaysRaw).keys
    }

    /// Consecutive days the user closed the books. Distinct from the
    /// under-budget insight, which measures spending level rather than habit.
    private var loggingStreakDays: Int {
        shownHome.loggingStreak
    }

    private var catchUpDismissed: Bool {
        guard let newest = catchUpState.newestUnloggedDate else { return false }
        return catchUpDismissedThrough >= newest.timeIntervalSince1970
    }

    /// Recomputes catch-up state from stored data.
    ///
    /// `extra` carries expenses just written in this run loop: `@Query`
    /// results do not refresh until the next view update, so a commit would
    /// otherwise still see the gap it just filled. Day-keyed aggregation makes
    /// any overlap harmless.
    private func refreshCatchUpState(
        overdueDates: [UUID: [Date]]? = nil,
        extra: [Expense] = []
    ) {
        let horizon = catchUpHorizon > 0
            ? Date(timeIntervalSince1970: catchUpHorizon) : nil
        // The index already holds every date and amount; fetching them all again stalls the screen.
        let index = SpendingIndex.shared
        let saved = index.isCurrent
            ? index.records.map { CatchUpDetector.Entry(date: $0.date, amount: $0.paid, createdAt: $0.createdAt) }
            : fetchAllExpenses().map { CatchUpDetector.Entry($0) }
        catchUpState = CatchUpDetector.state(
            entries: saved + extra.map { CatchUpDetector.Entry($0) },
            noSpendDays: noSpendDays,
            recurringRules: allRecurringRules,
            overdueDates: overdueDates ?? cachedOverdueDates,
            expectedAmount: { rule, date in
                SmartAmountPredictor.predict(for: rule, on: date).amount
            },
            notBefore: horizon
        )
    }

    private func dismissCatchUp() {
        guard let newest = catchUpState.newestUnloggedDate else { return }
        withAnimation(AppAnimation.snappy) {
            catchUpDismissedThrough = newest.timeIntervalSince1970
        }
    }

    /// Moves the detection floor past the truncated days instead of writing
    /// no-spend markers for them — the user is saying "stop counting these",
    /// not "I spent nothing on them".
    private func dismissOlderCatchUpDays() {
        guard let oldestShown = catchUpState.days.first?.date else { return }
        catchUpHorizon = oldestShown.timeIntervalSince1970
        refreshCatchUpState()
    }

    private func setNoSpend(_ date: Date, _ marked: Bool) {
        var store = NoSpendDayStore(raw: noSpendDaysRaw)
        store.set(marked, for: date)
        store.prune()
        noSpendDaysRaw = store.rawValue
        refreshCatchUpState()
    }

    /// Persists a backfill batch and reports the outcome in terms of the
    /// streak it restored — the reason the flow is worth finishing.
    private func commitCatchUp(_ drafts: [ExpenseDraft]) {
        let streakBefore = loggingStreakDays
        let created = ExpenseWriter.commit(
            drafts,
            source: .manual,
            in: context,
            options: .backfill,
            budgets: Array(activeBudgets)
        )
        guard !created.isEmpty else { return }

        if let account = created.last?.account {
            lastUsedAccountID = account.id.uuidString
        }
        Haptics.success()
        triggerSavePulse()
        refreshCatchUpState(extra: created)

        // Budget alerts were suppressed for the batch so a closed period
        // cannot fire a retroactive "over budget" push. Re-evaluate once, in
        // case a backfilled date landed inside the current window.
        evaluateBudgetAlerts()

        let streakAfter = LoggingStreak.current(
            expenses: fetchAllExpenses() + created,
            noSpendDays: noSpendDays
        )
        let undoTargets = created
        let message = (streakAfter > streakBefore && streakAfter >= 3)
            ? "\(streakAfter)-day streak restored"
            : (created.count == 1 ? "1 expense added" : "\(created.count) expenses added")
        showToast(message) {
            ExpenseWriter.revert(undoTargets, in: context)
            refreshCatchUpState()
            Haptics.warning()
        }
    }

    /// Materialises overdue recurring occurrences in one batch.
    private func confirmCatchUpRecurring(_ occurrences: [PendingOccurrence]) {
        guard !occurrences.isEmpty else { return }
        let rulesByID = Dictionary(
            allRecurringRules.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var logged = 0
        for occurrence in occurrences {
            guard let rule = rulesByID[occurrence.ruleID] else { continue }
            // Log the amount the user saw (and possibly edited) in the
            // sheet, not the rule's configured amount.
            RecurringEngine.createTransaction(
                rule: rule,
                date: occurrence.dueDate,
                in: context,
                customAmount: occurrence.expectedAmount,
                manual: true
            )
            // `lastGeneratedDate` means "last handled". Not advancing it here
            // would let `generateMissing` recreate this occurrence on the next
            // launch, silently duplicating the expense.
            if rule.lastGeneratedDate == nil
                || rule.lastGeneratedDate! < occurrence.dueDate
            {
                rule.lastGeneratedDate = occurrence.dueDate
            }
            if rule.isBill {
                rule.lastPaidDate = occurrence.dueDate
            }
            logged += 1
        }
        guard logged > 0 else { return }

        // createTransaction inserts without saving and fires no side effects —
        // one save and one widget refresh for the whole batch.
        context.safeSave()
        WidgetRefresh.refresh(using: context)
        NotificationPlanner.requestPlan()
        Haptics.success()
        refreshRecurringCaches()
        showToast(logged == 1 ? "1 payment logged" : "\(logged) payments logged")
    }

    // Sheet extracted to LogAmountSheetView (standalone struct below)

    private func confirmLog(rule: RecurringRule, date: Date) {
        // Compute prediction for the given date (not the cached next-due
        // prediction) so overdue items get the correct day-of-week amount.
        let prediction = SmartAmountPredictor.predict(for: rule, on: date)
        logConfirmation = LogConfirmationItem(
            rule: rule,
            date: date,
            prediction: prediction
        )
    }

    private func confirmSkip(rule: RecurringRule, date: Date) {
        pendingSkip = SkipTarget(rule: rule, date: date)
    }

    private func skipUpcoming(rule: RecurringRule, date: Date) {
        Haptics.tap()
        withAnimation(AppAnimation.snappy) {
            RecurringEngine.skipOccurrence(rule: rule, dueDate: date)
            if rule.isBill {
                rule.lastPaidDate = .now
            }
            context.safeSave()
            WidgetRefresh.refresh(using: context)
        }
        NotificationPlanner.requestPlan()
        refreshRecurringCaches()
        showToast("Skipped")
    }

    /// Mark a recurring occurrence as already paid without creating a
    /// duplicate expense. Advances the rule boundary past this date
    /// so the card disappears from the home screen.
    private func markAlreadyPaid(rule: RecurringRule, date: Date) {
        Haptics.success()
        withAnimation(AppAnimation.snappy) {
            RecurringEngine.skipOccurrence(rule: rule, dueDate: date)
            if rule.isBill {
                rule.lastPaidDate = .now
            }
            context.safeSave()
            WidgetRefresh.refresh(using: context)
        }
        NotificationPlanner.requestPlan()
        refreshRecurringCaches()
        showToast("Marked as paid")
    }

    /// Log a single upcoming/overdue occurrence from the home row.
    /// Uses the amount the user entered in the amount sheet. Cancels
    /// any pending notification for this date so the user isn't asked twice.
    private func logUpcoming(
        rule: RecurringRule,
        date: Date,
        paidOn: Date,
        customAmount: Double? = nil
    ) {
        Haptics.success()
        withAnimation(AppAnimation.snappy) {
            RecurringEngine.logOccurrence(rule: rule, due: date, paidOn: paidOn, in: context, customAmount: customAmount)
            context.safeSave()
            WidgetRefresh.refresh(using: context)
        }
        NotificationPlanner.requestPlan()
        refreshRecurringCaches()
        triggerSavePulse()
        let day = Calendar.current.isDateInToday(paidOn) ? "today" : paidOn.formatted(.dateTime.day().month(.abbreviated))
        showToast("Logged \(rule.name) for \(day)")
    }

    private func contextIcon(for context: HomeContext) -> String {
        switch context {
        case .review: return "tag.slash"
        case .upcoming(let rule, _):
            return rule.category?.iconKey ?? "arrow.clockwise.circle.fill"
        case .overdue(let rule, _):
            return rule.category?.iconKey ?? "exclamationmark.circle.fill"
        case .recurringOverflow: return "ellipsis.circle.fill"
        case .overdueOverflow: return "exclamationmark.circle.fill"
        case .insight(let i): return i.icon
        }
    }

    private func contextColor(for context: HomeContext) -> Color {
        switch context {
        case .review: return Color.tulaBrandFallback
        case .upcoming(let rule, _):
            return Color(hex: rule.category?.colorHex ?? "#D97706")
        case .overdue: return .red
        case .recurringOverflow: return .secondary
        case .overdueOverflow: return .red
        case .insight(let i): return i.color
        }
    }

    private func contextTitle(for context: HomeContext) -> String {
        switch context {
        case .review(let count):
            return String(inflecting: "^[\(count) expense](inflect: true) to review")
        case .upcoming(let rule, _):
            return rule.name
        case .overdue(let rule, _):
            return rule.name
        case .recurringOverflow(let count):
            return String(localized: "\(count) more recurring due")
        case .overdueOverflow(let count):
            return String(localized: "\(count) more overdue")
        case .insight(let i):
            return i.title
        }
    }

    private func contextDetail(for context: HomeContext) -> String {
        switch context {
        case .review:
            return "Tap to categorize"
        case .upcoming(let rule, let date):
            let dueLabel = upcomingRelativeLabel(for: date)
            if let prediction = cachedPredictions[rule.id] {
                let amountStr = Currency.format(
                    prediction.amount,
                    code: currencyCode
                )
                let isApprox =
                    prediction.basis != .ruleAmount
                    && abs(prediction.amount - rule.amount) >= 0.01
                let prefix = isApprox ? "~" : ""
                let hint = prediction.hint(ruleAmount: rule.amount)
                if hint.isEmpty {
                    return "\(dueLabel) · \(prefix)\(amountStr)"
                }
                return "\(dueLabel) · \(prefix)\(amountStr) · \(hint)"
            }
            return dueLabel
        case .overdue(let rule, let date):
            let dueLabel = overdueRelativeLabel(for: date, hasTime: rule.hasSpecificTime)
            // Compute prediction for the ACTUAL overdue date, not the
            // cached next-due-date prediction. The cache stores predictions
            // for the next occurrence (e.g. Wednesday), but the overdue
            // card needs the prediction for the missed date (e.g. Tuesday).
            // Day-of-week patterns differ — "Based on your Tuesdays" vs
            // "Based on your Wednesdays".
            let prediction = SmartAmountPredictor.predict(for: rule, on: date)
            let amountStr = Currency.format(
                prediction.amount,
                code: currencyCode
            )
            let isApprox =
                prediction.basis != .ruleAmount
                && abs(prediction.amount - rule.amount) >= 0.01
            let prefix = isApprox ? "~" : ""
            let hint = prediction.hint(ruleAmount: rule.amount)
            if hint.isEmpty {
                return "\(dueLabel) · \(prefix)\(amountStr)"
            }
            return "\(dueLabel) · \(prefix)\(amountStr) · \(hint)"
        case .recurringOverflow:
            return "Tap to see all"
        case .overdueOverflow:
            return "Tap to see all"
        case .insight(let i):
            return i.detail
        }
    }

    /// "Today", "Tomorrow", "in 3 days" — keeps the upcoming context row
    /// human-readable without exposing raw dates in the compact subtitle.
    private func upcomingRelativeLabel(for date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Due today" }
        if cal.isDateInTomorrow(date) { return "Due tomorrow" }
        let days = cal.dateComponents([.day], from: .now, to: date).day ?? 0
        if days <= 7 { return String(inflecting: "Due in ^[\(days) day](inflect: true)") }
        return "Due \(date.formatted(.dateTime.day().month(.abbreviated)))"
    }

    private func overdueRelativeLabel(for date: Date, hasTime: Bool) -> String {
        let cal = Calendar.current
        if cal.isDateInYesterday(date) { return "Overdue · yesterday" }
        if cal.isDateInToday(date) { return hasTime ? "Overdue · earlier today" : "Due today" }
        let days = cal.dateComponents([.day], from: date, to: .now).day ?? 0
        if days <= 7 { return String(inflecting: "Overdue · ^[\(days) day](inflect: true) ago") }
        return
            "Overdue · \(date.formatted(.dateTime.day().month(.abbreviated)))"
    }

    private func handleContextTap(_ context: HomeContext) {
        switch context {
        case .review:
            navPath.append(HomeDestination.reviewQueue)
        case .upcoming, .recurringOverflow, .overdue:
            showingRecurring = true
        case .overdueOverflow:
            showingOverdueOnly = true
        case .insight(let insight):
            switch insight.kind {
            case .recurringSuggestion:
                if let suggestion = insight.suggestion {
                    recurringSuggestionToCreate = suggestion
                }
            case .todayTotal, .biggestToday, .quietToday:
                let cal = Calendar.current
                let start = cal.startOfDay(for: .now)
                let end =
                    cal.date(
                        bySettingHour: 23,
                        minute: 59,
                        second: 59,
                        of: .now
                    ) ?? .now
                let filter = ExpenseFilter(
                    dateRange: .custom(start: start, end: end)
                )
                navPath.append(
                    HomeDestination.allExpenses(
                        filter: filter,
                        searchFocused: false
                    )
                )
            case .categoryAlert:
                var filter = ExpenseFilter(dateRange: .thisMonth)
                if let catID = insight.categoryID {
                    filter.categoryIDs = [catID]
                }
                navPath.append(
                    HomeDestination.allExpenses(
                        filter: filter,
                        searchFocused: false
                    )
                )
            case .monthPace, .bigSpender:
                let filter = ExpenseFilter(dateRange: .thisMonth)
                navPath.append(
                    HomeDestination.allExpenses(
                        filter: filter,
                        searchFocused: false
                    )
                )
            case .budgetPacing:
                var filter = ExpenseFilter(dateRange: .thisMonth)
                if let catID = insight.categoryID {
                    filter.categoryIDs = [catID]
                }
                navPath.append(
                    HomeDestination.allExpenses(
                        filter: filter,
                        searchFocused: false
                    )
                )
            case .youSaved:
                let filter = ExpenseFilter(dateRange: .thisMonth)
                navPath.append(
                    HomeDestination.allExpenses(
                        filter: filter,
                        searchFocused: false
                    )
                )
            case .anomaly:
                let cal = Calendar.current
                let start = cal.startOfDay(for: .now)
                let end =
                    cal.date(
                        bySettingHour: 23,
                        minute: 59,
                        second: 59,
                        of: .now
                    ) ?? .now
                let filter = ExpenseFilter(
                    dateRange: .custom(start: start, end: end)
                )
                navPath.append(
                    HomeDestination.allExpenses(
                        filter: filter,
                        searchFocused: false
                    )
                )
            case .merchantAutoRule:
                merchantRuleConfirmInsight = insight
            default:
                break
            }
        }
    }

    /// Applies the merchant auto-rule after user confirms in the sheet.
    private func applyMerchantAutoRule(_ insight: Insight) {
        let modelCtx = self.context
        guard let catID = insight.categoryID,
            let merchant = insight.merchantName,
            let category = allCategories.first(where: { $0.id == catID })
        else { return }
        let account = insight.accountID.flatMap { accID in
            allAccounts.first { $0.id == accID }
        }
        let rule = MerchantRule(
            pattern: merchant,
            category: category,
            account: account,
            isUserDefined: true
        )
        modelCtx.insert(rule)
        try? modelCtx.save()
        withAnimation(AppAnimation.snappy) {
            dismissInsight(insight.id)
        }
        Haptics.success()
        showToast("Rule created for \(merchant)") {
            modelCtx.delete(rule)
            try? modelCtx.save()
            Haptics.warning()
        }
    }

    // MARK: - Recent

    /// Recent expenses use a native `List` with `.scrollDisabled(true)` so we
    /// get real `.swipeActions` (same as AllExpensesView) while the list
    /// behaves as a static block inside the parent scroll view. Its height
    /// is the sum of the rows' *measured* heights, so there's no internal
    /// scroll area and nothing clips when rows grow with Dynamic Type.
    private var recentSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SectionHeader(title: "Recent") {
                if !recentExpenses.isEmpty {
                    SeeAllLink(sectionName: "recent expenses") {
                        navPath.append(
                            HomeDestination.allExpenses(
                                filter: nil,
                                searchFocused: false
                            )
                        )
                    }
                }
            }

            if !recentExpenses.isEmpty {
                recentList
            } else if home?.recentIDs.isEmpty == true {
                // Only once the snapshot says so: never "nothing yet" while
                // the numbers are still loading.
                emptyActivityState
            }
        }
    }

    /// Fallback until a row reports its measured height (first layout pass).
    @ScaledMetric(relativeTo: .body) private var estimatedRowHeight: CGFloat = 70

    private var recentListHeight: CGFloat {
        recentExpenses.reduce(0) { $0 + (recentRowHeights[$1.id] ?? estimatedRowHeight) }
    }

    private var recentList: some View {
        List {
            ForEach(Array(recentExpenses.enumerated()), id: \.element.id) {
                index,
                expense in
                Button {
                    Haptics.tap()
                    editingExpense = expense
                } label: {
                    ExpenseRow(expense: expense)
                        .padding(.horizontal, Spacing.lg)
                        // Old fixed 70pt row as a floor; grows with Dynamic Type.
                        .frame(minHeight: estimatedRowHeight)
                }
                .buttonStyle(PressableScaleStyle(scale: 0.97))
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    recentRowHeights[expense.id] = height
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                // Separator BELOW each row except the last. We must target
                // `edges: .bottom` explicitly — the default `.all` would
                // also hide the top edge of the last row, which is shared
                // with the bottom edge of the row before it, accidentally
                // erasing the line between them.
                .listRowSeparator(
                    index == recentExpenses.count - 1 ? .hidden : .visible,
                    edges: .bottom
                )
                .alignmentGuide(.listRowSeparatorLeading) { _ in 64 }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button {
                        expenseToDelete = expense
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .tint(.red)
                    .labelStyle(.iconOnly)

                    Button {
                        Haptics.impact()
                        editingExpense = expense
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .tint(.blue)
                    .labelStyle(.iconOnly)
                }
                .contextMenu {
                    expenseContextMenu(for: expense)
                } preview: {
                    ExpenseContextPreview(expense: expense)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        .frame(height: recentListHeight)
        .background(Color.tulaCardSurface)
        .clipShape(
            RoundedRectangle(
                cornerRadius: CornerRadius.medium,
                style: .continuous
            )
        )
        // Soft neutral elevation, matching the hero — cards float consistently.
        .shadow(color: .black.opacity(0.05), radius: 10, y: 4)
        // One delete dialog for the whole list, driven by `expenseToDelete`,
        // instead of one per row.
        .confirmationDialog(
            "Delete this expense?",
            isPresented: Binding(
                get: { expenseToDelete != nil },
                set: { if !$0 { expenseToDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: expenseToDelete
        ) { expense in
            Button("Delete", role: .destructive) {
                delete(expense)
                expenseToDelete = nil
            }
            Button("Cancel", role: .cancel) {
                expenseToDelete = nil
            }
        } message: { _ in
            Text("You can undo this from the confirmation for a few seconds.")
        }
    }

    @State private var shareableImage: UIImage?
    @State private var showingShareSheet = false

    @ViewBuilder
    private func expenseContextMenu(for expense: Expense) -> some View {
        Button {
            editingExpense = expense
        } label: {
            Label("Edit", systemImage: "pencil")
        }
        Button {
            duplicate(expense)
        } label: {
            Label("Duplicate", systemImage: "plus.square.on.square")
        }
        if let merchant = expense.merchant, !merchant.isEmpty {
            Button {
                logSimilar(to: expense)
            } label: {
                Label("Log Another \(merchant)", systemImage: "arrow.clockwise")
            }
        }
        Button {
            shareExpenseCard(expense)
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        PrivateExpenseMenuItems(expense: expense)
        if expense.recurringRule == nil {
            Button {
                Haptics.tap()
                emiConvertExpense = expense
            } label: {
                Label("Convert to EMI", systemImage: "calendar.badge.clock")
            }
        }
        Divider()
        Button(role: .destructive) {
            expenseToDelete = expense
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func shareExpenseCard(_ expense: Expense) {
        let renderer = ImageRenderer(
            content: SpendingCardView(
                expense: expense,
                currencyCode: currencyCode
            )
        )
        renderer.scale = displayScale
        if let image = renderer.uiImage {
            shareableImage = image
            showingShareSheet = true
        }
    }

    private func duplicate(_ expense: Expense) {
        let copy = Expense(
            amount: expense.amount,
            date: .now,
            merchant: expense.merchant,
            note: expense.note,
            source: .manual,
            category: expense.category,
            account: expense.account
        )
        context.insert(copy)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
        Haptics.success()
        showToast("Duplicated")
        triggerSavePulse()
    }

    private func logSimilar(to expense: Expense) {
        let template = Expense(
            amount: 0,
            date: .now,
            merchant: expense.merchant,
            note: nil,
            source: .manual,
            category: expense.category,
            account: expense.account
        )
        context.insert(template)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
        editingExpense = template
    }

    /// Value snapshot of an expense taken before deletion so the toast's
    /// Undo can rebuild it. Relationships (category, account, rule) are
    /// kept by reference — they outlive the expense; line items are
    /// cascade-deleted with it and so are copied by value.
    private struct ExpenseSnapshot {
        let amount: Double
        let date: Date
        let merchant: String?
        let note: String?
        let source: ExpenseSource
        let rawInput: String?
        let tax: Double?
        let discount: Double?
        let receiptImageData: Data?
        let createdAt: Date
        let category: Category?
        let account: Account?
        let recurringRule: RecurringRule?
        let items: [(name: String, price: Double?)]

        init(_ expense: Expense) {
            amount = expense.amount
            date = expense.date
            merchant = expense.merchant
            note = expense.note
            source = expense.source
            rawInput = expense.rawInput
            tax = expense.tax
            discount = expense.discount
            receiptImageData = expense.receiptImageData
            createdAt = expense.createdAt
            category = expense.category
            account = expense.account
            recurringRule = expense.recurringRule
            items = expense.items.map { ($0.name, $0.price) }
        }

        func restore(in context: ModelContext) {
            let expense = Expense(
                amount: amount,
                date: date,
                merchant: merchant,
                note: note,
                source: source,
                category: category,
                account: account
            )
            expense.rawInput = rawInput
            expense.tax = tax
            expense.discount = discount
            expense.setReceipt(receiptImageData)
            expense.createdAt = createdAt
            expense.recurringRule = recurringRule
            context.insert(expense)
            expense.items = items.map { LineItem(name: $0.name, price: $0.price) }
            context.safeSave()
        }
    }

    /// Deletes with Undo. Save/duplicate already offer Undo via the toast;
    /// delete — the one destructive action — previously did not.
    private func delete(_ expense: Expense) {
        Haptics.warning()
        let snapshot = ExpenseSnapshot(expense)
        let modelCtx = context
        context.delete(expense)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
        NotificationManager.refreshDailyReminder(using: context)
        showToast("Deleted") {
            snapshot.restore(in: modelCtx)
            WidgetRefresh.refresh(using: modelCtx)
            NotificationManager.refreshDailyReminder(using: modelCtx)
            Haptics.success()
        }
    }

    /// Contextual nudge for brand-new users. Points to the Quick Log bar
    /// with a hint example. Auto-disappears once the first expense is saved
    /// because `allExpenses.isEmpty` flips to false via @Query.
    private var firstExpensePrompt: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.up")
                .font(.tula(.caption, weight: .bold))
                .foregroundStyle(Color.tulaBrandFallback)
                .accessibilityHidden(true)
            Text("Type something like \"350 lunch\" above")
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.sm)
    }

    private var emptyActivityState: some View {
        VStack(spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(Color.tulaBrandFallback.opacity(0.10))
                    .frame(width: 56, height: 56)
                Image(systemName: "tray").font(.tula(.title2)).foregroundStyle(
                    Color.tulaBrandFallback
                )
            }
            .accessibilityHidden(true)
            VStack(spacing: Spacing.xs) {
                Text("Nothing logged yet").font(.tula(.subheadline, weight: .semibold))
                Text("Use the + button or Quick Log above")
                    .font(.tula(.caption)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xxl)
        .background(
            RoundedRectangle(
                cornerRadius: CornerRadius.medium,
                style: .continuous
            )
            .fill(Color.tulaCardSurface)
        )
    }
}

// MARK: - Swipeable Context Row

/// Custom swipe-to-act wrapper for the home upcoming context row.
///
/// **Why custom?** SwiftUI's `swipeActions(edge:)` only works inside a
/// `List`. The home view uses a `ScrollView` + `VStack` layout where
/// that modifier is silently ignored. This view provides equivalent
/// behavior outside of a List — drag the foreground content left or
/// right to reveal action backgrounds; release past the threshold to
/// fire the action.
///
/// **Behavior modeled on iOS Mail / Reminders:**
/// - Swipe RIGHT reveals the leading (primary positive) action.
/// - Swipe LEFT reveals the trailing (secondary / deferring) action.
/// - A *long* swipe past `commitThreshold` auto-fires the action.
/// - A *short* swipe (or release before the threshold) snaps back.
/// - Past the rubber-band threshold, drag resistance increases so the
///   user feels they're stretching against something — communicates the
///   commit boundary tactically.
/// - Haptic feedback fires once when the drag crosses the threshold,
///   giving a tactile "this will commit if released" cue.
///
/// **Accessibility:** the row is a button (double-tap = `onTap`) and both
/// swipe actions are exposed as named custom actions, so VoiceOver and
/// Switch Control users can Log/Skip without performing the drag.
/// One sentence of context for the hero total, plus the symbol and tint
/// that lead it.
private struct HeroInsight {
    let text: String
    let symbol: String
    let tint: Color
}

private struct SwipeableContextRow<Content: View>: View {
    let leadingLabel: String
    let leadingIcon: String
    let leadingColor: Color
    let leadingAction: () -> Void

    let trailingLabel: String
    let trailingIcon: String
    let trailingColor: Color
    let trailingAction: () -> Void

    let onTap: () -> Void

    @ViewBuilder let content: () -> Content

    @State private var offset: CGFloat = 0
    @State private var hapticArmed = true

    /// Drag distance required to commit the action on release. ~25% of a
    /// typical iPhone width — same feel as Apple Mail's swipe threshold.
    private let commitThreshold: CGFloat = 90
    /// Where rubber-band resistance kicks in. Set generously past the
    /// commit threshold so the user gets clear visual feedback that
    /// they've passed the trigger point.
    private let resistanceStart: CGFloat = 130

    var body: some View {
        content()
            .offset(x: offset)
            .background {
                // Action labels on each side. Only the side being
                // swiped toward is visible (opacity gated by offset sign).
                HStack(spacing: 0) {
                    actionBackground(
                        label: leadingLabel,
                        icon: leadingIcon,
                        color: leadingColor,
                        // Leading colour is the brand fill → theme-aware
                        // foreground; trailing is a neutral grey → white.
                        foreground: Color.onBrand,
                        alignment: .leading
                    )
                    .opacity(offset > 1 ? 1 : 0)

                    Spacer(minLength: 0)

                    actionBackground(
                        label: trailingLabel,
                        icon: trailingIcon,
                        color: trailingColor,
                        foreground: .white,
                        alignment: .trailing
                    )
                    .opacity(offset < -1 ? 1 : 0)
                }
                .accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
            .gesture(swipeGesture)
            .onTapGesture {
                onTap()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Double tap to log. Swipe up or down for more actions.")
            .accessibilityAction(named: Text(leadingLabel)) { leadingAction() }
            .accessibilityAction(named: Text(trailingLabel)) { trailingAction() }
    }

    private var swipeGesture: some Gesture {
        // minimumDistance: 12 prevents tap gesture from being eaten by
        // tiny drags. Anything below 12pt is treated as a tap.
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let raw = value.translation.width
                // Apply rubber-band past resistanceStart so the user
                // feels increasing pushback — Apple's standard pattern.
                if abs(raw) > resistanceStart {
                    let excess = abs(raw) - resistanceStart
                    let resisted = resistanceStart + excess * 0.3
                    offset = (raw < 0 ? -1 : 1) * resisted
                } else {
                    offset = raw
                }

                // Haptic feedback exactly once when crossing the commit
                // threshold. `hapticArmed` flips off after firing and
                // re-arms only when the user pulls back below threshold.
                let crossed = abs(raw) > commitThreshold
                if crossed && hapticArmed {
                    Haptics.impact()
                    hapticArmed = false
                } else if !crossed {
                    hapticArmed = true
                }
            }
            .onEnded { value in
                let raw = value.translation.width
                if raw > commitThreshold {
                    // Right-swipe past threshold — fire leading action.
                    withAnimation(.snappy(duration: 0.25)) { offset = 0 }
                    leadingAction()
                } else if raw < -commitThreshold {
                    // Left-swipe past threshold — fire trailing action.
                    withAnimation(.snappy(duration: 0.25)) { offset = 0 }
                    trailingAction()
                } else {
                    // Short swipe — snap back without firing.
                    withAnimation(.snappy(duration: 0.25)) { offset = 0 }
                }
                hapticArmed = true
            }
    }

    private func actionBackground(
        label: String,
        icon: String,
        color: Color,
        foreground: Color,
        alignment: Alignment
    ) -> some View {
        HStack(spacing: 8) {
            if alignment == .trailing { Spacer(minLength: 0) }

            Image(systemName: icon)
                .font(.tula(.title3, weight: .semibold))
                .foregroundStyle(foreground)
            Text(label)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(foreground)

            if alignment == .leading { Spacer(minLength: 0) }
        }
        .padding(.horizontal, Spacing.md + 4)
        // Width chosen so the background extends well past the commit
        // threshold — the user sees the colored region before they've
        // dragged enough to fire the action, so the affordance is clear.
        .frame(width: 130)
        .frame(maxHeight: .infinity, alignment: .center)
        .background(color)
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
    }
}

// MARK: - Log Amount Sheet

/// Standalone sheet for logging a recurring expense occurrence.
/// Uses a clean VStack layout inside a NavigationStack with system
/// grouped-style detail rows, a prominent hero amount area, and a
/// pinned bottom button — following Apple HIG patterns.
private struct LogAmountSheetView: View {
    let item: LogConfirmationItem
    let currencyCode: String
    /// Rule, the occurrence it covers, the day it was paid, amount.
    let onLog: (RecurringRule, Date, Date, Double) -> Void
    let onMarkPaid: (RecurringRule, Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var amountValue: Double
    @State private var paidOn: Date
    /// For a late payment: nil until the user says when it was paid.
    @State private var paidWhen: PaidWhen?
    private var asksWhen: Bool { RecurringEngine.asksPaidDate(for: item.rule, due: item.date) }
    /// Hero amount size, scaled with Dynamic Type relative to `.largeTitle`.
    @ScaledMetric(relativeTo: .largeTitle) private var heroFontSize: CGFloat = 42

    init(
        item: LogConfirmationItem,
        currencyCode: String,
        onLog: @escaping (RecurringRule, Date, Date, Double) -> Void,
        onMarkPaid: @escaping (RecurringRule, Date) -> Void
    ) {
        self.item = item
        self.currencyCode = currencyCode
        self.onLog = onLog
        self.onMarkPaid = onMarkPaid
        _amountValue = State(initialValue: item.amount)
        _paidOn = State(initialValue: RecurringEngine.defaultPaidDate(for: item.rule, due: item.date))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Scrollable content
                ScrollView {
                    VStack(spacing: 24) {
                        amountHero
                        detailSection
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.immediately)
                .scrollBounceBehavior(.basedOnSize)

                // Pinned bottom button
                logButton
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(item.ruleName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Amount hero

    private var amountHero: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(item.iconColor.opacity(0.12))
                    .frame(width: 52, height: 52)
                Image(systemName: item.iconName)
                    .font(.tula(.title3, weight: .semibold))
                    .foregroundStyle(item.iconColor)
            }

            FormattedAmountField(
                value: $amountValue,
                currencyCode: currencyCode,
                placeholder: Currency.format(0, code: currencyCode),
                font: .system(
                    size: AmountHeroSize.fontSize(for: amountValue, currencyCode: currencyCode, base: heroFontSize),
                    weight: .bold, design: .rounded
                ),
                alignment: .center
            )
            .frame(maxWidth: .infinity)
            .foregroundStyle(amountValue > 0 ? .primary : .quaternary)

            if !item.predictionHint.isEmpty {
                Text(item.predictionHint)
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
            } else if item.amount > 0, item.isVariable {
                Text(
                    "Usually \(Currency.format(item.amount, code: currencyCode))"
                )
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Detail rows (system grouped style)

    private var detailSection: some View {
        VStack(spacing: 0) {
            if let catName = item.categoryName,
                let catIcon = item.categoryIcon,
                let catColor = item.categoryColor
            {
                detailRow(
                    icon: catIcon,
                    color: catColor,
                    title: "Category",
                    value: catName
                )
                Divider().padding(.leading, 56)
            }

            if let accName = item.accountName,
                let accIcon = item.accountIcon,
                let accColor = item.accountColor
            {
                detailRow(
                    icon: accIcon,
                    color: accColor,
                    title: "Account",
                    value: accName
                )
                Divider().padding(.leading, 56)
            }

            detailRow(
                icon: "calendar",
                color: .blue,
                title: "Due",
                value: item.date.formatted(
                    .dateTime.weekday(.abbreviated).day().month(.abbreviated)
                )
            )
            Divider().padding(.leading, 56)

            paidOnRow
            Divider().padding(.leading, 56)

            detailRow(
                icon: "repeat",
                color: .secondary,
                title: "Repeats",
                value: item.cadenceLabel.capitalized
            )
        }
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var paidOnRow: some View {
        if asksWhen {
            VStack(alignment: .leading, spacing: 14) {
                Text("When did you pay?")
                    .font(.tula(.footnote, weight: .semibold))
                    .foregroundStyle(.secondary)
                PaidWhenRows(due: item.date, when: $paidWhen, other: $paidOn)
                    .font(.tula(.subheadline))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        } else {
            HStack(spacing: 12) {
                Image(systemName: "checkmark")
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.green)
                    .frame(width: 28, height: 28)
                    .background(
                        Color.green.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .padding(.leading, 16)
                DatePicker("Paid on", selection: $paidOn, in: ...Date.now, displayedComponents: .date)
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 16)
            }
            .padding(.vertical, 5)
        }
    }

    private func detailRow(
        icon: String,
        color: Color,
        title: String,
        value: String
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(
                    color.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .padding(.leading, 16)

            Text(title)
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)

            Spacer()

            Text(value)
                .font(.tula(.subheadline))
                .foregroundStyle(.primary)
                .padding(.trailing, 16)
        }
        .padding(.vertical, 11)
    }

    // MARK: - Log button

    private var logButton: some View {
        VStack(spacing: 12) {
            Button {
                let day = asksWhen ? paidWhen?.date(due: item.date, other: paidOn) : paidOn
                guard let day else { return }
                onLog(item.rule, item.date, day, amountValue)
                dismiss()
            } label: {
                Text("Log \(item.ruleName)")
                    .font(.tula(.body, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.tulaBrandFallback)
            .disabled(amountValue <= 0 || (asksWhen && paidWhen == nil))

            Button {
                onMarkPaid(item.rule, item.date)
                dismiss()
            } label: {
                Text("Already logged this")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(Color(.systemGroupedBackground))
    }
}

/// Animatable geometry effect for card stack positioning.
/// Unlike `.offset(y:)`, this declares `yOffset` as explicit `animatableData`,
/// guaranteeing SwiftUI interpolates the value during animation even when
/// the view's structural identity changes through `_ConditionalContent` branches.
private struct CardSlideEffect: GeometryEffect {
    var yOffset: CGFloat

    var animatableData: CGFloat {
        get { yOffset }
        set { yOffset = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: yOffset))
    }
}

/// Staggered entrance for Home sections: slide up + fade once `appeared`
/// flips. Reads Reduce Motion live — with it on, the slide is dropped and
/// the content simply crossfades in.
private struct EntranceReveal: ViewModifier {
    let appeared: Bool
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .offset(y: appeared || reduceMotion ? 0 : 16)
            .opacity(appeared ? 1 : 0)
            .animation(
                reduceMotion
                    ? .easeInOut(duration: 0.2)
                    : AppAnimation.gentle.delay(delay),
                value: appeared
            )
    }
}

extension View {
    func hideKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

// MARK: - Plain Row Button Style

struct PlainRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Toast

private struct Toast: View {
    let message: String
    var onUndo: (() -> Void)?
    var body: some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text(message).font(.tula(.subheadline, weight: .medium))
            if onUndo != nil {
                Text("·")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Button {
                    onUndo?()
                } label: {
                    Text("Undo")
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.tulaBrandFallback)
                        // 44pt hit target that doesn't inflate the toast:
                        // pad out, claim the area, then give the space back.
                        .padding(.vertical, 12)
                        .frame(minWidth: 44)
                        .contentShape(Rectangle())
                        .padding(.vertical, -12)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
    }
}

// MARK: - Quick Log Bar

/// After voice stops, the preview card grows in prominence and we DON'T
/// auto-focus the text field — so the parsed expense and submit button
/// are unmistakably visible. Tapping the preview card also submits, in
/// addition to the trailing arrow button.
private struct QuickLogBar: View {
    let accounts: [Account]
    let categories: [Category]
    let merchantRules: [MerchantRule]
    let itemRules: [ItemRule]
    let defaultAccount: Account?
    let currencyCode: String
    /// Save callback for typed input — receives the fully-built expenses
    /// produced by the shared `ExpenseInterpreter` (same pipeline as voice).
    let onSaveDrafts: ([Expense]) -> Void
    /// Save callback for a lend/borrow sentence ("lent 2000 to Ravi"). Never
    /// an expense: lending moves money but isn't spending.
    let onSaveDebt: (DebtPhrase, Account?, String) -> Void
    /// True when Apple Foundation Models is currently enriching a
    /// recent submission. Drives the radiant amber glow around the
    /// input capsule so the user sees that on-device AI is engaged.
    /// Parent passes `smartParseInFlight > 0`.
    let isSmartParsing: Bool
    /// Callback triggered when the user taps the mic button. HomeView
    /// presents the full-screen voice overlay in response.
    let onMicTap: () -> Void

    @State private var input: String = ""
    @FocusState private var focused: Bool
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Inline corrections applied to the live single-expense preview without
    /// retyping. Cleared whenever the field is cleared/submitted.
    @State private var categoryOverride: Category?
    @State private var accountOverride: Account?

    /// Interpreter output, cached in state and refreshed on a short debounce
    /// after typing pauses — NOT on every keystroke. The interpreter runs
    /// NLTagger NER + regex, so recomputing it per character (and per view
    /// render) made typing lag. Debouncing keeps the field buttery.
    @State private var parsedDrafts: [ExpenseDraft] = []
    /// The other whole reading, when it could be one expense or two.
    @State private var parsedAlternative: [ExpenseDraft] = []
    /// The text `parsedDrafts` came from, so submitting keeps an amount picked on the card.
    @State private var parsedText = ""
    @State private var parsedDebt: DebtPhrase?
    @State private var parseTask: Task<Void, Never>?

    /// The cached drafts with inline chip overrides applied (cheap).
    private var drafts: [ExpenseDraft] {
        guard parsedDrafts.count == 1 else { return parsedDrafts }
        var produced = parsedDrafts
        if let categoryOverride { produced[0].pick(categoryOverride) }
        if let accountOverride { produced[0].account = accountOverride }
        return produced
    }

    /// Debounced parse. Cancels any in-flight parse and runs once ~180ms after
    /// the last keystroke, on the main actor (the interpreter is synchronous
    /// and cheap once, just not once-per-character).
    private func scheduleParse(for text: String) {
        parseTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            parsedDrafts = []
            parsedAlternative = []
            parsedDebt = nil
            return
        }
        parseTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            if let debt = DebtPhraseParser.parse(text) {
                parsedDebt = debt
                parsedDrafts = []
                return
            }
            parsedDebt = nil
            read(text)
        }
    }

    private func read(_ text: String) {
        let reading = ExpenseInterpreter(
            accounts: accounts,
            categories: categories,
            merchantRules: merchantRules,
            defaultAccount: defaultAccount,
            itemRules: itemRules
        ).read(text)
        parsedDrafts = reading.drafts
        // A doubt about the entry as a whole belongs to its first card.
        if !parsedDrafts.isEmpty { parsedDrafts[0].question = parsedDrafts[0].question ?? reading.question }
        parsedAlternative = reading.alternative
        parsedText = text
    }

    private func switchReading() {
        Haptics.selection()
        (parsedDrafts, parsedAlternative) = (parsedAlternative, parsedDrafts)
        for index in parsedDrafts.indices { parsedDrafts[index].question = nil }
    }

    private var validDrafts: [ExpenseDraft] { drafts.filter { $0.isValid } }
    private var canSubmit: Bool { parsedDebt != nil || !validDrafts.isEmpty }
    private var showPreview: Bool { !validDrafts.isEmpty }

    /// Single-expense preview (nil for multi-expense — those show a summary row).
    private var previewDraft: ExpenseDraft? {
        validDrafts.count == 1 ? validDrafts.first : nil
    }

    private var activeAccounts: [Account] { accounts.filter { !$0.isArchived } }
    private var activeCategories: [Category] {
        categories.filter { !$0.isArchived }
    }

    var body: some View {
        VStack(spacing: Spacing.sm) {
            inputCapsule
            if let debt = parsedDebt {
                debtPreviewCard(debt)
                    .transition(.scale(scale: 0.95).combined(with: .opacity))
            } else if showPreview {
                previewCard
                    .transition(.scale(scale: 0.95).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : AppAnimation.bouncy,
                   value: showPreview || parsedDebt != nil)
        .keepsKeyboardOnTap()
        // Re-parse only after typing pauses — keeps the field responsive.
        .onChange(of: input) { _, newValue in
            scheduleParse(for: newValue)
        }
        // Voice deep-link from the Quick Actions widget — trigger the
        // full-screen voice overlay.
        .onReceive(
            NotificationCenter.default.publisher(for: .tulaStartVoiceCapture)
        ) { _ in
            onMicTap()
        }
    }

    // MARK: - Input capsule

    /// Text input capsule with a trailing mic/send button. Voice recording
    /// now lives in the full-screen VoiceInputOverlay; this capsule handles
    /// typed input only.
    private var inputCapsule: some View {
        HStack(spacing: Spacing.md) {
            idleMode
        }
        .padding(.leading, Spacing.lg)
        .padding(.trailing, Spacing.xs + 2)
        .padding(.vertical, Spacing.xs + 2)
        .frame(minHeight: 56)
        .background(
            // Background stays the same regardless of state. The AI signal
            // (amber halo) is carried by the shadow + stroke; the recording
            // signal (red) is in the stroke + the recordingMode subview's
            // own iconography (waveform, red stop button). Doubling up the
            // red on the background made the capsule feel alarmed; calmer
            // base + sharper ring reads as "engaged" without "warning".
            Capsule()
                .fill(Color.tulaCardSurface)
                // Soft neutral float, consistent with the hero and Recent cards.
                .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    capsuleStrokeColor,
                    lineWidth: aiActive ? 1.5 : 1
                )
        )
        // Radiant glow signals "on-device AI is engaged" — covers both
        // states: speech recognition is transcribing your voice (which
        // IS on-device AI), or Foundation Models is enriching a recent
        // entry. Visually it's one cohesive signal: "AI is helping you
        // right now". Honest framing — both stages are AI, both deserve
        // the same indicator.
        //
        // Layered shadows (inner + outer) at brand amber give the capsule
        // a soft halo. Recording adds a red outer ring on top of the amber
        // (via the stroke), so red+amber together = "voice mode" and amber
        // alone = "smart parsing" — same vocabulary, different inflection.
        .shadow(
            color: glowColor,
            radius: aiActive ? 14 : 0,
            x: 0,
            y: 0
        )
        .shadow(
            color: glowColor.opacity(0.55),
            radius: aiActive ? 6 : 0,
            x: 0,
            y: 0
        )
        .scaleEffect(aiActive && !reduceMotion ? glowPulse : 1.0)
        // The breathing loop runs only while AI is actually active (and
        // Reduce Motion is off) — not forever from `onAppear`.
        .onChange(of: aiActive, initial: true) { _, active in
            updateGlowPulse(active: active)
        }
        .onChange(of: reduceMotion) { _, _ in
            updateGlowPulse(active: aiActive)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: aiActive)
    }

    /// Starts or stops the breathing pulse. `.easeInOut` with autoreverses
    /// makes it feel like a slow exhale rather than a heartbeat — calm, not
    /// anxious. Idle (or Reduce Motion) settles the scale back to 1.0.
    private func updateGlowPulse(active: Bool) {
        if active && !reduceMotion {
            withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true)) {
                glowPulse = 1.012
            }
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                glowPulse = 1.0
            }
        }
    }

    /// True when Foundation Models is enriching a submitted expense.
    /// Drives the amber glow halo around the capsule.
    private var aiActive: Bool {
        isSmartParsing
    }

    /// Pulse scale state for the AI glow. Idles at 1.0; while AI is active,
    /// gently breathes between 1.0 and 1.012 — barely perceptible motion
    /// that signals "alive" without distracting from the user's reading.
    @State private var glowPulse: CGFloat = 1.0

    /// Stroke color: amber ring while smart parsing; otherwise a faint hairline
    /// so the field reads as a crisp, defined control rather than a flat blob.
    private var capsuleStrokeColor: Color {
        isSmartParsing ? Color.tulaBrandFallback.opacity(0.55) : Color.primary.opacity(0.06)
    }

    /// Glow color for the shadow ring. Always amber when AI is active —
    /// the recording state's red lives in the stroke, not the shadow, so
    /// the halo color stays consistent. Zero when idle so the shadow
    /// modifier collapses to no-op (no perf cost when nothing is happening).
    private var glowColor: Color {
        aiActive
            ? Color.tulaBrandFallback.opacity(0.65)
            : .clear
    }

    /// Idle / text-entry mode — full-width TextField + a bold trailing action.
    private var idleMode: some View {
        HStack(spacing: Spacing.md) {
            TextField("What did you spend?", text: $input)
                .limitText($input, to: TextLimits.entry)
                .focused($focused)
                .submitLabel(.send)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { submit() }
                .frame(maxWidth: .infinity)

            if !input.isEmpty {
                Button {
                    Haptics.tap()
                    clearInput()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.tula(.body))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .transition(.opacity)
                .accessibilityLabel("Clear")
            }

            trailingActionButton
        }
        .animation(.easeInOut(duration: 0.2), value: input.isEmpty)
    }

    // MARK: - Trailing action button

    /// 44pt circular button that morphs between mic / stop / send.
    /// Brand-amber in idle/send (signaling the primary action), red in
    /// recording (signaling stop). Meets Apple's 44pt minimum touch target.
    private var trailingActionButton: some View {
        Button(action: trailingAction) {
            ZStack {
                Circle()
                    .fill(trailingButtonFill)
                    .frame(width: 44, height: 44)
                    .shadow(
                        color: trailingButtonFill.opacity(0.22),
                        radius: 4,
                        y: 2
                    )

                Image(systemName: trailingIconName)
                    .font(.tula(.subheadline, weight: .bold))
                    // Brand fill → theme-aware foreground; the grey
                    // "disabled" fill keeps white.
                    .foregroundStyle(trailingDisabled ? Color.white : Color.onBrand)
                    .contentTransition(.symbolEffect(.replace))
                    // Value-triggered bounce; freezing the value under
                    // Reduce Motion stops it firing.
                    .symbolEffect(.bounce, value: reduceMotion ? 0 : validDrafts.count)
            }
        }
        .buttonStyle(PressableScaleStyle(scale: 0.92))
        .disabled(trailingDisabled)
        .accessibilityLabel(trailingAccessibilityLabel)
    }

    private var trailingAccessibilityLabel: String {
        if canSubmit { return "Submit expense" }
        return "Record expense"
    }

    private var trailingIconName: String {
        if canSubmit { return "arrow.up" }
        if !input.isEmpty { return "arrow.up" }
        return "mic.fill"
    }

    private var trailingButtonFill: Color {
        if canSubmit { return Color.tulaBrandFallback }
        if !input.isEmpty { return Color(uiColor: .tertiaryLabel) }
        return Color.tulaBrandFallback
    }

    private var trailingDisabled: Bool {
        !input.isEmpty && !canSubmit
    }

    private func trailingAction() {
        if canSubmit {
            submit()
        } else if input.isEmpty {
            onMicTap()
        } else {
            Haptics.error()
        }
    }

    /// Preview of what will be saved. Amount + summary read at a glance;
    /// Category and Account are explicit, labeled, tappable pills so it's
    /// obvious they can be changed; a clear Save button commits. Shimmers
    /// while on-device AI is enriching.
    private var previewCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            if let only = previewDraft {
                HStack(alignment: .top, spacing: Spacing.md) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Currency.format(only.amount, code: currencyCode))
                            .font(.tula(.title3, weight: .heavy))
                        let sub = previewSubtitle(only)
                        if !sub.isEmpty {
                            Text(sub)
                                .font(.tula(.caption))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    saveButton
                }
                DraftQuestion(
                    // By value: the array empties on save while the card is still animating out.
                    draft: Binding(
                        get: { parsedDrafts.first ?? only },
                        set: { if !parsedDrafts.isEmpty { parsedDrafts[0] = $0 } }
                    ),
                    currencyCode: currencyCode
                )
                CategoryQuestion(choices: only.categoryChoices) { categoryOverride = $0 }
                HStack(spacing: Spacing.sm) {
                    categoryPill(only.category)
                    accountPill(only.account)
                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: Spacing.sm) {
                    multiplePreviewRow
                    Spacer(minLength: 0)
                    saveButton
                }
                ForEach(Array(validDrafts.enumerated()), id: \.offset) { _, draft in
                    previewLine(draft)
                }
            }
            if !parsedAlternative.isEmpty {
                SwitchReadingButton(count: parsedAlternative.count, action: switchReading)
            }
        }
        .padding(Spacing.md)
        .background(
            RoundedRectangle(
                cornerRadius: CornerRadius.large,
                style: .continuous
            )
            .fill(Color.tulaCardSurface)
        )
        .shimmering(active: isSmartParsing, tint: Color.tulaBrandFallback)
    }

    /// One expense of several: enough to catch a wrong split before saving.
    private func previewLine(_ draft: ExpenseDraft) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Spacing.sm) {
                Text(Currency.format(draft.amount, code: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                Text([previewSubtitle(draft), draft.account?.name ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let question = draft.question {
                Text(question)
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(Color.orange)
            }
        }
    }

    /// Merchant, items and any day other than today, under the amount.
    private func previewSubtitle(_ p: ExpenseDraft) -> String {
        var parts: [String] = []
        if let merchant = p.merchant, !merchant.isEmpty {
            parts.append(merchant)
        }
        if !p.items.isEmpty {
            parts.append(p.items.map(\.title).joined(separator: ", "))
        }
        if !Calendar.current.isDateInToday(p.date) {
            parts.append(p.date.formatted(.dateTime.day().month(.abbreviated)))
        }
        return parts.joined(separator: " · ")
    }

    /// Tappable, labeled category pill. Amber when the parser didn't resolve one.
    private func categoryPill(_ current: Category?) -> some View {
        Menu {
            ForEach(activeCategories, id: \.id) { category in
                Button {
                    Haptics.selection()
                    categoryOverride = category
                } label: {
                    Label(category.name, systemImage: category.iconKey)
                }
            }
        } label: {
            pillLabel(
                icon: current?.iconKey ?? "tag",
                text: current?.name ?? "Category",
                tint: current.map { Color(hex: $0.colorHex) } ?? .orange,
                muted: current == nil
            )
        }
    }

    /// Tappable, labeled account pill.
    private func accountPill(_ current: Account?) -> some View {
        Menu {
            ForEach(activeAccounts, id: \.id) { account in
                Button {
                    Haptics.selection()
                    accountOverride = account
                } label: {
                    Label(
                        account.name,
                        systemImage: EditableExpenseCard.icon(for: account)
                    )
                }
            }
        } label: {
            pillLabel(
                icon: current.map(EditableExpenseCard.icon(for:))
                    ?? "creditcard",
                text: current?.name ?? "Account",
                tint: current.map { Color(hex: $0.colorHex) } ?? .orange,
                muted: current == nil
            )
        }
    }

    /// Shared pill look: icon + label + chevron, tinted, soft fill — reads as
    /// an editable control, not static text.
    private func pillLabel(icon: String, text: String, tint: Color, muted: Bool)
        -> some View
    {
        let color = muted ? Color.orange : tint
        return HStack(spacing: 5) {
            Image(systemName: icon).font(.tula(.caption2, weight: .semibold))
            Text(text).font(.tula(.caption, weight: .semibold)).lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.tula(.caption2, weight: .bold))
                .opacity(0.6)
                .accessibilityHidden(true)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(color.opacity(0.15)))
    }

    private var saveButton: some View {
        Button(action: submit) {
            HStack(spacing: 5) {
                Text("Save").font(.tula(.subheadline, weight: .bold))
                Image(systemName: "arrow.up")
                    .font(.tula(.caption2, weight: .bold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Color.onBrand)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(minHeight: 44)
            .background(Capsule().fill(Color.tulaBrandFallback))
        }
        .buttonStyle(PressableScaleStyle(scale: 0.96))
        .transition(.scale.combined(with: .opacity))
    }

    private var multiplePreviewRow: some View {
        HStack(spacing: Spacing.sm) {
            ZStack {
                Circle().fill(Color.tulaBrandFallback.opacity(0.18)).frame(
                    width: 28,
                    height: 28
                )
                Image(systemName: "checklist")
                    .font(.tula(.caption, weight: .medium))
                    .foregroundStyle(Color.tulaBrandFallback)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("^[\(validDrafts.count) expense](inflect: true)")
                    .font(.tula(.subheadline, weight: .bold))
                Text(
                    Currency.format(
                        validDrafts.reduce(0) { $0 + $1.amount },
                        code: currencyCode
                    )
                )
                .font(.tula(.caption2))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
    }

    // MARK: - Actions

    private func submit() {
        // Parse the current text synchronously — the live preview is debounced,
        // so a fast Return/tap could arrive before it refreshed.
        parseTask?.cancel()
        if let debt = DebtPhraseParser.parse(input) {
            onSaveDebt(debt, debtAccount(for: debt), input)
            clearInput()
            return
        }
        if parsedText != input {
            read(input)
            // A doubt nobody has seen yet: show the card instead of saving.
            if parsedDrafts.contains(where: { $0.question != nil }) {
                Haptics.warning()
                return
            }
        }
        let ds = validDrafts
        guard !ds.isEmpty else { return }
        let rawInput = input
        let expenses = ds.map { d -> Expense in
            let e = Expense(
                amount: d.amount,
                date: d.date,
                merchant: d.merchant,
                note: d.note,
                source: .smartParsed,
                category: d.category,
                account: d.account
            )
            e.rawInput = rawInput
            e.items = d.items.map { LineItem($0) }
            return e
        }
        ds.forEach { ItemRules.learn(from: $0, in: modelContext) }
        onSaveDrafts(expenses)
        clearInput()
    }

    /// Clears the field and any inline overrides — serves as both "clear" and
    /// "discard" for the typed path.
    private func clearInput() {
        parseTask?.cancel()
        input = ""
        focused = false
        parsedDrafts = []
        parsedAlternative = []
        parsedText = ""
        parsedDebt = nil
        categoryOverride = nil
        accountOverride = nil
    }

    // MARK: - Lend & borrow

    /// The pill choice wins; then an account named in the sentence ("via
    /// HDFC"); then the usual default.
    private func debtAccount(for debt: DebtPhrase) -> Account? {
        if let accountOverride { return accountOverride }
        if let hint = debt.accountHint,
           let named = AccountMatcher.match(accounts: accounts, last4: nil, hint: hint).account {
            return named
        }
        return defaultAccount
    }

    private func debtPreviewCard(_ debt: DebtPhrase) -> some View {
        HStack(alignment: .center, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Currency.format(debt.amount, code: currencyCode))
                    .font(.tula(.title3, weight: .heavy))
                Text(debt.kind == .principal && !DebtLedger.canAddPrincipal
                     ? "\(debt.summary) · part of Plus"
                     : "\(debt.summary) · not spending")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                accountPill(debtAccount(for: debt))
                    .padding(.top, Spacing.xs)
            }
            Spacer(minLength: 0)
            saveButton
        }
        .padding(Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
    }
}

// MARK: - Shareable Spending Card

/// Renders a visually appealing spending card image for sharing.
/// Used by ImageRenderer to generate a static PNG from an expense.
private struct SpendingCardView: View {
    let expense: Expense
    let currencyCode: String

    /// The card is tinted with the category's user-chosen colour, which
    /// may be light; pick the foreground by luminance instead of assuming
    /// white.
    private var cardColor: Color {
        Color(hex: expense.category?.colorHex ?? "#B45309")
    }
    private var foreground: Color { cardColor.contrastingForeground }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if let cat = expense.category {
                    Image(systemName: cat.iconKey)
                        .font(.tula(.title3, weight: .medium))
                        .foregroundStyle(foreground)
                        .frame(width: 40, height: 40)
                        .background(
                            foreground.opacity(0.18),
                            in: Circle()
                        )
                }
                Spacer()
                Text(
                    expense.date.formatted(
                        .dateTime.day().month(.abbreviated).year()
                    )
                )
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(foreground.opacity(0.8))
            }

            Text(Currency.format(expense.amount, code: currencyCode))
                .font(.tulaCardAmount)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(foreground)

            if let merchant = expense.merchant, !merchant.isEmpty {
                Text(merchant)
                    .font(.tula(.headline))
                    .foregroundStyle(foreground.opacity(0.9))
            }

            if let cat = expense.category {
                Text(cat.name)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(foreground.opacity(0.8))
            }

            HStack {
                Spacer()
                HStack(spacing: 5) {
                    TulaMark(style: .mono(foreground.opacity(0.5)))
                        .frame(height: 11)
                        .accessibilityHidden(true)
                    Text("Tula")
                        .font(.tula(.caption, weight: .bold))
                        .foregroundStyle(foreground.opacity(0.5))
                }
            }
        }
        .padding(24)
        .frame(width: 320)
        .background(
            LinearGradient(
                colors: [cardColor, cardColor.opacity(0.7)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

// MARK: - Merchant Rule Confirmation Sheet

/// Confirmation sheet shown when tapping a "Auto-categorize {merchant}?"
/// insight card. Explains clearly what the rule will do and lets the user
/// confirm or cancel.
private struct MerchantRuleConfirmSheet: View {
    let insight: Insight
    let categories: [Category]
    let accounts: [Account]
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var merchantName: String {
        insight.merchantName ?? "this merchant"
    }

    private var categoryName: String {
        guard let catID = insight.categoryID else { return "—" }
        return categories.first { $0.id == catID }?.name ?? "—"
    }

    private var categoryIcon: String {
        guard let catID = insight.categoryID else { return "folder" }
        return categories.first { $0.id == catID }?.iconKey ?? "folder"
    }

    private var categoryColor: Color {
        guard let catID = insight.categoryID else { return .secondary }
        if let hex = categories.first(where: { $0.id == catID })?.colorHex {
            return Color(hex: hex)
        }
        return .secondary
    }

    private var accountName: String? {
        guard let accID = insight.accountID else { return nil }
        return accounts.first { $0.id == accID }?.name
    }

    private var accountIcon: String? {
        guard let accID = insight.accountID else { return nil }
        return accounts.first { $0.id == accID }?.iconKey
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            VStack(spacing: Spacing.sm) {
                ZStack {
                    Circle()
                        .fill(categoryColor.opacity(0.15))
                        .frame(width: 56, height: 56)
                    Image(systemName: "wand.and.stars")
                        .font(.tula(.title2, weight: .medium))
                        .foregroundStyle(categoryColor)
                }
                .padding(.top, Spacing.xl)

                Text("Auto-categorize \(merchantName)?")
                    .font(.tula(.headline))
                    .multilineTextAlignment(.center)

                Text(
                    "Create a rule so future expenses from **\(merchantName)** are automatically categorized."
                )
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.xl)
            }

            // Rule details
            VStack(spacing: 0) {
                // Category row
                HStack(spacing: Spacing.md) {
                    ZStack {
                        Circle()
                            .fill(categoryColor.opacity(0.12))
                            .frame(width: 36, height: 36)
                        Image(systemName: categoryIcon)
                            .font(.tula(.subheadline, weight: .medium))
                            .foregroundStyle(categoryColor)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Category")
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                        Text(categoryName)
                            .font(.tula(.subheadline, weight: .semibold))
                    }
                    Spacer()
                }
                .padding(.horizontal, Spacing.lg)
                .padding(.vertical, Spacing.md)

                if let accName = accountName {
                    Divider()
                        .padding(.leading, Spacing.lg + 36 + Spacing.md)

                    // Account row
                    HStack(spacing: Spacing.md) {
                        ZStack {
                            Circle()
                                .fill(Color.secondary.opacity(0.12))
                                .frame(width: 36, height: 36)
                            Image(systemName: accountIcon ?? "creditcard")
                                .font(.tula(.subheadline, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Account")
                                .font(.tula(.caption))
                                .foregroundStyle(.secondary)
                            Text(accName)
                                .font(.tula(.subheadline, weight: .semibold))
                        }
                        Spacer()
                    }
                    .padding(.horizontal, Spacing.lg)
                    .padding(.vertical, Spacing.md)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                    .fill(Color.tulaCardSurface)
            )
            .padding(.horizontal, Spacing.xl)
            .padding(.top, Spacing.xl)

            Spacer()

            // Action buttons
            VStack(spacing: Spacing.sm) {
                Button {
                    dismiss()
                    onConfirm()
                } label: {
                    Text("Create Rule")
                        .font(.tula(.body, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            categoryColor,
                            in: RoundedRectangle(
                                cornerRadius: CornerRadius.medium,
                                style: .continuous
                            )
                        )
                        // User-chosen category colour: pick the text colour
                        // by luminance rather than assuming white.
                        .foregroundStyle(categoryColor.contrastingForeground)
                }

                Button {
                    dismiss()
                    onDismiss()
                } label: {
                    Text("Not Now")
                        .font(.tula(.body, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.xl)
        }
    }
}
