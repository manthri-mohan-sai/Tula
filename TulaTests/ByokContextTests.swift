import Foundation
import Testing
@testable import Tula

/// Your own key must see exactly what Tula AI sees: the cloud context, rendered as text.
@MainActor
@Suite("Own key context")
struct ByokContextTests {

    private let sample = TulaAICloudContext(
        merchants: ["Paradise", "DMart"],
        corrections: [.init(from: "mayur club", to: "Mayura Club")],
        ranges: [.init(merchant: "Paradise", low: 300, high: 650)],
        subcategories: ["Food": ["Dining out", "Snacks"], "Shopping": []]
    )

    private var fixedNow: Date { Date(timeIntervalSince1970: 1_767_000_000) }

    @Test func carriesEveryCloudContextField() {
        let text = FMContextBuilder.cloudContextText(sample, now: fixedNow)
        #expect(text.contains("Paradise, DMart"))
        #expect(text.contains("\"Paradise\": 300-650"))
        #expect(text.contains("\"mayur club\" → \"Mayura Club\""))
        #expect(text.contains("- Food: Dining out, Snacks"))
        #expect(!text.contains("- Shopping:"))
    }

    @Test func leavesOutWhatOnlyTheOnDeviceModelSees() {
        let text = FMContextBuilder.cloudContextText(sample, now: fixedNow)
        for marker in ["RECENT EXPENSES", "SPENDING VELOCITY", "TIME-PATTERN HINT", "LEARNED PREFERENCES", "PAYMENT ACCOUNTS"] {
            #expect(!text.contains(marker))
        }
    }

    @Test func emptyContextIsTimeOnly() {
        let text = FMContextBuilder.cloudContextText(.empty, now: fixedNow)
        #expect(text == FMContextBuilder.buildTimeOnly(now: fixedNow))
    }
}
