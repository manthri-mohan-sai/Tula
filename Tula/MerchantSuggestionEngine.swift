import Foundation

/// Ranks the merchants a user has paid before, for as-you-type completion
/// and amount-driven suggestions in the expense form.
///
/// Pure value type: built once from a snapshot of history and merchant
/// rules, then queried per keystroke in O(merchants). No SwiftData or
/// SwiftUI, so the ranking rules are unit-testable in isolation.
///
/// Merchants are grouped by a canonical key that ignores case, diacritics,
/// punctuation, spacing and common bank-alert noise, so "Swiggy", "SWIGGY ",
/// "D-Mart" / "D Mart" and "UPI-SWIGGY-4821093371" each collapse to one
/// merchant shown under its most-used clean spelling.
struct MerchantSuggestionEngine {

    // MARK: - Inputs

    struct HistoryEntry: Equatable {
        let merchant: String
        let categoryID: UUID?
        let accountID: UUID?
        let amount: Double
        let date: Date
        let note: String?

        init(
            merchant: String,
            categoryID: UUID? = nil,
            accountID: UUID? = nil,
            amount: Double,
            date: Date,
            note: String? = nil
        ) {
            self.merchant = merchant
            self.categoryID = categoryID
            self.accountID = accountID
            self.amount = amount
            self.date = date
            self.note = note
        }
    }

    /// Snapshot of a `MerchantRule`. `pattern` is stored lowercased by the
    /// app, matching what `AddExpenseView.learnMerchantCategory` writes.
    struct RuleEntry: Equatable {
        let pattern: String
        let categoryID: UUID?
        let accountID: UUID?
        let isUserDefined: Bool

        init(pattern: String, categoryID: UUID?, accountID: UUID? = nil, isUserDefined: Bool) {
            self.pattern = pattern
            self.categoryID = categoryID
            self.accountID = accountID
            self.isUserDefined = isUserDefined
        }
    }

    // MARK: - Outputs

    enum CategorySource: Equatable {
        case rule
        case history
        case unknown
    }

    struct Suggestion: Identifiable, Equatable {
        /// Canonical merchant key — stable across queries so chip identity
        /// (and its entrance animation) survives every keystroke.
        let id: String
        let displayName: String
        let categoryID: UUID?
        let categorySource: CategorySource
        let accountID: UUID?
        /// Note of the latest visit at the queried amount. Only set for
        /// exact-amount matches, where "same thing as last time" is likely.
        let note: String?
        let visitCount: Int
        let isExactAmountMatch: Bool
    }

    struct MerchantProfile {
        let key: String
        let displayName: String
        let words: [String]
        let visitCount: Int
        let lastUsed: Date
        let frecency: Double
        let modeCategoryID: UUID?
        let modeAccountID: UUID?
        /// Most common amounts first (ties → most recent), at most three.
        let typicalAmounts: [Double]
        let lastNote: String?
        let suggestedCategoryID: UUID?
        let categorySource: CategorySource
        let suggestedAccountID: UUID?

        fileprivate let amountStats: [Int64: AmountStat]
        fileprivate let timeBucketCounts: [Int]
    }

    struct CanonicalForm: Equatable {
        /// Words joined without separators: "D Mart" and "DMart" share a key.
        let key: String
        let words: [String]
        /// True when bank-alert noise was removed to reach `words`.
        let strippedNoise: Bool
    }

    // MARK: - State

    let profiles: [MerchantProfile]
    private let rules: [RuleEntry]
    private let indexByKey: [String: Int]
    private let currentTimeBucket: Int

    static let defaultLimit = 5
    static let defaultHalfLifeDays: Double = 30

    /// Lift for merchants usually visited at the current time of day when
    /// nothing has been typed. Kept small so it reorders near-ties only.
    private static let timeOfDayWeight = 0.25

    // MARK: - Init

    init(
        history: [HistoryEntry],
        rules: [RuleEntry],
        now: Date = .now,
        calendar: Calendar = .current,
        halfLifeDays: Double = MerchantSuggestionEngine.defaultHalfLifeDays
    ) {
        var accumulators: [String: Accumulator] = [:]
        for entry in history {
            let spelling = Self.cleanSpelling(entry.merchant)
            guard let form = Self.canonicalize(spelling) else { continue }
            let ageDays = max(0, now.timeIntervalSince(entry.date)) / 86_400
            let weight = pow(0.5, ageDays / max(halfLifeDays, 1))
            let bucket = Self.timeBucket(forHour: calendar.component(.hour, from: entry.date))
            accumulators[form.key, default: Accumulator()]
                .record(entry, spelling: spelling, form: form, weight: weight, timeBucket: bucket)
        }

        let built = accumulators
            .map { key, accumulator in accumulator.profile(key: key, rules: rules) }
            .sorted { $0.key < $1.key }
        self.profiles = built
        self.rules = rules
        self.indexByKey = Dictionary(
            uniqueKeysWithValues: built.enumerated().map { ($0.element.key, $0.offset) }
        )
        self.currentTimeBucket = Self.timeBucket(forHour: calendar.component(.hour, from: now))
    }

