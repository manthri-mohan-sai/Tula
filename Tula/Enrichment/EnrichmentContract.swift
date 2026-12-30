import Foundation

/// What was bought, asked about an expense that is already saved (CONTRACT.md v3.2). Every surface uses these types:
/// typed, voice, Siri, Watch and whatever was logged offline. Amount, date, account, shop and the number of
/// expenses belong to the parser: neither side of this contract has a field for them.
nonisolated struct EnrichmentRequest: Equatable, Sendable {
    struct Subject: Equatable, Sendable {
        enum Kind: String, Sendable { case item, shop }
        let kind: Kind
        let name: String
    }

    static let longestText = 300
    static let mostSubjects = 12

    /// The same on every retry, so the server counts the task once.
    let taskID: UUID
    let text: String
    let subjects: [Subject]
    let categories: [String]
    var alternatives: [String] = []
    /// The categories with what each is for. Only for a person's own key; Tula's server writes its own.
    var categoryGuide = ""

    var isSendable: Bool {
        !text.isEmpty && text.count <= Self.longestText && (1...Self.mostSubjects).contains(subjects.count) && !categories.isEmpty
    }
}

nonisolated struct EnrichmentAnswer: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        /// A word that was probably said instead. Only ever offered to the person, never applied.
        let suggestion: String?
        let category: String
        let isSure: Bool
    }

    let items: [Item]

    /// Nil unless the reply is exactly what the contract allows: one entry per subject, known categories, no other key.
    init?(json: [String: Any], for request: EnrichmentRequest) {
        guard Set(json.keys) == ["items"], let rows = json["items"] as? [[String: Any]], rows.count == request.subjects.count else { return nil }
        var found: [Int: Item] = [:]
        for row in rows {
            guard Set(row.keys) == ["i", "name", "category", "sure"],
                  let i = row["i"] as? Int, request.subjects.indices.contains(i), found[i] == nil,
                  let name = row["name"] as? String, let category = row["category"] as? String, request.categories.contains(category),
                  let sure = row["sure"] as? Bool else { return nil }
            found[i] = Item(suggestion: Self.suggestion(name, for: request.subjects[i], in: request.text), category: category, isSure: sure)
        }
        items = request.subjects.indices.compactMap { found[$0] }
    }

    /// Nil when it is the same word, a shop, or holds a figure that was never said.
    private static func suggestion(_ name: String, for subject: EnrichmentRequest.Subject, in text: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        func figures(_ s: String) -> Set<Substring> { Set(s.split { !$0.isNumber }) }
        guard subject.kind == .item, (1...60).contains(name.count), !name.contains(where: \.isNewline),
              name.caseInsensitiveCompare(subject.name) != .orderedSame, figures(name).isSubset(of: figures(text)) else { return nil }
        return name
    }

    /// The bill's category, when it may be set without asking: every item sure, none misheard, and one category that
    /// covers most of the money (most of the items when they have no prices).
    func billCategory(prices: [Double?]) -> String? {
        guard !items.isEmpty, items.allSatisfy({ $0.isSure && $0.suggestion == nil }) else { return nil }
        let priced = prices.count == items.count && prices.allSatisfy { $0 != nil }
        var weight: [String: Double] = [:]
        for (i, item) in items.enumerated() { weight[item.category, default: 0] += priced ? prices[i]! : 1 }
        guard let top = weight.values.max() else { return nil }
        let leaders = weight.filter { $0.value == top }
        return leaders.count == 1 ? leaders.first?.key : nil
    }
}

nonisolated enum EnrichmentFailure: Error, Equatable, Sendable {
    case offline
    /// The server or model didn't answer.
    case busy
    /// The reply broke the contract.
    case invalid
    case dailyLimit, monthlyLimit
    /// Free plan, no consent, or private: nobody may be asked.
    case notAllowed
}

/// When to ask again. Pure, so it can be tested without waiting.
nonisolated enum EnrichmentRetry {
    enum Step: Equatable { case retry(at: Date, counts: Bool), stop }

    /// The review list accepts an entry after a week, so an answer after that has nobody to help.
    static let lifetime: TimeInterval = 7 * 86_400
    private static let delays: [TimeInterval] = [30, 120, 600, 3_600, 21_600, 86_400]

    /// - Parameter attempts: failed attempts before this one. Being offline or over a limit isn't the task's fault, so it doesn't count.
    static func next(after failure: EnrichmentFailure, attempts: Int, savedAt: Date, now: Date) -> Step {
        let step: Step
        switch failure {
        case .notAllowed: return .stop
        case .invalid: step = attempts < 1 ? .retry(at: now + delays[0], counts: true) : .stop
        case .busy: step = attempts < delays.count ? .retry(at: now + delays[attempts], counts: true) : .stop
        case .offline: step = .retry(at: now + 60, counts: false)
        case .dailyLimit: step = .retry(at: start(of: .day, after: now), counts: false)
        case .monthlyLimit: step = .retry(at: start(of: .month, after: now), counts: false)
        }
        if case .retry(let at, _) = step, at.timeIntervalSince(savedAt) > lifetime { return .stop }
        return step
    }

    /// Limits reset at midnight UTC (CONTRACT.md).
    private static func start(of unit: Calendar.Component, after now: Date) -> Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return utc.dateInterval(of: unit, for: now)?.end ?? now + 86_400
    }
}
