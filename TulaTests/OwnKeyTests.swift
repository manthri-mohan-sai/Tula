import Foundation
import Testing
@testable import Tula

@Suite("Own AI key")
@MainActor
struct OwnKeyTests {
    private func outcome(_ status: Int, _ body: String = "{}") -> ByokCheckResult.Outcome {
        ByokChecker.result(status: status, body: Data(body.utf8), model: "m", seconds: 1).outcome
    }

    @Test("a refusal says what to fix")
    func refusals() {
        #expect(outcome(200) == .working)
        #expect(outcome(401) == .rejected)
        #expect(outcome(400, #"{"error":{"message":"API key not valid. Please pass a valid API key."}}"#) == .rejected)
        #expect(outcome(429, #"{"error":{"message":"You exceeded your current quota","code":"insufficient_quota"}}"#) == .noCredit)
        #expect(outcome(429) == .busy)
        #expect(outcome(400, #"[{"error":{"message":"Request contains an invalid argument."}}]"#) == .modelRefused)
        #expect(outcome(503) == .providerDown)
    }

    @Test("Gemini 3 is never asked to turn thinking off, which it refuses")
    func thinking() {
        func config(_ model: String) -> [String: Any]? {
            (CloudAIParser.leastThinking([:], for: model)["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any]
        }
        #expect(config(CloudAIConfig.geminiDefault.model)?["thinkingLevel"] as? String == "MINIMAL")
        #expect(config("gemini-2.5-flash-lite")?["thinkingBudget"] as? Int == 0)
        #expect(config("gemini-3.1-pro") == nil)
    }
}