    // MARK: - Query

    /// Ranked merchant suggestions for the form's current text and amount.
    ///
    /// - Text present: merchants with a word starting with the typed text.
    ///   Ranked by match quality (exact key, then prefix of the whole name,
    ///   then prefix of a later word), then exact-amount matches, then frecency.
    /// - Text empty, amount present: exact-amount merchants first, then frecency.
    /// - Both empty: frecency, lightly lifted for the current time of day.
    func suggestions(matching text: String, amount: Double?, limit: Int = MerchantSuggestionEngine.defaultLimit) -> [Suggestion] {
        guard limit > 0, !profiles.isEmpty else { return [] }
        let query = Self.canonicalize(text)
        let queriedAmount = amount.flatMap { $0 > 0 ? Self.amountKey($0) : nil }

        var candidates: [Candidate] = []
        candidates.reserveCapacity(query == nil ? profiles.count : 16)
        for (index, profile) in profiles.enumerated() {
            let tier: Int
            if let query {
                guard let matched = Self.matchTier(profile, query: query) else { continue }
                tier = matched
            } else {
                tier = 0
            }
            let amountVisits = queriedAmount.flatMap { profile.amountStats[$0]?.count } ?? 0
            var score = profile.frecency
            if query == nil && queriedAmount == nil {
                score *= 1 + Self.timeOfDayWeight * timeOfDayShare(profile)
            }
            candidates.append(Candidate(index: index, tier: tier, amountVisits: amountVisits, score: score))
        }

        candidates.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier > rhs.tier }
            if lhs.amountVisits != rhs.amountVisits { return lhs.amountVisits > rhs.amountVisits }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return profiles[lhs.index].displayName < profiles[rhs.index].displayName
        }

        return candidates.prefix(limit).map { candidate -> Suggestion in
            let profile = profiles[candidate.index]
            let isExact = candidate.amountVisits > 0
            return Suggestion(
                id: profile.key,
                displayName: profile.displayName,
                categoryID: profile.suggestedCategoryID,
                categorySource: profile.categorySource,
                accountID: profile.suggestedAccountID,
                note: isExact ? queriedAmount.flatMap { profile.amountStats[$0]?.lastNote } : nil,
                visitCount: profile.visitCount,
                isExactAmountMatch: isExact
            )
        }
    }

    /// Profile for whatever merchant `text` canonicalises to, if known.
    func profile(forMerchant text: String) -> MerchantProfile? {
        guard let key = Self.canonicalize(text)?.key, let index = indexByKey[key] else { return nil }
        return profiles[index]
    }

    /// Category to pre-select for a merchant the user typed: a matching rule
    /// first (user rules before defaults), else the known merchant's most-used
    /// category. Same precedence the suggestion chips use, so typing a name
    /// and tapping its chip always agree.
    func predictedCategoryID(forMerchant text: String) -> UUID? {
        if let rule = Self.matchingRule(for: text, in: rules, where: { $0.categoryID != nil }) {
            return rule.categoryID
        }
        return profile(forMerchant: text)?.modeCategoryID
    }

    // MARK: - Rules

    /// First rule whose pattern occurs in `merchant` (lowercased, trimmed),
    /// user-defined rules before shipped defaults — the semantics of the
    /// form's `applyMerchantRule`.
    static func matchingRule(
        for merchant: String,
        in rules: [RuleEntry],
        where isEligible: (RuleEntry) -> Bool = { _ in true }
    ) -> RuleEntry? {
        let needle = merchant.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        let ordered = rules.filter { $0.isUserDefined } + rules.filter { !$0.isUserDefined }
        return ordered.first { rule in
            !rule.pattern.isEmpty && isEligible(rule) && needle.contains(rule.pattern)
        }
    }

    // MARK: - Canonicalisation

    private static let apostrophes: Set<Character> = ["'", "\u{2019}", "`"]
    /// Bank-alert prefixes: "UPI-", "VPA ", "POS ", "UPI/P2M/…".
    private static let leadingNoise: Set<String> = ["upi", "vpa", "pos", "imps", "neft", "p2m", "p2a"]
    private static let trailingNoise: Set<String> = ["pvt", "ltd", "private", "limited", "llp", "inc"]

    static func canonicalKey(_ raw: String) -> String {
        canonicalize(raw)?.key ?? ""
    }

    /// Normalises a merchant string for grouping and matching. Returns nil
    /// when nothing alphanumeric remains. Noise stripping never removes the
    /// last remaining word, so "UPI" alone stays "upi".
    static func canonicalize(_ raw: String) -> CanonicalForm? {
        let folded = raw
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        let tokens = tokenize(folded)
        guard !tokens.isEmpty else { return nil }

        var words = tokens
        while words.count > 1, let first = words.first,
              leadingNoise.contains(first) || isIdentifierLike(first) {
            words.removeFirst()
        }
        while words.count > 1, let last = words.last,
              trailingNoise.contains(last) || isIdentifierLike(last) {
            words.removeLast()
        }
        return CanonicalForm(key: words.joined(), words: words, strippedNoise: words != tokens)
    }

    /// Splits on anything that isn't a letter or digit. A VPA chunk
    /// ("swiggy.food@ybl") keeps only its local part; apostrophes are
    /// dropped rather than split on, so "Levi's" and "Levis" agree.
    private static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        for chunk in text.split(whereSeparator: { $0.isWhitespace }) {
            var piece = chunk
            if let at = piece.firstIndex(of: "@"), at != piece.startIndex {
                piece = piece[..<at]
            }
            var cleaned = ""
            for character in piece where !apostrophes.contains(character) {
                cleaned.append(character)
            }
            let parts = cleaned.split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            tokens.append(contentsOf: parts.map { String($0) })
        }
        return tokens
    }

    /// Transaction references and terminal ids: five or more digits, or a
    /// longer mixed token that is mostly digits. Short numbers ("24",
    /// "1947") are kept because they are often part of a real name.
    private static func isIdentifierLike(_ token: String) -> Bool {
        let digits = token.reduce(0) { $0 + ($1.isNumber ? 1 : 0) }
        if digits == token.count { return digits >= 5 }
        return token.count >= 6 && digits >= 4
    }

    /// Trimmed, whitespace-collapsed original spelling used for display.
    private static func cleanSpelling(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    // MARK: - Matching helpers

    /// Higher is better. 3 = same merchant, 2 = name starts with the text,
    /// 1 = every typed word starts some word of the name.
    private static func matchTier(_ profile: MerchantProfile, query: CanonicalForm) -> Int? {
        if profile.key == query.key { return 3 }
        if profile.key.hasPrefix(query.key) { return 2 }
        let allWordsMatch = query.words.allSatisfy { typed in
            profile.words.contains { $0.hasPrefix(typed) }
        }
        return allWordsMatch ? 1 : nil
    }

    private func timeOfDayShare(_ profile: MerchantProfile) -> Double {
        guard profile.visitCount > 0 else { return 0 }
        return Double(profile.timeBucketCounts[currentTimeBucket]) / Double(profile.visitCount)
    }

    fileprivate static let timeBucketCount = 5

    /// Morning, lunch, afternoon, evening, late night — the same hour bands
    /// the form uses for its time-based default category.
    fileprivate static func timeBucket(forHour hour: Int) -> Int {
        switch hour {
        case 5...9: return 0
        case 10...13: return 1
        case 14...17: return 2
        case 18...22: return 3
        default: return 4
        }
    }

    fileprivate static func amountKey(_ amount: Double) -> Int64? {
        guard amount.isFinite, abs(amount) < 1e15 else { return nil }
        return Int64((amount * 100).rounded())
    }

    private struct Candidate {
        let index: Int
        let tier: Int
        let amountVisits: Int
        let score: Double
    }
}

