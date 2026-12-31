import Foundation
import Testing
@testable import Tula

@MainActor @Suite("How much was it?")
struct AnsweredAmountTests {
    @Test("one clear amount, in figures or words", arguments: [
        ("1240", 1240), ("₹1,240.50", 1240.5), ("500/-", 500), ("5", 5), ("twenty two rupees", 22), ("Twenty-two", 22), ("paid twenty two rupees", 22),
        ("it was twelve hundred and forty", 1240), ("two fifty", 250), ("1.2k", 1200), ("22 rupees 50 paise", 22.5), ("iravai rendu rupayalu", 22),
    ] as [(String, Double)])
    func clear(text: String, amount: Double) {
        #expect(AnsweredAmount(text)?.amount == amount)
        #expect(AnsweredAmount(text)?.day == nil)
    }

    @Test("anything else is asked again", arguments: [
        "", "yes", "not yet", "22 or 23 rupees", "22 rupees and 50 for parking", "minus 20", "-20", "0", "twenty to rupees", "100+50", "2 x 50", "2 bills 500", "99999999999",
    ])
    func unclear(text: String) { #expect(AnsweredAmount(text) == nil) }

    @Test("the day is kept when it is said")
    func day() throws {
        let answer = try #require(AnsweredAmount("paid 500 yesterday"))
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: .now))
        #expect(answer.amount == 500)
        #expect(try Calendar.current.isDate(#require(answer.day), inSameDayAs: yesterday))
    }
}
