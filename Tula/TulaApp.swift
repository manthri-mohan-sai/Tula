import SwiftUI
import SwiftData
import WidgetKit
import AppIntents

@main
struct TulaApp: App {
    @UIApplicationDelegateAdaptor(TulaAppDelegate.self) var appDelegate
    @AppStorage("primaryCurrencyCode") private var primaryCurrencyCode: String = "INR"
    @AppStorage("themePresetID") private var themePresetID: String = "saffron"
    @AppStorage("seedDataInstalled") private var seedDataInstalled: Bool = false
    @AppStorage("onboardingComplete") private var onboardingComplete: Bool = false

    /// Install the VisionKit recognizer hook into ReceiptStorage. The
    /// main app has VisionKit available (via VisionKitRecognizer.swift),
    /// but the share extension intentionally doesn't compile that file
    /// to avoid the framework's launch-time memory cost. ReceiptStorage
    /// holds an optional closure that, when set, routes OCR through
    /// VisionKit; when nil (share extension) it falls through to Vision.
    init() {
        // Bundled Instrument Serif + Inter, before any view draws.
        TulaType.register()
        TulaType.applyAppearance()
        ReceiptStorage.visionKitRecognizer = { image in
            await recognizeTextWithVisionKit(image)
        }
        // Apple Watch bridge: open the WatchConnectivity session and mirror
        // every widget-snapshot refresh (foreground, every save, share-
        // extension ping) to the watch so its "today" glance stays current.
        WatchSyncManager.shared.activate()
        WidgetRefresh.onRefresh = { context in
            WatchSyncManager.shared.pushSnapshot(using: context)
        }
        PrivacySession.shared.configureAtLaunch()
        PrivacyOverlayWindow.shared.container = sharedContainer
        let aiContainer = sharedContainer
        TulaAIBridge.cloudContext = {
            await MainActor.run { FMContextBuilder.cloudContext(modelContext: ModelContext(aiContainer)) }
        }
    }
    /// User opt-out for the launch animation. Defaults true (animation
    /// shown). Users who've seen the intro plenty of times can flip
    /// this off in Settings → General.
    @AppStorage("launchAnimationEnabled") private var launchAnimationEnabled: Bool = true

    /// In-session flag: true once the launch animation has completed
    /// (or was skipped, or is disabled). Using @State (not @AppStorage)
    /// means the animation replays on every cold launch but not on
    /// foreground returns within the same session.
    /// Holds a reference to the Darwin notification observer for the
    /// share-extension "did save" signal. The observer is created on
    /// first scene appearance and lives for the app's lifetime; the
    /// @State binding keeps SwiftUI from deallocating it across view
    /// rebuilds.
    @State private var shareExtensionObserver: DarwinNotificationObserver? = nil

    /// Set to true when the share extension posts a Darwin notification
    /// indicating it saved an expense. The main app reads this flag on
    /// the next ScenePhase change (or via the @Query system noticing
    /// the new SQLite rows) to re-fetch and refresh UI.
    @State private var shareExtensionDidSaveTick: Int = 0

    @State private var launchAnimationDone: Bool = false
    /// Face ID was asked for over the held splash on this cold start.
    @State private var launchUnlockAttempted = false
    @State private var launchPromptInFlight = false
    /// Foreground refresh work (widgets, reminders, shortcuts, monthly
    /// report) held back until the launch animation is done, so it can't
    /// take main-thread time from the animation's first frames.
    @State private var foregroundRefreshPending = false
    /// Lock state, unlock session and the private scope.
    private let privacy = PrivacySession.shared

    @Environment(\.scenePhase) private var scenePhase

