//
//  UseYourOwnKeyView.swift
//  Tula
//
//  Settings › Tula AI › Gemini or OpenAI API key (Plus and Pro), billed by the
//  provider. A new key is checked, then saved only once the user allows sending
//  entries to the provider. It's kept in the Keychain and synced encrypted
//  (OwnKeyRecord); requests go straight to the provider.
//

import SwiftUI
import SwiftData

struct UseYourOwnKeyView: View {
    @AppStorage("selectedAIProvider", store: UserDefaults(suiteName: WidgetStorage.appGroupID))
    private var providerRaw: String = AIProvider.gemini.rawValue
    @Environment(\.openURL) private var openURL

    @Environment(\.modelContext) private var context
    @State private var checker = ByokChecker.shared
    @State private var editing: ByokProvider?
    /// A saved key not yet allowed (set up before consent moved into the key flow).
    @State private var askingConsent = false
    @State private var confirmRemove = false
    @State private var showingGuide = false
    @State private var model = ""
    @State private var endpoint = ""
    /// Re-reads the Keychain and consent (neither is observable) after a change.
    @State private var version = 0

    private var checking: Bool { checker.running.contains(provider) }
    private var isSynced: Bool { CloudSyncCenter.shared.isEnabled && CloudSyncCenter.shared.pause == .none }
    private var provider: ByokProvider { providerRaw == AIProvider.openAI.rawValue ? .openAI : .gemini }
    private var config: CloudAIConfig { _ = version; return ByokKeyStore.load(provider) }
    private var hasKey: Bool { !config.apiKey.isEmpty }
    private var allowed: Bool { _ = version; return AIConsent.isGranted(.byok(provider)) }

    /// What reads entries once this key is gone: Tula AI if the plan has it and it's allowed.
    private var removalNote: String {
        let fallsBackToTulaAI = EntitlementsStore.shared.access(.tulaAi).isGranted && AIConsent.isGranted(.tulaAI)
        return "Remove the key to stop sending entries to \(provider.companyName). "
            + (fallsBackToTulaAI ? "Tula AI reads them instead, using your monthly allowance." : "This iPhone reads them instead.")
    }

