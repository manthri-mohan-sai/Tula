import Foundation
import Testing
@testable import Tula

@Suite("Nudges")
struct NudgeEngineTests {
    private let calendar = TestCalendar.utc
    /// Friday 18 December 2026, 18:30.
    private var fireAt: Date { TestCalendar.day(2026, 12, 18, hour: 18).addingTimeInterval(1800) }
    private var now: Date { TestCalendar.day(2026, 12, 18) }

    private func ago(_ days: Double) -> Date { fireAt.addingTimeInterval(-days * 86_400) }

    private func visits(_ days: [Double], merchant: String = "Swiggy", category: String = "food") -> [NudgeSpend] {
        days.map { NudgeSpend(date: ago($0), paise: 30_000, category: category, merchant: merchant) }
    }

    /// One unnamed spend on each of the last 47 days (1 November on).
    private func everyDay(paise: Int = 10_000) -> [NudgeSpend] {
        (0..<47).map { NudgeSpend(date: ago(Double($0) + 0.1), paise: paise, category: "other") }
    }

    private func found(_ facts: NudgeFacts, now: Date? = nil) -> [NudgeCandidate] {
        NudgeEngine.candidates(facts, now: now ?? self.now, fireAt: fireAt, calendar: calendar)
    }

    // MARK: Frequent

    @Test("four visits against a usual one is a pattern")
    func frequent() throws {
        let facts = NudgeFacts(spends: visits([0.5, 2, 3, 5, 10, 17, 24, 31]))
        let nudge = try #require(found(facts).first)
        #expect(nudge.kind == .frequent)
        #expect(nudge.count == 4)
        #expect(nudge.isFood)
    }

    @Test("a steady habit, a new user, and old news stay quiet")
    func notFrequent() {
        let daily = (0..<34).map { Double($0) + 0.2 }
        #expect(found(NudgeFacts(spends: visits(daily))).isEmpty)
        #expect(found(NudgeFacts(spends: visits([0.5, 2, 3, 5]))).isEmpty)
        #expect(found(NudgeFacts(spends: visits([3, 4, 5, 6, 31]))).isEmpty)
    }

    @Test("health, custom categories, private and recurring spends are never joked about")
    func offLimits() {
        let days: [Double] = [0.5, 2, 3, 5, 31]
        #expect(found(NudgeFacts(spends: visits(days, merchant: "Apollo", category: "health"))).isEmpty)
        #expect(found(NudgeFacts(spends: visits(days, category: "amma's medicines"))).isEmpty)
        var oneprivate = visits(days)
        oneprivate[4].isPrivate = true
        #expect(found(NudgeFacts(spends: oneprivate)).isEmpty)
        let recurring = visits(days).map { spend in var copy = spend; copy.isRecurring = true; return copy }
        #expect(found(NudgeFacts(spends: recurring)).isEmpty)
    }

    // MARK: Good news

    private func shopping(last: Int, this: Int, isPrivate: Bool = false) -> [NudgeSpend] {
        [NudgeSpend(date: TestCalendar.day(2026, 11, 5), paise: last, category: "shopping", isPrivate: isPrivate),
         // After this point last month: must not count.
         NudgeSpend(date: TestCalendar.day(2026, 11, 25), paise: 9_000_000, category: "shopping"),
         NudgeSpend(date: TestCalendar.day(2026, 12, 5), paise: this, category: "shopping")]
    }

    @Test("a category is compared with the same point last month")
    func goodNews() throws {
        let nudge = try #require(found(NudgeFacts(spends: everyDay() + shopping(last: 500_000, this: 200_000))).first)
        #expect(nudge.kind == .goodNews)
        #expect(nudge.name == "Shopping")
        #expect(nudge.paise == 300_000)
    }

    @Test("missing days never read as savings; days closed as no-spend count as logged")
    func goodNewsNeedsLogging() {
        let days = everyDay()
        let gappy = days.enumerated().filter { $0.offset % 3 == 0 }.map(\.element)
        let extra = shopping(last: 500_000, this: 200_000)
        #expect(found(NudgeFacts(spends: gappy + extra)).isEmpty)
        let closed = Set(days.map { DayKey.string(from: $0.date, calendar: calendar) })
        #expect(!found(NudgeFacts(spends: gappy + extra, noSpendDays: closed)).isEmpty)
    }