    let sharedContainer: ModelContainer = {
        let schema = SharedStorage.schema

        // **Primary path**: shared App Group container. This is the
        // location both the main app AND the TulaShare extension open
        // so they see the same expense list. On iOS 18+, SwiftData
        // relies on SQLite's built-in locking for cross-process safety;
        // sufficient for the share-extension write-and-die pattern.
        if let storeURL = SharedStorage.sharedStoreURL {
            let sharedConfig = ModelConfiguration("Tula",
                                                   schema: schema,
                                                   url: storeURL)
            if let container = try? ModelContainer(for: schema,
                                                    configurations: [sharedConfig]) {
                return container
            }
        }

        // **Fallback 1**: if the App Group entitlement is missing or
        // broken, fall back to a local store. The share extension
        // won't be able to write here (it'd be sandboxed elsewhere),
        // but the main app continues to function normally. User
        // notices the share feature doesn't work; everything else does.
        let primaryConfig = ModelConfiguration("Tula", schema: schema)
        if let container = try? ModelContainer(for: schema, configurations: [primaryConfig]) {
            return container
        }

        // **Fallback 2**: in-memory store. Only reached when the
        // disk-backed store is corrupt or sandbox permissions are
        // misconfigured. Lets the app launch (with empty data) so the
        // user can at least see the UI and report the issue.
        let memoryConfig = ModelConfiguration("Tula", schema: schema, isStoredInMemoryOnly: true)
        if let container = try? ModelContainer(for: schema, configurations: [memoryConfig]) {
            return container
        }

        // **Fallback 3**: empty-schema in-memory container. Last resort
        // before crashing — guarantees we can construct *something*
        // even if everything above failed.
        return (try? ModelContainer(for: Schema([]),
                                     configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]))
            ?? { preconditionFailure("Cannot create any ModelContainer.") }()
    }()

    var body: some Scene {
        WindowGroup {
            // The home view is always rendered, sitting behind the
            // launch overlay. The launch animation's portal grows out
            // of the merged dot at the end, "punching" a circular
            // hole in the amber that reveals the home view through
            // it. So home must be rendered *underneath* the launch
            // overlay throughout the animation — otherwise there'd be
            // nothing for the portal to reveal.
            //
            // Concurrent rendering is safe here because the launch
            // overlay uses `.compositingGroup()` to confine its
            // blend mode (`.destinationOut`) to its own layer —
            // home view's layout below is untouched. And the home
            // view's `onAppear` fires immediately at cold launch,
            // so by the time the portal opens (~3.15s in) the home
            // is fully rendered and ready.
            ZStack {
                let _ = themePresetID
                RootTabView(appDelegate: appDelegate, launchAnimationDone: $launchAnimationDone)
                    .tint(Color.tulaBrandFallback)
                    // Text without its own font (rows, labels, sheets) uses Inter.
                    .font(.tula(.body))
                    .onAppear {
                        NotificationPlanner.use(sharedContainer)
                        let context = ModelContext(sharedContainer)
                        if !seedDataInstalled {
                            SeedData.installIfNeeded(into: context)
                            seedDataInstalled = true
                        }
                        #if DEBUG
                        ScaleSeeder.runIfRequested(in: context)
                        #endif
                        privacy.refreshScope(using: context)
                        // Heavy work runs on a background thread with its
                        // own ModelContext. RecurringEngine.generateMissing
                        // loops through every rule doing repeated SwiftData
                        // property accesses — easily >5s with cold caches.
                        // Running on @MainActor (even in a Task) still
                        // starves the launch animation's asyncAfter callbacks.
                        // Task.detached moves the work entirely off the main
                        // thread; @Query views pick up changes via SQLite
                        // notifications once the background context saves.
                        let container = sharedContainer
                        Task.detached {
                            // Before anything reads by id: copies left by the old race crash those lookups.
                            DuplicateRecords.removeSharedIDs(in: container)
                            let bgContext = ModelContext(container)
                            SeedData.installMissingDefaultMerchantRules(into: bgContext)
                            RecurringEngine.generateMissing(in: bgContext)
                            let receiptCutoff = cleanupOldReceipts(in: bgContext)
                            ExpenseDerivedFields.backfillIfNeeded(in: bgContext)
                            // After generation and backfill: its first pass renumbers every plan.
                            await EMINumbering.shared.attach(container)
                            await MainActor.run {
                                let ctx = ModelContext(container)
                                WidgetRefresh.refresh(using: ctx)
                                if let receiptCutoff {
                                    ReceiptSyncCenter.shared.removeExpiredCloudCopies(before: receiptCutoff, context: ctx)
                                }
                            }
                        }

                        // Install the Darwin notification observer if it
                        // isn't already running. Listens for the share
                        // extension's "did save" signal so the main app
                        // can refresh its @Query views without waiting
                        // for the next foreground. Cross-process pings —
                        // in-process NotificationCenter wouldn't see
                        // changes from a separate process.
                        if shareExtensionObserver == nil {
                            shareExtensionObserver = DarwinNotificationObserver(
                                name: SharedNotifications.didSaveExpense
                            ) {
                                // Bump the tick counter to force SwiftUI
                                // to re-evaluate any views that key off
                                // it, and refresh the widget snapshot
                                // since totals may have changed.
                                shareExtensionDidSaveTick &+= 1
                                // Another process wrote the store.
                                SpendingIndex.shared.reloadAll()
                                let ctx = ModelContext(sharedContainer)
                                if Self.isNewestShared(in: ctx) { UsageCounter.count(.addShared) }
                                WidgetRefresh.refresh(
                                    using: ctx,
                                    upcomingRecurrings: buildUpcomingRecurrings(in: ctx)
                                )
                            }
                        }
                    }
                    // Onboarding is a required flow: an accidental swipe-down
                    // must not mark it complete, so interactive dismissal is
                    // off and the cover closes only when the flow sets
                    // `onboardingComplete` itself.
                    .fullScreenCover(isPresented: Binding(
                        get: { !onboardingComplete },
                        set: { if !$0 { onboardingComplete = true } }
                    )) {
                        OnboardingView()
                            .interactiveDismissDisabled()
                    }

                // Opaque cover behind the splash so no content shows on a
                // locked cold start. The lock screen itself lives in
                // `PrivacyOverlayWindow` (above sheets) and appears once the
                // splash is done.
                if privacy.isLocked {
                    PrivacyCoverView()
                        .zIndex(2)
                }

                if !launchAnimationDone {
                    LaunchAnimationView(isHeld: privacy.isLocked) {
                        launchAnimationDone = true
                    }
                    .onAppear {
                        if !launchAnimationEnabled || appDelegate.pendingShortcutURL != nil || appDelegate.launchedFromDeepLink {
                            launchAnimationDone = true
                        }
                        promptUnlockOverSplashIfNeeded()
                        showLockScreenIfSplashStalls()
                    }
                    // The scene can report active before UIKit does, so the
                    // prompt is also tried when the app is truly active.
                    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                        promptUnlockOverSplashIfNeeded()
                    }
                    .zIndex(3)
                }
            }
            .onChange(of: launchAnimationDone, initial: true) { _, done in
                guard done else { return }
                PrivacyOverlayWindow.shared.isReadyForLockScreen = true
                if foregroundRefreshPending {
                    foregroundRefreshPending = false
                    runForegroundRefresh()
                }
            }
        }
        .modelContainer(sharedContainer)
        .onChange(of: NetworkMonitor.shared.isConnected) { _, connected in
            if connected { EnrichmentQueue.shared.wake() }
        }
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            DeviceShake.setInFront(newPhase == .active)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                AppServices.shared.handleBecameActive()

                // Lifts the lock within the auto-lock grace period; the
                // lock screen prompts for Face ID / PIN on appear otherwise.
                privacy.scenePhaseChanged(to: .active)
                promptUnlockOverSplashIfNeeded()

                if launchAnimationDone {
                    runForegroundRefresh()
                } else {
                    foregroundRefreshPending = true
                }
            } else if newPhase == .inactive {
                privacy.scenePhaseChanged(to: .inactive)
            } else if newPhase == .background {
                privacy.scenePhaseChanged(to: .background)
                CloudSyncCenter.shared.detachListener()
                // Leaving mid-prompt: ask again when Tula is back, or the
                // held splash would wait with no prompt.
                if !launchAnimationDone { launchUnlockAttempted = false }
                appDelegate.scheduleWidgetRefresh()
                let ctx = ModelContext(sharedContainer)
                BackupManager.autoBackupIfNeeded(context: ctx)
            }
        }
    }

    /// The share sheet and Siri say "saved" the same way, and Siri's own are counted where they're saved.
    private static func isNewestShared(in context: ModelContext) -> Bool {
        var newest = FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        newest.fetchLimit = 1
        return (try? context.fetch(newest))?.first.map { $0.source != .siri } ?? false
    }

    /// Locked cold start: asks for Face ID straight away over the held
    /// splash (the animation plays after unlock). When Face ID isn't
    /// allowed (PIN due) or doesn't succeed, the lock screen appears at
    /// once instead of after the animation, without re-prompting a cancel.
    private func promptUnlockOverSplashIfNeeded() {
        guard !launchAnimationDone, launchAnimationEnabled,
              appDelegate.pendingShortcutURL == nil, !appDelegate.launchedFromDeepLink,
              privacy.isLocked, !launchUnlockAttempted,
              UIApplication.shared.applicationState == .active else { return }
        launchUnlockAttempted = true
        guard privacy.biometricsAllowed else {
            PrivacyOverlayWindow.shared.isReadyForLockScreen = true
            return
        }
        launchPromptInFlight = true
        Task {
            let outcome = await privacy.unlockWithBiometrics(reason: "Unlock Tula to view your expenses")
            launchPromptInFlight = false
            guard outcome != .success, privacy.isLocked else { return }
            PrivacyOverlayWindow.shared.skipNextAutoPrompt = true
            PrivacyOverlayWindow.shared.isReadyForLockScreen = true
        }
    }

    /// Safety net: a locked splash must never wait without a way in. If no
    /// Face ID prompt is running shortly after launch, the lock screen
    /// (Face ID / PIN) takes over.
    private func showLockScreenIfSplashStalls() {
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !launchAnimationDone, privacy.isLocked, !launchPromptInFlight,
                  !PrivacyOverlayWindow.shared.isReadyForLockScreen else { return }
            launchUnlockAttempted = true
            PrivacyOverlayWindow.shared.isReadyForLockScreen = true
        }
    }

    /// Widgets, daily reminder, Siri shortcut parameters and the monthly
    /// report, refreshed on each foreground.
    private func runForegroundRefresh() {
        let container = sharedContainer
        AIReaderSettings.migrateIfNeeded()
        SettingsRecord.startObserving()
        NotificationPlanner.use(container)
        NotificationPlanner.requestPlan()
        EnrichmentQueue.shared.attach(container)
        Task { await MonthlyReportCenter.shared.runIfNeeded(container: container) }
        Task { await CloudBackupCenter.shared.runIfDue(container: container) }
        Task {
            await CloudSyncCenter.shared.sync(container: container)
            if CloudSyncCenter.shared.isEnabled, CloudSyncCenter.shared.pause == .none { UsageCounter.count(.sync) }
            CloudSyncCenter.shared.attachListener()
        }
        Task.detached {
            let ctx = ModelContext(container)
            let upcomingRecurrings = buildUpcomingRecurrings(in: ctx)
            await MainActor.run {
                let mainCtx = ModelContext(container)
                WidgetRefresh.refresh(
                    using: mainCtx,
                    upcomingRecurrings: upcomingRecurrings
                )
                NotificationManager.refreshDailyReminder(using: mainCtx)
                TulaShortcuts.updateAppShortcutParameters()
            }
        }
    }
}