    var body: some View {
        List {
            providerSection
            keySection
            if hasKey { advancedSection }
        }
        .navigationTitle("\(provider.keyName) API key")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(provider.rawValue)-\(version)") { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: OwnKeyRecord.arrived)) { _ in version += 1 }
        .sheet(item: $editing) { p in
            ByokKeySheet(provider: p) { changed() }
        }
        .sheet(isPresented: $askingConsent) {
            AIConsentSheet(subject: .byok(provider)) { decision in
                if decision == .granted { AIConsent.record(.granted, for: .byok(provider)) }
                askingConsent = false
                changed()
            }
        }
        .sheet(isPresented: $showingGuide) { GeminiAPIKeyTutorialView() }
        .confirmationDialog("Remove your \(provider.keyName) key?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove key", role: .destructive) {
                ByokKeyStore.save(provider, key: "", model: config.model, endpoint: config.endpoint)
                // The next key asks again before it's used.
                AIConsent.reset(.byok(provider))
                checker.forget(provider)
                changed()
            }
        } message: {
            Text(removalNote + (isSynced ? " It's removed from your other phones too." : ""))
        }
    }

    // MARK: Sections

    private var providerSection: some View {
        Section {
            ForEach(ByokProvider.allCases, id: \.self) { p in
                Button {
                    guard p != provider else { return }
                    withAnimation(.snappy) { providerRaw = p == .openAI ? AIProvider.openAI.rawValue : AIProvider.gemini.rawValue }
                    changed()
                } label: {
                    HStack(spacing: Spacing.md) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.keyName).foregroundStyle(.primary)
                            Text(p == .gemini ? "Google · has a free tier" : "Pay as you go")
                                .font(.tula(.footnote)).foregroundStyle(.secondary)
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
        if hasKey {
            Section {
                LabeledContent("API key") {
                    Text("•••• \(String(config.apiKey.suffix(4)))").monospaced().foregroundStyle(.secondary)
                }
                .accessibilityLabel("API key ending in \(String(config.apiKey.suffix(4)))")
                if !allowed {
                    // A key from before consent moved into the key flow, or synced from another phone.
                    Button("Allow \(provider.keyName) to read entries") { askingConsent = true }
                }
                Button("Replace key") { editing = provider }
                checkRow
                checkFix
                Button("Remove key", role: .destructive) { confirmRemove = true }
            } header: {
                keyHeader
            } footer: {
                Text(allowed
                     ? removalNote + " " + (isSynced ? "Encrypted, and synced to your other phones." : "Encrypted on this iPhone. With sync on, your other phones get it too.")
                     : "This key isn't used until you allow it.")
                    .font(.tula(.footnote))
            }
        } else {
            // Where to get a key, then the one primary action on its own, below the card,
            // so the card keeps its corners and the button reads as the next step.
            Section {
                Button {
                    openURL(ByokKeyStore.keyPage(provider))
                } label: {
                    Label(provider == .gemini ? "Get a free key from Google AI Studio" : "Get a key from OpenAI", systemImage: "arrow.up.right.square")
                }
                if provider == .gemini {
                    Button { showingGuide = true } label: { Label("Step-by-step guide", systemImage: "list.number") }
                }
            } header: {
                keyHeader
            }
            Section {
                Button {
                    editing = provider
                } label: {
                    Text("Add your \(provider.productName) key")
                        .font(.tula(.body, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(Color.onBrand)
                        .background(Capsule().fill(Color.tulaBrandFallback))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                Text("Takes about a minute. Tula checks the key with \(provider.companyName) before saving it.")
                    .font(.tula(.footnote))
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .padding(.top, Spacing.xs)
            }
        }
    }

    private var keyHeader: some View {
        Text("Key")
            .font(.tula(.subheadline, weight: .medium))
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
                Button("Use recommended settings") {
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
        // No automatic check: the key is checked when it's pasted, and on demand from Check Connection.
    }

    /// Shows the change here and sends it to the user's other phones, when sync is on.
    private func changed() {
        version += 1
        OwnKeyRecord.touch()
        CloudSyncCenter.shared.scheduleSoon(container: context.container)
    }

    /// Runs the check in place: a spinner at the right while it runs, then a tick or a cross.
    private var checkRow: some View {
        Button {
            Task { await runCheck() }
        } label: {
            HStack(spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Check connection").foregroundStyle(.primary)
                    if let summary = checking ? "Checking…" : checker.latest[provider]?.summary {
                        Text(summary).font(.tula(.footnote)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: Spacing.sm)
                checkMark
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(checking)
        .accessibilityHint("Sends one short test message. None of your expenses are in it.")
    }

    @ViewBuilder private var checkMark: some View {
        if checking {
            ProgressView()
        } else if let outcome = checker.latest[provider]?.outcome {
            Group {
                switch outcome {
                case .working: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .rejected: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                case .offline: Image(systemName: "wifi.slash").foregroundStyle(.secondary)
                default: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                }
            }
            .font(.tula(.title3))
            .transition(.scale.combined(with: .opacity))
            .accessibilityHidden(true)
        }
    }

    /// The one fix that applies, under the check, only when the check found something to fix.
    @ViewBuilder private var checkFix: some View {
        if !checking, let outcome = checker.latest[provider]?.outcome {
            switch outcome {
            case .noCredit:
                Button("Open \(provider.companyName) billing") {
                    openURL(provider == .gemini ? ByokKeyStore.keyPage(.gemini) : URL(string: "https://platform.openai.com/settings/organization/billing")!)
                }
            case .modelRefused where config.model != ByokKeyStore.defaults(provider).model:
                Button("Use recommended model") {
                    ByokKeyStore.save(provider, key: config.apiKey, model: ByokKeyStore.defaults(provider).model, endpoint: config.endpoint)
                    model = ""
                    changed()
                    Task { await runCheck() }
                }
            default:
                EmptyView()
            }
        }
    }

    private func runCheck() async {
        guard !checking else { return }
        let result = await checker.run(provider, config: config)
        if result.outcome == .working { Haptics.success() } else { Haptics.warning() }
    }

    private func saveAdvanced() {
        let defaults = ByokKeyStore.defaults(provider)
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        ByokKeyStore.save(provider, key: config.apiKey,
                          model: m.isEmpty ? defaults.model : m,
                          endpoint: e.isEmpty ? defaults.endpoint : ByokKeyStore.normalizedEndpoint(e))
        checker.forget(provider)
        changed()
    }
}

/// Paste a key: it's checked with the provider, then saved only once the user allows
/// sending entries to it. Declining throws the key away and changes nothing.
struct ByokKeySheet: View {
    let provider: ByokProvider
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var reveal = false
    @State private var verifying = false
    @State private var problem: String?
    @State private var askingConsent = false
    @State private var consent: AIConsent.Decision?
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
                            Text("Stored encrypted. Tula never sees it.")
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
            .navigationTitle("Add key")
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
            .interactiveDismissDisabled(verifying || askingConsent)
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $askingConsent, onDismiss: finishConsent) {
            AIConsentSheet(subject: .byok(provider), context: .keyFlow) { decision in
                consent = decision
                askingConsent = false
            }
        }
    }

    private var placeholder: String { provider == .gemini ? "AIza…" : "sk-…" }

    private func connect() {
        problem = nil
        verifying = true
        let current = ByokKeyStore.load(provider)
        Task {
            let result = await ByokChecker.shared.run(provider, config: CloudAIConfig(endpoint: current.endpoint, apiKey: trimmed, model: current.model))
            verifying = false
            switch result.outcome {
            case .rejected:
                // It wasn't saved, so it says nothing about the key that is.
                ByokChecker.shared.forget(provider)
                problem = "\(provider.companyName) didn't accept this key. Check that you copied all of it."
                Haptics.warning()
            default:
                // Offline, out of credit or busy still keeps the key; the screen shows its state.
                // A first key asks before it's saved; replacing an allowed key doesn't ask again.
                if AIConsent.isGranted(.byok(provider)) {
                    save()
                } else {
                    focused = false
                    askingConsent = true
                }
            }
        }
    }

    private func save() {
        let current = ByokKeyStore.load(provider)
        ByokKeyStore.save(provider, key: trimmed, model: current.model, endpoint: current.endpoint)
        Haptics.success()
        onSaved()
        dismiss()
    }

    /// After the consent sheet is gone: allowed saves the key, declined discards it untouched.
    private func finishConsent() {
        defer { consent = nil }
        guard let consent else { return }
        if AIConsentOutcome.savesKey(consent) {
            AIConsent.record(.granted, for: .byok(provider))
            save()
        } else {
            ByokChecker.shared.forget(provider)
            dismiss()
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

/// Tests a key by asking the chosen model something tiny, in the same shape as
/// a real entry. Listing models, the earlier check, passes for a key with no
/// credit and for a model that refuses what Tula sends.
nonisolated struct ByokCheckResult: Equatable, Sendable {
    nonisolated enum Outcome: Equatable, Sendable {
        case working, offline, rejected, noCredit, busy, modelRefused, providerDown
    }
    var outcome: Outcome
    var model: String
    var seconds: Double = 0
    /// The provider's own words when it refused.
    var detail: String? = nil

    var summary: String {
        switch outcome {
        case .working: return "Working · answered in \(seconds.formatted(.number.precision(.fractionLength(1)))) s"
        case .offline: return "Couldn't connect"
        case .rejected: return "Key not accepted"
        case .noCredit: return "No credit left"
        case .busy: return "Limit reached for now"
        case .modelRefused: return "The model didn't answer"
        case .providerDown: return "Provider is having trouble"
        }
    }
}

@MainActor
@Observable
final class ByokChecker {
    static let shared = ByokChecker()
    /// The last result for each provider since Tula started.
    private(set) var latest: [ByokProvider: ByokCheckResult] = [:]
    private(set) var running: Set<ByokProvider> = []

    func forget(_ provider: ByokProvider) { latest[provider] = nil }

    @discardableResult
    func run(_ provider: ByokProvider, config: CloudAIConfig) async -> ByokCheckResult {
        running.insert(provider)
        defer { running.remove(provider) }
        let result = await Self.ask(provider, config)
        latest[provider] = result
        return result
    }

    private static func ask(_ provider: ByokProvider, _ config: CloudAIConfig) async -> ByokCheckResult {
        let model = config.model
        guard let request = makeRequest(provider, config) else {
            return ByokCheckResult(outcome: .modelRefused, model: model, detail: "The endpoint isn't a valid address.")
        }
        let started = Date()
        guard let (data, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse else {
            return ByokCheckResult(outcome: .offline, model: model)
        }
        return result(status: http.statusCode, body: data, model: model, seconds: Date().timeIntervalSince(started))
    }

    private static func makeRequest(_ provider: ByokProvider, _ config: CloudAIConfig) -> URLRequest? {
        let url: URL?
        let body: [String: Any]
        if provider == .gemini {
            url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(config.model):generateContent")
            body = CloudAIParser.leastThinking([
                "contents": [["role": "user", "parts": [["text": "Reply {\"ok\": true}"]]]],
                "generationConfig": [
                    "responseMimeType": "application/json",
                    "responseSchema": ["type": "OBJECT", "properties": ["ok": ["type": "BOOLEAN"]], "required": ["ok"]],
                ],
            ], for: config.model)
        } else {
            url = URL(string: config.endpoint)
            body = ["model": config.model, "messages": [["role": "user", "content": "Reply OK"]], "temperature": 0.1, "max_tokens": 20]
        }
        guard let url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if provider == .gemini {
            request.setValue(config.apiKey, forHTTPHeaderField: "x-goog-api-key")
        } else if config.endpoint.contains("openai.azure.com") {
            request.setValue(config.apiKey, forHTTPHeaderField: "api-key")
        } else {
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    nonisolated static func result(status: Int, body: Data, model: String, seconds: Double) -> ByokCheckResult {
        if (200..<300).contains(status) { return ByokCheckResult(outcome: .working, model: model, seconds: seconds) }
        let text = String(decoding: body, as: UTF8.self)
        let root = try? JSONSerialization.jsonObject(with: body)
        let object = root as? [String: Any] ?? (root as? [[String: Any]])?.first
        let message = ((object?["error"] as? [String: Any])?["message"] as? String).map { String($0.prefix(200)) }
        let outcome: ByokCheckResult.Outcome
        // Google answers 400, not 401, for a key it doesn't know.
        if status == 401 || status == 403 || message?.localizedCaseInsensitiveContains("API key") == true {
            outcome = .rejected
        } else if status == 402 || text.contains("insufficient_quota") {
            outcome = .noCredit
        } else if status == 429 {
            outcome = .busy
        } else if status >= 500 {
            outcome = .providerDown
        } else {
            outcome = .modelRefused
        }
        return ByokCheckResult(outcome: outcome, model: model, seconds: seconds, detail: message)
    }
}

extension ByokProvider: Identifiable {
    nonisolated var id: String { rawValue }
}
