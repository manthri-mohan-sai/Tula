//
//  UsageCounts.swift
//  Tula
//
//  How often each part of Tula is used, per day. Names of features and numbers, nothing else:
//  no amounts, names, text or times, and nothing that says whose phone it is.
//

import Foundation

/// The names are shared with the server and the Android app.
nonisolated enum TulaFeature: String, CaseIterable, Sendable {
    /// An expense saved that way.
    case addTyped = "add_typed", addVoice = "add_voice", addReceipt = "add_receipt", addShared = "add_shared"
    case addWidget = "add_widget", addWatch = "add_watch", addAssistant = "add_assistant", addAuto = "add_auto"
    /// A screen looked at, or its action done.
    case itemsSplit = "items_split", importStatement = "import_statement", catchUp = "catch_up"
    case deliveries, recurring, renewals, reminders, budgets, accounts, transfers, people, search, stats, insights
    case reports, pages, export, backup, sync, vault, review
}

nonisolated struct UsageCounts: Codable, Equatable, Sendable {
    struct Day: Codable, Equatable, Sendable {
        /// `yyyy-MM-dd` in India, as the server counts days.
        let day: String
        var counts: [String: Int] = [:]
        /// Used that day for the first time this month: people per month, without knowing who.
        var firstThisMonth: [String] = []
    }

    /// The server takes no more at once, and nothing older.
    private static let daysKept = 7
    private static let most = 99

    private(set) var days: [Day] = []
    private var month = ""
    private var usedThisMonth: Set<String> = []

    mutating func count(_ feature: TulaFeature, at now: Date) {
        let today = Self.day(of: now)
        let name = feature.rawValue
        forgetOld(now)
        if days.last?.day != today {
            days.removeAll { $0.day == today }
            days.append(Day(day: today))
        }
        days[days.count - 1].counts[name] = min(Self.most, (days[days.count - 1].counts[name] ?? 0) + 1)
        if month != today.prefix(7) {
            month = String(today.prefix(7))
            usedThisMonth = []
        }
        if usedThisMonth.insert(name).inserted { days[days.count - 1].firstThisMonth.append(name) }
    }

    /// The days that are over and not sent yet.
    func finished(at now: Date) -> [Day] {
        let today = Self.day(of: now), oldest = Self.oldest(at: now)
        return days.filter { $0.day < today && $0.day >= oldest }
    }

    mutating func sent(_ sent: [Day]) {
        days.removeAll { sent.contains($0) }
    }

    /// Turned off: nothing unsent stays. Which features were used this month is kept on this phone only,
    /// so turning it on again doesn't count them as new.
    mutating func clear() {
        days = []
    }

    private mutating func forgetOld(_ now: Date) {
        let oldest = Self.oldest(at: now)
        days.removeAll { $0.day < oldest }
    }

    private static func oldest(at now: Date) -> String { day(of: now.addingTimeInterval(-TimeInterval(daysKept) * 86_400)) }

    private static let india: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .gmt
        return calendar
    }()

    private static func day(of date: Date) -> String { DayKey.string(from: date, calendar: india) }
}
