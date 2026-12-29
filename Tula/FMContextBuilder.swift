import Foundation
import SwiftData

/// Builds rich contextual information to inject into Foundation Models
/// prompts. The goal is to give the FM the same situational awareness
/// a human would have when reading the user's input:
///
///   - **Time context**: what time is it, what day, what's the meal
///     period? Helps the FM resolve ambiguous queries like "spent 400
///     on food" → if it's 9pm, it's probably dinner.
///   - **DB context**: who does this user spend money with? What
///     categories do they typically use? This solves transcription
///     errors ("mayur club" mishearing) and category-guess accuracy.
///
/// **Output shape**: a multi-line string suitable for pasting into the
/// FM prompt. Always self-labels with markers like "CONTEXT:" so the
/// FM knows what each block represents.
///
/// **Performance**: builds in <50ms typically. Fetches from SwiftData
/// happen on the caller's actor (caller wraps in MainActor.run when
/// needed). Results are NOT cached across calls — each parse builds
/// fresh context, so changes to the DB are reflected immediately.
/// For very frequent parsing (e.g. live voice), the caller can build
/// context once and reuse the string across calls within a session.
enum FMContextBuilder {

    /// Build a complete context block: time + DB. Pass into the FM
    /// prompt's "CONTEXT" section. **MainActor-isolated** because it
    /// fetches from SwiftData.
    @MainActor
    static func build(modelContext: ModelContext,
                      now: Date = .now,
                      calendar: Calendar = .current) -> String {
        var sections: [String] = []
        // Private expenses, merchants, categories and vault accounts never
        // enter the context — it can be sent to a cloud model.
        let scope = PrivacyScope.make(in: modelContext)

        sections.append(timeContext(now: now, calendar: calendar))

        if let merchants = topMerchants(in: modelContext, scope: scope) {
            sections.append(merchants)
        }
        if let categories = topCategoryPatterns(in: modelContext, scope: scope, calendar: calendar) {
            sections.append(categories)
        }
        if let recent = recentActivity(in: modelContext, scope: scope, now: now, calendar: calendar) {
            sections.append(recent)
        }
        if let amountRanges = merchantAmountRanges(in: modelContext, scope: scope) {
            sections.append(amountRanges)
        }
        if let corrections = correctionHints(scope: scope) {
            sections.append(corrections)
        }
        if let affinities = userCategoryAffinities(scope: scope) {
            sections.append(affinities)
        }
        if let velocity = spendingVelocity(in: modelContext, scope: scope, now: now, calendar: calendar) {
            sections.append(velocity)
        }
        if let payments = paymentAccounts(in: modelContext) {
            sections.append(payments)
        }

        return sections.joined(separator: "\n\n")
    }

    /// Structured, non-private context for Tula AI v2 requests: the server
    /// renders it into the prompt, so only names and numbers leave the
    /// device, capped as CONTRACT.md v2.0 allows.
    @MainActor
    static func cloudContext(modelContext: ModelContext) -> TulaAICloudContext {
        let scope = PrivacyScope.make(in: modelContext)
        let fetched = (try? modelContext.fetch(FetchDescriptor<Expense>())) ?? []
        var amountsByMerchant: [String: [Double]] = [:]
        for expense in fetched where !scope.isPrivate(expense) {
            guard let merchant = expense.merchant?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !merchant.isEmpty else { continue }
            amountsByMerchant[merchant, default: []].append(expense.amount)
        }
        let byUse = amountsByMerchant.sorted { $0.value.count > $1.value.count }
        let ranges = byUse.filter { $0.value.count >= 3 }.prefix(10).map { merchant, amounts in
            let sorted = amounts.sorted()
            return TulaAICloudContext.AmountRange(
                merchant: merchant,
                low: sorted[max(0, sorted.count / 10)],
                high: sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
            )
        }
        let corrections = (publicCorrections(scope: scope) ?? [:])
            .sorted { $0.key < $1.key }
            .prefix(15)
            .map { TulaAICloudContext.Correction(from: $0.key, to: $0.value) }
        let categories = (try? modelContext.fetch(FetchDescriptor<Category>())) ?? []
        var subcategories: [String: [String]] = [:]
        for category in categories where !category.isArchived {
            subcategories[category.name] = category.subcategoryNames
        }
        return TulaAICloudContext(
            merchants: byUse.prefix(12).map(\.key),
            corrections: Array(corrections),
            ranges: Array(ranges),
            subcategories: subcategories
        )
    }

