//
//  NudgeEngine.swift
//  Tula
//
//  Decides whether anything in the user's own spending is worth a
//  notification, and which one thing it is. Pure: facts in, at most one
//  candidate out. `NudgeCenter` gathers the facts and schedules the result;
//  `NudgeLines` holds the words.
//

import Foundation

nonisolated enum NudgeTone: String, CaseIterable, Sendable {
    case playful, simple
    /// Bills, budgets and other alerts only; no nudges.
    case essentials

    var title: String {
        switch self {
        case .playful: "Playful"
        case .simple: "Simple"
        case .essentials: "Essentials only"
        }
    }
}

nonisolated enum NudgeKind: String, CaseIterable, Codable, Sendable {
    /// One place far more often than usual.
    case frequent
    /// Friday, with the monthly budget running ahead of the calendar.
    case weekend
    /// A category well below the same point last month.
    case goodNews
    /// A regular item cost more than last time at the same shop.
    case priceRise

    /// Quiet period before the same subject (shop, category, item) comes up again.
    var cooldownDays: Int {
        switch self {
        case .weekend: 6
        case .frequent, .goodNews: 14
        case .priceRise: 30
        }
    }
}

// MARK: - Facts

nonisolated struct NudgeSpend: Sendable {
    var date: Date
    var paise: Int
    /// Lower-cased category name.
    var category: String?
    /// Nil for people and unreadable UPI codes, which are never named.
    var merchant: String?
    var isPrivate = false
    /// Logged by a recurring rule, so not a choice made this week.
    var isRecurring = false
}

nonisolated struct NudgePrice: Sendable {
    var key: String
    var name: String
    var date: Date
    var merchant: String?
    var paise: Int
}

nonisolated struct NudgeBudget: Sendable {
    var leftPaise: Int
    var spentFraction: Double
    var elapsedFraction: Double
}

nonisolated struct NudgeFacts: Sendable {
    /// Everything since the start of last month, or the last 35 days if longer.
    var spends: [NudgeSpend] = []
    /// `DayKey`s the user closed as "nothing spent".
    var noSpendDays: Set<String> = []
    /// The overall monthly budget, measured at the time the nudge would fire.
    var budget: NudgeBudget?
    var prices: [NudgePrice] = []
}

// MARK: - Candidate

nonisolated struct NudgeCandidate: Equatable, Sendable {
    var kind: NudgeKind
    /// What it is about; with `kind`, drives the cooldown.
    var key: String
    var score: Double
    var isFood = false
    var name: String?
    var merchant: String?
    var count: Int?
    var paise: Int?
}

// MARK: - Rules

nonisolated enum NudgeRules {
    static let maxPerWeek = 3
    static let minScheduleLead: TimeInterval = 60
    static let fireHour = 18
    static let fireMinute = 30

    /// Categories it is fine to be light about. An allow-list on purpose:
    /// health, loans, rent and anything the user made up are never eligible.
    static let habitCategories: Set<String> = ["food", "shopping", "entertainment", "transport"]
    static let goodNewsCategories = habitCategories.union(["groceries", "fuel"])
    static let priceCategories: Set<String> = ["groceries", "food"]

    static let frequentMinimum = 3
    /// Visits in 7 days above the weekly average of the 4 weeks before.
    static let frequentExcess = 2.0
    static let maxNameLength = 26

    static let goodNewsFromDay = 10
    static let goodNewsMinDrop = 0.20
    /// The saving must also matter: a share of last month's spending to this point.
    static let goodNewsMinShare = 0.03
    /// Share of days that need an entry before "you spent less" can be trusted.
    static let minLoggedShare = 0.6

    static let weekendAheadBy = 0.05

    static let priceMinPurchases = 3
    /// Above 40% it is more likely a different pack size than a price rise.
    static let priceRisePercent = 8...40

    static let ignoredBeforeQuiet = 3
    static let quietDays = 30
    static let fewerDays = 60
}

// MARK: - Engine