// MARK: - Receipt Auto-Delete

/// Strips receipt images from expenses older than the configured threshold.
/// Only removes the image data — the expense record itself is preserved.
/// Called on app launch in a background context so it never blocks UI.
/// Returns the cutoff when auto-delete is on, so cloud-only copies past it can be removed too.
@discardableResult
nonisolated func cleanupOldReceipts(in context: ModelContext) -> Date? {
    let days = UserDefaults.standard.integer(forKey: "receiptAutoDeleteDays")
    guard days > 0 else { return nil }

    let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: .now) ?? .distantPast
    var descriptor = FetchDescriptor<Expense>(
        predicate: #Predicate { $0.date < cutoff && $0.receiptImageData != nil }
    )
    descriptor.fetchLimit = 500  // batch to avoid memory spikes

    if let stale = try? context.fetch(descriptor), !stale.isEmpty {
        // A normal removal: the next receipt sync deletes the cloud copy too.
        for expense in stale {
            expense.setReceipt(nil)
        }
        context.safeSave()
    }
    return cutoff
}

// MARK: - Upcoming Recurrings Builder

/// Builds the next 3 recurring expenses due for embedding in the widget snapshot.
/// Kept separate from WidgetRefresh (which lives in a shared file) because it
/// depends on RecurringEngine, which is not compiled into the share extension.
nonisolated func buildUpcomingRecurrings(in context: ModelContext) -> [WidgetSnapshot.UpcomingRecurring] {
    let rulesFetch = FetchDescriptor<RecurringRule>(
        predicate: #Predicate { $0.isPaused == false }
    )
    let rules = (try? context.fetch(rulesFetch)) ?? []
    let scope = PrivacyScope.make(in: context)
    let upcoming = rules.compactMap { rule -> WidgetSnapshot.UpcomingRecurring? in
        guard rule.kind == .expense else { return nil }
        // The widget can't unlock, so private bills never appear there.
        guard !scope.isPrivate(rule) else { return nil }
        // A bill stays listed until it's paid; other items move on once their time has passed.
        guard let due = rule.isBill ? RecurringEngine.pendingDate(for: rule) : RecurringEngine.nextDueDate(for: rule) else { return nil }
        return WidgetSnapshot.UpcomingRecurring(
            id: rule.id,
            name: rule.name,
            amount: rule.asksAmount ? 0 : rule.amount,
            dueDate: due,
            colorHex: rule.category?.colorHex ?? "#D97706",
            iconKey: rule.category?.iconKey ?? "calendar"
        )
    }
    return Array(upcoming.sorted { $0.dueDate < $1.dueDate }.prefix(3))
}

