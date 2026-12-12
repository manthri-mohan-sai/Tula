//
//  AskTulaQuery.swift
//  Tula
//
//  Ask Tula, step 1: the server's AI turns a question into this query
//  (CONTRACT.md v2.2, task `ask`). It never sees expenses and never answers
//  with numbers; the app runs the query on the device (AskTulaEngine).
//

import Foundation

nonisolated struct AskTulaQuery: Equatable, Sendable {
    nonisolated enum Kind: String, Sendable, CaseIterable {
        case total, compare, breakdown, top, average, count, list, largest, unsupported
    }

    nonisolated enum Group: String, Sendable, CaseIterable {
        case category, merchant, account, day, week, month
    }

    nonisolated enum Per: String, Sendable {
        case day, week, month
    }

    /// Inclusive local-day range.
    nonisolated struct Range: Equatable, Sendable {
        var start: Date
        var end: Date
    }

    var kind: Kind
    var range: Range
    var compareRange: Range?
    var category: String?
    var merchant: String?
    var account: String?
    var groupBy: Group?
    var averagePer: Per?
    var limit: Int?
    var note: String?

    static let maxLimit = 20
    /// Longest range a question may cover; older history is still there, but
    /// a runaway range from the model should not scan years by accident.
    static let maxYears = 5

    /// Parses and sanitises the model's JSON. Dates in the future are pulled
    /// back to today, a reversed range is swapped, limits are clamped.
    /// Returns nil when the JSON is not a usable query.
    static func parse(_ json: [String: Any], today: Date, calendar: Calendar = .current) -> AskTulaQuery? {
        guard let kindRaw = json["kind"] as? String, let kind = Kind(rawValue: kindRaw) else { return nil }
        let todayStart = calendar.startOfDay(for: today)
        guard let range = dayRange(json["from"], json["to"], todayStart: todayStart, calendar: calendar) else {
            return kind == .unsupported
                ? AskTulaQuery(kind: .unsupported, range: Range(start: todayStart, end: todayStart), note: text(json["note"]))
                : nil
        }
        var query = AskTulaQuery(kind: kind, range: range)
        query.compareRange = dayRange(json["compare_from"], json["compare_to"], todayStart: todayStart, calendar: calendar)
        query.category = text(json["category"])
        query.merchant = text(json["merchant"])
        query.account = text(json["account"])
        query.groupBy = (json["group_by"] as? String).flatMap(Group.init(rawValue:))
        query.averagePer = (json["average_per"] as? String).flatMap(Per.init(rawValue:))
        if let limit = (json["limit"] as? NSNumber)?.intValue {
            query.limit = min(max(limit, 1), maxLimit)
        }
        query.note = text(json["note"])
        if kind == .compare && query.compareRange == nil { query.compareRange = previousRange(before: range, calendar: calendar) }
        if (kind == .breakdown || kind == .top) && query.groupBy == nil { query.groupBy = .category }
        return query
    }

    init(kind: Kind, range: Range, compareRange: Range? = nil, category: String? = nil, merchant: String? = nil,
         account: String? = nil, groupBy: Group? = nil, averagePer: Per? = nil, limit: Int? = nil, note: String? = nil) {
        self.kind = kind
        self.range = range
        self.compareRange = compareRange
        self.category = category
        self.merchant = merchant
        self.account = account
        self.groupBy = groupBy
        self.averagePer = averagePer
        self.limit = limit
        self.note = note
    }

    private static func text(_ value: Any?) -> String? {
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return String(s.prefix(60))
    }

    private static func dayRange(_ from: Any?, _ to: Any?, todayStart: Date, calendar: Calendar) -> Range? {
        guard let start = day(from, calendar: calendar), let end = day(to, calendar: calendar) else { return nil }
        var lower = min(start, end), upper = max(start, end)
        upper = min(upper, todayStart)
        lower = min(lower, upper)
        if let earliest = calendar.date(byAdding: .year, value: -maxYears, to: todayStart) {
            lower = max(lower, earliest)
        }
        return Range(start: lower, end: upper)
    }

    private static func day(_ value: Any?, calendar: Calendar) -> Date? {
        guard let s = value as? String else { return nil }
        let parts = s.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// The same number of days just before `range`.
    static func previousRange(before range: Range, calendar: Calendar) -> Range? {
        let days = (calendar.dateComponents([.day], from: range.start, to: range.end).day ?? 0) + 1
        guard let end = calendar.date(byAdding: .day, value: -1, to: range.start),
              let start = calendar.date(byAdding: .day, value: -days, to: range.start) else { return nil }
        return Range(start: start, end: end)
    }
}
