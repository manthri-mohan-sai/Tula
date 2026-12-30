import Foundation
import Testing
@testable import Tula

@Suite("AI routing")
struct AIRoutingTests {

    private func context(
        plan: PlanTier,
        reachable: Bool = true,
        consented: Bool = true,
        exhausted: Bool = false,
        byok: ByokProvider? = nil,
        reader: AIReader = .tulaAI,
        backup: Bool = true,
        onDevice: Bool = false
    ) -> AIRoutingContext {
        AIRoutingContext(
            plan: plan,
            features: Entitlements.defaultFeatures(for: plan),
            tulaAIReachable: reachable,
            tulaAIConsented: consented,
            quotaExhausted: exhausted,
            byokProvider: byok,
            reader: reader,
            backup: backup,
            onDeviceModelAvailable: onDevice
        )
    }

    @Test("Free is rules-only, even with a key or Apple's model")
    func freeIsRulesOnly() {
        for task in TulaAITask.allCases {
            #expect(AIRouter.routes(for: task, context: context(plan: .free, byok: .gemini, onDevice: true)).isEmpty)
        }
    }

    @Test("Plus: Tula AI first for receipts and entries, then own key, Apple model last")
    func plusRouting() {
        let ctx = context(plan: .plus, byok: .gemini, onDevice: true)
        #expect(AIRouter.routes(for: .receipt, context: ctx) == [.tulaAI, .byok(.gemini), .onDeviceModel])
        #expect(AIRouter.routes(for: .parseText, context: ctx) == [.tulaAI, .byok(.gemini), .onDeviceModel])
        // Plans v2.2: Plus includes AI entries, so Tula AI works with no key.
        #expect(AIRouter.routes(for: .parseText, context: context(plan: .plus)) == [.tulaAI])
    }

