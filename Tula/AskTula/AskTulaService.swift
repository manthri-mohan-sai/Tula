//
//  AskTulaService.swift
//  Tula
//
//  Ask Tula end to end: checks the plan, keeps private data on the phone,
//  sends only the question plus category, account and merchant names
//  (never amounts or expenses), then answers locally with AskTulaEngine.
//

import Foundation
import SwiftData

@MainActor
enum AskTulaService {
    enum Failure: Error, Equatable {
        case locked
        case needsConsent
        case notConfigured
        /// The question names a private merchant: it is not sent anywhere.
        case privateMerchant
        case limit(String)
        case offline
        case failed
    }

    static let maxQuestionLength = 300
    /// Ask Tula may send this many merchant names so it can match "Swiggy"
    /// in a question (CONTRACT.md v2.2).
    static let maxMerchants = 40

    static let suggestions = [
        "How much on food this month?",
        "This month vs last month",
        "Top 5 merchants this year",
        "Biggest expense last month",
        "Average spend a day this month",
    ]

    static func ask(_ question: String, in modelContext: ModelContext, now: Date = .now) async -> Result<AskTulaAnswer, Failure> {
        let question = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxQuestionLength))
        guard !question.isEmpty else { return .failure(.failed) }
        guard EntitlementsStore.shared.access(.askTula).isGranted else { return .failure(.locked) }
        guard AIConsent.isGranted(.tulaAI) else { return .failure(.needsConsent) }
        guard let transport = TulaAIBridge.transport else { return .failure(.notConfigured) }

        let scope = PrivacyScope.make(in: modelContext)
        if scope.mentionsPrivateMerchant(question) { return .failure(.privateMerchant) }

        let expenses = (try? modelContext.fetch(FetchDescriptor<Expense>())) ?? []
        let visible = expenses.filter { !scope.isPrivate($0) }
        let request = makeRequest(question: question, visible: visible, scope: scope, in: modelContext, now: now)

        let response: TulaAIResponse
        do {
            response = try await transport.send(request)
        } catch let error as TulaAIError {
            return .failure(failure(for: error))
        } catch {
            return .failure(.failed)
        }
        if let usage = response.usage { TulaAIBridge.onUsage?(usage) }
        guard let json = TulaAISchema.parseModelJSON(response.text),
              let query = AskTulaQuery.parse(json, today: now) else { return .failure(.failed) }
        AIUsageCounters.record(.ask)

        let code = UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let engine = AskTulaEngine(format: { Currency.format($0, code: code) })
        let records = visible.map {
            AskTulaRecord(amount: $0.amount, date: $0.date, category: $0.category?.name,
                          merchant: $0.merchant, account: $0.account?.name, title: $0.note)
        }
        let hidden = expenses.count - visible.count
        return .success(engine.answer(query, records: records, hiddenPrivateCount: hidden))
    }

    private static func makeRequest(question: String, visible: [Expense], scope: PrivacyScope,
                                    in modelContext: ModelContext, now: Date) -> TulaAIRequest {
        let categories = ((try? modelContext.fetch(FetchDescriptor<Category>())) ?? [])
            .filter { !$0.isArchived && !$0.isPrivate }
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.name)
        let accounts = ((try? modelContext.fetch(FetchDescriptor<Account>())) ?? [])
            .filter { !$0.isArchived && !$0.isVault }
            .map { TulaAIV2Input.Account(name: $0.name, kind: $0.kind.rawValue, last4: nil) }
        var uses: [String: Int] = [:]
        for expense in visible {
            guard let merchant = expense.merchant?.trimmingCharacters(in: .whitespacesAndNewlines), !merchant.isEmpty else { continue }
            uses[merchant, default: 0] += 1
        }
        let merchants = uses.sorted { $0.value > $1.value }.prefix(maxMerchants).map(\.key)

        var input = TulaAIV2Input(task: TulaAITask.ask.rawValue, text: question, categories: categories, accounts: accounts)
        input.context = TulaAICloudContext(merchants: merchants, corrections: [], ranges: [])
        input.now = now
        var request = TulaAIRequest(task: .ask, system: "", user: "", schemaJSON: nil,
                                    imageBase64: nil, imageMime: nil, maxOutputTokens: nil)
        request.v2 = input
        return request
    }

    private static func failure(for error: TulaAIError) -> Failure {
        switch error {
        case .quotaExhausted, .dailyLimit, .fairUseReached:
            if TulaAIQuota.markExhausted(for: .ask, error: error) {
                TulaAIBridge.onQuotaExhausted?(.ask, error)
            }
            return .limit(AILimitCopy.notice(task: .ask, error: error, limits: EntitlementsStore.shared.current.limits))
        case .notEntitled: return .locked
        case .network: return .offline
        case .notConfigured: return .notConfigured
        default: return .failed
        }
    }

    static func message(for failure: Failure) -> String {
        switch failure {
        case .locked: return "Ask Tula is part of Pro."
        case .needsConsent: return "Allow Tula AI to send your question."
        case .notConfigured: return "Tula's online services aren't set up in this build."
        case .privateMerchant: return "This question names a private merchant, so it stays on your phone. Open the merchant's expenses to see them."
        case .limit(let text): return text
        case .offline: return "You're offline. Ask again when you're connected."
        case .failed: return "Couldn't understand that one. Try asking about an amount, a category, a merchant or a period."
        }
    }
}
