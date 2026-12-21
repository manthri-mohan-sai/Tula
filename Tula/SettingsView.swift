import SwiftUI
import SwiftData
import WidgetKit
import UserNotifications
import UniformTypeIdentifiers

/// Top-level settings screen reached from the Home toolbar.
///
/// Reorganized into clear groups:
///   - **General**: currency, daily reminder
///   - **Alerts**: budget threshold notifications
///   - **Data**: accounts, categories, recurring
///   - **Privacy**: backup/restore
///   - **Tools**: export
///   - **About**: version footer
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
    @State private var showingAccounts = false
    @State private var showingCategories = false
    @State private var showingRecurring = false
    @State private var showingCurrencyPicker = false
    @State private var showingReminders = false
    @AppStorage(UserName.key) private var firstName: String = ""
    @State private var editingName = false
    @State private var nameDraft = ""
    @State private var showingBackup = false
    @State private var showingExport = false
    @State private var showingReceiptGallery = false
    @State private var showingTransfer = false
    @State private var showingImport = false
    @State private var showingOnboarding = false
    @State private var showingBackupFolderPicker = false
    @State private var customBackupFolderName: String? = BackupManager.customBackupDirectoryName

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
                planSection
                generalSection
                dataSection
                voiceSection
                aiSection
                toolsSection
                privacySection
                aboutSection
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showingAccounts) { AccountsView() }
            .sheet(isPresented: $showingCategories) { CategoriesView() }
            .sheet(isPresented: $showingRecurring) { RecurringRulesView() }
            .fullScreenCover(isPresented: $showingOnboarding) { OnboardingView() }
            .sheet(isPresented: $showingReminders) { RemindersView() }
            .sheet(isPresented: $showingBackup) { BackupRestoreView() }
            .sheet(isPresented: $showingExport) { ExportView() }
            .sheet(isPresented: $showingImport) { ImportView() }
            .fileImporter(
                isPresented: $showingBackupFolderPicker,
                allowedContentTypes: [.folder]
            ) { result in
                switch result {
                case .success(let url):
                    if BackupManager.setCustomBackupDirectory(url) {
                        customBackupFolderName = url.lastPathComponent
                    }
                case .failure:
                    break
                }
            }
            .sheet(isPresented: $showingCurrencyPicker) {
                CurrencyPickerView(selectedCode: $primaryCurrencyCode)
            }
            .sheet(isPresented: $showingReceiptGallery) {
                NavigationStack {
                    ReceiptGalleryView()
                }
            }
            .sheet(isPresented: $showingTransfer) {
                TransferFormView()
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
                    Image(systemName: "chevron.right")
                        .font(.tula(.caption2, weight: .semibold))
                        .foregroundStyle(.tertiary)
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
        content.title = "तुला"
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

    private var generalSection: some View {
        Section {
            settingsLinkRow(
                title: "Your Name",
                icon: "person.crop.circle.fill",
                color: .orange,
                trailing: firstName.isEmpty ? "Add" : firstName
            ) {
                nameDraft = firstName
                editingName = true
            }
            .alert("What should Tula call you?", isPresented: $editingName) {
                TextField("First name", text: $nameDraft)
                    .textContentType(.givenName)
                    .textInputAutocapitalization(.words)
                Button("Save") { firstName = UserName.firstName(from: nameDraft) ?? "" }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Used in Home's greeting. It stays on this phone.")
            }

            settingsLinkRow(
                title: "Currency",
                icon: "indianrupeesign.circle.fill",
                color: .green,
                trailing: "\(Currency.symbol(for: primaryCurrencyCode)) \(primaryCurrencyCode)"
            ) { showingCurrencyPicker = true }

            NavigationLink {
                // Pushed onto Settings' stack — don't nest another one.
                RemindersView(embedInNavigationStack: false)
            } label: {
                HStack {
                    settingsLabel("Notifications", icon: "bell.badge.fill", color: .red)
                    Spacer()
                    Text(notificationSummary)
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                }
            }

            // The तु calligraphy intro that plays on cold launch.
            // First-time users get the brand moment; long-time users
            // can opt out if they've seen it enough times.
            Toggle(isOn: $launchAnimationEnabled) {
                settingsLabel("Launch Animation", icon: "sparkles", color: Color.tulaBrandFallback)
            }

            Toggle(isOn: $hapticsEnabled) {
                settingsLabel("Haptics", icon: "iphone.radiowaves.left.and.right", color: .indigo)
            }

        } header: {
            Text("General")
                .font(.tula(.subheadline, weight: .medium))
        }
    }


    private var dataSection: some View {
        Section {
            settingsLinkRow(title: "Accounts", icon: "creditcard.fill", color: .blue) {
                showingAccounts = true
            }
            settingsLinkRow(title: "Categories", icon: "tag.fill", color: .pink) {
                showingCategories = true
            }
            settingsLinkRow(title: "Recurring", icon: "arrow.clockwise.circle.fill", color: .orange) {
                showingRecurring = true
            }
        } header: {
            Text("Data")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    private var voiceSection: some View {
        Section {
            // Tappable row that opens iOS Settings → Siri & Search → Tula.
            // We can't query Siri's authorization state from the app
            // (no public Apple API), so this row is explicitly a
            // navigation link to where the real toggle lives. The
            // trailing "iOS Settings" label + chevron remove any
            // ambiguity about it being a toggle vs a deep-link.
            Button {
                Haptics.tap()
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                HStack {
                    settingsLabel("Siri & Shortcuts", icon: "mic.fill", color: .indigo)
                    Spacer()
                    Text("iOS Settings")
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.tula(.caption, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } header: {
            Text("Voice")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("Configure Tula's Siri phrases in iOS Settings. Say \"Hey Siri, log expense in Tula\" to log without opening the app.")
                .font(.tula(.footnote))
        }
    }

    /// Tools section is for one-shot actions that act *on* the data —
    /// exports, deep links, etc. Backups stay in Privacy since they're
    /// about data safety, not data export.
    private var toolsSection: some View {
        Section {
            settingsLinkRow(title: "Receipt Gallery", icon: "photo.on.rectangle", color: .orange) {
                showingReceiptGallery = true
            }
            Picker(selection: $receiptAutoDeleteDays) {
                Text("Never").tag(0)
                Text("30 days").tag(30)
                Text("90 days").tag(90)
                Text("6 months").tag(180)
                Text("1 year").tag(365)
            } label: {
                settingsLabel("Auto-Delete Receipts",
                              icon: "clock.badge.xmark",
                              color: .orange)
            }
            // Menu style keeps the selected value compact on the trailing edge
            // so a long label + value don't wrap to a second line.
            .pickerStyle(.menu)
            settingsLinkRow(title: "Transfer", icon: "arrow.left.arrow.right", color: .blue) {
                showingTransfer = true
            }
            settingsLinkRow(title: "Export", icon: "square.and.arrow.up.fill", color: .teal) {
                showingExport = true
            }
            settingsLinkRow(title: "Import CSV", icon: "square.and.arrow.down.fill", color: .indigo) {
                showingImport = true
            }
        } header: {
            Text("Tools")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Group {
                if receiptAutoDeleteDays > 0 {
                    Text("Receipt images will be removed from expenses older than \(receiptAutoDeleteLabel.lowercased()). The expense record itself is kept.")
                } else {
                    Text("Save your expenses as a CSV spreadsheet or PDF report.")
                }
            }
            .font(.tula(.footnote))
        }
    }

    /// How many days to keep receipt images before auto-deleting.
    /// 0 = never delete (default).
    @AppStorage("receiptAutoDeleteDays") private var receiptAutoDeleteDays: Int = 0

    private var receiptAutoDeleteLabel: String {
        switch receiptAutoDeleteDays {
        case 0:   return "Never"
        case 30:  return "30 Days"
        case 90:  return "90 Days"
        case 180: return "6 Months"
        case 365: return "1 Year"
        default:  return "Never"
        }
    }

    private var privacySummary: String {
        switch PrivacySession.shared.lockMode {
        case .off: return PrivacyDisplay.shared.hideNumbers ? "Numbers hidden" : "Off"
        case .device: return AppLockManager.biometricTypeName
        case .pinOnly: return "PIN"
        case .pinAndBiometrics: return "PIN + \(AppLockManager.biometricTypeName)"
        }
    }

    private var privacySection: some View {
        Section {
            NavigationLink {
                PrivacySettingsView()
            } label: {
                HStack {
                    settingsLabel("Privacy & App Lock", icon: "hand.raised.fill", color: .blue)
                    Spacer()
                    Text(privacySummary)
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                }
            }

            settingsLinkRow(title: "Backup & Restore", icon: "externaldrive.fill", color: .gray) {
                showingBackup = true
            }

            Button {
                showingBackupFolderPicker = true
            } label: {
                HStack {
                    settingsLabel("Auto-Backup Location", icon: "folder.fill", color: .orange)
                    Spacer()
                    Text(customBackupFolderName ?? "Default")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.tula(.caption, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)

            if customBackupFolderName != nil {
                Button {
                    BackupManager.clearCustomBackupDirectory()
                    customBackupFolderName = nil
                } label: {
                    settingsLabel("Reset to Default Location", icon: "arrow.counterclockwise", color: .red)
                }
            }

        } header: {
            Text("Privacy")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Group {
                if let lastDate = BackupManager.lastAutoBackupDate {
                    Text("Auto-backup: \(lastDate.formatted(.relative(presentation: .named))). Keeps last 7 days on device.")
                } else {
                    Text("Auto-backup runs daily. Your data never leaves your device unless you share it.")
                }
            }
            .font(.tula(.footnote))
        }
    }


    // MARK: - Plan, account, AI

    private var planSection: some View {
        Section {
            NavigationLink {
                PlanSettingsView()
            } label: {
                HStack {
                    settingsLabel("Plan", icon: "crown.fill", color: Color.tulaBrandFallback)
                    Spacer()
                    Text(planSummary)
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                }
            }
            NavigationLink {
                AccountSettingsView(onAccountDeleted: { dismiss() })
            } label: {
                HStack {
                    settingsLabel("Account", icon: "person.crop.circle.fill", color: .gray)
                    Spacer()
                    if let tulaID = AppServices.shared.tulaID {
                        Text(tulaID)
                            .font(.tula(.subheadline).monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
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

    private var aiSection: some View {
        Section {
            NavigationLink {
                AISettingsView()
            } label: {
                settingsLabel("AI", icon: "sparkles", color: .indigo)
            }
            NavigationLink {
                ReportSettingsView()
            } label: {
                settingsLabel("Reports", icon: "calendar.badge.checkmark", color: .teal)
            }
        } header: {
            Text("AI & reports")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    private var aboutSection: some View {
        Section {
            HStack {
                settingsLabel("Version", icon: "info.circle.fill", color: .gray)
                Spacer()
                Text(appVersion)
                    .foregroundStyle(.secondary)
            }
            settingsLinkRow(title: "Replay Onboarding", icon: "arrow.counterclockwise.circle.fill", color: .purple) {
                showingOnboarding = true
            }
            settingsLinkRow(title: "Terms of Service", icon: "doc.text.fill", color: .gray) {
                openURL(TulaLegal.termsURL)
            }
            settingsLinkRow(title: "Privacy Policy", icon: "hand.raised.fill", color: .blue) {
                openURL(TulaLegal.privacyURL)
            }
        } header: {
            Text("About")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            HStack {
                Spacer()
                // Tagline. Previously .tertiary which was barely
                // readable — at the bottom of a scroll where the
                // user has visually "arrived," the brand line
                // deserves to be legible, not whispered.
                Text("तुला · Balance your spend")
                    .font(.tula(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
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
                Image(systemName: "chevron.right")
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                    Text("Indian Rupee uses Indian-style grouping (1,25,000); other currencies use Western grouping (125,000).")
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
                    Text("Applies across the entire app and all widgets. Themes and app icons other than Saffron are part of Plus.")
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
                                Text("तुला")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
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
            detail: "Go back to Settings > Smart Parsing > Configure, paste the key, and tap Save."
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
                    Text("The free tier includes 1,500 requests/day — more than enough for personal expense tracking. Your key is stored only on your device.")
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