nonisolated enum NudgeEngine {
    private static let day: TimeInterval = 86_400

    /// The next slot a nudge could take: today's, or tomorrow's once it has passed.
    static func nextSlot(after now: Date, calendar: Calendar = .current) -> Date? {
        func slot(_ date: Date) -> Date? {
            calendar.date(bySettingHour: NudgeRules.fireHour, minute: NudgeRules.fireMinute, second: 0, of: date)
        }
        if let today = slot(now), today.timeIntervalSince(now) > NudgeRules.minScheduleLead { return today }
        return calendar.date(byAdding: .day, value: 1, to: now).flatMap(slot)
    }

    /// The one nudge worth sending at `fireAt`, or nil for silence.
    static func pick(_ facts: NudgeFacts, state: NudgeState, now: Date, fireAt: Date,
                     calendar: Calendar = .current) -> NudgeCandidate? {
        guard state.hasRoom(at: fireAt) else { return nil }
        return candidates(facts, now: now, fireAt: fireAt, calendar: calendar)
            .filter { state.allows($0, at: fireAt) }
            .max { ($0.score, $1.key) < ($1.score, $0.key) }
    }

    static func candidates(_ facts: NudgeFacts, now: Date, fireAt: Date,
                           calendar: Calendar = .current) -> [NudgeCandidate] {
        var found = frequent(facts, at: fireAt) + priceRises(facts, at: fireAt)
        // Running totals can move before tomorrow, and a scheduled
        // notification can't. They are only offered for later today.
        if calendar.isDate(now, inSameDayAs: fireAt) {
            found += goodNews(facts, at: fireAt, calendar: calendar)
            if let weekend = weekend(facts, at: fireAt, calendar: calendar) { found.append(weekend) }
        }
        return found
    }

    // MARK: Kinds

    private static func frequent(_ facts: NudgeFacts, at fireAt: Date) -> [NudgeCandidate] {
        let weekStart = fireAt.addingTimeInterval(-7 * day)
        let baseStart = fireAt.addingTimeInterval(-35 * day)
        // Without four earlier weeks there is no "usual" to compare with.
        guard let first = facts.spends.map(\.date).min(), first <= fireAt.addingTimeInterval(-28 * day) else { return [] }

        let named = facts.spends.filter { $0.merchant != nil && !$0.isRecurring && $0.paise > 0 }
        return Dictionary(grouping: named) { $0.merchant!.lowercased() }.compactMap { key, visits in
            let week = visits.filter { $0.date > weekStart && $0.date <= fireAt }
            let usual = Double(visits.count { $0.date > baseStart && $0.date <= weekStart }) / 4
            guard week.count >= NudgeRules.frequentMinimum,
                  Double(week.count) >= usual + NudgeRules.frequentExcess,
                  !visits.contains(where: \.isPrivate),
                  week.allSatisfy({ $0.category.map(NudgeRules.habitCategories.contains) ?? false }),
                  let latest = week.max(by: { $0.date < $1.date }),
                  fireAt.timeIntervalSince(latest.date) <= 1.5 * day,
                  let name = latest.merchant, name.count <= NudgeRules.maxNameLength
            else { return nil }
            return NudgeCandidate(kind: .frequent, key: key,
                                  score: 70 + min(5 * (Double(week.count) - usual), 25),
                                  isFood: week.allSatisfy { $0.category == "food" },
                                  merchant: name, count: week.count)
        }
    }

    private static func goodNews(_ facts: NudgeFacts, at fireAt: Date, calendar: Calendar) -> [NudgeCandidate] {
        guard calendar.component(.day, from: fireAt) >= NudgeRules.goodNewsFromDay,
              let month = calendar.dateInterval(of: .month, for: fireAt)?.start,
              let lastMonth = calendar.date(byAdding: .month, value: -1, to: month) else { return [] }
        let samePoint = min(lastMonth.addingTimeInterval(fireAt.timeIntervalSince(month)), month)

        // A gap in logging looks exactly like saving money.
        guard isWellLogged(facts, from: month, to: fireAt, calendar: calendar),
              isWellLogged(facts, from: lastMonth, to: samePoint, calendar: calendar),
              facts.spends.contains(where: { $0.date <= fireAt && fireAt.timeIntervalSince($0.date) <= 2 * day })
        else { return [] }

        let before = facts.spends.filter { $0.date >= lastMonth && $0.date < samePoint }
        let current = facts.spends.filter { $0.date >= month && $0.date <= fireAt }
        let beforeTotal = before.reduce(0) { $0 + $1.paise }

        return NudgeRules.goodNewsCategories.compactMap { category in
            let then = before.filter { $0.category == category }
            let since = current.filter { $0.category == category }
            guard !(then + since).contains(where: \.isPrivate) else { return nil }
            let thenPaise = then.reduce(0) { $0 + $1.paise }
            let drop = thenPaise - since.reduce(0) { $0 + $1.paise }
            guard thenPaise > 0, !since.isEmpty,
                  Double(drop) >= Double(thenPaise) * NudgeRules.goodNewsMinDrop,
                  Double(drop) >= Double(beforeTotal) * NudgeRules.goodNewsMinShare else { return nil }
            return NudgeCandidate(kind: .goodNews, key: category,
                                  score: 50 + 40 * Double(drop) / Double(thenPaise),
                                  name: category.capitalized, paise: drop)
        }
    }

    private static func weekend(_ facts: NudgeFacts, at fireAt: Date, calendar: Calendar) -> NudgeCandidate? {
        guard calendar.component(.weekday, from: fireAt) == 6,
              let budget = facts.budget,
              budget.leftPaise > 0,   // a blown budget is not a joke
              budget.spentFraction >= budget.elapsedFraction + NudgeRules.weekendAheadBy,
              let sunday = calendar.date(byAdding: .day, value: 2, to: fireAt),
              calendar.isDate(sunday, equalTo: fireAt, toGranularity: .month)
        else { return nil }
        return NudgeCandidate(kind: .weekend, key: "budget", score: 85, paise: budget.leftPaise)
    }

    private static func priceRises(_ facts: NudgeFacts, at fireAt: Date) -> [NudgeCandidate] {
        Dictionary(grouping: facts.prices, by: \.key).compactMap { key, points in
            let sorted = points.filter { $0.date <= fireAt }.sorted { $0.date < $1.date }
            guard sorted.count >= NudgeRules.priceMinPurchases, let last = sorted.last,
                  fireAt.timeIntervalSince(last.date) <= 2 * day,
                  let shop = last.merchant, shop.count <= NudgeRules.maxNameLength,
                  last.name.count <= NudgeRules.maxNameLength,
                  let previous = sorted.dropLast().last(where: { last.date.timeIntervalSince($0.date) > day / 2 }),
                  previous.merchant?.lowercased() == shop.lowercased(), previous.paise > 0
            else { return nil }
            let rise = last.paise - previous.paise
            let percent = Int((Double(rise) * 100 / Double(previous.paise)).rounded())
            guard NudgeRules.priceRisePercent.contains(percent) else { return nil }
            return NudgeCandidate(kind: .priceRise, key: key, score: 60 + Double(percent) / 2,
                                  name: last.name, merchant: shop, paise: rise)
        }
    }

    // MARK: Helpers

    private static func isWellLogged(_ facts: NudgeFacts, from start: Date, to end: Date, calendar: Calendar) -> Bool {
        let logged = Set(facts.spends.filter { $0.date >= start && $0.date <= end }
            .map { DayKey.string(from: $0.date, calendar: calendar) })
        var total = 0, covered = 0
        var cursor = start
        while cursor < end {
            let key = DayKey.string(from: cursor, calendar: calendar)
            total += 1
            if logged.contains(key) || facts.noSpendDays.contains(key) { covered += 1 }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return total > 0 && Double(covered) / Double(total) >= NudgeRules.minLoggedShare
    }
}

// MARK: - State

/// What was sent and how it went. On this device only.
nonisolated struct NudgeState: Codable, Equatable, Sendable {
    nonisolated struct Sent: Codable, Equatable, Sendable {
        var kind: NudgeKind
        var key: String
        var lineID: String
        var at: Date
        var tapped = false
    }

    private(set) var history: [Sent] = []
    /// Scheduled but not yet fired. iOS doesn't report deliveries, so a plan
    /// whose time has passed is taken as sent.
    var planned: Sent?
    private(set) var mutedUntil: [String: Date] = [:]

    private static let historyLimit = 60

    mutating func settle(now: Date) {
        guard let plan = planned, plan.at <= now else { return }
        history = (history + [plan]).suffix(Self.historyLimit)
        planned = nil
    }

    mutating func recordTap(kind: NudgeKind, key: String) {
        guard let index = history.lastIndex(where: { $0.kind == kind && $0.key == key }) else { return }
        history[index].tapped = true
    }

    mutating func sendFewer(_ kind: NudgeKind, now: Date) {
        mutedUntil[kind.rawValue] = now.addingTimeInterval(Double(NudgeRules.fewerDays) * 86_400)
    }

    func hasRoom(at date: Date) -> Bool {
        history.count { date.timeIntervalSince($0.at) < 7 * 86_400 } < NudgeRules.maxPerWeek
    }

    func allows(_ candidate: NudgeCandidate, at date: Date) -> Bool {
        if let until = mutedUntil[candidate.kind.rawValue], until > date { return false }
        let ofKind = history.filter { $0.kind == candidate.kind }
        if let same = ofKind.last(where: { $0.key == candidate.key }),
           date.timeIntervalSince(same.at) < Double(candidate.kind.cooldownDays) * 86_400 { return false }
        // Ignored three times running: try again once a month, not every week.
        let recent = ofKind.suffix(NudgeRules.ignoredBeforeQuiet)
        if recent.count == NudgeRules.ignoredBeforeQuiet, recent.allSatisfy({ !$0.tapped }),
           let last = recent.last, date.timeIntervalSince(last.at) < Double(NudgeRules.quietDays) * 86_400 { return false }
        return true
    }
}