    @Test("small drops and private spends are left out")
    func goodNewsFilters() {
        #expect(found(NudgeFacts(spends: everyDay() + shopping(last: 500_000, this: 450_000))).isEmpty)
        #expect(found(NudgeFacts(spends: everyDay() + shopping(last: 500_000, this: 200_000, isPrivate: true))).isEmpty)
    }

    // MARK: Weekend

    @Test("the weekend nudge needs a Friday, money left and spending ahead of the month")
    func weekend() {
        func kinds(left: Int, spent: Double, at date: Date) -> [NudgeKind] {
            let facts = NudgeFacts(budget: NudgeBudget(leftPaise: left, spentFraction: spent, elapsedFraction: 0.57))
            return NudgeEngine.candidates(facts, now: date, fireAt: date, calendar: calendar).map(\.kind)
        }
        #expect(kinds(left: 210_000, spent: 0.8, at: fireAt) == [.weekend])
        #expect(kinds(left: 210_000, spent: 0.5, at: fireAt).isEmpty)
        #expect(kinds(left: -100, spent: 1.1, at: fireAt).isEmpty)
        #expect(kinds(left: 210_000, spent: 0.8, at: fireAt.addingTimeInterval(-86_400)).isEmpty)
        #expect(kinds(left: 210_000, spent: 0.99, at: TestCalendar.day(2027, 4, 30)).isEmpty) // Sunday is in May
    }

    @Test("running totals are never written a day ahead")
    func totalsAreSameDayOnly() {
        let facts = NudgeFacts(spends: everyDay() + shopping(last: 500_000, this: 200_000),
                               budget: NudgeBudget(leftPaise: 210_000, spentFraction: 0.8, elapsedFraction: 0.57))
        #expect(found(facts).count == 2)
        #expect(found(facts, now: ago(0.9)).isEmpty)
    }

    // MARK: Price

    private func ghee(_ prices: [(Double, Int)], shop: String = "Ratnadeep") -> [NudgePrice] {
        prices.map { NudgePrice(key: "ghee", name: "Ghee", date: ago($0.0), merchant: shop, paise: $0.1) }
    }

    @Test("a rise at the same shop counts; a likely pack-size change doesn't")
    func priceRise() {
        #expect(found(NudgeFacts(prices: ghee([(40, 60_000), (20, 60_000), (0.5, 66_000)]))).first?.paise == 6_000)
        #expect(found(NudgeFacts(prices: ghee([(40, 60_000), (20, 60_000), (0.5, 120_000)]))).isEmpty)
        #expect(found(NudgeFacts(prices: ghee([(20, 60_000), (0.5, 66_000)]))).isEmpty)
        let moved = ghee([(40, 60_000), (20, 60_000)]) + ghee([(0.5, 66_000)], shop: "DMart")
        #expect(found(NudgeFacts(prices: moved)).isEmpty)
    }

    // MARK: Limits

    private func sent(_ kind: NudgeKind, key: String, daysAgo: Double, line: String = "pf1") -> NudgeState.Sent {
        NudgeState.Sent(kind: kind, key: key, lineID: line, at: ago(daysAgo))
    }

    private func state(_ sent: [NudgeState.Sent]) -> NudgeState {
        var state = NudgeState()
        for item in sent.sorted(by: { $0.at < $1.at }) {
            state.planned = item
            state.settle(now: now)
        }
        return state
    }

    private let swiggy = NudgeCandidate(kind: .frequent, key: "swiggy", score: 90, isFood: true, merchant: "Swiggy", count: 4)

    @Test("three in seven days is the limit")
    func weeklyLimit() {
        let three = [1.0, 3, 5].map { sent(.priceRise, key: "\($0)", daysAgo: $0) }
        #expect(!state(three).hasRoom(at: fireAt))
        #expect(state(Array(three.dropLast()) + [sent(.priceRise, key: "x", daysAgo: 7)]).hasRoom(at: fireAt))
    }

