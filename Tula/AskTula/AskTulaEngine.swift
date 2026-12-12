//
//  AskTulaEngine.swift
//  Tula
//
//  Ask Tula, step 2: runs a query over the user's expenses on the device and
//  writes the answer. Every number is computed here; nothing generated.
//  Pure: takes plain records and a money formatter, so it is unit-tested
//  without SwiftData.
//

import Foundation

nonisolated struct AskTulaRecord: Equatable, Sendable {
    var amount: Double
    var date: Date
    var category: String?
    var merchant: String?
    var account: String?
    var title: String?
}

nonisolated struct AskTulaAnswer: Equatable, Sendable {
    nonisolated struct Row: Equatable, Sendable, Identifiable {
        var label: String
        var value: String
        /// 0...1 of the answer's total, for a share bar.
        var share: Double?
        var id: String { label + value }
    }

    var headline: String
    var detail: String?
    var rows: [Row] = []
    var footnote: String?
    /// "Food · 1–12 Dec": what the numbers cover, shown under the answer.
    var scope: String?
}

nonisolated struct AskTulaEngine {
    var calendar: Calendar = .current
    var format: @Sendable (Double) -> String
    var locale: Locale = Locale(identifier: "en_IN")

    func answer(_ query: AskTulaQuery, records all: [AskTulaRecord], hiddenPrivateCount: Int = 0) -> AskTulaAnswer {
        var answer = compute(query, all)
        if hiddenPrivateCount > 0, query.kind != .unsupported {
            answer.footnote = [answer.footnote, "Private items aren't included."].compactMap { $0 }.joined(separator: " ")
        }
        return answer
    }

    private func compute(_ q: AskTulaQuery, _ all: [AskTulaRecord]) -> AskTulaAnswer {
        let filtered = all.filter { matches($0, q) }
        let inRange = filtered.filter { contains(q.range, $0.date) }
        let scope = scopeLabel(q)
        switch q.kind {
        case .unsupported:
            return AskTulaAnswer(
                headline: "I can't answer that one yet.",
                detail: q.note.map { "\($0)." },
                footnote: "Try \"How much on food this month?\", \"Top 5 merchants this year\" or \"Biggest expense in November\"."
            )
        case _ where inRange.isEmpty && q.kind != .compare:
            return AskTulaAnswer(headline: "No expenses found.", detail: "Nothing matches \(scope).", scope: scope)
        case .total:
            return total(q, inRange, scope)
        case .compare:
            return compare(q, filtered, scope)
        case .breakdown, .top:
            return breakdown(q, inRange, scope)
        case .average:
            return average(q, inRange, scope)
        case .count:
            let sum = inRange.reduce(0) { $0 + $1.amount }
            return AskTulaAnswer(headline: "\(inRange.count) \(inRange.count == 1 ? "expense" : "expenses")",
                                 detail: "\(format(sum)) in total.", scope: scope)
        case .list:
            let limit = q.limit ?? 10
            let rows = inRange.sorted { $0.date > $1.date }.prefix(limit).map(listRow)
            let more = inRange.count > limit ? "Showing the latest \(limit) of \(inRange.count)." : nil
            return AskTulaAnswer(headline: "\(inRange.count) \(inRange.count == 1 ? "expense" : "expenses"), \(format(inRange.reduce(0) { $0 + $1.amount }))",
                                 detail: more, rows: Array(rows), scope: scope)
        case .largest:
            let limit = q.limit ?? 1
            let sorted = inRange.sorted { $0.amount > $1.amount }
            guard let top = sorted.first else { return AskTulaAnswer(headline: "No expenses found.", scope: scope) }
            let headline = "Biggest: \(format(top.amount))\(top.merchant.map { " at \($0)" } ?? "") on \(dayLabel(top.date))"
            let rows = limit > 1 ? sorted.prefix(limit).map(listRow) : []
            return AskTulaAnswer(headline: headline, detail: top.category.map { "Category: \($0)." }, rows: rows, scope: scope)
        }
    }

    // MARK: Kinds

    private func total(_ q: AskTulaQuery, _ items: [AskTulaRecord], _ scope: String) -> AskTulaAnswer {
        let sum = items.reduce(0) { $0 + $1.amount }
        let biggest = items.max { $0.amount < $1.amount }
        var detail = "\(items.count) \(items.count == 1 ? "expense" : "expenses")"
        if let biggest, items.count > 1 {
            detail += " · biggest \(format(biggest.amount))\(biggest.merchant.map { " at \($0)" } ?? "")"
        }
        // Where the money went, along the dimension the question didn't fix.
        let group: AskTulaQuery.Group = q.category == nil ? .category : (q.merchant == nil ? .merchant : .day)
        let rows = groupRows(items, by: group, total: sum, limit: 3)
        return AskTulaAnswer(headline: "\(format(sum)) spent", detail: detail + ".", rows: rows.count > 1 ? rows : [], scope: scope)
    }

    private func compare(_ q: AskTulaQuery, _ filtered: [AskTulaRecord], _ scope: String) -> AskTulaAnswer {
        guard let other = q.compareRange else { return total(q, filtered.filter { contains(q.range, $0.date) }, scope) }
        let now = filtered.filter { contains(q.range, $0.date) }
        let then = filtered.filter { contains(other, $0.date) }
        let a = now.reduce(0) { $0 + $1.amount }, b = then.reduce(0) { $0 + $1.amount }
        let headline: String
        if b == 0 {
            headline = a == 0 ? "Nothing spent in either period." : "\(format(a)), up from nothing"
        } else {
            let change = (a - b) / b * 100
            let pct = Int(abs(change).rounded())
            headline = pct == 0
                ? "\(format(a)), about the same as before"
                : "\(format(a)), \(change > 0 ? "up" : "down") \(pct)% from \(format(b))"
        }
        // Biggest movers between the two periods.
        let group: AskTulaQuery.Group = q.category == nil ? .category : .merchant
        let nowBy = sums(now, by: group), thenBy = sums(then, by: group)
        let movers = Set(nowBy.keys).union(thenBy.keys)
            .map { ($0, (nowBy[$0] ?? 0) - (thenBy[$0] ?? 0)) }
            .filter { abs($0.1) >= 1 }
            .sorted { abs($0.1) > abs($1.1) }
            .prefix(3)
            .map { AskTulaAnswer.Row(label: $0.0, value: ($0.1 > 0 ? "+" : "−") + format(abs($0.1)), share: nil) }
        return AskTulaAnswer(
            headline: headline,
            detail: "\(rangeLabel(q.range)) vs \(rangeLabel(other)).",
            rows: Array(movers),
            scope: scope
        )
    }

    private func breakdown(_ q: AskTulaQuery, _ items: [AskTulaRecord], _ scope: String) -> AskTulaAnswer {
        let group = q.groupBy ?? .category
        let sum = items.reduce(0) { $0 + $1.amount }
        let limit = q.kind == .top ? (q.limit ?? 5) : (q.limit ?? 8)
        let all = groupRows(items, by: group, total: sum, limit: Int.max)
        let rows = Array(all.prefix(limit))
        var detail: String?
        if let first = rows.first, let share = first.share {
            detail = "\(first.label) is the biggest at \(Int((share * 100).rounded()))%."
        }
        let noun = Self.noun(group, count: all.count)
        return AskTulaAnswer(
            headline: "\(format(sum)) across \(all.count) \(noun)",
            detail: detail,
            rows: rows,
            footnote: all.count > rows.count ? "\(all.count - rows.count) more not shown." : nil,
            scope: scope
        )
    }

    private func average(_ q: AskTulaQuery, _ items: [AskTulaRecord], _ scope: String) -> AskTulaAnswer {
        let per = q.averagePer ?? .day
        let sum = items.reduce(0) { $0 + $1.amount }
        let days = Double((calendar.dateComponents([.day], from: q.range.start, to: q.range.end).day ?? 0) + 1)
        let periods: Double
        switch per {
        case .day: periods = days
        case .week: periods = max(1, days / 7)
        case .month: periods = max(1, days / 30.44)
        }
        return AskTulaAnswer(
            headline: "\(format(sum / periods)) a \(per.rawValue) on average",
            detail: "\(format(sum)) over \(Int(days)) \(days == 1 ? "day" : "days").",
            scope: scope
        )
    }

    // MARK: Helpers

    private func matches(_ r: AskTulaRecord, _ q: AskTulaQuery) -> Bool {
        if let c = q.category, !same(r.category, c) { return false }
        if let a = q.account, !same(r.account, a) { return false }
        if let m = q.merchant {
            guard let name = r.merchant?.lowercased() else { return false }
            let wanted = m.lowercased()
            if !(name.contains(wanted) || wanted.contains(name)) { return false }
        }
        return true
    }

    private func same(_ value: String?, _ wanted: String) -> Bool {
        value?.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private func contains(_ range: AskTulaQuery.Range, _ date: Date) -> Bool {
        let day = calendar.startOfDay(for: date)
        return day >= range.start && day <= range.end
    }

    private func sums(_ items: [AskTulaRecord], by group: AskTulaQuery.Group) -> [String: Double] {
        items.reduce(into: [:]) { $0[key($1, group), default: 0] += $1.amount }
    }

    private func groupRows(_ items: [AskTulaRecord], by group: AskTulaQuery.Group, total: Double, limit: Int) -> [AskTulaAnswer.Row] {
        let byKey = sums(items, by: group)
        let ordered: [(String, Double)]
        switch group {
        case .day, .week, .month:
            // Time groups read best in time order.
            let firstDate = items.reduce(into: [String: Date]()) { $0[key($1, group)] = min($0[key($1, group)] ?? $1.date, $1.date) }
            ordered = byKey.sorted { (firstDate[$0.key] ?? .distantPast) < (firstDate[$1.key] ?? .distantPast) }
        default:
            ordered = byKey.sorted { $0.value > $1.value }
        }
        return ordered.prefix(limit).map {
            AskTulaAnswer.Row(label: $0.0, value: format($0.1), share: total > 0 ? $0.1 / total : nil)
        }
    }

    private func key(_ r: AskTulaRecord, _ group: AskTulaQuery.Group) -> String {
        switch group {
        case .category: return r.category ?? "Uncategorised"
        case .merchant: return r.merchant ?? "No merchant"
        case .account: return r.account ?? "No account"
        case .day: return dayLabel(r.date)
        case .week:
            let start = calendar.dateInterval(of: .weekOfYear, for: r.date)?.start ?? r.date
            return "Week of \(dayLabel(start))"
        case .month: return monthLabel(r.date)
        }
    }

    private func listRow(_ r: AskTulaRecord) -> AskTulaAnswer.Row {
        let name = r.merchant ?? r.title ?? r.category ?? "Expense"
        return AskTulaAnswer.Row(label: "\(dayLabel(r.date)) · \(name)", value: format(r.amount), share: nil)
    }

    private static func noun(_ group: AskTulaQuery.Group, count: Int) -> String {
        let one: String
        switch group {
        case .category: one = "category"
        case .merchant: one = "merchant"
        case .account: one = "account"
        case .day: one = "day"
        case .week: one = "week"
        case .month: one = "month"
        }
        guard count != 1 else { return one }
        return one == "category" ? "categories" : one + "s"
    }

    // MARK: Labels

    func scopeLabel(_ q: AskTulaQuery) -> String {
        let filters = [q.category, q.merchant, q.account].compactMap { $0 }
        return (filters + [rangeLabel(q.range)]).joined(separator: " · ")
    }

    /// "Nov 2026" for a whole month, "1–12 Dec", "28 Nov – 3 Dec", "12 Dec".
    func rangeLabel(_ r: AskTulaQuery.Range) -> String {
        if let month = calendar.dateInterval(of: .month, for: r.start),
           calendar.isDate(r.start, inSameDayAs: month.start),
           let last = calendar.date(byAdding: .day, value: -1, to: month.end),
           calendar.isDate(r.end, inSameDayAs: last) {
            return monthLabel(r.start)
        }
        if calendar.isDate(r.start, inSameDayAs: r.end) { return dayLabel(r.start) }
        let sameMonth = calendar.isDate(r.start, equalTo: r.end, toGranularity: .month)
        let startDay = calendar.component(.day, from: r.start)
        return sameMonth ? "\(startDay)–\(dayLabel(r.end))" : "\(dayLabel(r.start)) – \(dayLabel(r.end))"
    }

    private func dayLabel(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.abbreviated))
    }

    private func monthLabel(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).year())
    }
}
