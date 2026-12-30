import Foundation
import Testing
@testable import Tula

@MainActor
@Suite("AI points at an amount")
struct AmountPickerTests {
    private let text = "Flipkart: order OD331298765432109000 for 9876543210 worth Rs.1899 is confirmed. You saved Rs.901"

    @Test("only figures from the message can be chosen, and long numbers stay on the phone")
    func question() throws {
        let question = try #require(AmountQuestion(text))
        #expect(question.amounts == [1899, 901])
        #expect(question.figures.count == 2)
        #expect(!question.text.contains("9876543210") && !question.text.contains("331298765432109000"))
        #expect(AmountQuestion("Your order is on its way") == nil)
    }

    @Test("a reply that isn't exactly one position is refused")
    func replies() throws {
        let question = try #require(AmountQuestion(text))
        #expect(question.choice(in: ["i": 0]) == 0)
        #expect(question.choice(in: ["i": -1]) == -1)
        for reply: [String: Any] in [["i": 2], ["i": -2], ["i": "0"], ["amount": 1899], ["i": 0, "amount": 1899], [:]] {
            #expect(question.choice(in: reply) == nil)
        }
    }
}
