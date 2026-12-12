//
//  UseYourOwnKeyView.swift
//  Tula
//
//  Settings › AI › Advanced › "Use your own key" (BYOK, Plus and Pro).
//  The provider configuration UI moved here unchanged from SettingsView;
//  saving a key asks for the provider consent before any data is sent.
//

import SwiftUI

struct UseYourOwnKeyView: View {
    @AppStorage("smartParsingEnabled") private var smartParsingEnabled: Bool = true
    @AppStorage("appleFMEnabled", store: UserDefaults(suiteName: WidgetStorage.appGroupID))
    private var appleFMEnabled: Bool = false
    @AppStorage("selectedAIProvider", store: UserDefaults(suiteName: WidgetStorage.appGroupID))
    private var selectedProviderRaw: String = AIProvider.gemini.rawValue

    /// Result of the most recent "Test smart parsing" tap in Settings —
    /// nil while idle, populated after a test parse. Surfaces what
    /// Foundation Models actually returned (or an error reason).
    @State private var smartTestResult: String? = nil
    @State private var smartTestInFlight: Bool = false

    // Cloud AI config editing state
    @State private var cloudEndpoint: String = ""
    @State private var cloudAPIKey: String = ""
    @State private var cloudModel: String = ""
    @State private var showingCloudConfig: Bool = false

    // Gemini config editing state
    @State private var geminiEndpoint: String = ""
    @State private var geminiAPIKey: String = ""
    @State private var geminiModel: String = ""
    @State private var showingGeminiConfig: Bool = false
    @State private var showingAPIKeyTutorial: Bool = false
    @State private var showGeminiKey: Bool = false
    @State private var showCloudKey: Bool = false

    @State private var configVersion: Int = 0

    @State private var pendingConsent: AIConsent.Subject?
    @State private var overridesTulaAI: Bool = ByokPreferences.overridesTulaAI

    private var isPro: Bool { EntitlementsStore.shared.access(.tulaAi).isGranted }

    var body: some View {
        List {
            smartParsingSection
            if isPro {
                Section {
                    Toggle(isOn: $overridesTulaAI) {
                        settingsLabel("Use my key instead of Tula AI", icon: "key.horizontal.fill",
                                      color: Color.tulaBrandFallback)
                    }
                    .tint(Color.tulaBrandFallback)
                    .onChange(of: overridesTulaAI) { _, newValue in
                        ByokPreferences.overridesTulaAI = newValue
                    }
                } footer: {
                    Text("Off: Tula AI handles parsing and your key is a backup. On: your key goes first and Tula AI is the backup.")
                }
            }
            Section {
                ForEach(ByokProvider.allCases, id: \.self) { provider in
                    HStack {
                        Text("\(provider.companyName) (\(provider.productName))")
                        Spacer()
                        Text(consentLabel(provider))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { pendingConsent = .byok(provider) }
                }
            } header: {
                Text("Data sharing")
            } footer: {
                Text("Your key is stored on this device. With your key, requests go straight from your phone to the provider and you pay them directly.")
            }
        }
        .navigationTitle("Use your own key")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $pendingConsent) { subject in
            AIConsentSheet(subject: subject) { decision in
                AIConsent.record(decision, for: subject)
                pendingConsent = nil
                configVersion += 1
            }
        }
    }

    private func consentLabel(_ provider: ByokProvider) -> String {
        switch AIConsent.decision(for: .byok(provider)) {
        case .granted: return "Allowed"
        case .declined: return "Not allowed"
        case .none: return "Not asked"
        }
    }

