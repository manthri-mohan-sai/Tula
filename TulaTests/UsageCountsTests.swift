import Foundation
import Testing
@testable import Tula

@Suite("Usage counts")
struct UsageCountsTests {
    private func day(_ month: Int, _ day: Int, hour: Int = 6) -> Date { TestCalendar.day(2027, month, day, hour: hour) }

    @Test("counts per day, and says what was used for the first time this month")
    func counting() {
        var usage = UsageCounts()
        usage.count(.addVoice, at: day(1, 5))
        usage.count(.addVoice, at: day(1, 5))
        usage.count(.stats, at: day(1, 5))
        usage.count(.addVoice, at: day(1, 6))
        #expect(usage.days == [.init(day: "2027-01-05", counts: ["add_voice": 2, "stats": 1], firstThisMonth: ["add_voice", "stats"]),
                               .init(day: "2027-01-06", counts: ["add_voice": 1], firstThisMonth: [])])
    }

    @Test("a new month starts again")
    func months() {
        var usage = UsageCounts()
        usage.count(.stats, at: day(1, 31))
        usage.count(.stats, at: day(2, 1))
        #expect(usage.days.map(\.firstThisMonth) == [["stats"], ["stats"]])
    }

    @Test("days are India's")
    func timeZone() {
        var usage = UsageCounts()
        usage.count(.stats, at: day(1, 5, hour: 18))
        usage.count(.stats, at: day(1, 5, hour: 19))
        #expect(usage.days.map(\.day) == ["2027-01-05", "2027-01-06"])
    }

    @Test("sends only days that are over, at most the last seven, and forgets them")
    func sending() {
        var usage = UsageCounts()
        for date in 1...12 { usage.count(.stats, at: day(1, date)) }
        #expect(usage.finished(at: day(1, 12)).map(\.day) == (5...11).map { String(format: "2027-01-%02d", $0) })
        usage.sent(usage.finished(at: day(1, 12)))
        #expect(usage.days.map(\.day) == ["2027-01-12"])
        #expect(usage.finished(at: day(1, 12)).isEmpty)
        #expect(usage.finished(at: day(1, 25)).isEmpty)
    }

    @Test("turned off and on again, nothing unsent stays and nobody is counted twice")
    func turningOff() {
        var usage = UsageCounts()
        usage.count(.stats, at: day(1, 5))
        usage.clear()
        #expect(usage.days.isEmpty)
        usage.count(.stats, at: day(1, 5))
        #expect(usage.days == [.init(day: "2027-01-05", counts: ["stats": 1], firstThisMonth: [])])
    }

    @Test("never more than 99, and only names the server knows")
    func limits() {
        var usage = UsageCounts()
        for _ in 0..<150 { usage.count(.stats, at: day(1, 5)) }
        #expect(usage.days.first?.counts == ["stats": 99])
        #expect(Set(TulaFeature.allCases.map(\.rawValue)) == Set("""
            add_typed add_voice add_receipt add_shared add_widget add_watch add_assistant add_auto items_split import_statement deliveries \
            recurring renewals reminders budgets accounts transfers people search stats insights reports pages export backup sync vault review catch_up
            """.split(separator: " ").map(String.init)))
    }
}