    @Test("The chosen reader goes first; the other cloud reader only as backup")
    func readerChains() {
        for plan in [PlanTier.plus, .pro] {
            #expect(AIRouter.routes(for: .parseVoice, context: context(plan: plan, byok: .openAI))
                    == [.tulaAI, .byok(.openAI)])
            #expect(AIRouter.routes(for: .parseVoice, context: context(plan: plan, byok: .openAI, backup: false))
                    == [.tulaAI])
            #expect(AIRouter.routes(for: .receipt, context: context(plan: plan, byok: .gemini, reader: .ownKey))
                    == [.byok(.gemini), .tulaAI])
            #expect(AIRouter.routes(for: .receipt, context: context(plan: plan, byok: .gemini, reader: .ownKey, backup: false))
                    == [.byok(.gemini)])
            // Backup to Tula AI needs its consent.
            #expect(AIRouter.routes(for: .parseText, context: context(plan: plan, consented: false, byok: .gemini, reader: .ownKey))
                    == [.byok(.gemini)])
        }
    }

    @Test("This iPhone only sends nothing; Apple's model still reads text")
    func onDeviceReader() {
        let ctx = context(plan: .pro, byok: .gemini, reader: .onDevice)
        for task in TulaAITask.allCases {
            #expect(AIRouter.routes(for: task, context: ctx).isEmpty)
        }
        #expect(AIRouter.routes(for: .parseText, context: context(plan: .pro, byok: .gemini, reader: .onDevice, onDevice: true))
                == [.onDeviceModel])
    }

    @Test("Free stays rules-only whatever reader is stored")
    func freeIgnoresReader() {
        for reader in AIReader.allCases {
            #expect(AIRouter.routes(for: .parseText, context: context(plan: .free, byok: .gemini, reader: reader)).isEmpty)
        }
    }

    private func migrated(consent: AIConsent.Decision?, keyFirst: Bool, hasKey: Bool) -> String {
        let choice = AIReaderSettings.migratedChoice(consent: consent, keyFirst: keyFirst, hasKey: hasKey)
        return "\(choice.reader.rawValue)-\(choice.backup)"
    }

    @Test("old switches map to one reader choice")
    func migration() {
        #expect(migrated(consent: .granted, keyFirst: true, hasKey: true) == "ownKey-true")
        #expect(migrated(consent: .granted, keyFirst: true, hasKey: false) == "tulaAI-false")
        #expect(migrated(consent: .granted, keyFirst: false, hasKey: true) == "tulaAI-true")
        #expect(migrated(consent: .declined, keyFirst: true, hasKey: true) == "ownKey-false")
        #expect(migrated(consent: .declined, keyFirst: false, hasKey: false) == "onDevice-true")
        #expect(migrated(consent: nil, keyFirst: true, hasKey: true) == "ownKey-false")
        #expect(migrated(consent: nil, keyFirst: true, hasKey: false) == "tulaAI-true")
    }

    @Test("a reader without its key or consent falls back")
    func effectiveReader() {
        #expect(AIReaderSettings.effective(stored: .ownKey, hasKey: false, tulaAIConsented: true) == .tulaAI)
        #expect(AIReaderSettings.effective(stored: .ownKey, hasKey: false, tulaAIConsented: false) == .onDevice)
        #expect(AIReaderSettings.effective(stored: .ownKey, hasKey: true, tulaAIConsented: false) == .ownKey)
        #expect(AIReaderSettings.effective(stored: .onDevice, hasKey: true, tulaAIConsented: true) == .onDevice)
        // Tula AI without its consent never shows as ticked: nothing reads in the cloud.
        #expect(AIReaderSettings.effective(stored: .tulaAI, hasKey: true, tulaAIConsented: false) == .onDevice)
        #expect(AIReaderSettings.effective(stored: .tulaAI, hasKey: false, tulaAIConsented: true) == .tulaAI)
    }

    @Test("Not now changes nothing; allowing applies what was waiting")
    func consentOutcome() {
        let declined = AIConsentOutcome.apply(.declined, pendingReader: .ownKey, pendingBackup: true)
        #expect(declined.reader == nil && declined.backup == nil)
        let granted = AIConsentOutcome.apply(.granted, pendingReader: .tulaAI, pendingBackup: false)
        #expect(granted.reader == .tulaAI && granted.backup == nil)
        let backup = AIConsentOutcome.apply(.granted, pendingReader: nil, pendingBackup: true)
        #expect(backup.reader == nil && backup.backup == true)
    }

    @Test("a new key is saved only when allowed")
    func keyFlowConsent() {
        #expect(AIConsentOutcome.savesKey(.granted))
        #expect(!AIConsentOutcome.savesKey(.declined))
        #expect(!AIConsentOutcome.savesKey(nil))
    }

    @Test("Pro's bar shows whichever is furthest along, capped at full")
    func proBarFill() {
        #expect(AIReaderUsage.proFill(fairUsePct: 30, credits: 50, creditCap: 100, scans: 10, scanCap: 100) == 0.5)
        #expect(AIReaderUsage.proFill(fairUsePct: 80, credits: 50, creditCap: 100, scans: 10, scanCap: 100) == 0.8)
        #expect(AIReaderUsage.proFill(fairUsePct: 0, credits: 120, creditCap: 100, scans: 0, scanCap: 0) == 1)
        #expect(AIReaderUsage.proFill(fairUsePct: 0, credits: 0, creditCap: -1, scans: 0, scanCap: -1) == 0)
    }

    @Test("today's line sits at the share of the UTC month gone")
    func monthElapsed() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let start = utc.date(from: DateComponents(year: 2026, month: 4, day: 1))!
        let mid = utc.date(from: DateComponents(year: 2026, month: 4, day: 16))!
        #expect(AIReaderUsage.monthElapsed(now: start) == 0)
        #expect(abs(AIReaderUsage.monthElapsed(now: mid) - 0.5) < 0.001)
    }

    @Test("Tula AI is skipped without consent, transport or quota")
    func tulaAIPreconditions() {
        #expect(AIRouter.routes(for: .receipt, context: context(plan: .pro, consented: false)).isEmpty)
        #expect(AIRouter.routes(for: .receipt, context: context(plan: .pro, reachable: false)).isEmpty)
        #expect(AIRouter.routes(for: .receipt, context: context(plan: .pro, exhausted: true, onDevice: true))
                == [.onDeviceModel])
    }

    // MARK: - Schema bridging

    @Test("Gemini schema converts to OpenAI-strict JSON Schema")
    func schemaConversion() throws {
        let gemini: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "amount": ["type": "NUMBER"],
                "merchant": ["type": "STRING", "nullable": true],
                "items": ["type": "ARRAY", "items": ["type": "OBJECT", "properties": ["name": ["type": "STRING"]], "required": ["name"]]],
            ],
            "required": ["amount", "items"],
        ]
        let schema = TulaAISchema.jsonSchema(fromGemini: gemini)
        #expect(schema["type"] as? String == "object")
        #expect(schema["additionalProperties"] as? Bool == false)
        let properties = try #require(schema["properties"] as? [String: Any])
        let merchant = try #require(properties["merchant"] as? [String: Any])
        let anyOf = try #require(merchant["anyOf"] as? [[String: Any]])
        #expect(anyOf.count == 2)
        #expect(anyOf[1]["type"] as? String == "null")
        let items = try #require(properties["items"] as? [String: Any])
        #expect(items["type"] as? String == "array")

        let stripped = TulaAISchema.removingItems(fromGemini: gemini)
        let strippedProperties = try #require(stripped["properties"] as? [String: Any])
        #expect(strippedProperties["items"] == nil)
        #expect(stripped["required"] as? [String] == ["amount"])
    }

    @Test("model JSON parsing tolerates code fences")
    func parsesFencedJSON() {
        let parsed = TulaAISchema.parseModelJSON("```json\n{\"amount\": 40}\n```")
        #expect(parsed?["amount"] as? Int == 40)
        #expect(TulaAISchema.parseModelJSON("not json") == nil)
    }

    // MARK: - Request limits

    @Test("requests are clamped to the callable's limits")
    func clamping() {
        let request = TulaAIRequest(
            task: .parseText,
            system: String(repeating: "s", count: 20_000),
            user: String(repeating: "u", count: 9_000),
            schemaJSON: nil, imageBase64: nil, imageMime: nil,
            maxOutputTokens: 10_000
        ).clamped()
        #expect(request.system.count == TulaAIRequest.maxSystemChars)
        #expect(request.user.count == TulaAIRequest.maxUserChars)
        #expect(request.maxOutputTokens == TulaAIRequest.maxOutputTokensCap)
    }

    @Test("payload sends only contract fields")
    func payloadFields() throws {
        let schema = try JSONSerialization.data(withJSONObject: ["type": "object", "properties": [:]])
        let payload = TulaAIRequest(task: .receipt, system: "s", user: "u", schemaJSON: schema,
                                    imageBase64: "AAAA", imageMime: "image/jpeg", maxOutputTokens: 2048).payload()
        #expect(Set(payload.keys) == ["task", "system", "user", "schema", "imageBase64", "imageMime", "maxOutputTokens", "requestId"])
        #expect(payload["task"] as? String == "receipt")
    }

    @Test("v2 payload sends inputs only, never prompt text")
    func v2PayloadFields() {
        var request = TulaAIRequest(task: .receipt, system: "", user: "", schemaJSON: nil,
                                    imageBase64: "AAAA", imageMime: "image/jpeg", maxOutputTokens: nil)
        request.v2 = TulaAIV2Input(
            task: "receipt", text: nil, categories: ["Food"],
            accounts: [.init(name: "HDFC", kind: "Credit Card", last4: "1234")],
            context: TulaAICloudContext(merchants: ["Mayur Club"]),
            now: Date(timeIntervalSince1970: 1_797_000_000)
        )
        let payload = request.payload()
        #expect(Set(payload.keys) == ["v", "task", "requestId", "input"])
        let input = payload["input"] as? [String: Any]
        #expect(input?["today"] as? String != nil)
        #expect(input?["imageBase64"] as? String == "AAAA")
        #expect((input?["merchants"] as? [String]) == ["Mayur Club"])
        #expect(input?["system"] == nil)
    }

    @Test("response parsing reads text, credits and usage")
    func responseParsing() {
        let response = TulaAIResponse.from(jsonObject: [
            "text": "{}", "model": "gemini-2.5-flash", "creditsUsed": 1,
            "usage": ["scans": 3, "aiCredits": 41],
        ] as [String: Any])
        #expect(response?.creditsUsed == 1)
        #expect(response?.usage?.aiCredits == 41)
        #expect(TulaAIResponse.from(jsonObject: ["model": "x"]) == nil)
    }

    @Test("quota months are UTC")
    func utcMonth() {
        // 1 Feb 02:00 in India (UTC+5:30) is still 31 Jan in UTC.
        let date = Date(timeIntervalSince1970: 1_801_427_400) // 2027-01-31T20:30:00Z
        #expect(TulaAIQuota.monthKey(for: date) == "2027-01")
    }
}

