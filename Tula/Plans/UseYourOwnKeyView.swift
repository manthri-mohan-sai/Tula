//
//  UseYourOwnKeyView.swift
//  Tula
//
//  Settings › AI › Your own AI key (Plus and Pro). Connect a Google Gemini
//  or OpenAI key for unlimited receipt scans and AI entries, billed by the
//  provider. The key is checked against the provider when it is added and
//  stays in this iPhone's Keychain; requests go straight to the provider.
//

import SwiftUI

struct UseYourOwnKeyView: View {
    @AppStorage("selectedAIProvider", store: UserDefaults(suiteName: WidgetStorage.appGroupID))
    private var providerRaw: String = AIProvider.gemini.rawValue
    @Environment(\.openURL) private var openURL

    @State private var overridesTulaAI = ByokPreferences.overridesTulaAI
    @State private var editing: ByokProvider?
    @State private var pendingConsent: AIConsent.Subject?
    @State private var status: ByokKeyCheck.Outcome?
    @State private var checking = false
    @State private var confirmRemove = false
    @State private var showingGuide = false
    @State private var model = ""
    @State private var endpoint = ""
    /// Re-reads the Keychain and consent (neither is observable) after a change.
    @State private var version = 0

    private var isPro: Bool { EntitlementsStore.shared.access(.tulaAi).isGranted }
    private var provider: ByokProvider { providerRaw == AIProvider.openAI.rawValue ? .openAI : .gemini }
    private var config: CloudAIConfig { _ = version; return ByokKeyStore.load(provider) }
    private var hasKey: Bool { !config.apiKey.isEmpty }
    private var sharingAllowed: Bool { _ = version; return AIConsent.isGranted(.byok(provider)) }

