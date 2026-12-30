//
//  AIRouting.swift
//  Tula
//
//  Decides which AI backend handles a parse, per plan (CONTRACT.md "Plans"):
//    Free  → nothing (rule-based parsing only).
//    Plus  → receipts via Tula AI within quota, everything else via the
//            user's own key (BYOK); Apple's on-device model as a fallback.
//    Pro   → Tula AI for everything unless the user chose their own key as
//            an override; then BYOK, then the on-device model.
//
//  Also holds the transport contract for the `ai` callable and the small
//  App Group stores the share extension needs (consent, quota, counters).
//  The Firebase-backed transport itself lives in the main app and is
//  installed into `TulaAIBridge.transport` at launch.
//
//  XCODE TARGET MEMBERSHIP: Tula + TulaShare.
//

import Foundation

// MARK: - Tasks and routes

/// `ai` callable task names (CONTRACT.md).
nonisolated enum TulaAITask: String, Sendable, CaseIterable {
    case parseText, parseVoice, receipt, review
    /// What was bought in an expense that is already saved (CONTRACT.md v3.2).
    case enrich
    /// Which figure of a shared order was paid, when no label says so (CONTRACT.md v3.3).
    case pickAmount

    /// Feature that entitles the task on Tula AI.
    var requiredFeature: PlanFeature {
        switch self {
        case .parseText, .parseVoice, .enrich, .pickAmount: return .tulaAi
        case .receipt: return .scanCloud
        case .review: return .aiReview
        }
    }

    /// Server quota bucket the task draws from.
    var quotaBucket: TulaAIQuota.Bucket {
        switch self {
        case .receipt: return .scans
        case .enrich, .pickAmount: return .repairs
        case .parseText, .parseVoice, .review: return .credits
        }
    }
}

/// Bring-your-own-key providers. Mirrors the cloud cases of `AIProvider`
/// without depending on it (that enum is main-actor isolated in the app).
nonisolated enum ByokProvider: String, Sendable, CaseIterable {
    case gemini, openAI

    var companyName: String {
        switch self {
        case .gemini: return "Google"
        case .openAI: return "OpenAI"
        }
    }

    var productName: String {
        switch self {
        case .gemini: return "Gemini"
        case .openAI: return "ChatGPT"
        }
    }

    /// The name people know the API key by: "Gemini" or "OpenAI".
    var keyName: String {
        switch self {
        case .gemini: return "Gemini"
        case .openAI: return "OpenAI"
        }
    }
}

nonisolated enum AIRoute: Equatable, Sendable {
    case tulaAI
    case byok(ByokProvider)
    /// Apple Foundation Models. Never used on Free.
    case onDeviceModel
}

nonisolated struct AIRoutingContext: Equatable, Sendable {
    var plan: PlanTier
    var features: Set<PlanFeature>
    /// A Tula AI transport is installed (Firebase configured, main app).
    var tulaAIReachable: Bool
    var tulaAIConsented: Bool
    /// This month's quota for the task's bucket was reported exhausted.
    var quotaExhausted: Bool
    /// Provider with a saved key and the user's consent, if any.
    var byokProvider: ByokProvider?
    /// Who reads entries, chosen in Settings › Tula AI.
    var reader: AIReader = .tulaAI
    /// The other cloud reader steps in when the chosen one fails or runs out.
    var backup: Bool = true
    /// Apple's on-device model is enabled by the user and ready.
    var onDeviceModelAvailable: Bool
    /// Private expense, vault item, or text naming a private merchant: never
    /// leaves the device, whatever the plan.
    var onDeviceOnly: Bool = false
}