    /// Prompt text for the user's own key: exactly what Tula AI receives (`cloudContext` plus the
    /// time, which Tula AI sends as `now`). Recent expenses, spending pace and category habits stay
    /// in `build(...)`, which only the on-device model sees.
    nonisolated static func cloudContextText(_ context: TulaAICloudContext,
                                             now: Date = .now,
                                             calendar: Calendar = .current) -> String {
        var sections = [timeContext(now: now, calendar: calendar)]
        if !context.merchants.isEmpty {
            sections.append("""
            USER'S FREQUENT MERCHANTS (most-used first):
            \(context.merchants.joined(separator: ", "))
            """)
        }
        if !context.ranges.isEmpty {
            let ranges = context.ranges.map { "\"\($0.merchant)\": \(Int($0.low))-\(Int($0.high))" }
            sections.append("""
            MERCHANT AMOUNT RANGES (typical spend at each place):
            \(ranges.joined(separator: ", "))
            If the parsed amount is wildly outside a merchant's range, the amount likely has a \
            transcription error. Prefer the reading that falls within the typical range.
            """)
        }
        if !context.corrections.isEmpty {
            let entries = context.corrections.map { "\"\($0.from)\" → \"\($0.to)\"" }
            sections.append("""
            LEARNED CORRECTIONS (apply the same fix when you see the left side):
            \(entries.joined(separator: ", "))
            """)
        }
        let subcategories = context.subcategories
            .filter { !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
            .map { "- \($0.key): \($0.value.joined(separator: ", "))" }
        if !subcategories.isEmpty {
            sections.append("""
            SUBCATEGORIES BY CATEGORY (sort items into these):
            \(subcategories.joined(separator: "\n"))
            """)
        }
        return sections.joined(separator: "\n\n")
    }

    /// Build a TIME-ONLY context block — no DB access. **Not MainActor-
    /// isolated**, so callers without a live ModelContext (share
    /// extension, tests, off-main-actor pipelines) can use this safely.
    /// The share extension uses this variant because building DB context
    /// from a non-main actor would require crossing back to MainActor
    /// twice per parse — adds latency to the already-budgeted share flow.
    static func buildTimeOnly(now: Date = .now,
                               calendar: Calendar = .current) -> String {
        return timeContext(now: now, calendar: calendar)
    }

    // MARK: - Time context

    /// Build the time-awareness block. Pure function — no actor
    /// isolation needed. Includes:
    ///   - Current date in human form ("Wednesday, 21 May 2026")
    ///   - Current local time ("9:42 PM")
    ///   - Period of day ("Late Evening") — for meal disambiguation
    ///   - Weekday vs. weekend flag — affects spending patterns
    ///
    /// **Why period-of-day matters**: when a user says "spent 300 on
    /// food," whether to label it Breakfast/Lunch/Dinner depends on
    /// when the message was sent. The FM gets this period name as a
    /// strong hint.
    nonisolated static func timeContext(now: Date, calendar: Calendar) -> String {
        let dayFmt = DateFormatter()
        dayFmt.dateFormat = "EEEE, d MMMM yyyy"
        let day = dayFmt.string(from: now)

        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "h:mm a"
        let time = timeFmt.string(from: now)

        let hour = calendar.component(.hour, from: now)
        let period = periodOfDay(hour: hour)

        let weekday = calendar.component(.weekday, from: now)
        let isWeekend = (weekday == 1 || weekday == 7)  // Sun=1, Sat=7

        let mealHint: String = {
            switch period {
            case "Early Morning", "Morning":
                return "If user mentions food, likely BREAKFAST."
            case "Late Morning", "Noon":
                return "If user mentions food, likely BRUNCH or early LUNCH."
            case "Afternoon":
                return "If user mentions food, likely LUNCH or snack."
            case "Late Afternoon":
                return "If user mentions food, likely SNACK or chai/tea."
            case "Evening":
                return "If user mentions food, likely SNACK or early DINNER."
            case "Late Evening", "Night":
                return "If user mentions food, likely DINNER."
            case "Late Night":
                return "If user mentions food, likely LATE-NIGHT SNACK or DINNER."
            default:
                return ""
            }
        }()

        return """
        SITUATIONAL CONTEXT:
        - Today: \(day) (\(isWeekend ? "weekend" : "weekday"))
        - Current time: \(time) — \(period)
        - Meal-time hint: \(mealHint)
        Use this time context when the user's input is ambiguous about \
        when something happened. "Just ate" / "had food" without a meal \
        name → use the meal-time hint above.
        """
    }

    /// Map a 24-hour hour value to a named period-of-day. Calibrated to
    /// Indian routines: late dinners are common (9-10 PM), late-night
    /// snacks happen until midnight.
    nonisolated private static func periodOfDay(hour: Int) -> String {
        switch hour {
        case 5..<7:   return "Early Morning"
        case 7..<10:  return "Morning"
        case 10..<12: return "Late Morning"
        case 12..<13: return "Noon"
        case 13..<16: return "Afternoon"
        case 16..<18: return "Late Afternoon"
        case 18..<20: return "Evening"
        case 20..<22: return "Late Evening"
        case 22..<24: return "Night"
        default:      return "Late Night"  // 0-5
        }
    }

    // MARK: - DB context: top merchants

    /// Fetch the user's most-used merchants (by frequency) so the FM
    /// can recognize them in transcripts even when speech recognition
    /// mangles the name. "Mayur Club" becoming "may or club" or
    /// "mai you club" — listing the real names lets the FM correct.
    ///
    /// **Strategy**: count merchant occurrences across ALL expenses,
    /// return the top 20. Frequency-sorted so most-used appear first.
    /// Skip merchants with empty/nil values.
    ///
    /// Returns nil when there are no expenses (new install) — no point
    /// emitting an empty list.
    private static func topMerchants(in context: ModelContext, scope: PrivacyScope) -> String? {
        let descriptor = FetchDescriptor<Expense>()
        guard let fetched = try? context.fetch(descriptor) else { return nil }
        let expenses = fetched.filter { !scope.isPrivate($0) }
        guard !expenses.isEmpty else { return nil }

        var counts: [String: Int] = [:]
        for expense in expenses {
            guard let merchant = expense.merchant?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !merchant.isEmpty else { continue }
            counts[merchant, default: 0] += 1
        }

        let topMerchants = counts.sorted { $0.value > $1.value }
            .prefix(20)
            .map { "\"\($0.key)\" (\($0.value) times)" }

        guard !topMerchants.isEmpty else { return nil }

        return """
        USER'S FREQUENT MERCHANTS (most-used first):
        \(topMerchants.joined(separator: ", "))
        If a transcript mentions something that PHONETICALLY MATCHES one \
        of these names, prefer the exact spelling above. Voice recognition \
        garbles unusual names — "Mayur Club" may transcribe as \
        "mature club" / "may yor club" / "may you're club" / "majoor"; \
        when you see anything close, use the canonical spelling.
        """
    }

    // MARK: - DB context: category patterns

    /// Compute the user's typical category usage by time of day. Some
    /// users always eat out at lunch, some spend on Transport in the
    /// morning. Knowing the pattern lets the FM bias category guesses.
    ///
    /// **Output**: "Categories user typically uses this hour of day: X, Y, Z"
    /// when there's a strong pattern, nil otherwise.
    private static func topCategoryPatterns(in context: ModelContext,
                                              scope: PrivacyScope,
                                              calendar: Calendar) -> String? {
        let descriptor = FetchDescriptor<Expense>()
        guard let fetched = try? context.fetch(descriptor) else { return nil }
        let expenses = fetched.filter { !scope.isPrivate($0) }
        guard expenses.count >= 5 else { return nil }

        // Get current hour for filtering.
        let currentHour = calendar.component(.hour, from: .now)
        // Window: ±2 hours around current hour. Counts category usage
        // in that window across the user's history.
        var counts: [String: Int] = [:]
        for expense in expenses {
            let hour = calendar.component(.hour, from: expense.date)
            let diff = abs(hour - currentHour)
            // Wrap-around: distance from 23 to 0 should be 1, not 23.
            let circularDiff = min(diff, 24 - diff)
            guard circularDiff <= 2 else { continue }
            guard let category = expense.category?.name else { continue }
            counts[category, default: 0] += 1
        }

        let topCategories = counts.sorted { $0.value > $1.value }
            .prefix(5)
            .map(\.key)

        guard topCategories.count >= 2 else { return nil }

        return """
        TIME-PATTERN HINT: At this hour of day, user typically logs \
        expenses in these categories: \(topCategories.joined(separator: ", ")).
        Use as a tiebreaker when category is ambiguous; don't override \
        clear merchant/item signals.
        """
    }

    // MARK: - DB context: recent activity

    /// Surface the user's last 1-2 expenses if very recent — gives the
    /// FM a sense of whether this new entry is a follow-up to a recent
    /// one ("oh that was the wrong amount, it was actually 450").
    ///
    /// **Window**: only the last 4 hours. Beyond that the context isn't
    /// useful for the current input.
    private static func recentActivity(in context: ModelContext,
                                         scope: PrivacyScope,
                                         now: Date,
                                         calendar: Calendar) -> String? {
        let fourHoursAgo = calendar.date(byAdding: .hour, value: -4, to: now) ?? now
        var descriptor = FetchDescriptor<Expense>(
            predicate: #Predicate { $0.date >= fourHoursAgo },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        descriptor.fetchLimit = 12

        guard let fetched = try? context.fetch(descriptor) else { return nil }
        let recent = Array(fetched.filter { !scope.isPrivate($0) }.prefix(3))
        guard !recent.isEmpty else { return nil }

        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "h:mm a"

        let entries = recent.map { exp -> String in
            let merchant = exp.merchant?.isEmpty == false ? exp.merchant! : "—"
            let categoryName = exp.category?.name ?? "uncategorized"
            return "₹\(Int(exp.amount)) at \(merchant) (\(categoryName), \(timeFmt.string(from: exp.date)))"
        }

        return """
        USER'S RECENT EXPENSES (last 4 hours):
        \(entries.joined(separator: " · "))
        If the current input appears to refer to one of these (e.g. \
        "actually that was 500 not 450"), note that — but the user is \
        usually logging a NEW expense, not editing.
        """
    }

    // MARK: - DB context: merchant amount ranges

    /// Computes typical spend ranges per merchant so the FM can flag
    /// implausible values. "Chai Point" is typically ₹80-200, not ₹5000.
    /// When the transcribed amount is wildly outside a merchant's range,
    /// the FM can prefer the interpretation that falls within it.
    ///
    /// Uses p10-p90 percentile range across all historical expenses per
    /// merchant. Only includes merchants with 3+ data points (enough for
    /// a meaningful range). Returns nil when not enough data exists.
    private static func merchantAmountRanges(in context: ModelContext, scope: PrivacyScope) -> String? {
        let descriptor = FetchDescriptor<Expense>()
        guard let fetched = try? context.fetch(descriptor) else { return nil }
        let expenses = fetched.filter { !scope.isPrivate($0) }
        guard expenses.count >= 10 else { return nil }

        var merchantAmounts: [String: [Double]] = [:]
        for expense in expenses {
            guard let merchant = expense.merchant?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !merchant.isEmpty else { continue }
            merchantAmounts[merchant, default: []].append(expense.amount)
        }

        let ranges = merchantAmounts
            .filter { $0.value.count >= 3 }
            .sorted { $0.value.count > $1.value.count }
            .prefix(15)
            .map { merchant, amounts -> String in
                let sorted = amounts.sorted()
                let p10 = sorted[max(0, sorted.count / 10)]
                let p90 = sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
                return "\"\(merchant)\": ₹\(Int(p10))-\(Int(p90))"
            }

        guard !ranges.isEmpty else { return nil }

        return """
        MERCHANT AMOUNT RANGES (typical spend at each place):
        \(ranges.joined(separator: ", "))
        If the parsed amount is wildly outside a merchant's range \
        (e.g. ₹5000 for chai), the amount likely has a transcription \
        error. Prefer the interpretation that falls within the typical \
        range when two readings are plausible.
        """
    }

    // MARK: - Correction history

    /// Reads the user's merchant correction map — a dictionary of
    /// "original transcription" → "corrected name" pairs that the user
    /// built by editing voice-parsed expenses. Injected into the FM
    /// prompt so the model applies the same correction next time the
    /// same transcription error recurs.
    ///
    /// No DB access — reads from UserDefaults directly. Safe to call
    /// from any actor.
    /// Key shared with UserLearningEngine — both read/write the same store.
    nonisolated private static let merchantMapKey = "merchantCorrectionMap"

    nonisolated private static func correctionHints(scope: PrivacyScope) -> String? {
        guard let dict = publicCorrections(scope: scope), !dict.isEmpty else { return nil }

        let entries = dict.prefix(20)
            .map { "\"\($0.key)\" → \"\($0.value)\"" }

        return """
        LEARNED CORRECTIONS (user has previously corrected these \
        transcriptions — apply the same fix when you see the left side):
        \(entries.joined(separator: ", "))
        """
    }

    // MARK: - Learned category affinities

    /// Surfaces the user's learned merchant→category preferences so the
    /// FM applies the same mapping the user has historically chosen.
    /// Learned corrections minus any that name a private merchant.
    nonisolated private static func publicCorrections(scope: PrivacyScope) -> [String: String]? {
        guard let dict = UserDefaults.standard.dictionary(forKey: merchantMapKey) as? [String: String]
        else { return nil }
        guard !scope.privateMerchantPatterns.isEmpty else { return dict }
        return dict.filter { !scope.merchantIsPrivate($0.key) && !scope.merchantIsPrivate($0.value) }
    }

    nonisolated private static func userCategoryAffinities(scope: PrivacyScope) -> String? {
        guard let dict = publicCorrections(scope: scope), !dict.isEmpty else { return nil }

        let correctionEntries = dict.prefix(15)
            .map { "\"\($0.key)\" → \"\($0.value)\"" }

        return """
        USER'S LEARNED PREFERENCES:
        Merchant corrections: \(correctionEntries.joined(separator: ", "))
        Apply these corrections AUTOMATICALLY when you see the left-hand \
        side in the input. The user has confirmed these mappings by \
        previously editing parsed results.
        """
    }

    // MARK: - Spending velocity

    /// Average daily spend over last 30 days. Helps FM flag implausible
    /// amounts (e.g. ₹50,000 for chai when daily average is ₹800).
    private static func spendingVelocity(in context: ModelContext,
                                          scope: PrivacyScope,
                                          now: Date,
                                          calendar: Calendar) -> String? {
        let thirtyDaysAgo = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        let descriptor = FetchDescriptor<Expense>(
            predicate: #Predicate { $0.date >= thirtyDaysAgo }
        )
        guard let fetched = try? context.fetch(descriptor) else { return nil }
        let recent = fetched.filter { !scope.isPrivate($0) }
        guard recent.count >= 10 else { return nil }

        let total = recent.reduce(0.0) { $0 + $1.amount }
        let avgPerDay = total / 30.0

        return """
        SPENDING VELOCITY: User averages ~₹\(Int(avgPerDay))/day over \
        the last 30 days (total ₹\(Int(total))). If a parsed amount is \
        wildly above this (e.g. 10x daily average), double-check the \
        amount interpretation — it may be a transcription error.
        """
    }

    // MARK: - Payment accounts

    /// Surfaces the user's payment accounts with type metadata so the FM
    /// can resolve "credit card", "bank", "cash", "UPI" keywords to the
    /// correct account. Without this, the FM only sees flat names and
    /// can't distinguish account types.
    private static func paymentAccounts(in context: ModelContext) -> String? {
        let descriptor = FetchDescriptor<Account>(
            predicate: #Predicate { !$0.isArchived },
            sortBy: [SortDescriptor(\.sortOrder)]
        )
        guard let fetched = try? context.fetch(descriptor) else { return nil }
        let accounts = fetched.filter { !$0.isVault }
        guard !accounts.isEmpty else { return nil }

        let lines = accounts.map { acct -> String in
            var s = "- \(acct.name) [\(acct.kind.displayName)]"
            if let d = acct.last4Digits, !d.isEmpty { s += " (ending \(d))" }
            return s
        }

        return """
        PAYMENT ACCOUNTS:
        \(lines.joined(separator: "\n"))
        When user says "card" or "credit card", prefer [Credit Card] accounts.
        When user says "bank" or "transfer" or "NEFT", prefer [Bank] accounts.
        When user says "cash", prefer [Cash] accounts.
        When user says "UPI" or "wallet" or "Paytm" or "PhonePe" or "GPay", \
        prefer [Wallet] accounts.
        Match last-4 digits if the user mentions them (e.g. "card ending 8891").
        Return ONLY the account name — no brackets or digits.
        """
    }
}