    var body: some View {
        List {
            hero
            providerSection
            keySection
            if hasKey { sharingSection }
            if isPro && hasKey { prioritySection }
            if hasKey { advancedSection }
        }
        .navigationTitle("Your Own AI Key")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(provider.rawValue)-\(version)") { await refresh() }
        .sheet(item: $editing) { p in
            ByokKeySheet(provider: p) {
                version += 1
                if !AIConsent.isGranted(.byok(p)) {
                    Task { try? await Task.sleep(for: .seconds(0.6)); pendingConsent = .byok(p) }
                }
            }
        }
        .sheet(item: $pendingConsent) { subject in
            AIConsentSheet(subject: subject) { decision in
                AIConsent.record(decision, for: subject)
                pendingConsent = nil
                version += 1
            }
        }
        .sheet(isPresented: $showingGuide) { GeminiAPIKeyTutorialView() }
        .confirmationDialog("Remove your \(provider.productName) key?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Key", role: .destructive) {
                ByokKeyStore.save(provider, key: "", model: config.model, endpoint: config.endpoint)
                status = nil
                version += 1
            }
        } message: {
            Text(isPro ? "Tula AI keeps working within your plan's limits." : "AI scans and entries go back to your plan's limits.")
        }
    }

    // MARK: Sections

    private var hero: some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.md) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(LinearGradient(colors: [Color.tulaBrandFallback, Color.tulaBrandFallback.opacity(0.7)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 48, height: 48)
                        Image(systemName: "key.horizontal.fill")
                            .font(.tula(.title3, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Unlimited with your own key").font(.tula(.headline))
                        statusLine
                    }
                }
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    benefit("infinity", "No scan or entry limits from Tula")
                    benefit("creditcard", "Your provider bills you directly; Gemini has a free tier")
                    benefit("lock.fill", "The key stays in this iPhone's Keychain")
                }
            }
            .padding(.vertical, Spacing.xs)
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if !hasKey {
            Text("Not connected").font(.tula(.subheadline)).foregroundStyle(.secondary)
        } else if checking {
            Label("Checking…", systemImage: "arrow.triangle.2.circlepath").font(.tula(.subheadline)).foregroundStyle(.secondary)
        } else {
            switch status {
            case .valid, .none:
                Label("Connected · \(provider.companyName) \(provider.productName)", systemImage: "checkmark.circle.fill")
                    .font(.tula(.subheadline)).foregroundStyle(.green)
            case .rejected:
                Label("Key not accepted", systemImage: "exclamationmark.circle.fill")
                    .font(.tula(.subheadline)).foregroundStyle(.red)
            case .offline:
                Label("Saved · couldn't check offline", systemImage: "wifi.slash")
                    .font(.tula(.subheadline)).foregroundStyle(.secondary)
            case .failed:
                Label("Couldn't reach \(provider.companyName)", systemImage: "exclamationmark.triangle.fill")
                    .font(.tula(.subheadline)).foregroundStyle(.orange)
            }
        }
    }

    private func benefit(_ icon: String, _ text: String) -> some View {
        Label {
            Text(text).font(.tula(.subheadline))
        } icon: {
            Image(systemName: icon).foregroundStyle(Color.tulaBrandFallback)
        }
    }

    private var providerSection: some View {
        Section {
            ForEach(ByokProvider.allCases, id: \.self) { p in
                Button {
                    withAnimation(.snappy) { providerRaw = p == .openAI ? AIProvider.openAI.rawValue : AIProvider.gemini.rawValue }
                } label: {
                    HStack(spacing: Spacing.md) {
                        ProviderMark(provider: p)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("\(p.companyName) \(p.productName)").foregroundStyle(.primary)
                                if p == .gemini {
                                    Text("Recommended")
                                        .font(.tula(.caption2, weight: .semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.tulaBrandFallback.opacity(0.15), in: Capsule())
                                        .foregroundStyle(Color.tulaBrandFallback)
                                }
                            }
                            Text(p == .gemini ? "Free tier, great with receipts" : "Pay as you go")
                                .font(.tula(.caption)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if p == provider {
                            Image(systemName: "checkmark").font(.tula(.body, weight: .semibold)).foregroundStyle(Color.tulaBrandFallback)
                        } else if ByokKeyStore.hasKey(p) {
                            Text("Key saved").font(.tula(.caption)).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(p == provider ? .isSelected : [])
            }
        } header: {
            Text("Provider")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    @ViewBuilder
    private var keySection: some View {
        Section {
            if hasKey {
                LabeledContent("API key") {
                    Text("•••• \(String(config.apiKey.suffix(4)))").monospaced().foregroundStyle(.secondary)
                }
                .accessibilityLabel("API key ending in \(String(config.apiKey.suffix(4)))")
                Button("Replace Key") { editing = provider }
                Button {
                    Task { await check() }
                } label: {
                    HStack {
                        Text("Check Connection")
                        Spacer()
                        if checking { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(checking)
                Button("Remove Key", role: .destructive) { confirmRemove = true }
            } else {
                Button {
                    editing = provider
                } label: {
                    Text("Add Your \(provider.productName) Key")
                        .font(.tula(.body, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(Color.onBrand)
                        .background(Color.tulaBrandFallback, in: RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous))
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                Button {
                    openURL(ByokKeyStore.keyPage(provider))
                } label: {
                    Label(provider == .gemini ? "Get a free key from Google AI Studio" : "Get a key from OpenAI", systemImage: "arrow.up.right.square")
                }
                if provider == .gemini {
                    Button { showingGuide = true } label: { Label("Step-by-step guide", systemImage: "list.number") }
                }
            }
        } header: {
            Text("Key")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Group {
                if case .rejected = status {
                    Text("\(provider.companyName) didn't accept this key. Copy it again from \(provider == .gemini ? "Google AI Studio" : "your OpenAI account") and replace it.")
                } else if !hasKey {
                    Text("Takes about a minute. Tula checks the key with \(provider.companyName) before saving it.")
                }
            }
            .font(.tula(.footnote))
        }
    }

    private var sharingSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { sharingAllowed },
                set: { allowed in
                    if allowed { pendingConsent = .byok(provider) } else {
                        AIConsent.record(.declined, for: .byok(provider))
                        version += 1
                    }
                }
            )) {
                Text("Send entries to \(provider.companyName)")
            }
            .tint(Color.tulaBrandFallback)
        } footer: {
            Group {
                Text(sharingAllowed
                     ? "What you type, say or scan goes straight from this iPhone to \(provider.companyName) under your account. Private items are never sent."
                     : "Off: your key isn't used until you allow it.")
            }
            .font(.tula(.footnote))
        }
    }

    private var prioritySection: some View {
        Section {
            Picker("Use first", selection: $overridesTulaAI) {
                Text("Tula AI").tag(false)
                Text("My key").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: overridesTulaAI) { _, on in ByokPreferences.overridesTulaAI = on }
        } header: {
            Text("When both are available")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Group {
                Text(overridesTulaAI
                     ? "Your key handles everything; Tula AI steps in if it fails."
                     : "Tula AI handles everything within your plan; your key takes over at the limit.")
            }
            .font(.tula(.footnote))
        }
    }

    private var advancedSection: some View {
        Section {
            DisclosureGroup("Advanced") {
                LabeledContent("Model") {
                    TextField(ByokKeyStore.defaults(provider).model, text: $model)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit(saveAdvanced)
                }
                if provider == .openAI {
                    LabeledContent("Endpoint") {
                        TextField("api.openai.com", text: $endpoint)
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .onSubmit(saveAdvanced)
                    }
                }
                Button("Use Recommended Settings") {
                    model = ""
                    endpoint = ""
                    saveAdvanced()
                }
            }
        } footer: {
            Group {
                Text(provider == .openAI
                     ? "Leave these as they are unless you use a specific model or an OpenAI-compatible service."
                     : "Leave this as it is unless you want a specific Gemini model.")
            }
            .font(.tula(.footnote))
        }
    }

    // MARK: Actions

    private func refresh() async {
        let c = config
        model = c.model == ByokKeyStore.defaults(provider).model ? "" : c.model
        endpoint = c.endpoint == ByokKeyStore.defaults(provider).endpoint ? "" : c.endpoint
        status = nil
        if hasKey { await check() }
    }

    private func check() async {
        checking = true
        let c = config
        status = await ByokKeyCheck.verify(key: c.apiKey, endpoint: c.endpoint)
        checking = false
    }

    private func saveAdvanced() {
        let defaults = ByokKeyStore.defaults(provider)
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        ByokKeyStore.save(provider, key: config.apiKey,
                          model: m.isEmpty ? defaults.model : m,
                          endpoint: e.isEmpty ? defaults.endpoint : ByokKeyStore.normalizedEndpoint(e))
        version += 1
    }
}

/// A coloured initial for each provider; brand logos aren't bundled.
private struct ProviderMark: View {
    let provider: ByokProvider
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(provider == .gemini ? Color.blue : Color(white: 0.15))
                .frame(width: 32, height: 32)
            Image(systemName: provider == .gemini ? "sparkle" : "circle.hexagongrid.fill")
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(.white)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Add key

private struct ByokKeySheet: View {
    let provider: ByokProvider
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var reveal = false
    @State private var verifying = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Group {
                            if reveal { TextField(placeholder, text: $key) } else { SecureField(placeholder, text: $key) }
                        }
                        .font(.tula(.body).monospaced())
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focused)
                        Button { reveal.toggle() } label: {
                            Image(systemName: reveal ? "eye.slash" : "eye").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(reveal ? "Hide key" : "Show key")
                    }
                    PasteButton(payloadType: String.self) { items in
                        if let first = items.first { key = first.trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                    .labelStyle(.titleAndIcon)
                } header: {
                    Text("\(provider.companyName) \(provider.productName) API key")
                        .font(.tula(.subheadline, weight: .medium))
                } footer: {
                    Group {
                        if let problem {
                            Text(problem).foregroundStyle(.red)
                        } else {
                            Text("Stored only in this iPhone's Keychain. Tula never sees it.")
                        }
                    }
                    .font(.tula(.footnote))
                }
                Section {
                    Button {
                        openURL(ByokKeyStore.keyPage(provider))
                    } label: {
                        Label(provider == .gemini ? "Get a free key from Google AI Studio" : "Get a key from OpenAI", systemImage: "arrow.up.right.square")
                    }
                }
            }
            .navigationTitle("Add Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if verifying {
                        ProgressView()
                    } else {
                        Button("Connect", action: connect).fontWeight(.semibold).disabled(trimmed.isEmpty)
                    }
                }
            }
            .onAppear { focused = true }
            .interactiveDismissDisabled(verifying)
        }
        .presentationDetents([.medium, .large])
    }

    private var placeholder: String { provider == .gemini ? "AIza…" : "sk-…" }

    private func connect() {
        problem = nil
        verifying = true
        let current = ByokKeyStore.load(provider)
        Task {
            let outcome = await ByokKeyCheck.verify(key: trimmed, endpoint: current.endpoint)
            verifying = false
            switch outcome {
            case .rejected:
                problem = "\(provider.companyName) didn't accept this key. Check that you copied all of it."
                Haptics.warning()
            case .valid, .offline, .failed:
                // Offline or a provider hiccup: keep the key; the screen shows its state.
                ByokKeyStore.save(provider, key: trimmed, model: current.model, endpoint: current.endpoint)
                Haptics.success()
                onSaved()
                dismiss()
            }
        }
    }
}

// MARK: - Storage and checks

enum ByokKeyStore {
    static func defaults(_ provider: ByokProvider) -> CloudAIConfig {
        provider == .gemini ? .geminiDefault : .default
    }

    static func load(_ provider: ByokProvider) -> CloudAIConfig {
        provider == .gemini ? CloudAIConfig.loadGemini() : CloudAIConfig.load()
    }

    static func hasKey(_ provider: ByokProvider) -> Bool { !load(provider).apiKey.isEmpty }

    static func save(_ provider: ByokProvider, key: String, model: String, endpoint: String) {
        let config = CloudAIConfig(endpoint: endpoint, apiKey: key, model: model)
        if provider == .gemini { config.saveAsGemini() } else { config.save() }
    }

    static func keyPage(_ provider: ByokProvider) -> URL {
        URL(string: provider == .gemini ? "https://aistudio.google.com/apikey" : "https://platform.openai.com/api-keys")!
    }

    /// Accepts a bare host ("api.example.com") or a base URL and returns the
    /// chat-completions URL Tula calls.
    static func normalizedEndpoint(_ input: String) -> String {
        var s = input.hasPrefix("http") ? input : "https://\(input)"
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/chat/completions") { return s }
        if s.hasSuffix("/v1") { return s + "/chat/completions" }
        return s + "/v1/chat/completions"
    }
}

/// Checks a key by listing models: free, quick, and sends none of the user's data.
nonisolated enum ByokKeyCheck {
    enum Outcome: Equatable, Sendable { case valid, rejected, offline, failed }

    static func verify(key: String, endpoint: String) async -> Outcome {
        let base = endpoint.hasSuffix("/chat/completions") ? String(endpoint.dropLast("/chat/completions".count)) : endpoint
        guard let url = URL(string: base + "/models") else { return .failed }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200..<300, 429: return .valid    // 429: a real key that's just busy
            case 400, 401, 403: return .rejected
            default: return .failed
            }
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .dataNotAllowed].contains(error.code) {
            return .offline
        } catch {
            return .failed
        }
    }
}

extension ByokProvider: Identifiable {
    nonisolated var id: String { rawValue }
}
