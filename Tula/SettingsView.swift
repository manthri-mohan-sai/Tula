import SwiftUI
import SwiftData
import WidgetKit
import UserNotifications
import UniformTypeIdentifiers

/// Top-level settings screen reached from the Home toolbar.
///
/// Groups, top to bottom:
///   - Account and Plan
///   - **General**: accounts, currency, categories, recurring
///   - **Data**: reports, backup, export, import, receipts
///   - **AI & Privacy**: AI, privacy and app lock, privacy policy
///   - **App**: notifications, Siri, haptics, launch animation
///   - **About**: version, onboarding, terms
struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @AppStorage("primaryCurrencyCode") private var primaryCurrencyCode: String = "INR"
    @AppStorage("reminderEnabled") private var reminderEnabled: Bool = false
    @AppStorage("reminderHour") private var reminderHour: Int = 21
    @AppStorage("reminderMinute") private var reminderMinute: Int = 0
    @AppStorage("summaryEnabled") private var summaryEnabled: Bool = false
    @AppStorage("summaryHour") private var summaryHour: Int = 21
    @AppStorage("summaryMinute") private var summaryMinute: Int = 0
    @AppStorage("budgetAlertsEnabled") private var budgetAlertsEnabled: Bool = false
    @AppStorage("themePresetID") private var themePresetID: String = "saffron"
    @AppStorage("launchAnimationEnabled") private var launchAnimationEnabled: Bool = true
    @AppStorage(Haptics.enabledKey) private var hapticsEnabled: Bool = true

    @State private var showingThemePicker = false
    @State private var themeBeforeEdit: String = ""
    @State private var showingThemeRestartAlert = false
    @State private var showingCurrencyPicker = false
    @State private var showingReminders = false
    @AppStorage(UserName.key) private var firstName: String = ""
    @AppStorage(UserName.lastKey) private var lastName: String = ""
    /// Pages pushed onto Settings' stack. Rows are buttons rather than NavigationLinks so every row draws the same chevron.
    @State private var route: SettingsRoute?
    @State private var showingOnboarding = false

    private var notificationSummary: String {
        let count = [reminderEnabled, summaryEnabled, budgetAlertsEnabled].filter { $0 }.count
        switch count {
        case 0: return "Off"
        case 3: return "All On"
        case 1:
            if reminderEnabled { return "Reminder" }
            if summaryEnabled { return "Summary" }
            return "Budget"
        default:
            var parts: [String] = []
            if reminderEnabled { parts.append("Reminder") }
            if summaryEnabled { parts.append("Summary") }
            if budgetAlertsEnabled { parts.append("Budget") }
            return parts.joined(separator: " & ")
        }
    }

    var body: some View {
        NavigationStack {
            List {
                // themeSection — parked for now
                accountSection
                generalSection
                repeatingSection
                dataSection
                aiPrivacySection
                appSection
                aboutSection
            }
            // Canvas row rhythm: 56pt for one line; rows with a subtitle grow to fit.
            .environment(\.defaultMinListRowHeight, 56)
            .scrollContentBackground(.hidden)
            .background { TulaSettingsBackground() }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .fullScreenCover(isPresented: $showingOnboarding) { OnboardingView() }
            .sheet(isPresented: $showingReminders) { RemindersView() }
            .navigationDestination(item: $route) { route in
                switch route {
                case .account: AccountSettingsView(onAccountDeleted: { dismiss() })
                case .plan: PlanSettingsView()
                case .deliveries: DeliveriesView()
                case .renewals: RenewalsView()
                case .reports: ReportSettingsView()
                case .ai: AISettingsView()
                case .privacy: PrivacySettingsView()
                // Pushed onto Settings' stack — don't nest another one.
                case .notifications: RemindersView(embedInNavigationStack: false)
                case .siri: SiriShortcutsView()
                case .accounts: AccountsView(pushed: true)
                case .categories: CategoriesView(pushed: true)
                case .recurring: RecurringRulesView(pushed: true)
                case .backup: CloudBackupView()
                case .export: ExportView(pushed: true)
                case .importCSV: ImportView(pushed: true)
                case .receipts: ReceiptGalleryView(pushed: true)
                }
            }
            .sheet(isPresented: $showingCurrencyPicker) {
                CurrencyPickerView(selectedCode: $primaryCurrencyCode)
            }
        }
    }

    // MARK: - Sections

    private var currentThemeName: String {
        TulaTheme.presets.first { $0.id == themePresetID }?.name ?? "Saffron"
    }

    private var themeSection: some View {
        Section {
            Button {
                Haptics.tap()
                themeBeforeEdit = themePresetID
                showingThemePicker = true
            } label: {
                HStack {
                    HStack(spacing: Spacing.md) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.tulaBrandFallback)
                                .frame(width: 28, height: 28)
                            Image(systemName: "paintpalette.fill")
                                .font(.tula(.subheadline, weight: .medium))
                                .foregroundStyle(.white)
                        }
                        Text("Theme")
                            .foregroundStyle(.primary)
                    }
                    Spacer()
                    Text(currentThemeName)
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showingThemePicker, onDismiss: {
                if themePresetID != themeBeforeEdit {
                    showingThemeRestartAlert = true
                }
            }) {
                ThemePickerView(selectedID: $themePresetID)
            }
            .alert("Restart to apply theme", isPresented: $showingThemeRestartAlert) {
                Button("Restart Now") {
                    scheduleReopenAndExit()
                }
                Button("Later", role: .cancel) { }
            } message: {
                Text("Tula will close and reopen with your new theme.")
            }
        } header: {
            Text("Appearance")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    private func scheduleReopenAndExit() {
        let content = UNMutableNotificationContent()
        content.title = "Tula"
        content.body = "Tap to reopen with your new theme."
        content.sound = nil

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.5, repeats: false)
        let request = UNNotificationRequest(identifier: "theme-restart", content: content, trigger: trigger)

        UNUserNotificationCenter.current().add(request) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                exit(0)
            }
        }
    }

    // MARK: Account and plan

    private var accountSection: some View {
        Section {
            settingsLinkRow(
                title: "Profile",
                icon: "person.crop.circle.fill",
                color: .gray,
                trailing: UserName.fullName(first: firstName, last: lastName) ?? "Add your name"
            ) { route = .account }
            settingsLinkRow(title: "Plan", icon: "crown.fill", color: Color.tulaBrandFallback, trailing: planSummary) {
                route = .plan
            }
        }
    }

    private var planSummary: String {
        let current = EntitlementsStore.shared.current
        switch current.source {
        case .trial: return "Pro trial"
        case .promo: return "\(current.plan.displayName) · code"
        default: return current.plan.displayName
        }
    }

    // MARK: General

    private var generalSection: some View {
        Section {
            settingsLinkRow(title: "Accounts", icon: "creditcard.fill", color: .blue) {
                route = .accounts
            }
            settingsLinkRow(
                title: "Currency",
                icon: Currency.signSymbol(for: primaryCurrencyCode),
                color: .green,
                trailing: "\(Currency.symbol(for: primaryCurrencyCode)) \(primaryCurrencyCode)"
            ) { showingCurrencyPicker = true }
            settingsLinkRow(title: "Categories", icon: "tag.fill", color: .pink) {
                route = .categories
            }
        } header: {
            Text("General")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    // MARK: Repeating

    private var repeatingSection: some View {
    Section {
        settingsLinkRow(title: "Recurring Payments", icon: "repeat", color: .orange) {
            route = .recurring
        }
        settingsLinkRow(title: "Daily Deliveries", icon: "shippingbox.fill", color: .brown) {
            route = .deliveries
        }
        settingsLinkRow(title: "Renewals", icon: "shield.fill", color: .indigo) {
            route = .renewals
        }
    } header: {
        Text("Repeating")
            .font(.tula(.subheadline, weight: .medium))
    }
}

    // MARK: Data

    private var dataSection: some View {
        Section {
            settingsLinkRow(title: "Reports", icon: "calendar.badge.checkmark", color: .teal) { route = .reports }

            settingsLinkRow(title: "Backup & Sync", icon: "externaldrive.fill", color: .gray) {
                route = .backup
            }

            settingsLinkRow(title: "Export", icon: "square.and.arrow.up.fill", color: .teal) {
                route = .export
            }
            settingsLinkRow(title: "Import", icon: "square.and.arrow.down.fill", color: .indigo) {
                route = .importCSV
            }

            settingsLinkRow(title: "Receipt Gallery", icon: "photo.on.rectangle", color: .orange) {
                route = .receipts
            }
            Picker(selection: autoDeleteSelection) {
                Text("Never").tag(0)
                Text("30 Days").tag(30)
                Text("90 Days").tag(90)
                Text("6 Months").tag(180)
                Text("1 Year").tag(365)
            } label: {
                settingsLabel("Auto-Delete Receipts", icon: "clock.badge.xmark", color: .orange)
            }
            // Menu style keeps the selected value compact on the trailing edge
            // so a long label + value don't wrap to a second line.
            .pickerStyle(.menu)
            .alert("Remove older receipt photos?", isPresented: Binding(
                get: { pendingAutoDelete != nil },
                set: { if !$0 { pendingAutoDelete = nil } }
            ), presenting: pendingAutoDelete) { days in
                Button("Remove", role: .destructive) { receiptAutoDeleteDays = days }
                Button("Cancel", role: .cancel) {}
            } message: { days in
                Text("Receipt photos older than \(Self.autoDeleteLabel(days).lowercased()) will be deleted from \(CloudSyncCenter.shared.isEnabled ? "your devices and the cloud" : "this device"). Your expenses are kept. This can\u{2019}t be undone.")
            }
        } header: {
            Text("Data")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            if receiptAutoDeleteDays > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Receipt photos older than \(receiptAutoDeleteLabel) are removed from this device and the cloud. Your expenses are kept. Syncs across your devices.")
                        .font(.tula(.footnote))
                }
            }
        }
    }

    /// How many days to keep receipt images before auto-deleting.
    /// 0 = never delete (default).
    @AppStorage("receiptAutoDeleteDays") private var receiptAutoDeleteDays: Int = 0

    /// Turning auto-delete on or shortening it removes photos for good, so it's confirmed first.
    @State private var pendingAutoDelete: Int?

    private var autoDeleteSelection: Binding<Int> {
        Binding(
            get: { receiptAutoDeleteDays },
            set: { days in
                if days > 0, receiptAutoDeleteDays == 0 || days < receiptAutoDeleteDays {
                    pendingAutoDelete = days
                } else {
                    receiptAutoDeleteDays = days
                }
            }
        )
    }

    private var receiptAutoDeleteLabel: String { Self.autoDeleteLabel(receiptAutoDeleteDays) }

    private static func autoDeleteLabel(_ days: Int) -> String {
        switch days {
        case 0:   return "Never"
        case 30:  return "30 Days"
        case 90:  return "90 Days"
        case 180: return "6 Months"
        case 365: return "1 Year"
        default:  return "Never"
        }
    }

    // MARK: AI and privacy

    private var aiPrivacySection: some View {
        Section {
            settingsLinkRow(title: "Tula AI", icon: "sparkles", color: Color.tulaBrandFallback, trailing: AIReaderUsage.summary) { route = .ai }
            settingsLinkRow(title: "Privacy & App Lock", icon: "hand.raised.fill", color: .blue, trailing: privacySummary) {
                route = .privacy
            }
            
        } header: {
            Text("AI & Privacy")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    private var privacySummary: String {
        switch PrivacySession.shared.lockMode {
        case .off: return PrivacyDisplay.shared.hideNumbers ? "Amounts Hidden" : "Off"
        case .device: return AppLockManager.biometricTypeName
        case .pinOnly: return "PIN"
        case .pinAndBiometrics: return "PIN + \(AppLockManager.biometricTypeName)"
        }
    }

    // MARK: App

    private var appSection: some View {
        Section {
            settingsLinkRow(title: "Notifications", icon: "bell.badge.fill", color: .red, trailing: notificationSummary) {
                route = .notifications
            }
            settingsLinkRow(title: "Siri & Shortcuts", icon: "mic.fill", color: .indigo) { route = .siri }
            Toggle(isOn: $hapticsEnabled) {
                settingsLabel("Haptics", icon: "iphone.radiowaves.left.and.right", color: .indigo)
            }
            // The intro that plays on cold launch; long-time users can turn it off.
            Toggle(isOn: $launchAnimationEnabled) {
                settingsLabel("Launch Animation", icon: "sparkles", color: Color.tulaBrandFallback)
            }
        } header: {
            Text("App")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    // MARK: About

    private var aboutSection: some View {
        Section {
            HStack {
                settingsLabel("Version", icon: "info.circle.fill", color: .gray)
                Spacer()
                Text(appVersion)
                    .foregroundStyle(.secondary)
            }
            Button {
                Haptics.tap()
                showingOnboarding = true
            } label: {
                HStack {
                    HStack(spacing: Spacing.md) {
                        onboardingTile
                        Text("Replay Onboarding").foregroundStyle(.primary)
                    }
                    Spacer()
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            legalRow(title: "Privacy Policy", icon: "doc.text.magnifyingglass", color: .blue, url: TulaLegal.privacyURL)
            legalRow(title: "Terms of Service", icon: "doc.text.fill", color: .gray, url: TulaLegal.termsURL)
        } header: {
            Text("About")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            HStack(spacing: 6) {
                TulaMark()
                    .frame(height: 12)
                    .accessibilityHidden(true)
                Text("Tula · Money, in balance.")
                    .font(.tula(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Spacing.md)
        }
    }

    /// Version string from the bundle. Falls back to "1.0" if missing —
    /// matches the previous hardcoded value so older test builds still
    /// read sensibly.
    private var appVersion: String {
        let dict = Bundle.main.infoDictionary
        let version = dict?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = dict?["CFBundleVersion"] as? String
        if let build, build != version { return "\(version) (\(build))" }
        return version
    }

    // MARK: - Row Builders

    private var rowChevron: some View { SettingsChevron() }

    /// A row that opens one of Tula's pages in the in-app browser.
    private func legalRow(title: String, icon: String, color: Color, url: URL) -> some View {
        Link(destination: url) {
            HStack {
                settingsLabel(title, icon: icon, color: color)
                Spacer()
                rowChevron
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opensLegalPagesInApp()
    }

    private func settingsLinkRow(
        title: String,
        icon: String,
        color: Color,
        trailing: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack {
                settingsLabel(title, icon: icon, color: color)
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                rowChevron
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The Tula mark in white on the mark's own amber-to-ember gradient, the same size as the other tiles.
    private var onboardingTile: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(LinearGradient(colors: [Color(hex: "FFB02E"), Color(hex: "F2541B")],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 28, height: 28)
            .overlay {
                TulaMark(style: .glyph(.white))
                    .frame(width: 18)
                    .shadow(color: .black.opacity(0.18), radius: 0.5, x: 0, y: 0.5)
            }
            .accessibilityHidden(true)
    }

    private func settingsLabel(_ title: String, icon: String, color: Color) -> some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color)
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.white)
            }
            Text(title)
                .foregroundStyle(.primary)
        }
    }
}


// MARK: - Currency Picker

struct CurrencyPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedCode: String

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Currency.supported, id: \.self) { code in
                        Button {
                            Haptics.selection()
                            selectedCode = code
                            dismiss()
                        } label: {
                            HStack {
                                Text(Currency.symbol(for: code))
                                    .font(.tula(.title3, weight: .medium))
                                    .frame(width: 36, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Currency.longName(for: code))
                                        .foregroundStyle(.primary)
                                    Text(code)
                                        .font(.tula(.caption))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if code == selectedCode {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.tulaBrandFallback)
                                        .fontWeight(.semibold)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text("Rupees group as 1,25,000; other currencies as 125,000.")
                        .font(.tula(.footnote))
                }
            }
            .navigationTitle("Currency")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Theme Picker

struct ThemePickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedID: String
    @State private var showingPaywall = false

    /// Themes and their app icons are Plus; the default preset is free.
    private func access(_ preset: ThemePreset) -> PlanAccess {
        EntitlementsStore.shared.themeAccess(presetID: preset.id,
                                             defaultPresetID: TulaTheme.presets[0].id)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 4), spacing: 20) {
                        ForEach(TulaTheme.presets) { preset in
                            Button {
                                guard access(preset).isGranted || preset.id == selectedID else {
                                    Haptics.tap()
                                    showingPaywall = true
                                    return
                                }
                                Haptics.selection()
                                withAnimation(.snappy(duration: 0.25)) {
                                    selectedID = preset.id
                                    TulaTheme.select(preset)
                                }
                                WidgetCenter.shared.reloadAllTimelines()
                            } label: {
                                VStack(spacing: 8) {
                                    Circle()
                                        .fill(preset.color)
                                        .frame(width: 48, height: 48)
                                        .overlay {
                                            if preset.id == selectedID {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 16, weight: .bold))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                        .shadow(color: preset.color.opacity(preset.id == selectedID ? 0.5 : 0), radius: 6, y: 2)
                                        .overlay(alignment: .bottomTrailing) {
                                            if !access(preset).isGranted && preset.id != selectedID {
                                                Image(systemName: "lock.fill")
                                                    .font(.tula(.caption2, weight: .bold))
                                                    .foregroundStyle(.white)
                                                    .padding(4)
                                                    .background(Circle().fill(.black.opacity(0.55)))
                                                    .accessibilityLabel("Requires Plus")
                                            }
                                        }
                                    Text(preset.name)
                                        .font(.tula(.caption, weight: .medium))
                                        .foregroundStyle(preset.id == selectedID ? .primary : .secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)
                } footer: {
                    Text("Applies to the app and widgets. Themes and icons other than Saffron need Plus.")
                        .font(.tula(.footnote))
                }

                Section {
                    HStack {
                        Text("Preview")
                            .font(.tula(.subheadline, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(TulaTheme.presets.first { $0.id == selectedID }?.color ?? Color.tulaBrandFallback)
                            .frame(width: 80, height: 32)
                            .overlay {
                                TulaMark(style: .mono(.white))
                                    .frame(height: 16)
                            }
                    }
                }
            }
            .navigationTitle("Theme")
            .navigationBarTitleDisplayMode(.inline)
            .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Gemini API Key Tutorial

/// Step-by-step guide for obtaining a free Gemini API key from
/// Google AI Studio. Each step has a number, title, and description
/// with visual cues. A prominent "Open Google AI Studio" button at
/// the bottom links directly to the key creation page.
struct GeminiAPIKeyTutorialView: View {
    @Environment(\.dismiss) private var dismiss

    private let steps: [(icon: String, title: String, detail: String)] = [
        (
            icon: "globe",
            title: "Open Google AI Studio",
            detail: "Navigate to aistudio.google.com and sign in with your Google account."
        ),
        (
            icon: "key.fill",
            title: "Go to API Keys",
            detail: "Click on \"API Keys\" in the left sidebar menu."
        ),
        (
            icon: "plus.circle.fill",
            title: "Create API Key",
            detail: "Click the \"Create API key\" button at the top of the dashboard."
        ),
        (
            icon: "folder.fill",
            title: "Select a Project",
            detail: "Choose the default Gemini project or pick an existing Google Cloud project."
        ),
        (
            icon: "doc.on.doc.fill",
            title: "Copy Your Key",
            detail: "Give your key a name if prompted, click \"Create key\", then copy the generated key to your clipboard."
        ),
        (
            icon: "checkmark.circle.fill",
            title: "Paste in Tula",
            detail: "Go to Settings › AI › Your own AI key, paste it and tap Save."
        )
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    // Header
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        HStack(spacing: Spacing.sm) {
                            Image(systemName: "sparkle")
                                .font(.tula(.title2, weight: .semibold))
                                .foregroundStyle(.blue)
                            Text("Get Your Free API Key")
                                .font(.tula(.title2, weight: .bold))
                        }
                        Text("Gemini offers a generous free tier. Follow these steps to get your API key in under a minute.")
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, Spacing.xl)
                    .padding(.top, Spacing.lg)

                    // Steps
                    VStack(spacing: 0) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .top, spacing: Spacing.md) {
                                // Step number with connector line
                                VStack(spacing: 0) {
                                    ZStack {
                                        Circle()
                                            .fill(Color.blue.opacity(0.15))
                                            .frame(width: 36, height: 36)
                                        Text("\(index + 1)")
                                            .font(.tula(.subheadline, weight: .bold))
                                            .foregroundStyle(.blue)
                                    }
                                    if index < steps.count - 1 {
                                        Rectangle()
                                            .fill(Color.blue.opacity(0.15))
                                            .frame(width: 2)
                                            .frame(maxHeight: .infinity)
                                    }
                                }
                                .frame(width: 36)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Image(systemName: step.icon)
                                            .font(.tula(.subheadline, weight: .medium))
                                            .foregroundStyle(.blue)
                                            .frame(width: 18)
                                        Text(step.title)
                                            .font(.tula(.subheadline, weight: .semibold))
                                    }
                                    Text(step.detail)
                                        .font(.tula(.caption))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.bottom, Spacing.lg)
                            }
                        }
                    }
                    .padding(.horizontal, Spacing.xl)

                    // Open AI Studio button
                    Button {
                        if let url = URL(string: "https://aistudio.google.com/apikey") {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack(spacing: Spacing.sm) {
                            Image(systemName: "arrow.up.right.square.fill")
                                .font(.tula(.subheadline, weight: .semibold))
                            Text("Open Google AI Studio")
                                .font(.tula(.subheadline, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.blue)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .padding(.horizontal, Spacing.xl)

                    // Footnote
                    Text("The free tier includes 1,500 requests/day — more than enough for personal expense tracking. Your key is stored encrypted, and reaches your other phones only through encrypted sync.")
                        .font(.tula(.caption))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, Spacing.xl)
                        .padding(.bottom, Spacing.xl)
                }
            }
            .background(Color.tulaBackground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large])
    }
}

private enum SettingsRoute: Hashable {
    case account, plan, deliveries, renewals, reports, ai, privacy, notifications, siri
    case accounts, categories, recurring, backup, export, importCSV, receipts
}
