//
//  AIProviderConfig.swift
//  Tula
//
//  Stores the user's choice of AI parsing provider and any credentials
//  needed for cloud-based models. Persisted via @AppStorage / UserDefaults.
//

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Provider Enum

/// The AI provider options available for smart expense parsing.
enum AIProvider: String, CaseIterable, Identifiable {
    case appleFM = "appleFM"
    case openAI = "openAI"
    case gemini = "gemini"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleFM: return "Apple Intelligence (On Device)"
        case .openAI: return "ChatGPT (Cloud)"
        case .gemini: return "Google Gemini (Cloud)"
        }
    }

    var icon: String {
        switch self {
        case .appleFM: return "apple.intelligence"
        case .openAI: return "cloud.fill"
        case .gemini: return "sparkle"
        }
    }

    /// Fallback icon for iOS < 26 where apple.intelligence doesn't exist
    var iconFallback: String {
        switch self {
        case .appleFM: return "sparkles"
        case .openAI: return "cloud.fill"
        case .gemini: return "sparkle"
        }
    }

    var subtitle: String {
        switch self {
        case .appleFM: return "Private, on-device. No data leaves your phone."
        case .openAI: return "Requires API key. Data sent to OpenAI servers."
        case .gemini: return "Requires API key. Data sent to Google servers."
        }
    }

    /// Whether this provider requires user-entered credentials.
    var requiresConfiguration: Bool {
        switch self {
        case .appleFM: return false
        case .openAI: return true
        case .gemini: return true
        }
    }

    /// Whether this provider is currently usable (hardware + config).
    var isReady: Bool {
        switch self {
        case .appleFM:
            guard FMFeature.enabled else { return false }
            #if canImport(FoundationModels)
            guard #available(iOS 26.0, *) else { return false }
            if case .available = SystemLanguageModel.default.availability {
                return true
            }
            return false
            #else
            return false
            #endif
        case .openAI:
            let config = CloudAIConfig.load()
            return !config.apiKey.isEmpty
        case .gemini:
            let config = CloudAIConfig.loadGemini()
            return !config.apiKey.isEmpty
        }
    }
}

// MARK: - Cloud AI Configuration

/// Stores cloud AI provider settings (endpoint, key, model).
/// Endpoint and model live in the App Group's UserDefaults; the key lives in
/// the Keychain group shared with the share extension, so it never lands in a
/// plist, a device backup or a jailbroken file dump. It leaves this phone only
/// inside encrypted sync (OwnKeyRecord).
struct CloudAIConfig: Codable {
    var endpoint: String
    var apiKey: String
    var model: String

    /// Default OpenAI-compatible settings.
    static let `default` = CloudAIConfig(
        endpoint: "https://api.openai.com/v1/chat/completions",
        apiKey: "",
        model: "gpt-4o-mini"
    )

    /// Default Gemini settings (OpenAI-compatible endpoint).
    static let geminiDefault = CloudAIConfig(
        endpoint: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
        apiKey: "",
        model: "gemini-3.5-flash-lite"
    )

    /// The earlier default. Google shut it down on 1 Dec 2026 and answers with
    /// the default above, which refuses what 2.5 accepted.
    static let retiredGeminiModel = "gemini-2.5-flash"

    // MARK: - Persistence

    private static let storageKey = "cloudAIConfig"
    private static let geminiStorageKey = "geminiAIConfig"

    private static var keychain: KeychainStore {
        KeychainStore(service: "com.app.tula-native.ai-keys", accessGroup: SharedKeychain.accessGroup)
    }