// MARK: - Root Tabs

enum TulaTab: Hashable {
    case home, stats, budgets, accounts, add
}

/// Four navigation tabs (Home, Stats, Budgets, Accounts) plus a separate
/// Add accessory rendered via the `.search` role — iOS 26 shows it as a
/// distinct pill/button in the tab bar, visually separated from the
/// navigation tabs. The role is for placement only; an explicit
/// accessibility label/hint keeps VoiceOver from calling it "search".
/// Selecting it never switches tabs: `tabBinding` intercepts the selection
/// and presents the Add Expense sheet. Settings lives in Home's toolbar.
struct RootTabView: View {
    let appDelegate: TulaAppDelegate
    @Binding var launchAnimationDone: Bool
    @State private var selectedTab: TulaTab = .home
    /// Single atomic state for the Add Expense sheet. Using one `item:`
    /// binding instead of two separate bools (`showingAddExpense` +
    /// `pendingScanOnAdd`) eliminates the race where SwiftUI's sheet
    /// content closure captured `pendingScanOnAdd` before it was updated,
    /// making `openCameraOnAppear` always `false` on scan launches.
    @State private var addExpenseMode: AddExpenseMode?
    @AppStorage("onboardingComplete") private var onboardingComplete: Bool = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @State private var renewalOffers = RenewalOfferCenter.shared
    /// One root-level plan sheet at a time (terms update, trial ending,
    /// Tula AI consent). Re-evaluated on launch, foreground and dismissal.
    @State private var planSheet: RootPlanSheet?
    @State private var planSheetTick = 0
    @State private var showingPrivacyPaywall = false