nonisolated enum AIRouter {
    /// Ordered fallback chain. Empty means "rules only".
    static func routes(for task: TulaAITask, context: AIRoutingContext) -> [AIRoute] {
        guard context.plan > .free else { return [] }
        if context.onDeviceOnly {
            return context.onDeviceModelAvailable ? [.onDeviceModel] : []
        }

        let tulaAI: AIRoute? = (context.features.contains(task.requiredFeature)
            && context.tulaAIReachable
            && context.tulaAIConsented
            && !context.quotaExhausted) ? .tulaAI : nil

        let byok: AIRoute? = context.features.contains(.byok)
            ? context.byokProvider.map { AIRoute.byok($0) }
            : nil

        var chain: [AIRoute]
        switch context.reader {
        case .tulaAI: chain = [tulaAI, context.backup ? byok : nil].compactMap { $0 }
        case .ownKey: chain = [byok, context.backup ? tulaAI : nil].compactMap { $0 }
        case .onDevice: chain = []
        }
        // Apple's model only as an on-device fallback on paid plans.
        if context.onDeviceModelAvailable {
            chain.append(.onDeviceModel)
        }
        return chain
    }
}

// MARK: - Private items stay on device

/// Held while a private expense or the vault is being edited, so every
/// parse started from that screen routes on device only. A counter, so
/// nested forms balance out.
nonisolated enum PrivateAIGuard {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var depth = 0

    static func begin() {
        lock.lock(); defer { lock.unlock() }
        depth += 1
    }

    static func end() {
        lock.lock(); defer { lock.unlock() }
        depth = max(0, depth - 1)
    }

    static var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return depth > 0
    }

    /// True when `text` should be parsed on device only: a private form is
    /// open, or the text names a private merchant.
    static func requiresOnDevice(for text: String?, scope: PrivacyScope = PrivacyScopeStore.load()) -> Bool {
        if isActive { return true }
        guard let text, !text.isEmpty else { return false }
        return scope.mentionsPrivateMerchant(text)
    }
}

// MARK: - Transport contract

nonisolated struct TulaAIRequest: Equatable, Sendable {
    static let maxSystemChars = 12_000
    static let maxUserChars = 4_000
    static let maxImageBytes = 4 * 1024 * 1024
    static let maxOutputTokensCap = 2_048
    static let allowedImageMimes: Set<String> = [
        "image/jpeg", "image/png", "image/webp", "image/heic", "image/heif",
    ]

    var task: TulaAITask
    var system: String
    var user: String
    /// JSON Schema (OpenAI-strict style), serialized.
    var schemaJSON: Data?
    var imageBase64: String?
    var imageMime: String?
    var maxOutputTokens: Int?
    /// Contract v2: the server builds the prompt from these inputs and
    /// `system` / `user` / `schemaJSON` are not sent.
    var v2: TulaAIV2Input?
    /// Same id on a retry of the same user action, so it's charged once.
    var requestId: String = UUID().uuidString

    /// Enforces the server's input limits so a long context block degrades
    /// the prompt instead of failing with `invalid-argument`.
    func clamped() -> TulaAIRequest {
        var copy = self
        if copy.v2 != nil { return copy }
        if copy.system.count > Self.maxSystemChars {
            copy.system = String(copy.system.prefix(Self.maxSystemChars))
        }
        if copy.user.count > Self.maxUserChars {
            copy.user = String(copy.user.prefix(Self.maxUserChars))
        }
        if let tokens = copy.maxOutputTokens {
            copy.maxOutputTokens = min(max(tokens, 1), Self.maxOutputTokensCap)
        }
        return copy
    }

    /// Decoded image size, estimated from the base64 length.
    var imageByteEstimate: Int {
        guard let imageBase64 else { return 0 }
        return imageBase64.count / 4 * 3
    }

    /// Callable payload (`ai` function input).
    func payload() -> [String: Any] {
        if let v2 {
            return ["v": 2, "task": v2.task, "requestId": requestId, "input": v2.inputPayload(image: imageBase64, mime: imageMime)]
        }
        var body: [String: Any] = [
            "task": task.rawValue,
            "system": system,
            "user": user,
        ]
        if let schemaJSON,
           let schema = try? JSONSerialization.jsonObject(with: schemaJSON) {
            body["schema"] = schema
        }
        if let imageBase64 { body["imageBase64"] = imageBase64 }
        if let imageMime { body["imageMime"] = imageMime }
        if let maxOutputTokens { body["maxOutputTokens"] = maxOutputTokens }
        body["requestId"] = requestId
        return body
    }
}