/// Exercises the Tula AI path end to end with a fake transport.
@MainActor
@Suite("Tula AI transport", .serialized)
struct TulaAITransportTests {

    private let categories = [
        CategoryEntry(name: "Food", iconKey: "fork.knife"),
        CategoryEntry(name: "Transport", iconKey: "car.fill"),
    ]

    private final class Recorder: @unchecked Sendable {
        var requests: [TulaAIRequest] = []
        var reports = 0
    }

    @Test("parse goes through the installed transport with v2 inputs only")
    func parseUsesTransport() async {
        let recorder = Recorder()
        TulaAIBridge.transport = TulaAITransport { request in
            recorder.requests.append(request)
            return TulaAIResponse(text: #"{"amount": 40, "merchant": null, "item": "Chai", "category": "Food", "account": null}"#,
                                  model: "fake", creditsUsed: 1, usage: nil)
        }
        defer { TulaAIBridge.transport = nil }

        let result = await CloudAIParser.parse("chai 40", categories: categories,
                                               backend: .tulaAI(includeReceiptItems: false))

        #expect(result?.amount == 40)
        #expect(result?.category == "Food")
        #expect(recorder.requests.first?.task == .parseText)
        // Contract v2: the server owns prompt and schema; the app sends inputs.
        #expect(recorder.requests.first?.v2?.task == "parseText")
        #expect(recorder.requests.first?.v2?.text?.isEmpty == false)
        #expect(recorder.requests.first?.schemaJSON == nil)
        #expect(recorder.requests.first?.system.isEmpty == true)
    }