// MARK: - Aggregation

private struct Tally {
    var count = 0
    var last = Date.distantPast

    mutating func record(_ date: Date) {
        count += 1
        if date > last { last = date }
    }

    /// Mode with ties broken by recency, then by key for determinism.
    static func mode<Key: Hashable>(_ tallies: [Key: Tally], tieBreak: (Key) -> String) -> Key? {
        tallies.max { lhs, rhs in
            if lhs.value.count != rhs.value.count { return lhs.value.count < rhs.value.count }
            if lhs.value.last != rhs.value.last { return lhs.value.last < rhs.value.last }
            return tieBreak(lhs.key) > tieBreak(rhs.key)
        }?.key
    }
}

private struct AmountStat {
    var tally = Tally()
    var lastNote: String?
    var lastNoteDate = Date.distantPast

    var count: Int { tally.count }
}

private struct SpellingTally {
    var tally = Tally()
    var isNoisy = false
}

private struct Accumulator {
    var spellings: [String: SpellingTally] = [:]
    var words: Set<String> = []
    var visits = Tally()
    var frecency = 0.0
    var categories: [UUID: Tally] = [:]
    var accounts: [UUID: Tally] = [:]
    var amounts: [Int64: AmountStat] = [:]
    var lastNote: String?
    var lastNoteDate = Date.distantPast
    var timeBuckets = [Int](repeating: 0, count: MerchantSuggestionEngine.timeBucketCount)