/// Context the server may use in v2 prompts. Built from non-private data
/// only (FMContextBuilder.cloudContext).
nonisolated struct TulaAICloudContext: Equatable, Sendable {
    struct Correction: Equatable, Sendable { let from: String; let to: String }
    struct AmountRange: Equatable, Sendable { let merchant: String; let low: Double; let high: Double }

    var merchants: [String] = []
    var corrections: [Correction] = []
    var ranges: [AmountRange] = []
    /// Each category's subcategories by name, sent with receipts so items
    /// sort into the person's own (CONTRACT.md v2.9).
    var subcategories: [String: [String]] = [:]

    static let empty = TulaAICloudContext()
}

/// Inputs for an `ai` v2 request (CONTRACT.md v2.0).
nonisolated struct TulaAIV2Input: Equatable, Sendable {
    struct Account: Equatable, Sendable { let name: String; let kind: String; let last4: String? }
    struct Page: Equatable, Sendable { let base64: String; let mime: String }

    /// What a saved expense is about, by position in the answer.
    struct Subject: Equatable, Sendable { let kind: String; let name: String }

    /// parseText | parseVoice | parseVoiceMulti | receipt | enrich | pickAmount
    var task: String
    var text: String?
    /// Enrich only: the recogniser's other transcripts, best first.
    var alternatives: [String] = []
    var subjects: [Subject] = []
    /// pickAmount only: the figures to choose from, as written.
    var figures: [String] = []
    var categories: [String]
    var accounts: [Account] = []
    var context: TulaAICloudContext = .empty
    var now: Date = .now
    /// Pages of one multi-page receipt (CONTRACT.md v2.1); replaces the
    /// single image when more than one.
    var pages: [Page] = []
    /// A receipt read from a PDF's text, as Markdown (CONTRACT.md v2.5).
    /// Sent instead of images: far fewer tokens than a page render.
    var document: String?

    static let maxDocumentChars = 16_000

    func inputPayload(image: String?, mime: String?) -> [String: Any] {
        let day = DateFormatter()
        day.calendar = Calendar(identifier: .gregorian)
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_US_POSIX")
        weekday.dateFormat = "EEEE"

        var input: [String: Any] = [
            "today": day.string(from: now),
            "weekday": weekday.string(from: now),
            "categories": Array(categories.prefix(40)).map { name -> [String: Any] in
                var entry: [String: Any] = ["name": String(name.prefix(60))]
                // Receipts only; the server falls back to the fixed list for a default category without one.
                if task == "receipt", let subs = context.subcategories[name] {
                    var seen = Set<String>()
                    entry["subcategories"] = subs.map { String($0.trimmingCharacters(in: .whitespaces).prefix(30)) }
                        .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
                        .prefix(30).map { $0 }
                }
                return entry
            },
            "accounts": Array(accounts.prefix(20)).map { account -> [String: Any] in
                var entry: [String: Any] = ["name": String(account.name.prefix(60)), "kind": String(account.kind.prefix(20))]
                if let last4 = account.last4, last4.count == 4, last4.allSatisfy(\.isNumber) { entry["last4"] = last4 }
                return entry
            },
            "merchants": Array(context.merchants.prefix(12)).map { String($0.prefix(60)) },
            "corrections": Array(context.corrections.prefix(15)).map { ["from": String($0.from.prefix(60)), "to": String($0.to.prefix(60))] },
            "ranges": Array(context.ranges.prefix(10)).map { ["merchant": String($0.merchant.prefix(60)), "low": $0.low, "high": $0.high] },
        ]
        if let text { input["text"] = String(text.prefix(4_000)) }
        if !alternatives.isEmpty { input["alternatives"] = alternatives.prefix(3).map { String($0.prefix(300)) } }
        if !subjects.isEmpty { input["subjects"] = subjects.map { ["kind": $0.kind, "name": $0.name] } }
        if !figures.isEmpty { input["figures"] = figures }
        if let document {
            input["document"] = String(document.prefix(Self.maxDocumentChars))
            return input
        }
        if pages.count > 1 {
            input["images"] = pages.prefix(3).map { ["base64": $0.base64, "mime": $0.mime] }
        } else {
            if let image { input["imageBase64"] = image }
            if let mime { input["imageMime"] = mime }
        }
        return input
    }
}