    enum RootPlanSheet: Identifiable {
        case updatedTerms
        case grantEnding(GrantEnding)
        case tulaAIConsent

        var id: String {
            switch self {
            case .updatedTerms: return "terms"
            case .grantEnding(let ending): return "ending-\(ending.endsAt.timeIntervalSince1970)"
            case .tulaAIConsent: return "consent"
            }
        }
    }

    private var planSheetTrigger: String {
        "\(launchAnimationDone)-\(onboardingComplete)-\(planSheetTick)-\(scenePhase == .active)"
    }

    enum AddExpenseMode: Identifiable {
        case normal
        case scan
        var id: Int {
            switch self {
            case .normal: return 0
            case .scan: return 1
            }
        }
    }

    static let addTabTitle = "Add"

    /// Fallback for when `AddTabSelectionGuard` couldn't install.
    /// Intercepts selection of the `.add` tab to present the sheet
    /// instead of switching tabs. All other tabs behave normally.
    private var tabBinding: Binding<TulaTab> {
        Binding(
            get: { selectedTab },
            set: { newValue in
                if newValue == .add {
                    Haptics.impact()
                    addExpenseMode = .normal
                } else if newValue == selectedTab {
                    TabReselection.shared.reselect(newValue)
                } else {
                    selectedTab = newValue
                }
            }
        )
    }