    mutating func record(
        _ entry: MerchantSuggestionEngine.HistoryEntry,
        spelling: String,
        form: MerchantSuggestionEngine.CanonicalForm,
        weight: Double,
        timeBucket: Int
    ) {
        visits.record(entry.date)
        frecency += weight
        timeBuckets[timeBucket] += 1
        words.formUnion(form.words)

        spellings[spelling, default: SpellingTally()].tally.record(entry.date)
        if form.strippedNoise { spellings[spelling]?.isNoisy = true }

        if let id = entry.categoryID { categories[id, default: Tally()].record(entry.date) }
        if let id = entry.accountID { accounts[id, default: Tally()].record(entry.date) }

        let note = entry.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usableNote = (note?.isEmpty == false) ? note : nil
        if let usableNote, entry.date >= lastNoteDate {
            lastNote = usableNote
            lastNoteDate = entry.date
        }
        if let key = MerchantSuggestionEngine.amountKey(entry.amount) {
            amounts[key, default: AmountStat()].tally.record(entry.date)
            if let usableNote, entry.date >= (amounts[key]?.lastNoteDate ?? .distantPast) {
                amounts[key]?.lastNote = usableNote
                amounts[key]?.lastNoteDate = entry.date
            }
        }
    }

    func profile(
        key: String,
        rules: [MerchantSuggestionEngine.RuleEntry]
    ) -> MerchantSuggestionEngine.MerchantProfile {
        let displayName = bestSpelling() ?? key
        let modeCategory = Tally.mode(categories, tieBreak: { $0.uuidString })
        let modeAccount = Tally.mode(accounts, tieBreak: { $0.uuidString })

        let ruleCategory = MerchantSuggestionEngine.matchingRule(
            for: displayName, in: rules, where: { $0.categoryID != nil }
        )?.categoryID
        let ruleAccount = MerchantSuggestionEngine.matchingRule(
            for: displayName, in: rules, where: { $0.accountID != nil }
        )?.accountID

        let categorySource: MerchantSuggestionEngine.CategorySource
        if ruleCategory != nil {
            categorySource = .rule
        } else if modeCategory != nil {
            categorySource = .history
        } else {
            categorySource = .unknown
        }

        let typicalAmounts = amounts
            .sorted { lhs, rhs in
                if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
                if lhs.value.tally.last != rhs.value.tally.last {
                    return lhs.value.tally.last > rhs.value.tally.last
                }
                return lhs.key < rhs.key
            }
            .prefix(3)
            .map { Double($0.key) / 100 }

        return MerchantSuggestionEngine.MerchantProfile(
            key: key,
            displayName: displayName,
            words: words.sorted(),
            visitCount: visits.count,
            lastUsed: visits.last,
            frecency: frecency,
            modeCategoryID: modeCategory,
            modeAccountID: modeAccount,
            typicalAmounts: typicalAmounts,
            lastNote: lastNote,
            suggestedCategoryID: ruleCategory ?? modeCategory,
            categorySource: categorySource,
            suggestedAccountID: ruleAccount ?? modeAccount,
            amountStats: amounts,
            timeBucketCounts: timeBuckets
        )
    }

    /// Most-used spelling, ties → most recent. Spellings that needed
    /// bank-alert noise stripped only win when no clean spelling exists.
    private func bestSpelling() -> String? {
        let clean = spellings.filter { !$0.value.isNoisy }
        let pool = clean.isEmpty ? spellings : clean
        return Tally.mode(pool.mapValues(\.tally), tieBreak: { $0 })
    }
}