nonisolated struct TulaAIResponse: Equatable, Sendable {
    var text: String
    var model: String
    var creditsUsed: Int
    var usage: PlanUsage?

    /// Parses the callable result (`{ text, model, creditsUsed, usage }`).
    static func from(jsonObject: Any) -> TulaAIResponse? {
        guard let dict = jsonObject as? [String: Any],
              let text = dict["text"] as? String else { return nil }
        var usage: PlanUsage?
        if let raw = dict["usage"] as? [String: Any] {
            usage = PlanUsage(
                month: raw["month"] as? String ?? "",
                scans: (raw["scans"] as? NSNumber)?.intValue ?? 0,
                aiCredits: (raw["aiCredits"] as? NSNumber)?.intValue ?? 0
            )
        }
        return TulaAIResponse(
            text: text,
            model: dict["model"] as? String ?? "",
            creditsUsed: (dict["creditsUsed"] as? NSNumber)?.intValue ?? 0,
            usage: usage
        )
    }
}

nonisolated enum TulaAIError: Error, Equatable, Sendable {
    /// `resource-exhausted` with `{ reason: "quota" }`: the month's count is used.
    case quotaExhausted
    /// `resource-exhausted` with `{ reason: "daily" }`: today's count is used.
    case dailyLimit
    /// `resource-exhausted` with `{ reason: "fair-use" }`: the hidden monthly
    /// AI allowance is used, for every task.
    case fairUseReached
    /// `resource-exhausted` for the per-minute rate limit.
    case rateLimited
    /// `unavailable`: model error, fall back on device.
    case unavailable
    /// `permission-denied`: plan does not include the task.
    case notEntitled
    case unauthenticated
    case invalidRequest
    /// No Firebase configuration / transport.
    case notConfigured
    case network
}

/// Closure-based transport so the share extension can compile this file
/// without Firebase. The main app installs a Functions-backed one.
nonisolated struct TulaAITransport: Sendable {
    let send: @Sendable (TulaAIRequest) async throws -> TulaAIResponse

    init(send: @escaping @Sendable (TulaAIRequest) async throws -> TulaAIResponse) {
        self.send = send
    }
}

/// Process-wide hooks installed by the main app at launch. Nil in the share
/// extension, which then routes past Tula AI.
nonisolated enum TulaAIBridge {
    nonisolated(unsafe) static var transport: TulaAITransport?
    /// Called once when a task's limit (month, day or fair use) is first reported reached.
    nonisolated(unsafe) static var onQuotaExhausted: (@Sendable (TulaAITask, TulaAIError) -> Void)?
    /// Server usage after each successful call.
    nonisolated(unsafe) static var onUsage: (@Sendable (PlanUsage) -> Void)?
    /// Non-private context for v2 requests; installed by the main app.
    nonisolated(unsafe) static var cloudContext: (@Sendable () async -> TulaAICloudContext)?
}

// MARK: - JSON Schema bridging

