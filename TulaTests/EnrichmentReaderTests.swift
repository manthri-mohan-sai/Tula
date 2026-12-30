import Foundation
import Testing
@testable import Tula

@MainActor
@Suite("Enrichment request")
struct EnrichmentReaderTests {
    private let request = EnrichmentRequest(taskID: UUID(), text: "ghee 180 at DMart", subjects: [.init(kind: .item, name: "ghee")],
                                            categories: ["Groceries"], alternatives: ["gee 180"])

    @Test("carries the entry's words and category names, no context about the person, and the same id every time")
    func payload() throws {
        let sent = TulaAIRequest(enrich: request)
        #expect(sent.requestId == request.taskID.uuidString.lowercased())
        #expect(TulaAIRequest(enrich: request).requestId == sent.requestId)
        let payload = sent.payload(), input = try #require(payload["input"] as? [String: Any])
        #expect(payload["task"] as? String == "enrich")
        #expect(input["subjects"] as? [[String: String]] == [["kind": "item", "name": "ghee"]])
        #expect(input["alternatives"] as? [String] == ["gee 180"])
        for key in ["accounts", "merchants", "corrections", "ranges"] { #expect((input[key] as? [Any])?.isEmpty == true) }
    }

    @Test("asking for an amount sends the message and its figures, and nothing about the person")
    func amountPayload() throws {
        let question = try #require(AmountQuestion("order for 9876543210 worth Rs.1899. You saved Rs.901"))
        let payload = TulaAIRequest(pickAmount: question).payload(), input = try #require(payload["input"] as? [String: Any])
        #expect(payload["task"] as? String == "pickAmount")
        #expect((input["figures"] as? [String])?.count == 2)
        #expect((input["text"] as? String)?.contains("9876543210") == false)
        for key in ["categories", "accounts", "merchants", "corrections", "ranges"] { #expect((input[key] as? [Any])?.isEmpty == true) }
    }

    @Test("a limit waits, a refusal stops, a lost connection doesn't count")
    func failures() {
        #expect(EnrichmentFailure(.network) == .offline)
        #expect(EnrichmentFailure(.unavailable) == .busy)
        #expect(EnrichmentFailure(.dailyLimit) == .dailyLimit)
        #expect(EnrichmentFailure(.fairUseReached) == .monthlyLimit)
        #expect(EnrichmentFailure(.notEntitled) == .notAllowed)
    }

    @Test("Free asks nobody; Plus and Pro may")
    func plans() {
        #expect(TulaAITask.enrich.quotaBucket == .repairs)
        #expect(Entitlements.defaultFeatures(for: .plus).contains(TulaAITask.enrich.requiredFeature))
        #expect(!Entitlements.defaultFeatures(for: .free).contains(TulaAITask.enrich.requiredFeature))
    }
}