    /// Presented after the key sheet has closed so the two sheets don't
    /// collide.
    private func askConsentIfNeeded(_ provider: ByokProvider) {
        guard AIConsent.decision(for: .byok(provider)) != .granted else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.6))
            pendingConsent = .byok(provider)
        }
    }

    /// Apple Foundation Models integration — opt-out toggle for letting
    /// Tula's parser fall back to on-device Apple Intelligence for
    /// inputs the rule-based parser can't categorize. Grayed out on
    /// devices without Apple Intelligence support, with a status footer
    /// explaining why.
    private var smartParsingSection: some View {
        Section {
            Toggle(isOn: $smartParsingEnabled) {
                settingsLabel("Smart parsing",
                              icon: "sparkle",
                              color: Color.tulaBrandFallback)
            }
            .tint(Color.tulaBrandFallback)

            if smartParsingEnabled {
                DisclosureGroup("Configuration") {
                    providerPickerSection
                        .id(configVersion)
                }
            }

            // Test row: actually fires the selected provider with a
            // sample sentence so the user gets a definitive yes/no.
            Button {
                runSmartParseTest()
            } label: {
                HStack {
                    settingsLabel("Test smart parsing",
                                  icon: "play.circle.fill",
                                  color: .indigo)
                    Spacer()
                    if smartTestInFlight {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!smartParsingEnabled || smartTestInFlight)

            if let result = smartTestResult {
                Text(result)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Your own key")
        } footer: {
            smartParsingFooter
        }
    }

    // MARK: - Provider Picker

    private var selectedProvider: AIProvider {
        get { AIProvider(rawValue: selectedProviderRaw) ?? .gemini }
        nonmutating set { selectedProviderRaw = newValue.rawValue }
    }

    private var providerPickerSection: some View {
        Group {
            // Apple Intelligence is an opt-in "Pro" option — its on-device model
            // isn't accurate enough to be a default. Off by default; when on it
            // becomes selectable below.
            Toggle(isOn: $appleFMEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Intelligence (Beta)")
                        .font(.subheadline.weight(.medium))
                    Text("On-device & private, but less accurate. Off by default.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .tint(Color.tulaBrandFallback)
            .onChange(of: appleFMEnabled) { _, isOn in
                // When turning it off, make sure we're not left selected on FM.
                if !isOn, selectedProvider == .appleFM {
                    selectedProviderRaw = AIProvider.gemini.rawValue
                }
            }

            let visibleProviders: [AIProvider] = appleFMEnabled ? [.appleFM, .gemini] : [.gemini]
            ForEach(visibleProviders) { provider in
                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        selectedProviderRaw = provider.rawValue
                        smartTestResult = nil
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: providerIcon(provider))
                            .font(.subheadline)
                            .foregroundStyle(provider == selectedProvider ? Color.tulaBrandFallback : .secondary)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(provider.displayName)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(provider.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        if provider == selectedProvider {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.tulaBrandFallback)
                                .font(.subheadline)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // Cloud config row — shown when a cloud provider is selected
            if selectedProvider == .openAI {
                cloudConfigRow
            }
            if selectedProvider == .gemini {
                geminiConfigRow
            }
        }
    }

    private func providerIcon(_ provider: AIProvider) -> String {
        if #available(iOS 26.0, *) {
            return provider.icon
        }
        return provider.iconFallback
    }

    // MARK: - Cloud Config

    private var cloudConfigRow: some View {
        Group {
            Button {
                let config = CloudAIConfig.load()
                cloudEndpoint = config.endpoint
                cloudAPIKey = config.apiKey
                cloudModel = config.model
                showingCloudConfig = true
            } label: {
                HStack {
                    settingsLabel("Configure",
                                  icon: "key.fill",
                                  color: .orange)
                    Spacer()
                    if CloudAIConfig.load().apiKey.isEmpty {
                        Text("Not set")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        Text("Configured")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showingCloudConfig) {
                cloudConfigSheet
            }
        }
    }

    private var cloudConfigSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://api.openai.com/v1/chat/completions", text: $cloudEndpoint)
                        .font(.subheadline)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    HStack {
                        if showCloudKey {
                            TextField("sk-...", text: $cloudAPIKey)
                                .font(.subheadline)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        } else {
                            SecureField("sk-...", text: $cloudAPIKey)
                                .font(.subheadline)
                                .textContentType(.password)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                        Button {
                            showCloudKey.toggle()
                        } label: {
                            Image(systemName: showCloudKey ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showCloudKey ? "Hide API key" : "Show API key")
                    }

                    TextField("gpt-4o-mini", text: $cloudModel)
                        .font(.subheadline)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("OpenAI-Compatible API")
                } footer: {
                    Text("Works with OpenAI, Azure OpenAI, and any OpenAI-compatible endpoint (Ollama, LM Studio, etc.). Your key is stored locally in the App Group.")
                }
            }
            .navigationTitle("Cloud AI Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingCloudConfig = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let config = CloudAIConfig(
                            endpoint: cloudEndpoint.trimmingCharacters(in: .whitespacesAndNewlines),
                            apiKey: cloudAPIKey.trimmingCharacters(in: .whitespacesAndNewlines),
                            model: cloudModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "gpt-4o-mini"
                                : cloudModel.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        config.save()
                        askConsentIfNeeded(.openAI)
                        showingCloudConfig = false
                        smartTestResult = nil
                        configVersion += 1
                    }
                    .fontWeight(.semibold)
                    .disabled(cloudAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Gemini Config

    private var geminiConfigRow: some View {
        Group {
            Button {
                let config = CloudAIConfig.loadGemini()
                geminiEndpoint = config.endpoint
                geminiAPIKey = config.apiKey
                geminiModel = config.model
                showingGeminiConfig = true
            } label: {
                HStack {
                    settingsLabel("Configure",
                                  icon: "key.fill",
                                  color: .blue)
                    Spacer()
                    if CloudAIConfig.loadGemini().apiKey.isEmpty {
                        Text("Not set")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        Text("Configured")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showingGeminiConfig) {
                geminiConfigSheet
            }

            Button {
                Haptics.tap()
                showingAPIKeyTutorial = true
            } label: {
                HStack {
                    settingsLabel("How to get API key",
                                  icon: "questionmark.circle.fill",
                                  color: .purple)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showingAPIKeyTutorial) {
                GeminiAPIKeyTutorialView()
            }
        }
    }

    private var geminiConfigSheet: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        if showGeminiKey {
                            TextField("AI...", text: $geminiAPIKey)
                                .font(.subheadline)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        } else {
                            SecureField("AI...", text: $geminiAPIKey)
                                .font(.subheadline)
                                .textContentType(.password)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                        Button {
                            showGeminiKey.toggle()
                        } label: {
                            Image(systemName: showGeminiKey ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showGeminiKey ? "Hide API key" : "Show API key")
                    }

                    TextField("gemini-2.5-flash", text: $geminiModel)
                        .font(.subheadline)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    TextField("https://generativelanguage.googleapis.com/v1beta/openai/chat/completions", text: $geminiEndpoint)
                        .font(.subheadline)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("Google Gemini API")
                } footer: {
                    Text("Get a free API key at aistudio.google.com/apikey. Gemini 2.5 Flash is recommended for speed and generous free limits.")
                }
            }
            .navigationTitle("Gemini Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingGeminiConfig = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let config = CloudAIConfig(
                            endpoint: geminiEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? CloudAIConfig.geminiDefault.endpoint
                                : geminiEndpoint.trimmingCharacters(in: .whitespacesAndNewlines),
                            apiKey: geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines),
                            model: geminiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "gemini-2.5-flash"
                                : geminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        config.saveAsGemini()
                        askConsentIfNeeded(.gemini)
                        showingGeminiConfig = false
                        smartTestResult = nil
                        configVersion += 1
                    }
                    .fontWeight(.semibold)
                    .disabled(geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    /// Fires the selected AI provider with a sample expense sentence and
    /// displays the result inline. Gives the user a deterministic
    /// way to verify parsing works on their device / with their key.
    private func runSmartParseTest() {
        guard SmartExpenseParser.isAvailable else {
            smartTestResult = "No AI provider configured. Add your Gemini API key."
            return
        }
        smartTestInFlight = true
        smartTestResult = nil
        Haptics.tap()

        let sample = "spent 350 on lunch with team at sagar ratna"
        let categories: [CategoryEntry] = [
            CategoryEntry(name: "Food", iconKey: "fork.knife"),
            CategoryEntry(name: "Groceries", iconKey: "basket.fill"),
            CategoryEntry(name: "Transport", iconKey: "car.fill"),
            CategoryEntry(name: "Shopping", iconKey: "bag.fill"),
            CategoryEntry(name: "Entertainment", iconKey: "tv.fill"),
            CategoryEntry(name: "Bills & Utilities", iconKey: "bolt.fill"),
            CategoryEntry(name: "Rent", iconKey: "house.fill"),
            CategoryEntry(name: "Health", iconKey: "cross.case.fill"),
            CategoryEntry(name: "Education", iconKey: "book.fill"),
            CategoryEntry(name: "Travel", iconKey: "suitcase.fill"),
            CategoryEntry(name: "Personal Care", iconKey: "scissors"),
            CategoryEntry(name: "Other", iconKey: "tag.fill")
        ]
        let startedAt = Date()

        Task {
            let parsed = await SmartExpenseParser.parse(
                sample,
                categories: categories
            )
            let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)

            await MainActor.run {
                smartTestInFlight = false
                if let parsed {
                    let amount = String(format: "%.0f", parsed.amount)
                    let merchant = parsed.merchant ?? "—"
                    let category = parsed.category ?? "—"
                    let providerLabel = selectedProvider.displayName
                    smartTestResult = """
                    ✓ Provider: \(providerLabel)
                    Input: "\(sample)"
                    Amount: ₹\(amount) · Merchant: \(merchant) · Category: \(category)
                    Round-trip: \(elapsed)ms
                    """
                    Haptics.success()
                } else {
                    let reason: String
                    switch selectedProvider {
                    case .appleFM:
                        reason = SmartExpenseParser.unavailableReason
                            ?? "Foundation Models call failed. Check Settings → Apple Intelligence."
                    case .openAI:
                        let config = CloudAIConfig.load()
                        if config.apiKey.isEmpty {
                            reason = "API key not configured. Tap 'Configure API' above."
                        } else {
                            reason = "Cloud AI call failed. Check your endpoint, key, and model."
                        }
                    case .gemini:
                        let config = CloudAIConfig.loadGemini()
                        if config.apiKey.isEmpty {
                            reason = "API key not configured. Tap 'Configure API' above."
                        } else {
                            reason = "Gemini call failed. Check your API key and model."
                        }
                    }
                    smartTestResult = "✗ \(reason)"
                    Haptics.warning()
                }
            }
        }
    }

    /// Footer copy explains current status: on, off, or unavailable
    /// (with a reason). Honest about limitations — users on iPhone 14
    /// shouldn't be left wondering why the toggle is gray.
    @ViewBuilder
    private var smartParsingFooter: some View {
        if smartParsingEnabled {
            switch selectedProvider {
            case .appleFM:
                if let reason = SmartExpenseParser.unavailableReason {
                    Text(reason)
                } else {
                    Text("Using on-device Apple Intelligence. Inputs never leave your device. Adds ~200-500ms for complex entries only.")
                }
            case .openAI:
                if CloudAIConfig.load().apiKey.isEmpty {
                    Text("Cloud AI selected but API key not configured. Tap 'Configure' to set up.")
                } else {
                    Text("Using cloud AI (\(CloudAIConfig.load().model)). Expense text is sent to the configured endpoint for parsing.")
                }
            case .gemini:
                if CloudAIConfig.loadGemini().apiKey.isEmpty {
                    Text("Gemini selected but API key not configured. Tap 'Configure' to set up.")
                } else {
                    Text("Using Google Gemini (\(CloudAIConfig.loadGemini().model)). Expense text/image is sent to Google's servers for parsing.")
                }
            }
        } else {
            Text("Tula works fully without AI - expense entry, voice input, receipt scanning (via OCR), budgets, and insights all work. Enable this for smarter category suggestions and receipt parsing.")
        }
    }

    private func settingsLabel(_ title: String, icon: String, color: Color) -> some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color)
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            }
            Text(title)
                .foregroundStyle(.primary)
        }
    }
}