nonisolated enum TulaAISchema {
    /// Converts the Gemini-native schemas `CloudAIParser` already maintains
    /// (`type: "OBJECT"`, `nullable: true`) into the OpenAI-strict JSON
    /// Schema the `ai` callable accepts (`anyOf [T, null]`).
    static func jsonSchema(fromGemini node: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        let type = (node["type"] as? String)?.lowercased() ?? "string"
        out["type"] = type
        if let description = node["description"] as? String {
            out["description"] = description
        }
        if type == "object" {
            let properties = node["properties"] as? [String: Any] ?? [:]
            var converted: [String: Any] = [:]
            for (key, value) in properties {
                if let child = value as? [String: Any] {
                    converted[key] = jsonSchema(fromGemini: child)
                }
            }
            out["properties"] = converted
            out["required"] = (node["required"] as? [String]) ?? []
            out["additionalProperties"] = false
        } else if type == "array", let items = node["items"] as? [String: Any] {
            out["items"] = jsonSchema(fromGemini: items)
        }
        if node["nullable"] as? Bool == true {
            return ["anyOf": [out, ["type": "null"]]]
        }
        return out
    }

    /// Plus receipts must not ask for line items (CONTRACT.md `ai`).
    static func removingItems(fromGemini schema: [String: Any]) -> [String: Any] {
        var copy = schema
        if var properties = copy["properties"] as? [String: Any] {
            properties.removeValue(forKey: "items")
            copy["properties"] = properties
        }
        if let required = copy["required"] as? [String] {
            copy["required"] = required.filter { $0 != "items" }
        }
        return copy
    }

    /// Model output → JSON object. Tolerates stray code fences.
    static func parseModelJSON(_ text: String) -> [String: Any]? {
        let cleaned = text
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = cleaned.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

// MARK: - App Group stores

nonisolated enum AIAppGroup {
    static let id = WidgetStorage.appGroupID
}

/// Consent recorded before data is first sent to Tula AI or to a BYOK
/// provider (App Review guideline 5.1.2(i)).
nonisolated enum AIConsent {
    nonisolated enum Subject: Hashable, Identifiable, Sendable {
        case tulaAI
        case byok(ByokProvider)

        var id: String { storageKey }

        var storageKey: String {
            switch self {
            case .tulaAI: return "aiConsent.tulaAI"
            case .byok(let provider): return "aiConsent.byok.\(provider.rawValue)"
            }
        }
    }

    nonisolated enum Decision: String, Sendable {
        case granted, declined
    }

    static func decision(for subject: Subject) -> Decision? {
        UserDefaults(suiteName: AIAppGroup.id)?
            .string(forKey: subject.storageKey)
            .flatMap(Decision.init(rawValue:))
    }

    static func isGranted(_ subject: Subject) -> Bool {
        decision(for: subject) == .granted
    }

    static func record(_ decision: Decision, for subject: Subject) {
        UserDefaults(suiteName: AIAppGroup.id)?.set(decision.rawValue, forKey: subject.storageKey)
    }

    static func reset(_ subject: Subject) {
        UserDefaults(suiteName: AIAppGroup.id)?.removeObject(forKey: subject.storageKey)
    }
}

/// What a consent answer changes. Not now changes nothing: the reader, the backup and
/// a key waiting to be saved all stay as they were.
nonisolated enum AIConsentOutcome {
    static func apply(_ decision: AIConsent.Decision, pendingReader: AIReader?,
                      pendingBackup: Bool) -> (reader: AIReader?, backup: Bool?) {
        guard decision == .granted else { return (nil, nil) }
        return (pendingReader, pendingBackup ? true : nil)
    }

    static func savesKey(_ decision: AIConsent.Decision?) -> Bool { decision == .granted }
}

/// Who reads entries: Tula AI, the user's own API key, or nothing that leaves the phone.
/// Same raw values as Android's, so the synced settings record carries one choice.
nonisolated enum AIReader: String, Sendable, CaseIterable {
    case tulaAI, ownKey, onDevice
}

/// Settings › Tula AI: the reader and backup choices. In the App Group, so the
/// share extension routes the same way.
enum AIReaderSettings {
    static let readerKey = "ai.reader"
    static let backupKey = "ai.backup"
    private static let migratedKey = "ai.reader.migrated"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AIAppGroup.id) }

    /// The stored choice, falling back when its reader can't work, so what's ticked is
    /// what reads: Tula AI needs its consent, the own key a saved key the user allowed.
    static var reader: AIReader {
        get { effective(stored: storedReader, hasKey: hasUsableKey, tulaAIConsented: AIConsent.isGranted(.tulaAI)) }
        set { defaults?.set(newValue.rawValue, forKey: readerKey) }
    }

    static var storedReader: AIReader {
        defaults?.string(forKey: readerKey).flatMap(AIReader.init(rawValue:)) ?? .tulaAI
    }

    static var backup: Bool {
        get { defaults?.object(forKey: backupKey) as? Bool ?? true }
        set { defaults?.set(newValue, forKey: backupKey) }
    }

    static var hasAnyKey: Bool {
        !CloudAIConfig.loadGemini().apiKey.isEmpty || !CloudAIConfig.load().apiKey.isEmpty
    }

    /// A saved key the user allowed to read entries. A key without that consent is never used.
    static var hasUsableKey: Bool {
        ByokProvider.allCases.contains { provider in
            let config = provider == .gemini ? CloudAIConfig.loadGemini() : CloudAIConfig.load()
            return !config.apiKey.isEmpty && AIConsent.isGranted(.byok(provider))
        }
    }

    nonisolated static func effective(stored: AIReader, hasKey: Bool, tulaAIConsented: Bool) -> AIReader {
        switch stored {
        case .tulaAI: return tulaAIConsented ? .tulaAI : .onDevice
        case .ownKey: return hasKey ? .ownKey : (tulaAIConsented ? .tulaAI : .onDevice)
        case .onDevice: return .onDevice
        }
    }

    /// Maps the old switches to the new choice once, before settings start syncing,
    /// so it counts as set before sync and a synced choice wins.
    static func migrateIfNeeded() {
        guard let defaults, !defaults.bool(forKey: migratedKey) else { return }
        defer { defaults.set(true, forKey: migratedKey) }
        guard defaults.object(forKey: readerKey) == nil else { return }
        let choice = migratedChoice(consent: AIConsent.decision(for: .tulaAI),
                                    keyFirst: ByokPreferences.overridesTulaAI,
                                    hasKey: hasAnyKey)
        defaults.set(choice.reader.rawValue, forKey: readerKey)
        defaults.set(choice.backup, forKey: backupKey)
    }

    nonisolated static func migratedChoice(consent: AIConsent.Decision?, keyFirst: Bool,
                                           hasKey: Bool) -> (reader: AIReader, backup: Bool) {
        switch consent {
        case .granted:
            if keyFirst && hasKey { return (.ownKey, true) }
            return (.tulaAI, hasKey)
        case .declined:
            return hasKey ? (.ownKey, false) : (.onDevice, true)
        case nil:
            if hasKey { return (.ownKey, false) }
            // Never asked: Tula AI, so first use asks for consent as before. Free routes
            // nothing to the cloud whatever is stored, and gets Tula AI on upgrade.
            return (.tulaAI, true)
        }
    }
}

