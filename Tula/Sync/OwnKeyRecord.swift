//
//  OwnKeyRecord.swift
//  Tula
//
//  The own-key setup as one synced record: keys, provider, models, "Use my key
//  first" and the sharing answer. It travels only inside encrypted sync, sealed
//  with the account's data key, and never in a backup. The newest change wins
//  whole. Same record on Android (OwnKeyRecord.kt); "ownKey" in DATA_MODEL.md.
//

import Foundation

@MainActor
enum OwnKeyRecord {
    static let type = "ownKey"
    static let id = StableID.make("tula.ownKey").uuidString.lowercased()
    /// Posted after another phone's setup arrives, for an open key screen.
    static let arrived = Notification.Name("ownKeyArrived")
    private static let changedKey = "ownKey.changedAt"

    struct Fields: Codable, Equatable {
        var id: String? = nil
        var provider: String? = nil
        var geminiKey: String? = nil
        var openAIKey: String? = nil
        var geminiModel: String? = nil
        var openAIModel: String? = nil
        /// Only when it isn't OpenAI's own.
        var openAIEndpoint: String? = nil
        var useFirst: Bool? = nil
        var sharing: Bool? = nil
        var updatedAt: String? = nil
    }

    /// When the setup last changed (epoch ms); nil when there's nothing to send.
    static var changedAt: Int64? {
        get {
            if let at = UserDefaults.standard.object(forKey: changedKey) as? NSNumber { return at.int64Value }
            // Set up before keys synced: older than any other phone's setup, but still sent if there is none.
            return ByokProvider.allCases.contains(where: ByokKeyStore.hasKey) ? 1 : nil
        }
        set { UserDefaults.standard.set(newValue.map { NSNumber(value: $0) }, forKey: changedKey) }
    }

    /// Call after any change made on this phone, so sync sends it.
    static func touch() {
        changedAt = Int64(Date().timeIntervalSince1970 * 1000)
    }

    static func encode() throws -> Data {
        let gemini = ByokKeyStore.load(.gemini)
        let openAI = ByokKeyStore.load(.openAI)
        func filled(_ s: String) -> String? { s.isEmpty ? nil : s }
        let selected: ByokProvider = AIProviderStorage.selected == .openAI ? .openAI : .gemini
        return try JSONEncoder().encode(Fields(
            id: id, provider: selected.rawValue,
            geminiKey: filled(gemini.apiKey), openAIKey: filled(openAI.apiKey),
            geminiModel: custom(gemini.model, .gemini), openAIModel: custom(openAI.model, .openAI),
            openAIEndpoint: openAI.endpoint == ByokKeyStore.defaults(.openAI).endpoint ? nil : filled(openAI.endpoint),
            useFirst: ByokPreferences.overridesTulaAI,
            sharing: AIConsent.decision(for: .byok(selected)).map { $0 == .granted },
            updatedAt: changedAt.map { Date(timeIntervalSince1970: Double($0) / 1000).ISO8601Format() }))
    }

    static func apply(_ json: Data) throws {
        let fields = try JSONDecoder().decode(Fields.self, from: json)
        AIProviderStorage.selected = fields.provider == ByokProvider.openAI.rawValue ? .openAI : .gemini
        let gemini = ByokKeyStore.defaults(.gemini)
        ByokKeyStore.save(.gemini, key: fields.geminiKey ?? "", model: fields.geminiModel ?? gemini.model, endpoint: gemini.endpoint)
        let openAI = ByokKeyStore.defaults(.openAI)
        ByokKeyStore.save(.openAI, key: fields.openAIKey ?? "", model: fields.openAIModel ?? openAI.model,
                          endpoint: fields.openAIEndpoint ?? openAI.endpoint)
        if let useFirst = fields.useFirst { ByokPreferences.overridesTulaAI = useFirst }
        if let sharing = fields.sharing {
            // The answer was given for that provider only.
            let provider: ByokProvider = AIProviderStorage.selected == .openAI ? .openAI : .gemini
            AIConsent.record(sharing ? .granted : .declined, for: .byok(provider))
        }
        for provider in ByokProvider.allCases { ByokChecker.shared.forget(provider) }
        NotificationCenter.default.post(name: arrived, object: nil)
    }

    private static func custom(_ model: String, _ provider: ByokProvider) -> String? {
        model.isEmpty || model == ByokKeyStore.defaults(provider).model ? nil : model
    }
}