    @Test("the same subject waits out its cooldown")
    func cooldown() {
        #expect(!state([sent(.frequent, key: "swiggy", daysAgo: 10)]).allows(swiggy, at: fireAt))
        #expect(state([sent(.frequent, key: "swiggy", daysAgo: 15)]).allows(swiggy, at: fireAt))
        #expect(state([sent(.frequent, key: "zomato", daysAgo: 10)]).allows(swiggy, at: fireAt))
    }

    @Test("ignored three times goes quiet for a month; a tap keeps it coming")
    func learnsFromIgnores() {
        var ignored = state([30.0, 20, 9].map { sent(.frequent, key: "k\($0)", daysAgo: $0) })
        #expect(!ignored.allows(swiggy, at: fireAt))
        #expect(ignored.allows(swiggy, at: fireAt.addingTimeInterval(22 * 86_400)))
        ignored.recordTap(kind: .frequent, key: "k9.0")
        #expect(ignored.allows(swiggy, at: fireAt))
    }

    @Test("Fewer like this silences only that kind")
    func fewer() {
        var state = NudgeState()
        state.sendFewer(.frequent, now: now)
        #expect(!state.allows(swiggy, at: fireAt))
        #expect(state.allows(NudgeCandidate(kind: .weekend, key: "budget", score: 1), at: fireAt))
    }

    @Test("a plan counts as sent only once its time has passed")
    func settle() {
        var state = NudgeState()
        state.planned = NudgeState.Sent(kind: .weekend, key: "budget", lineID: "pw1", at: fireAt)
        state.settle(now: now)
        #expect(state.history.isEmpty)
        state.settle(now: fireAt)
        #expect(state.history.count == 1)
        #expect(state.planned == nil)
    }

    @Test("the slot moves to tomorrow once today's has passed")
    func slot() {
        #expect(NudgeEngine.nextSlot(after: now, calendar: calendar) == fireAt)
        #expect(NudgeEngine.nextSlot(after: fireAt, calendar: calendar) == fireAt.addingTimeInterval(86_400))
    }

    // MARK: Lines

    @Test("every line fills completely and ids are unique")
    func lines() {
        var ids: [String] = []
        for tone in [NudgeTone.playful, .simple] {
            for kind in NudgeKind.allCases {
                for isFood in kind == .frequent && tone == .playful ? [true, false] : [false] {
                    var candidate = NudgeCandidate(kind: kind, key: "k", score: 1)
                    switch kind {
                    case .frequent: candidate.merchant = "Swiggy"; candidate.count = 4
                    case .weekend: candidate.paise = 210_000
                    case .goodNews: candidate.name = "Food"; candidate.paise = 184_000
                    case .priceRise: candidate.name = "Ghee"; candidate.merchant = "DMart"; candidate.paise = 4_500
                    }
                    let lines = NudgeLines.lines(kind: kind, isFood: isFood, tone: tone)
                    #expect(!lines.isEmpty)
                    for line in lines {
                        ids.append(line.id)
                        let used = line.title + line.body
                        #expect(!used.contains("{count}") || candidate.count != nil)
                        #expect(!used.contains("{amount}") || candidate.paise != nil)
                        #expect(!used.contains("{merchant}") || candidate.merchant != nil)
                        #expect(!used.contains("{name}") || candidate.name != nil)
                        let text = line.filled(with: candidate) { "₹\($0 / 100)" }
                        #expect(!(text.title + text.body).contains("{"))
                    }
                }
            }
        }
        #expect(Set(ids).count == ids.count)
        #expect(NudgeLines.lines(kind: .frequent, isFood: true, tone: .essentials).isEmpty)
    }

    @Test("lines rotate, and the same facts keep the same line")
    func rotation() {
        #expect(NudgeLines.pick(for: swiggy, tone: .playful, history: [])?.id == "pf1")
        #expect(NudgeLines.pick(for: swiggy, tone: .playful, history: [])?.id == "pf1")
        let all = NudgeLines.lines(kind: .frequent, isFood: true, tone: .playful)
        let history = all.enumerated().map { sent(.frequent, key: "k", daysAgo: Double(50 - $0.offset), line: $0.element.id) }
        #expect(NudgeLines.pick(for: swiggy, tone: .playful, history: Array(history.prefix(2)))?.id == "pf3")
        #expect(NudgeLines.pick(for: swiggy, tone: .playful, history: history)?.id == "pf1")
    }
}
