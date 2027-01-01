import SwiftUI
import UserNotifications
import SwiftData

struct RemindersView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var context

    @AppStorage("reminderEnabled") private var reminderEnabled: Bool = false
    @AppStorage("reminderHour") private var reminderHour: Int = 21
    @AppStorage("reminderMinute") private var reminderMinute: Int = 0

    @AppStorage("summaryEnabled") private var summaryEnabled: Bool = false
    @AppStorage("summaryHour") private var summaryHour: Int = 21
    @AppStorage("summaryMinute") private var summaryMinute: Int = 0

    @AppStorage("budgetAlertsEnabled") private var budgetAlertsEnabled: Bool = false
    @AppStorage(ReviewNotifications.enabledKey) private var reviewPromptsEnabled: Bool = true
    @AppStorage(PushCenter.newsKey) private var newsEnabled: Bool = false
    @AppStorage(NudgeCenter.toneKey) private var nudgeTone: NudgeTone = .playful

    @State private var authStatus: UNAuthorizationStatus = .notDetermined
    @State private var showingDeniedAlert = false

    /// When `true` (the default) the view provides its own `NavigationStack`
    /// and a Done button, for presentation as a sheet. Pass `false` when
    /// pushing from an existing stack (Settings) to avoid nested bars.
    let embedInNavigationStack: Bool

    init(embedInNavigationStack: Bool = true) {
        self.embedInNavigationStack = embedInNavigationStack
    }

    private var reminderTime: Date {
        var c = Calendar.current.dateComponents([.year, .month, .day], from: .now)
        c.hour = reminderHour; c.minute = reminderMinute
        return Calendar.current.date(from: c) ?? .now
    }

    private var summaryTime: Date {
        var c = Calendar.current.dateComponents([.year, .month, .day], from: .now)
        c.hour = summaryHour; c.minute = summaryMinute
        return Calendar.current.date(from: c) ?? .now
    }

    private var permissionDenied: Bool { authStatus == .denied }

    var body: some View {
        if embedInNavigationStack {
            NavigationStack {
                content
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { dismiss() }
                        }
                    }
            }
        } else {
            content
        }
    }

    private var content: some View {
        List {
            if permissionDenied {
                deniedSection
            }

            nudgesSection

            Section {
                Toggle("Log Reminder", isOn: $reminderEnabled)
                    .disabled(permissionDenied)
                    .onChange(of: reminderEnabled) { _, enabled in
                        if enabled {
                            requestAndScheduleReminder()
                        } else {
                            NotificationManager.cancelDailyReminder()
                            Haptics.tap()
                        }
                    }

                if reminderEnabled {
                    DatePicker(
                        "Time",
                        selection: Binding(
                            get: { reminderTime },
                            set: { newDate in
                                let comps = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                                reminderHour = comps.hour ?? 21
                                reminderMinute = comps.minute ?? 0
                                NotificationManager.scheduleLogReminder(at: reminderHour, minute: reminderMinute)
                            }
                        ),
                        displayedComponents: .hourAndMinute
                    )
                }
            } header: {
                Text("Log Reminder")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                Group {
                    if reminderEnabled {
                        Text("A daily reminder to log any expenses you might have missed.")
                    } else {
                        Text("Get a daily reminder to log missed expenses at a time you choose.")
                    }
                }
                .font(.tula(.footnote))
            }

            Section {
                Toggle("Daily Summary", isOn: $summaryEnabled)
                    .disabled(permissionDenied)
                    .onChange(of: summaryEnabled) { _, enabled in
                        if enabled {
                            requestAndScheduleSummary()
                        } else {
                            NotificationManager.cancelDailySummary()
                            Haptics.tap()
                        }
                    }

                if summaryEnabled {
                    DatePicker(
                        "Time",
                        selection: Binding(
                            get: { summaryTime },
                            set: { newDate in
                                let comps = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                                summaryHour = comps.hour ?? 21
                                summaryMinute = comps.minute ?? 0
                                NotificationManager.scheduleDailySummary(at: summaryHour, minute: summaryMinute, context: context)
                            }
                        ),
                        displayedComponents: .hourAndMinute
                    )
                }
            } header: {
                Text("Daily Summary")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Group {
                        if summaryEnabled {
                            Text("A personalised daily recap of your top categories, budgets, and spending against your average.")
                        } else {
                            Text("Get a personalised daily recap of your top categories, budgets, and spending against your average at a time you choose.")
                        }
                    }
                    .font(.tula(.footnote))
                }
            }

            Section {
                Toggle("Budget Alerts", isOn: Binding(
                    get: { budgetAlertsEnabled },
                    set: { toggleBudgetAlerts(to: $0) }
                ))
                .disabled(permissionDenied)
            } header: {
                Text("Budget Alerts")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                Group {
                        if budgetAlertsEnabled {
                            Text("Alerts you when a budget reaches \(BudgetAttention.percentText) or goes over. Adjust this threshold in Budgets.")
                        } else {
                            Text("Budget alerts are off. Turn this on to get notified when a budget reaches \(BudgetAttention.percentText) or goes over.")
                        }
                    }.font(.tula(.footnote))
            }

            Section {
                Toggle("Ask About New Bank Spends", isOn: $reviewPromptsEnabled)
                    .disabled(permissionDenied)
            } header: {
                Text("Bank Alerts")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                Text("Asks you to pick a category when a bank alert doesn’t have one. Touch and hold the notification to choose—Tula remembers the merchant next time.")
                    .font(.tula(.footnote))
            }

            Section {
                Toggle("News and Offers", isOn: Binding(
                    get: { newsEnabled },
                    set: { toggleNews(to: $0) }
                ))
                // Off always works: it also stops the ones shown in the app.
                .disabled(permissionDenied && !newsEnabled)
            } header: {
                Text("From Tula")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                Text("New features and the occasional offer. Off until you turn it on.")
                    .font(.tula(.footnote))
            }
        }
        .countsUse(.reminders)
        .tulaSettingsList("Notifications")
        .task {
            await refreshAuthStatus()
        }
        .onChange(of: scenePhase) { _, phase in
            // The user may have flipped the switch in iOS Settings while we
            // were in the background; re-query so the toggles un-disable.
            if phase == .active {
                Task { await refreshAuthStatus() }
            }
        }
        .alert("Notifications are off", isPresented: $showingDeniedAlert) {
            Button("Open Settings") { openSystemSettings() }
            Button("Not Now", role: .cancel) { }
        } message: {
            Text("Tula can't send reminders until notifications are allowed in iOS Settings.")
        }
    }

    private var nudgesSection: some View {
        Section {
            Picker("Style", selection: $nudgeTone) {
                ForEach(NudgeTone.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(permissionDenied)
            .onChange(of: nudgeTone) { _, _ in
                Haptics.selection()
                updateNudges()
            }
        } header: {
            Text("Nudges")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text(nudgeFooter)
                .font(.tula(.footnote))
        }
    }

    private var nudgeFooter: String {
        let limit = "Up to once a day and three times a week. Paused while notification details or amounts are hidden."
    return switch nudgeTone {
    case .playful: "\u{201C}Food delivery, 4 times in 7 days. Your kitchen is asking about you.\u{201D} \(limit)"
    case .simple: "\u{201C}Food delivery: 4 times in 7 days. That\u{2019}s more than your usual week.\u{201D} \(limit)"
    case .essentials: "No nudges. Bills, budgets, and other alerts still arrive."
    }
    }

    private func updateNudges() {
        Task {
            if nudgeTone != .essentials, authStatus == .notDetermined {
                _ = await NotificationManager.requestAuthorization()
                await refreshAuthStatus()
            }
            await NudgeCenter.updateAllowed()
            NudgeCenter.refresh(using: context)
        }
    }

    /// Shown at the top (not buried below the toggles) so the reason the
    /// controls are disabled is the first thing the user reads.
    private var deniedSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                Image(systemName: "bell.slash.fill")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                Text("Notifications are off for Tula. Open iOS Settings to enable them.")
                    .foregroundStyle(.primary)
            }
            .accessibilityElement(children: .combine)

            SettingsActionRow(title: "Open iOS Settings") { openSystemSettings() }
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func refreshAuthStatus() async {
        authStatus = await NotificationManager.currentStatus()
    }

    /// Surfaces a denial instead of silently snapping the toggle off.
    private func handleDenied() {
        Haptics.warning()
        if authStatus == .denied {
            showingDeniedAlert = true
        }
    }

    private func requestAndScheduleReminder() {
        Task {
            let granted = await NotificationManager.requestAuthorization()
            await refreshAuthStatus()
            if granted {
                NotificationManager.scheduleLogReminder(at: reminderHour, minute: reminderMinute)
                Haptics.success()
            } else {
                reminderEnabled = false
                handleDenied()
            }
        }
    }

    private func toggleBudgetAlerts(to newValue: Bool) {
        if newValue {
            Task {
                let granted = await NotificationManager.requestAuthorization()
                await refreshAuthStatus()
                if granted {
                    budgetAlertsEnabled = true
                    Haptics.success()
                } else {
                    handleDenied()
                }
            }
        } else {
            budgetAlertsEnabled = false
            NotificationManager.resetAllBudgetAlertFlags()
            Haptics.tap()
        }
    }

    private func toggleNews(to newValue: Bool) {
        guard newValue else {
            newsEnabled = false
            PushCenter.shared.newsChanged()
            Haptics.tap()
            return
        }
        Task {
            let granted = await NotificationManager.requestAuthorization()
            await refreshAuthStatus()
            if granted {
                newsEnabled = true
                PushCenter.shared.newsChanged()
                Haptics.success()
            } else {
                handleDenied()
            }
        }
    }

    private func requestAndScheduleSummary() {
        Task {
            let granted = await NotificationManager.requestAuthorization()
            await refreshAuthStatus()
            if granted {
                NotificationManager.scheduleDailySummary(at: summaryHour, minute: summaryMinute, context: context)
                Haptics.success()
            } else {
                summaryEnabled = false
                handleDenied()
            }
        }
    }
}
