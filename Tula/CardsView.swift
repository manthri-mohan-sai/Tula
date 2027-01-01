import SwiftUI
import SwiftData

/// Dedicated cards page. Pushed onto Home's navigation stack from the
/// wallet icon in Home's toolbar.
///
/// **Mobile-first redesign.** Cards are presented as a horizontal,
/// page-snapping carousel — the iOS-native pattern for browsing through
/// a collection on a phone (App Store, Music album art, Wallet). The
/// horizontal swipe axis is **orthogonal** to the page's vertical scroll
/// axis, so they never compete for gestures.
///
/// **Layout (top → bottom):**
/// 1. Horizontal carousel of cards (the centered card is the "active" one)
/// 2. Page indicator dots showing position in the carousel
/// 3. Account panel — last month, this month's count and the account's
///    latest transactions this month. Follows the card the carousel
///    has settled on.
///
/// **Interactions:**
/// - Swipe carousel horizontally → active card changes; section below updates.
/// - Tap any card → opens its detail screen.
/// - Tap a transaction → edit that expense.
/// - Swipe a transaction left → edit/delete.
struct CardsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var queriedAccounts: [Account]
    private let privacy = PrivacySession.shared
    /// Vault accounts live only in the vault.
    private var allAccounts: [Account] { privacy.visibleAccounts(queriedAccounts) }

    // Expense figures come from `AccountsSnapshot`, computed off the main
    // thread from the spending index; this screen never walks expenses.
    private let index = SpendingIndex.shared
    @State private var accountsCache: (version: Int, inputs: AccountsSnapshot.Inputs, snapshot: AccountsSnapshot)?
    /// Every account's latest expenses this month, fetched together so the panel never waits for them.
    @State private var recentRows: [UUID: [Expense]] = [:]
    @PrimaryCurrency private var currencyCode

    @Namespace private var cardNamespace
    @State private var navigateAccount: Account?
    /// Cards hold still from the tap until the zoom back has landed (the binding clears as the pop starts).
    @State private var cardsFrozen = false
    @State private var editingExpense: Expense?
    @State private var isAddingAccount: Bool = false
    @State private var showingPeople = false
    @State private var showingTransfer: Bool = false
    /// Account currently being edited via the context menu's "Edit"
    /// action. Drives the edit sheet presentation.
    @State private var editingAccount: Account?
    @State private var updatingBalanceAccount: Account?
    @State private var paidAccount: Account?
    /// Account the user has chosen to archive. Drives the confirmation
    /// alert — set to non-nil to show the alert, cleared after the
    /// user confirms or cancels.
    @State private var accountPendingArchive: Account?
    @State private var expensePendingDelete: Expense?

    /// Measured heights of the inline transaction rows, keyed by expense.
    /// The inline `List` is scroll-disabled and must be given an explicit
    /// height; summing the rows' real heights (instead of `count × 72`)
    /// lets each `ExpenseRow` grow with Dynamic Type without clipping.
    @State private var inlineRowHeights: [UUID: CGFloat] = [:]
    /// Fallback for rows not yet measured (first layout pass).
    @ScaledMetric(relativeTo: .body) private var estimatedRowHeight: CGFloat = 72

    /// UUID of the card currently centered in the horizontal carousel.
    /// Bound to the carousel's `scrollPosition`; updating it programmatically
    /// scrolls the carousel; the user swiping updates it from the system.
    @State private var activeCardID: UUID?

    /// The account the panel shows: the centred card, a moment behind it, so flicking past ten
    /// cards doesn't build ten panels.
    @State private var panelCardID: UUID?
    @State private var cardsAreMoving = false

    /// The color of the currently active card, used for the gradient
    /// backdrop. Tracked separately so the gradient animates smoothly
    /// as the carousel snaps between cards.
    private var activeCardColor: Color {
        guard let id = activeCardID,
              let account = displayAccounts.first(where: { $0.id == id }) else {
            return displayAccounts.first.map { Color(hex: $0.colorHex).cardified() }
                ?? Color.tulaBrandFallback
        }
        return Color(hex: account.colorHex).cardified()
    }

    // MARK: - Sorting

    /// Fixed `sortOrder` (the query's sort), so a card always sits in the
    /// same place. Recency only picks which card the page opens on.
    private var displayAccounts: [Account] {
        allAccounts.filter { !$0.isArchived }
    }

    private var mostRecentlyUsedAccount: Account? {
        displayAccounts
            .compactMap { account in lastUsedDate(for: account).map { (account, $0) } }
            .max { $0.1 < $1.1 }?.0
    }

    private func lastUsedDate(for account: Account) -> Date? {
        var dates: [Date] = []
        if let last = shownAccounts.lastExpenseDate[account.id] { dates.append(last) }
        dates.append(contentsOf: account.outgoingTransfers.map(\.date))
        dates.append(contentsOf: account.incomingTransfers.map(\.date))
        return dates.max()
    }

    // MARK: - Active card derivation

    /// The currently focused card — whichever the carousel has centered.
    /// Falls back to the first display account if `activeCardID` is nil
    /// (which happens for one render on first appearance).
    private var activeAccount: Account? {
        if let id = activeCardID,
           let account = displayAccounts.first(where: { $0.id == id }) {
            return account
        }
        return displayAccounts.first
    }

    private var panelAccount: Account? {
        if let id = panelCardID,
           let account = displayAccounts.first(where: { $0.id == id }) {
            return account
        }
        return activeAccount
    }

    private func settlePanel(on id: UUID?) {
        guard let id, id != panelCardID else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
            panelCardID = id
        }
    }

    /// Follows the centred card without waiting for the scroll to stop.
    private func followActiveCard() async {
        guard let id = activeCardID, id != panelCardID else { return }
        try? await Task.sleep(for: .milliseconds(60))
        // Cancelled when another card has taken the centre since.
        guard !Task.isCancelled else { return }
        settlePanel(on: id)
    }

    // MARK: - Snapshot

    private var accountsInputs: AccountsSnapshot.Inputs {
        let cal = Calendar.current
        let month = cal.dateInterval(of: .month, for: .now) ?? DateInterval(start: .now, duration: 0)
        let previous = cal.dateInterval(of: .month, for: month.start.addingTimeInterval(-1)) ?? month
        // Through the end of today's day number, capped at last month's end
        // (the 31st compares with all of a 30-day month).
        let daysIn = cal.dateComponents([.day], from: month.start, to: cal.startOfDay(for: .now)).day ?? 0
        let toDateEnd = min(cal.date(byAdding: .day, value: daysIn + 1, to: previous.start) ?? previous.end, previous.end)
        return AccountsSnapshot.Inputs(
            month: month,
            previousMonthToDate: DateInterval(start: previous.start, end: toDateEnd),
            previousMonth: previous,
            revealed: privacy.privateRevealed
        )
    }

    private struct AccountsKey: Hashable {
        var version: Int
        var built: Int
        var inputs: AccountsSnapshot.Inputs
    }

    private var accountsKey: AccountsKey {
        AccountsKey(version: index.version, built: index.builtVersion, inputs: accountsInputs)
    }

    /// Figures for exactly this data, or nil while they're computed.
    private var accountsSnapshot: AccountsSnapshot? {
        guard let accountsCache, accountsCache.version == index.version,
              accountsCache.inputs == accountsInputs else { return nil }
        return accountsCache.snapshot
    }

    /// Same inputs, one save behind: kept on screen until the new figures
    /// land, so a save animates balances instead of flashing placeholders.
    private var previousAccounts: AccountsSnapshot? {
        guard let accountsCache, accountsCache.inputs == accountsInputs else { return nil }
        return accountsCache.snapshot
    }

    private var shownAccounts: AccountsSnapshot { accountsSnapshot ?? previousAccounts ?? AccountsSnapshot() }

    private func refreshAccounts() async {
        // `.task(id:)` restarts on every tab appearance; skip when current.
        guard accountsSnapshot == nil else { return }
        let inputs = accountsInputs
        guard let result = await SnapshotRunner.compute({ AccountsSnapshot.make(records: $0, inputs: inputs) })
        else { return }
        accountsCache = (result.version, inputs, result.snapshot)
    }

    private func balance(for account: Account) -> Double {
        account.derivedBalance(expenseTotal: shownAccounts.expenseTotal[account.id] ?? 0)
    }

    private var balances: [UUID: Double] {
        Dictionary(displayAccounts.map { ($0.id, balance(for: $0)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Nil while a new snapshot computes: the rows on screen stay.
    private var recentIDs: [UUID: [UUID]]? { accountsSnapshot?.recentIDs }

    private func loadRecentRows(_ idsByAccount: [UUID: [UUID]]) {
        let ids = idsByAccount.values.flatMap { $0 }
        guard !ids.isEmpty else {
            recentRows = [:]
            return
        }
        let descriptor = FetchDescriptor<Expense>(predicate: #Predicate { ids.contains($0.id) })
        let fetched = (try? context.fetch(descriptor)) ?? []
        let byID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        recentRows = idsByAccount.mapValues { $0.compactMap { byID[$0] } }
    }

    // MARK: - Aggregates

    /// The panel's rows, once fetched for this account. A row deleted a
    /// moment ago drops out before the next snapshot lands.
    private func recentExpenses(for account: Account, limit: Int = 5) -> [Expense] {
        Array((recentRows[account.id] ?? [])
            .filter { !$0.isDeleted && $0.modelContext != nil && $0.account?.id == account.id }
            .prefix(limit))
    }

    // MARK: - Body

    /// Split out of `body`, whose size had outgrown the type checker.
    private var carousel: some View {
        CardsCarousel(
            accounts: displayAccounts,
            namespace: cardNamespace,
            transitioning: cardsFrozen,
            onTap: { account in
                // Flatten first, without animation, so the zoom snapshots a settled card.
                var flat = Transaction()
                flat.disablesAnimations = true
                withTransaction(flat) { cardsFrozen = true }
                navigateAccount = account
            },
            onEdit: { account in
                editingAccount = account
            },
            onArchive: { account in
                accountPendingArchive = account
            },
            onSettle: { id in
                settlePanel(on: id)
            },
            onMoving: { cardsAreMoving = $0 },
            onUpdateBalance: { account in
                updatingBalanceAccount = account
            },
            onPaid: { account in
                paidAccount = account
            },
            activeID: $activeCardID,
            balances: balances,
            monthSpent: shownAccounts.monthSpent
        )
        .sheet(item: $paidAccount) { account in
            CardPaymentSheet(account: account)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if displayAccounts.isEmpty {
                    emptyState
                } else {
                    // Carousel is full-width (no horizontal padding) so cards
                    // can use the entire screen for the peek effect.
                    carousel
                    .padding(.top, Spacing.sm)

                    CardPageDots(ids: displayAccounts.map(\.id), activeID: $activeCardID, cardsAreMoving: cardsAreMoving)
                        // The dots carry their own padding, for the touch area.
                        .padding(.top, Spacing.xs - Spacing.sm)
                        .padding(.bottom, Spacing.xxl - Spacing.sm)
                        .frame(maxWidth: .infinity)

                    if let account = panelAccount {
                        activeCardSection(for: account)
                            .adaptiveContentWidth()
                    }
                }
            }
            .padding(.bottom, Spacing.xxxl)
            // Until this data's snapshot lands: no stale or zero balances.
            .redacted(reason: accountsSnapshot == nil && previousAccounts == nil ? .placeholder : [])
        }
        .scrollsToTopOnReselect(.accounts)
        .task(id: accountsKey) { await refreshAccounts() }
        .task(id: recentIDs) {
            if let recentIDs { loadRecentRows(recentIDs) }
        }
        .task(id: activeCardID) { await followActiveCard() }
        .onChange(of: activeCardID) { old, new in
            // A tick per card passed, as with a picker; not when the page first opens.
            if old != nil, new != nil { Haptics.selection() }
        }
        .background {
            ZStack {
                Color.tulaBackground
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [
                            activeCardColor.opacity(0.25),
                            activeCardColor.opacity(0.08),
                            Color.clear
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 420)
                    Spacer(minLength: 0)
                }
            }
            .ignoresSafeArea()
            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: activeCardID)
        }
        .countsUse(.accounts, isTab: true)
        .navigationTitle("Accounts")
        .tulaNavigationSubtitle(subtitleText)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                LendBorrowButton { showingPeople = true }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.tap()
                    showingTransfer = true
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.tula(.body, weight: .medium))
                }
                .tint(.primary)
                .accessibilityLabel("Transfer")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.tap()
                    isAddingAccount = true
                } label: {
                    Image(systemName: "plus")
                        .font(.tula(.body, weight: .semibold))
                }
                .tint(.primary)
                .accessibilityLabel("Add account")
            }
        }
        .navigationDestination(isPresented: $showingPeople) {
            PeopleView()
        }
        .onChange(of: navigateAccount == nil) { _, closed in
            if !closed {
                cardsFrozen = true
            } else {
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    if navigateAccount == nil { cardsFrozen = false }
                }
            }
        }
        .navigationDestination(item: $navigateAccount) { account in
            AccountDetailView(account: account)
                .navigationTransition(.zoom(sourceID: account.id, in: cardNamespace))
        }
        .sheet(item: $editingExpense) { expense in
            AddExpenseView(existingExpense: expense)
        }
        .sheet(isPresented: $isAddingAccount) {
            NavigationStack {
                AccountFormView()
            }
        }
        .sheet(isPresented: $showingTransfer) {
            TransferFormView(presetFromAccount: panelAccount)
        }
        .sheet(item: $updatingBalanceAccount) { account in
            UpdateBalanceView(account: account)
        }
        .sheet(item: $editingAccount) { account in
            NavigationStack {
                AccountFormView(account: account)
            }
        }
        // Archive confirmation — context menu's destructive Archive
        // surfaces here so the user can back out before the card
        // disappears from the carousel. Uses presentation binding tied
        // to `accountPendingArchive` so the alert only renders when
        // a target account is set.
        .alert(
            "Archive this account?",
            isPresented: Binding(
                get: { accountPendingArchive != nil },
                set: { if !$0 { accountPendingArchive = nil } }
            ),
            presenting: accountPendingArchive
        ) { account in
            Button("Archive", role: .destructive) {
                archive(account)
            }
            Button("Cancel", role: .cancel) {
                accountPendingArchive = nil
            }
        } message: { account in
            Text("\(account.name) will be hidden from your active accounts. Existing transactions stay intact and you can unarchive any time from Settings → Accounts.")
        }
        .alert(
            "Delete Expense?",
            isPresented: Binding(
                get: { expensePendingDelete != nil },
                set: { if !$0 { expensePendingDelete = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { expensePendingDelete = nil }
            Button("Delete", role: .destructive) {
                if let expense = expensePendingDelete {
                    delete(expense)
                    expensePendingDelete = nil
                }
            }
        } message: {
            if let expense = expensePendingDelete {
                Text("This will permanently remove \(Currency.format(expense.amount, code: currencyCode)) from \(expense.merchant ?? "this expense").")
            }
        }
        .task(id: accountsSnapshot == nil) {
            // Open on the most-recently-used card, once the snapshot that
            // knows each account's last expense has landed.
            if activeCardID == nil, accountsSnapshot != nil {
                let startID = (mostRecentlyUsedAccount ?? displayAccounts.first)?.id
                activeCardID = startID
                panelCardID = startID
            }
        }
    }

    // MARK: - Subtitle

    private static var monthName: String { Date.now.formatted(.dateTime.month(.wide)) }

    /// Short enough to survive the collapsed title; the page dots already show how many accounts there are.
    private var subtitleText: String {
        "\(Currency.whole(shownAccounts.monthTotal, code: currencyCode)) spent in \(Self.monthName)"
    }

    // MARK: - Active card section

    /// Max number of transactions surfaced inline. Picked so the whole
    /// page fits on a typical iPhone without forcing an awkward inner
    /// scroll. Beyond this, the user taps "See all" to drill into the
    /// account's full detail screen.
    private let maxInlineTransactions = 4

    /// Per-account panel below the carousel: last month and this month's
    /// count, transactions and the "See all" footer in one rounded
    /// container.
    private func activeCardSection(for account: Account) -> some View {
        let recents = recentExpenses(for: account, limit: maxInlineTransactions)

        return VStack(spacing: 0) {
            monthStats(for: account)

            if recents.isEmpty {
                emptyCardActivity(for: account)
            } else {
                inlineTransactions(recents)
            }
            if lastUsedDate(for: account) != nil {
                seeAllFooter(for: account)
            }
        }
        .background(Color.tulaCardSurface)
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        // New identity per account, so `settlePanel`'s animation
        // cross-fades the old panel into the new one.
        .id(account.id)
        .transition(.opacity)
    }

    /// Context for the month on the card. The card above already names the account.
    private func monthStats(for account: Account) -> some View {
        let spent = shownAccounts.monthSpent[account.id] ?? 0
        let lastToDate = shownAccounts.lastMonthSpentToDate[account.id] ?? 0
        return HStack(spacing: Spacing.sm) {
            statTile("Last month", value: Currency.whole(shownAccounts.lastMonthSpent[account.id] ?? 0, code: currencyCode),
                       change: lastToDate > 0 ? (spent - lastToDate) / lastToDate : nil)
            statTile("Expenses in \(Self.monthName)", value: "\(shownAccounts.monthCount[account.id] ?? 0)")
        }
        .padding([.top, .horizontal], Spacing.md)
        .padding(.bottom, Spacing.xs)
    }

    private func statTile(_ title: String, value: String, change: Double? = nil) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
            HStack(spacing: Spacing.xs + 2) {
                Text(value)
                    .font(.tula(.body, weight: .semibold))
                    .monospacedDigit()
                    .layoutPriority(1)
                if let change {
                    changeBadge(change)
                        .fixedSize()
                        // Taller than the figure: keep it from making this tile taller than the other.
                        .padding(.vertical, -4)
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.sm + 2)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .quaternarySystemFill),
                    in: RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// This month so far against the same days last month: red when more.
    private func changeBadge(_ change: Double) -> some View {
        let isMore = change > 0
        let tint: Color = isMore ? .red : .green
        let percent = Int((abs(change) * 100).rounded())
        // Past 100% a multiplier reads better: "3.6x", not "255%".
        let label = percent > 100 ? String(format: "%.1fx", 1 + change) : "\(percent)%"
        return HStack(spacing: 2) {
            Image(systemName: isMore ? "arrow.up.right" : "arrow.down.right")
                .font(.tula(.caption2, weight: .bold))
            Text(label)
                .font(.tula(.caption2, weight: .bold))
                .monospacedDigit()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.15), in: Capsule())
        .accessibilityLabel("\(percent) percent \(isMore ? "more" : "less") this month than by now last month")
    }

    /// Inline transactions list. Uses native List for swipe actions but
    /// is height-locked and scroll-disabled so it behaves as a static
    /// inline block within the parent ScrollView (no nested scrolling).
    private func inlineTransactions(_ expenses: [Expense]) -> some View {
        List {
            ForEach(Array(expenses.enumerated()), id: \.element.id) { index, expense in
                Button {
                    Haptics.tap()
                    editingExpense = expense
                } label: {
                    ExpenseRow(expense: expense)
                        .padding(.horizontal, Spacing.lg)
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    inlineRowHeights[expense.id] = height
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                // Separator BELOW each row except the last. We must target
                // `edges: .bottom` explicitly — the default `.all` would
                // also hide the top edge of the last row, which is shared
                // with the bottom edge of the row before it, accidentally
                // erasing the line between them. iOS's List handles the
                // first row's top edge automatically (no separator above
                // the first row inside a section).
                .listRowSeparator(index == expenses.count - 1 ? .hidden : .visible, edges: .bottom)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 64 }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        expensePendingDelete = expense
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
        // Sum of the rows' measured heights (estimate until measured) so
        // the static block is exactly as tall as its content at any
        // Dynamic Type size. Same approach as HomeView's recent list.
        .frame(height: inlineListHeight(for: expenses))
    }

    private func inlineListHeight(for expenses: [Expense]) -> CGFloat {
        expenses.reduce(0) { $0 + (inlineRowHeights[$1.id] ?? estimatedRowHeight) }
    }

    /// Footer: tappable row that navigates to the full account detail
    /// screen. Mirrors Apple's "See All" pattern from Mail, Photos, etc.
    private func seeAllFooter(for account: Account) -> some View {
        Button {
            Haptics.tap()
            navigateAccount = account
        } label: {
            HStack {
                Text("See all transactions")
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(Color.tulaBrandFallback)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func emptyCardActivity(for account: Account) -> some View {
        let isUsed = lastUsedDate(for: account) != nil
        return HStack(spacing: Spacing.md) {
            Image(systemName: "tray")
                .font(.tula(.title3))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(isUsed ? "No activity in \(Self.monthName)" : "No activity yet")
                    .font(.tula(.subheadline, weight: .semibold))
                Text(isUsed ? "Earlier transactions are under See all." : "Expenses logged to \(account.name) will appear here.")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func delete(_ expense: Expense) {
        withAnimation {
            context.delete(expense)
            context.safeSave()
        }
        WidgetRefresh.refresh(using: context)
        NotificationManager.refreshDailyReminder(using: context)
        Haptics.warning()
    }

    /// Soft-delete the given account — flips `isArchived` true so it
    /// disappears from the carousel and account pickers throughout the
    /// app. Existing transactions remain attached and visible; the user
    /// can unarchive later from Settings → Accounts. If the archived
    /// account was the currently focused card, we shift focus to
    /// whichever other account remains so the page indicator and
    /// active-card section don't render against a stale ID.
    private func archive(_ account: Account) {
        let wasActive = activeCardID == account.id
        account.isArchived = true
        context.safeSave()
        Haptics.success()

        // Shift focus if we just archived the visible card. Picks the
        // first remaining active account; the carousel resnaps on next
        // layout. If no accounts remain, activeCardID becomes nil and
        // the empty state takes over.
        if wasActive {
            let remaining = allAccounts.filter { !$0.isArchived && $0.id != account.id }
            activeCardID = remaining.first?.id
        }
        if panelCardID == account.id {
            panelCardID = activeCardID
        }
        accountPendingArchive = nil
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(Color.tulaBrandFallback.opacity(0.10))
                    .frame(width: 64, height: 64)
                Image(systemName: "creditcard")
                    .font(.tula(.title))
                    .foregroundStyle(Color.tulaBrandFallback)
            }
            VStack(spacing: Spacing.xs) {
                Text("No accounts yet")
                    .font(.tula(.headline, weight: .semibold))
                Text("Add an account to see it here — bank, cash, credit card, or anything you spend from.")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            // Explicit call to action — the only other way in was the
            // small "+" in the toolbar.
            Button {
                Haptics.tap()
                isAddingAccount = true
            } label: {
                Label("Add Account", systemImage: "plus")
                    .font(.tula(.subheadline, weight: .semibold))
                    .padding(.horizontal, Spacing.sm)
                    .padding(.vertical, Spacing.xs)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, Spacing.sm)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.xxl * 2)
    }
}