    @Test("a misheard sentence goes out with names only, and running out of checks is quiet")
    func voiceRepair() async {
        TulaAIQuota.clear()
        let recorder = Recorder()
        TulaAIBridge.transport = TulaAITransport { request in
            recorder.requests.append(request)
            if recorder.requests.count > 1 { throw TulaAIError.fairUseReached }
            return TulaAIResponse(text: #"{"text": "spent 47 on 6 eggs"}"#, model: "fake", creditsUsed: 0, usage: nil)
        }
        TulaAIBridge.cloudContext = {
            TulaAICloudContext(merchants: ["DMart"], corrections: [.init(from: "a", to: "b")], ranges: [.init(merchant: "DMart", low: 1, high: 2)])
        }
        TulaAIBridge.onQuotaExhausted = { _, _ in recorder.reports += 1 }
        defer {
            TulaAIBridge.transport = nil
            TulaAIBridge.cloudContext = nil
            TulaAIBridge.onQuotaExhausted = nil
            TulaAIQuota.clear()
        }

        let accounts = [AccountEntry(name: "SBI", kind: "Bank", last4Digits: nil)]
        let first = await CloudAIParser.repairVoice("spent 47 on 6 aches", alternatives: ["spent 47 on 6 eggs"], accounts: accounts,
                                                    backend: .tulaAI(includeReceiptItems: false))
        #expect(first == "spent 47 on 6 eggs")
        let input = recorder.requests.first?.v2?.inputPayload(image: nil, mime: nil)
        #expect(recorder.requests.first?.v2?.task == "repair")
        #expect(input?["alternatives"] as? [String] == ["spent 47 on 6 eggs"])
        #expect(input?["merchants"] as? [String] == ["DMart"])
        #expect((input?["corrections"] as? [Any])?.isEmpty == true)
        #expect((input?["ranges"] as? [Any])?.isEmpty == true)

        let second = await CloudAIParser.repairVoice("6 aches 47", alternatives: [], accounts: accounts, backend: .tulaAI(includeReceiptItems: false))
        #expect(second == nil)
        #expect(recorder.reports == 0)
        #expect(TulaAIQuota.isExhausted(.repairs))
        #expect(!TulaAIQuota.isExhausted(.scans) && !TulaAIQuota.isExhausted(.credits))
    }

    @Test("quota exhaustion falls back (nil) and reports once")
    func quotaFallback() async {
        TulaAIQuota.clear()
        let reported = Recorder()
        TulaAIBridge.transport = TulaAITransport { _ in throw TulaAIError.quotaExhausted }
        TulaAIBridge.onQuotaExhausted = { _, _ in
            reported.reports += 1
        }
        defer {
            TulaAIBridge.transport = nil
            TulaAIBridge.onQuotaExhausted = nil
            TulaAIQuota.clear()
        }

        let first = await CloudAIParser.parse("auto 120", categories: categories,
                                              backend: .tulaAI(includeReceiptItems: false))
        let second = await CloudAIParser.parse("auto 120", categories: categories,
                                               backend: .tulaAI(includeReceiptItems: false))

        #expect(first == nil)
        #expect(second == nil)
        #expect(reported.reports == 1)
        #expect(TulaAIQuota.isExhausted(.credits))
    }

    @Test("a daily limit lapses the next UTC day; fair use closes both buckets for the month")
    func limitPeriods() {
        TulaAIQuota.clear()
        defer { TulaAIQuota.clear() }
        let day = TestCalendar.day(2027, 1, 10)
        #expect(TulaAIQuota.markExhausted(for: .receipt, error: .dailyLimit, now: day))
        #expect(TulaAIQuota.isExhausted(.scans, now: day))
        #expect(!TulaAIQuota.isExhausted(.credits, now: day))
        #expect(!TulaAIQuota.isExhausted(.scans, now: day.addingTimeInterval(86_400)))

        #expect(TulaAIQuota.markExhausted(for: .parseText, error: .fairUseReached, now: day))
        #expect(TulaAIQuota.isExhausted(.scans, now: day.addingTimeInterval(5 * 86_400)))
        #expect(TulaAIQuota.isExhausted(.credits, now: day.addingTimeInterval(5 * 86_400)))
        #expect(!TulaAIQuota.markExhausted(for: .parseText, error: .unavailable, now: day))
    }

    @Test("receipt text reaches Tula AI as a document, never as an empty image")
    func receiptTextIsADocument() async {
        let recorder = Recorder()
        TulaAIBridge.transport = TulaAITransport { request in
            recorder.requests.append(request)
            return TulaAIResponse(text: "{}", model: "fake", creditsUsed: 3, usage: nil)
        }
        defer { TulaAIBridge.transport = nil }

        _ = await CloudAIParser.parseReceipt("TOTAL 140", categories: categories,
                                             backend: .tulaAI(includeReceiptItems: false))
        #expect(recorder.requests.count == 1)
        #expect(recorder.requests.first?.v2?.document == "TOTAL 140")
        #expect(recorder.requests.first?.imageBase64 == nil)
    }
}