    /// Settings from UserDefaults, key from the Keychain. A key saved by an
    /// earlier build inside the UserDefaults copy is moved to the Keychain.
    private static func read(_ storageKey: String) -> CloudAIConfig? {
        guard let defaults = UserDefaults(suiteName: WidgetStorage.appGroupID),
              let data = defaults.data(forKey: storageKey),
              var config = try? JSONDecoder().decode(CloudAIConfig.self, from: data) else { return nil }
        if !config.apiKey.isEmpty {
            config.write(storageKey)
        } else {
            config.apiKey = keychain.data(for: storageKey).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        return config
    }

    private func write(_ storageKey: String) {
        guard let defaults = UserDefaults(suiteName: WidgetStorage.appGroupID) else { return }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            Self.keychain.remove(storageKey)
        } else if !Self.keychain.set(Data(key.utf8), for: storageKey) {
            // Never fall back to the plist: without the Keychain the key is not kept.
            return
        }
        var stored = self
        stored.apiKey = ""
        guard let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: storageKey)
    }

    /// Load from UserDefaults (shared App Group container) and the Keychain.
    static func load() -> CloudAIConfig {
        read(storageKey) ?? .default
    }

    /// Save to UserDefaults (shared App Group container) and the Keychain.
    func save() {
        write(CloudAIConfig.storageKey)
    }

    // MARK: - Gemini Persistence

    /// Load Gemini config from UserDefaults.
    static func loadGemini() -> CloudAIConfig {
        guard var config = read(geminiStorageKey) else {
            return .geminiDefault
        }
        // Self-heal: earlier builds could persist a non-model string (e.g. the
        // provider label "Google Gemini Key") in `model`, which forced a
        // per-request fallback and log noise. Reset to a valid default.
        let m = config.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if m == retiredGeminiModel || !(m.hasPrefix("gemini") || m.hasPrefix("gemma")) {
            config.model = CloudAIConfig.geminiDefault.model
        }
        return config
    }

    /// Save as Gemini config to UserDefaults.
    func saveAsGemini() {
        write(CloudAIConfig.geminiStorageKey)
    }

}

// MARK: - Receipt Parsing Mode

/// How receipts are parsed when using a cloud AI provider.
/// Apple FM always uses OCR (on-device only), so this setting only
/// applies when OpenAI or Gemini is selected.
enum ReceiptParsingMode: String, CaseIterable, Identifiable {
    case ocrThenAI = "ocrThenAI"
    case directImage = "directImage"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ocrThenAI: return "OCR → Text → AI"
        case .directImage: return "Send Image Directly"
        }
    }

    var subtitle: String {
        switch self {
        case .ocrThenAI: return "Extract text on-device first, then send text to AI."
        case .directImage: return "Send receipt photo directly to AI for better accuracy."
        }
    }

    var icon: String {
        switch self {
        case .ocrThenAI: return "doc.text.viewfinder"
        case .directImage: return "photo"
        }
    }
}

enum ReceiptParsingModeStorage {
    private static let key = "receiptParsingMode"

    static var selected: ReceiptParsingMode {
        get {
            guard let defaults = UserDefaults(suiteName: WidgetStorage.appGroupID),
                  let raw = defaults.string(forKey: key),
                  let mode = ReceiptParsingMode(rawValue: raw) else {
                return .directImage
            }
            return mode
        }
        set {
            guard let defaults = UserDefaults(suiteName: WidgetStorage.appGroupID) else { return }
            defaults.set(newValue.rawValue, forKey: key)
        }
    }
}

// MARK: - Selected Provider Storage

/// Convenience for reading/writing the selected provider to UserDefaults.
enum AIProviderStorage {
    private static let key = "selectedAIProvider"

    /// Whether the user has explicitly chosen a provider in Settings.
    /// When false, `selected` returns a default — callers should use
    /// their own auto-detection logic rather than trusting the default.
    static var hasExplicitSelection: Bool {
        UserDefaults(suiteName: WidgetStorage.appGroupID)?
            .string(forKey: key) != nil
    }

    static var selected: AIProvider {
        get {
            guard let defaults = UserDefaults(suiteName: WidgetStorage.appGroupID),
                  let raw = defaults.string(forKey: key),
                  let provider = AIProvider(rawValue: raw), provider != .appleFM else {
                return .gemini
            }
            return provider
        }
        set {
            guard let defaults = UserDefaults(suiteName: WidgetStorage.appGroupID) else { return }
            defaults.set(newValue.rawValue, forKey: key)
        }
    }
}

// MARK: - Apple Intelligence (Pro / opt-in) gate

/// Apple's on-device Foundation Model is currently too weak for our parsing to
/// meet the bar, so it is NEVER used by default — it ships as an explicit,
/// off-by-default "Pro" option. All FM code paths check this flag; when off,
/// the app uses the deterministic parser (+ cloud when a key is configured).
enum FMFeature {
    /// The opt-in switch was removed (Dec 2026): Apple's on-device model isn't used.
    static var enabled: Bool { false }
}