/// User preferences for "Use your own key". Kept only to migrate the old
/// "Use my key first" switch and for older phones' synced key records.
nonisolated enum ByokPreferences {
    private static let overrideKey = "byok.overridesTulaAI"

    /// Pro only: prefer the user's own key over Tula AI. On unless turned
    /// off: adding a key means wanting it used.
    static var overridesTulaAI: Bool {
        get { UserDefaults(suiteName: AIAppGroup.id)?.object(forKey: overrideKey) as? Bool ?? true }
        set { UserDefaults(suiteName: AIAppGroup.id)?.set(newValue, forKey: overrideKey) }
    }
}

/// Remembers a `resource-exhausted { reason: "quota" }` for the rest of the
/// month so we stop calling the server and parse on device instead.
nonisolated enum TulaAIQuota {
    nonisolated enum Bucket: String, Sendable {
        case scans, credits, repairs
    }

    private static func key(_ bucket: Bucket) -> String { "tulaAI.quotaExhausted.\(bucket.rawValue)" }

    /// Server usage months are UTC (CONTRACT.md v1.2).
    static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    static func monthKey(for date: Date, calendar: Calendar = utcCalendar) -> String {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", comps.year ?? 0, comps.month ?? 0)
    }

    static func dayKey(for date: Date, calendar: Calendar = utcCalendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    /// Stored as the month ("2027-01") or the UTC day ("2027-01-10") the
    /// limit holds for; it lapses on its own when that period ends.
    static func isExhausted(_ bucket: Bucket, now: Date = .now) -> Bool {
        guard let stored = UserDefaults(suiteName: AIAppGroup.id)?.string(forKey: key(bucket)) else { return false }
        return stored == monthKey(for: now) || stored == dayKey(for: now)
    }

    /// Marks the buckets an error closes: a daily or monthly limit closes the
    /// task's own bucket, fair use closes all. Returns true when something
    /// was newly marked (toast once).
    @discardableResult
    static func markExhausted(for task: TulaAITask, error: TulaAIError, now: Date = .now) -> Bool {
        let buckets: [Bucket]
        let period: String
        switch error {
        case .quotaExhausted: buckets = [task.quotaBucket]; period = monthKey(for: now)
        case .dailyLimit: buckets = [task.quotaBucket]; period = dayKey(for: now)
        // Background checks must not close scans and entries without a word.
        case .fairUseReached: buckets = task.quotaBucket == .repairs ? [.repairs] : [.scans, .credits, .repairs]; period = monthKey(for: now)
        default: return false
        }
        // A bucket closed for the day still takes a month-long close: the
        // longer period must win, or fair use would reopen tomorrow.
        let defaults = UserDefaults(suiteName: AIAppGroup.id)
        var marked = false
        for bucket in buckets {
            let stored = defaults?.string(forKey: key(bucket))
            guard stored != period, stored != monthKey(for: now) else { continue }
            defaults?.set(period, forKey: key(bucket))
            marked = true
        }
        return marked
    }

    static func clear() {
        let defaults = UserDefaults(suiteName: AIAppGroup.id)
        for bucket in [Bucket.scans, .credits, .repairs] {
            defaults?.removeObject(forKey: key(bucket))
        }
    }
}

/// Local tallies of what Tula AI did, for the trial-ending summary.
nonisolated struct AIUsageCounters: Equatable, Sendable {
    var expensesFilled: Int
    var receiptsRead: Int

    private static let expensesKey = "aiCounters.expensesFilled"
    private static let receiptsKey = "aiCounters.receiptsRead"

    static func load() -> AIUsageCounters {
        let defaults = UserDefaults(suiteName: AIAppGroup.id)
        return AIUsageCounters(
            expensesFilled: defaults?.integer(forKey: expensesKey) ?? 0,
            receiptsRead: defaults?.integer(forKey: receiptsKey) ?? 0
        )
    }

    static func record(_ task: TulaAITask, count: Int = 1) {
        guard count > 0, let defaults = UserDefaults(suiteName: AIAppGroup.id) else { return }
        let key: String
        switch task {
        case .parseText, .parseVoice: key = expensesKey
        case .receipt: key = receiptsKey
        case .review, .enrich, .pickAmount: return
        }
        defaults.set(defaults.integer(forKey: key) + count, forKey: key)
    }

    static func reset() {
        let defaults = UserDefaults(suiteName: AIAppGroup.id)
        for key in [expensesKey, receiptsKey] {
            defaults?.removeObject(forKey: key)
        }
    }
}

// MARK: - Sensitive data copy

/// Shown wherever users type or attach free content (receipts, notes, AI
/// consent, share extension).
nonisolated enum SensitiveDataCopy {
    static let message = "Don't add sensitive details — no full card or account numbers, CVV, OTPs, PINs, passwords, Aadhaar/PAN or medical information. Tula only needs amount, merchant and date."
    static let short = "Skip card numbers, OTPs, PINs, Aadhaar/PAN and medical details."
}