    /// `.prominent` (iOS 27+) renders Add as its own pill, filled with the
    /// app tint (brand colour), detached from the navigation tab group.
    /// On iOS 26 `.search` is the closest equivalent: a separate pill.
    private var addTabRole: TabRole {
        if #available(iOS 27.0, *) {
            return .prominent
        }
        return .search
    }

    /// The tracked renewal an offer would move on, when it extends one.
    private func renewalToExtend(_ offer: RenewalOfferCenter.Offer) -> Renewal? {
        guard let id = offer.suggestion.extend?.id else { return nil }
        var d = FetchDescriptor<Renewal>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try? modelContext.fetch(d).first
    }

    var body: some View {
        TabView(selection: tabBinding) {
            Tab("Home", systemImage: "house.fill", value: TulaTab.home) {
                HomeView()
            }

            Tab("Stats", systemImage: "chart.bar.fill", value: TulaTab.stats) {
                StatsView()
            }

            Tab("Budgets", systemImage: "chart.pie.fill", value: TulaTab.budgets) {
                NavigationStack {
                    BudgetsView()
                }
            }

            Tab("Accounts", systemImage: "creditcard.fill", value: TulaTab.accounts) {
                NavigationStack {
                    CardsView()
                }
            }

            Tab(Self.addTabTitle, systemImage: "plus", value: TulaTab.add, role: addTabRole) {
                // Never shown: `tabBinding` presents the Add sheet instead
                // of selecting this tab. Kept non-empty so the tab is valid.
                Color.tulaBackground.ignoresSafeArea()
            }
            // The role is used purely for the separated, brand-tinted
            // placement; the explicit label/hint stop VoiceOver describing
            // it as search on the fallback path.
            .accessibilityLabel("Add expense")
            .accessibilityHint("Opens the new expense form")
        }
        .minimizesTabBarOnScroll()
        .background {
            AddTabSelectionGuard(addTabTitle: Self.addTabTitle) {
                Haptics.impact()
                addExpenseMode = .normal
            }
        }
        // Keeps the off-main-thread spending index in step with the store.
        .background { SpendingIndexFeeder() }
        .sheet(item: $addExpenseMode) { mode in
            AddEntrySheet(openCameraOnAppear: mode == .scan)
                .presentationSizing(.page)
                // The sheet's own colour from its first frame: no white
                // flash while the form lays out.
                .presentationBackground(Color.tulaBackground)
        }
        .sheet(item: $planSheet, onDismiss: { planSheetTick += 1 }) { sheet in
            planSheetContent(sheet)
        }
        // "Remind before it ends?" after saving a payment that looks like a renewal.
        .sheet(item: $renewalOffers.pending) { offer in
            RenewalFormView(existing: renewalToExtend(offer), offer: offer)
        }
        .task {
            RenewalAttachments.pruneOrphans(context: modelContext)
        }
        .modifier(StatementRevealHost(launchFinished: launchAnimationDone) { planSheetTick += 1 })
        .modifier(AppMessagePages(launchFinished: launchAnimationDone, select: { selectedTab = $0 }) { planSheetTick += 1 })
        .overlay { AppNoticeOverlay() }
        .task(id: planSheetTrigger) {
            try? await Task.sleep(for: .seconds(1.2))
            evaluatePlanSheet()
        }
        // Handle deep links from widgets. `tula://add` opens the Add
        // Expense sheet directly. `tula://voice` keeps the user on Home
        // and posts a notification that the QuickLogBar listens to —
        // starting voice capture without manual tap.
        // Local saves schedule an encrypted sync shortly after; sync's own saves don't.
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { note in
            guard (note.object as? ModelContext)?.author != CloudSyncCenter.author else { return }
            CloudSyncCenter.shared.scheduleSoon(container: modelContext.container)
        }
        .onOpenURL { url in
            if GoogleSignInFlow.handle(url) { return }
            if !launchAnimationDone { launchAnimationDone = true }
            handleDeepLink(url)
        }
        .paywallSheet(isPresented: $showingPrivacyPaywall, highlight: .pro)
        .onReceive(NotificationCenter.default.publisher(for: .tulaShowPrivacyPaywall)) { _ in
            showingPrivacyPaywall = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .tulaDeviceShaken)) { _ in
            guard PrivacySettings.shakeToHide, !PrivacySession.shared.isLocked else { return }
            HideNumbersToggle.toggle { WidgetRefresh.refresh(using: modelContext) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tulaQuickAction)) { note in
            if let url = note.object as? URL {
                appDelegate.pendingShortcutURL = nil
                // Widget Quick Add parks the same URL; it's handled now.
                _ = QuickActionRouter.consumePending()
                if !launchAnimationDone { launchAnimationDone = true }
                handleDeepLink(url)
            }
        }
        .task {
            // Home-screen quick action, or a widget Quick Add tap whose
            // intent ran before this view subscribed (cold launch).
            guard let url = appDelegate.pendingShortcutURL ?? QuickActionRouter.consumePending()
            else { return }
            appDelegate.pendingShortcutURL = nil
            if !launchAnimationDone { launchAnimationDone = true }
            try? await Task.sleep(for: .seconds(0.5))
            handleDeepLink(url)
        }
    }

    // MARK: Plan sheets

    @ViewBuilder
    private func planSheetContent(_ sheet: RootPlanSheet) -> some View {
        switch sheet {
        case .updatedTerms:
            UpdatedTermsSheet {
                TulaLegal.recordAcceptance()
                planSheet = nil
            }
        case .grantEnding(let ending):
            TrialEndingSheet(ending: ending) {
                AppServices.shared.dismissGrantEnding()
                planSheet = nil
            }
        case .tulaAIConsent:
            AIConsentSheet(subject: .tulaAI) { decision in
                AIConsent.record(decision, for: .tulaAI)
                planSheet = nil
            }
        }
    }

    /// Only when nothing else is on screen: launch animation finished,
    /// onboarding done, no Add sheet.
    private func evaluatePlanSheet() {
        guard launchAnimationDone, onboardingComplete, scenePhase == .active,
              planSheet == nil, addExpenseMode == nil, !StatementReveal.shared.isActive, AppMessageCenter.shared.isIdle else { return }
        if TulaLegal.needsUpdatedTermsNotice(onboardingComplete: onboardingComplete) {
            planSheet = .updatedTerms
            return
        }
        if let ending = AppServices.shared.pendingGrantEnding {
            planSheet = .grantEnding(ending)
            return
        }
        let store = EntitlementsStore.shared
        let usesTulaAI = store.access(.tulaAi).isGranted || store.access(.scanCloud).isGranted
        if usesTulaAI, TulaAIBridge.transport != nil, AIConsent.decision(for: .tulaAI) == nil {
            planSheet = .tulaAIConsent
        }
    }

    private func handleDeepLink(_ url: URL) {
        guard url.scheme == "tula" else { return }
        StatementReveal.shared.finish()
        switch url.host {
        case "add":
            Haptics.impact()
            addExpenseMode = .normal
        case "voice":
            Haptics.impact()
            selectedTab = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                NotificationCenter.default.post(
                    name: .tulaStartVoiceCapture,
                    object: nil
                )
            }
        case "scan":
            Haptics.impact()
            addExpenseMode = .scan
        case "home":
            selectedTab = .home
        case RecurringAmountRouter.host:
            selectedTab = .home
            RecurringAmountRouter.open(url)
        case "stats":
            selectedTab = .stats
        case "budgets":
            selectedTab = .budgets
        default: break
        }
    }
}

// MARK: - Notifications

extension Notification.Name {
    /// Posted when the user taps the Voice button on the Quick Actions
    /// widget. The QuickLogBar on Home observes this and starts the
    /// microphone automatically.
    static let tulaStartVoiceCapture = Notification.Name("tula.startVoiceCapture")
    static let tulaStartReceiptScan = Notification.Name("tula.startReceiptScan")
    static let tulaQuickAction = QuickActionRouter.notification
    static let tulaExpenseSaved = Notification.Name("tula.expenseSaved")

    /// Posted when the user taps a gap-aware log reminder. HomeView observes
    /// this and opens the catch-up sheet, so the notification lands the user
    /// on the flow instead of on Home to go find it.
    static let tulaOpenCatchUp = Notification.Name("tula.openCatchUp")
}

private extension View {
    /// iOS 26 shrinks the bar to the current tab while scrolling down; Add stays beside it.
    @ViewBuilder
    func minimizesTabBarOnScroll() -> some View {
        if #available(iOS 26, *) {
            tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
    }
}
