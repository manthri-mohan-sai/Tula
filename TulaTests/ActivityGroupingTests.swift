import Foundation
import Testing
@testable import Tula

@Suite("Activity grouping on a newest-first list")
struct ActivityGroupingTests {
    private let cal = Calendar.current

    /// Dates over ~40 days, several per day, newest first, with some exact repeats.
    private func dates() -> [Date] {
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        var result: [Date] = []
        for step in 0..<300 {
            let date = now.addingTimeInterval(-Double(step * step % 997) * 3_600 - Double(step) * 11_000)
            result.append(date)
            if step % 17 == 0 { result.append(date) }
        }
        return result.sorted(by: >)
    }

    @Test func sliceMatchesAFullScan() {
        let items = dates()
        let windows: [(Date, Date)] = [
            (items[items.count / 2], items[10]),
            (.distantPast, .distantFuture),
            (items[0].addingTimeInterval(1), .distantFuture),
            (.distantPast, items.last!),
            (items[40], items[40]),
            (items[5], items[5].addingTimeInterval(1)),
        ]
        for (start, end) in windows {
            let fast = Array(NewestFirst.slice(items, from: start, to: end) { $0 })
            let scanned = items.filter { $0 >= start && $0 < end }
            #expect(fast == scanned)
        }
    }

    @Test func runsMatchDictionaryGrouping() {
        for ascending in [false, true] {
            let items = ascending ? Array(dates().reversed()) : dates()
            let grouped = Dictionary(grouping: items) { cal.startOfDay(for: $0) }
            let expected = grouped.keys.sorted(by: ascending ? (<) : (>)).map { day in
                (day, grouped[day]!.sorted(by: ascending ? (<) : (>)))
            }
            let runs = NewestFirst.runs(items) { cal.startOfDay(for: $0) }
            #expect(runs.map(\.key) == expected.map(\.0))
            #expect(runs.map(\.items) == expected.map(\.1))
        }
    }

    @Test func emptyInput() {
        #expect(NewestFirst.slice([Date](), from: .distantPast, to: .distantFuture) { $0 }.isEmpty)
        #expect(NewestFirst.runs([Date]()) { $0 }.isEmpty)
    }
}
