import Foundation

/// Extracts a transaction from a bank or card alert.
///
/// **Structure-driven, not template-driven.** There is no per-bank template
/// list. Indian bank SMS varies enormously in wording but is remarkably
/// consistent in *shape*: a currency-marked amount, a direction verb, an
/// account token carrying masked digits, a merchant after a preposition, and
/// a reference. Matching those invariants generalises to banks nobody has
/// tested, where a template library silently fails on the first unseen format.
///
/// Pure and synchronous — no `ModelContext`, no network, no AI. This path has
/// to run from a Shortcuts automation in the background, in the second or two
/// iOS allows, offline.
enum BankMessageParser {

    // MARK: - Entry point

    /// - Parameter receivedAt: when the message came, if known. Fills in the time of an alert that only gives today's date.
    static func parse(_ message: String, receivedAt: Date? = nil) -> BankTransaction? {
        let text = oneLine(message)
        let lower = text.lowercased()

        guard !isNonTransactional(lower) else { return nil }
        guard let amount = extractAmount(from: text, lower: lower) else { return nil }

        let direction = extractDirection(from: lower)
        let last4 = extractAccountLast4(from: text)
        let rawMerchant = extractMerchant(from: text)
        let reference = extractReference(from: text)

        return BankTransaction(
            amount: amount,
            direction: direction,
            accountLast4: last4,
            merchantRaw: rawMerchant,
            merchant: rawMerchant.map(normalizeMerchant),
            reference: reference,
            date: date(in: text, receivedAt: receivedAt),
            currencyCode: extractCurrency(from: lower),
            counterparty: direction == .credit
                ? extractCreditCounterparty(from: text).map(normalizeMerchant)
                : nil
        )
    }

    // MARK: - Amount

    /// Words that mean the number next to them is a *balance*, not the
    /// transaction. Nearly every alert ends with "Avl Bal Rs.12,345", and
    /// naively taking the first or largest currency figure logs the balance
    /// as a purchase — the single most damaging failure this parser can have.
    private static let balanceMarkers = [
        "bal", "balance", "avl", "avbl", "available", "limit", "lmt",
        "outstanding", "due", "remaining",
    ]

    /// Currency-marked figure. The lookbehind stops `rs` matching inside
    /// "users", "yours" or "transfers", which would otherwise anchor on the
    /// next number in the message — typically the masked account digits.
    private static let currencyAmountPattern =
        #"(?<![a-z])(?:rs|inr|₹)\s*[.:]?\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)(?![0-9])"#

    /// A bare figure directly governed by a transaction verb.
    ///
    /// SBI's UPI alerts carry no currency marker at all — "A/C X1234 debited
    /// by 120.0". Without this the only digits left to grab were the account
    /// token, which is how the last four digits ended up logged as the amount.
    /// The figure must follow the verb (optionally through a preposition and a
    /// currency word); masked tokens never sit in that position because they
    /// are always introduced by "A/c", "card" or "from".
    private static let verbAmountPattern =
        #"\b(?:debited|credited|deducted|withdrawn|spent|paid|charged|sent|received|transferred)\s+(?:(?:by|for|with|of|with an amount of)\s+)?(?:(?:rs|inr|₹)\s*[.:]?\s*)?([0-9][0-9,]*(?:\.[0-9]{1,2})?)(?![0-9a-z@/]|[:\-][0-9])"#

    /// "Amount: 120.00", "Amt Rs 120", "amount of 120" — common in emails.
    private static let labelledAmountPattern =
        #"\b(?:transaction\s+)?(?:amount|amt)\s*(?:of)?\s*[:\-]?\s*(?:(?:rs|inr|₹)\s*[.:]?\s*)?([0-9][0-9,]*(?:\.[0-9]{1,2})?)(?![0-9a-z@/]|[:\-][0-9])"#

    /// Anything at or above ten crore is a phone number or a reference that
    /// slipped past the anchors, not a retail transaction.
    private static let maximumPlausibleAmount: Double = 100_000_000

    /// Earliest anchored, non-balance figure wins.
    ///
    /// Every candidate is anchored — by a currency marker, a transaction verb
    /// or an "amount" label. A free-floating number is never accepted, which
    /// is what keeps masked account tokens (X1234, **1234, "ending 1234"),
    /// references, dates and helplines out by construction rather than by a
    /// growing exclusion list. No confident figure means no transaction.
    private static func extractAmount(from text: String, lower: String) -> Double? {
        var candidates: [(location: Int, value: Double)] = []

        for pattern in [currencyAmountPattern, verbAmountPattern, labelledAmountPattern] {
            for match in matches(of: pattern, in: lower, options: [.caseInsensitive]) {
                guard match.numberOfRanges > 1,
                      let valueRange = Range(match.range(at: 1), in: lower)
                else { continue }

                let valueLocation = match.range(at: 1).location
                if isBalanceContext(lower, matchStart: match.range.location) { continue }
                if isMaskedToken(lower, valueLocation: valueLocation) { continue }

                let digits = String(lower[valueRange]).replacingOccurrences(of: ",", with: "")
                guard let value = Double(digits),
                      value > 0, value < maximumPlausibleAmount
                else { continue }
                candidates.append((valueLocation, value))
            }
        }
        return candidates.min { $0.location < $1.location }?.value
    }

    /// True when the figure is glued to a mask character — `X1234`, `**1234`.
    /// The anchored patterns should never produce one; this is the belt to
    /// their braces, because logging an account number as spend is the one
    /// failure this parser has already shipped.
    private static func isMaskedToken(_ lower: String, valueLocation: Int) -> Bool {
        let nsLower = lower as NSString
        guard valueLocation > 0 else { return false }
        let previous = nsLower.substring(with: NSRange(location: valueLocation - 1, length: 1))
        return previous == "x" || previous == "*"
    }

    /// Looks back a short window for a balance word. A window rather than the
    /// whole string because "Avl Bal" always sits immediately before its
    /// figure, while the transaction amount appears earlier and unqualified.
    private static func isBalanceContext(_ lower: String, matchStart: Int) -> Bool {
        let windowSize = 24
        let start = max(0, matchStart - windowSize)
        let nsLower = lower as NSString
        guard start < nsLower.length else { return false }
        let window = nsLower.substring(with: NSRange(location: start, length: matchStart - start))
        return balanceMarkers.contains { window.contains($0) }
    }

    private static func extractCurrency(from lower: String) -> String? {
        if lower.contains("inr") || lower.contains("rs.") || lower.contains("rs ")
            || lower.contains("rs:") || lower.contains("₹") {
            return "INR"
        }
        if lower.contains("usd") || lower.contains("$") { return "USD" }
        return nil
    }

    // MARK: - Direction

    private static let debitWords = [
        "debited", "debit", "spent", "withdrawn", "withdrawal", "paid",
        "purchase", "purchased", "deducted", "charged", "sent", "transferred to",
        "payment of", "dr", "used for", "used at", "has been used", "using your",
    ]
    private static let creditWords = [
        "credited", "credit of", "received", "refund", "refunded", "reversed",
        "reversal", "cashback", "deposited", "cr",
    ]

    /// Whichever keyword appears **first** wins.
    ///
    /// Many UPI alerts contain both — "debited from your A/c and credited to
    /// merchant" — and the leading verb is the one describing what happened to
    /// *the user's* money. Scanning for the earliest occurrence rather than
    /// any occurrence gets this right without special-casing.
    private static func extractDirection(from lower: String) -> TransactionDirection {
        let debitAt = earliestIndex(of: debitWords, in: lower)
        let creditAt = earliestIndex(of: creditWords, in: lower)

        switch (debitAt, creditAt) {
        case (nil, nil): return .unknown
        case (_, nil): return .debit
        case (nil, _): return .credit
        case let (d?, c?): return d <= c ? .debit : .credit
        }
    }

    /// Whole-word matching. Plain substring search found "sent" inside
    /// "consent" and "cr" inside every "credit card", so short keywords were
    /// unusable.
    private static func earliestIndex(of words: [String], in lower: String) -> Int? {
        var best: Int?
        for word in words {
            let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: word) + #"\b"#
            guard let match = matches(of: pattern, in: lower, options: []).first else { continue }
            if best == nil || match.range.location < best! { best = match.range.location }
        }
        return best
    }

    // MARK: - Non-transactional alerts

    /// Phrases that mean "this message is about money but is not a completed
    /// transaction" — OTPs, statements and due reminders, mandate pre-debit
    /// notices, declines and collect requests. Each carries an amount and
    /// often a debit verb, so without this gate they log as spend.
    private static let nonTransactionalPatterns = [
        // OTP. Deliberately not a bare "otp": genuine alerts end with
        // "Never share your OTP".
        #"\botp\s+(?:is|for)\b"#,
        #"\botp\s*[:\-]\s*\d"#,
        #"\bis\s+(?:your|the)\s+otp\b"#,
        #"one[\s-]time\s+password"#,
        #"\bverification\s+code\b"#,
        // Statements and payment-due reminders.
        #"\b(?:total|minimum|min\.?)\s+(?:amount|amt\.?)\s+due\b"#,
        #"\bpayment\s+(?:is\s+)?due\b"#,
        #"\bdue\s+date\b"#,
        #"\be-?statement\b"#,
        #"\bstatement\s+(?:is|has been)\s+(?:ready|generated|sent)"#,
        #"\bstatement\s+for\s+(?:the\s+)?(?:month|period|card|your)"#,
        // Future-tense mandate and autopay notices.
        #"\b(?:will|shall|to)\s+be\s+(?:debited|deducted|charged)\b"#,
        #"\bdue\s+for\s+debit\b"#,
        // Failed or declined attempts never moved money.
        #"\b(?:declined|unsuccessful|failed|could not be processed)\b"#,
        // UPI collect requests: someone asking for money, not a payment.
        #"\bcollect\s+request\b"#,
        #"\bhas\s+requested\s+(?:money|rs|inr|₹|a\s+payment)"#,
    ]

    /// Marketing copy. Only consulted when no completed-transaction phrase is
    /// present, because bank emails routinely append a promotional banner
    /// below a genuine alert.
    private static let promotionalPatterns = [
        #"\bpre-?approved\b"#, #"\bapply\s+now\b"#, #"\boffer\b"#,
        #"\bcongratulations\b"#, #"\beligible\s+for\b"#, #"\bvoucher\b"#,
        #"\blimited\s+(?:time|period)\b"#, #"\bt\s*&\s*c\s+apply\b"#,
    ]

    private static let completedTransactionPattern =
        #"\b(?:debited|credited|spent|deducted|withdrawn|charged|paid|sent|received|transferred|has been used|used for)\b"#

    static func isNonTransactional(_ lower: String) -> Bool {
        if nonTransactionalPatterns.contains(where: {
            !matches(of: $0, in: lower, options: []).isEmpty
        }) {
            return true
        }
        let looksCompleted = !matches(of: completedTransactionPattern, in: lower, options: []).isEmpty
        guard !looksCompleted else { return false }
        return promotionalPatterns.contains {
            !matches(of: $0, in: lower, options: []).isEmpty
        }
    }

    // MARK: - Shape detection

    /// Whether `message` is machine-shaped like a bank alert, independent of
    /// whether a transaction could be extracted from it.
    ///
    /// Lets free-text entry points refuse an alert they cannot parse instead
    /// of shredding it through the natural-language interpreter, which reads
    /// every number — account digits included — as a candidate amount.
    static func looksLikeBankAlert(_ message: String) -> Bool {
        let text = message.replacingOccurrences(of: "\n", with: " ")
        if extractAccountLast4(from: text) != nil { return true }
        if extractReference(from: text) != nil { return true }
        let shapes = [
            #"\b(?:a/c|acct|account|card)\b[^.]{0,20}?[xX*]{1,}\d{3,4}\b"#,
            #"\b(?:debited|credited)\b"#,
            #"\bavl\.?\s*bal\b"#,
        ]
        return shapes.contains {
            !matches(of: $0, in: text, options: [.caseInsensitive]).isEmpty
        }
    }

    // MARK: - Account

    /// Ordered most-specific first: a labelled account or card token beats a
    /// bare masked number, which could be anything.
    /// Word boundaries matter here: without `\b`, `ac` matches inside
    /// "transaction", "account" and "contact", so an unrelated four-digit run
    /// could be read as the card number.
    ///
    /// The keyword may also run straight into the mask — SBI writes
    /// "A/cX1234" — so a mask character counts as a boundary too. The digits
    /// must end there (`(?!\d)`) so a full account number never yields its
    /// first four digits.
    private static let accountPatterns = [
        #"\b(?:a/c|ac|acct|account)(?:\b|(?=[xX*]))\s*(?:no\.?|number)?\s*[:.]?\s*[xX*]{0,}(\d{4})(?!\d)"#,
        #"\bcard\b\s*(?:no\.?)?\s*(?:ending\s*)?(?:with|in)?\s*[xX*]{0,}(\d{4})(?!\d)"#,
        #"\bending\b\s*(?:with|in)?\s*[xX*]{0,}(\d{4})(?!\d)"#,
        #"[xX*]{2,}\s?(\d{4})(?!\d)"#,
    ]

    private static func extractAccountLast4(from text: String) -> String? {
        for pattern in accountPatterns {
            let found = matches(of: pattern, in: text, options: [.caseInsensitive])
            for match in found where match.numberOfRanges > 1 {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let digits = String(text[range])
                if digits.count == 4 { return digits }
            }
        }
        return nil
    }

    // MARK: - Merchant

    /// Where a payee name stops. "Refno" (SBI) and "Not you?" (most banks)
    /// follow the payee with no punctuation in between, so they need listing.
    private static let merchantTerminator =
        #"(?=\s+on\b|\s+ref|\s+upi\b|\s+avl\b|\s+via\b|\s+not\s+you|\s+if\b|\s+from\b|\s+(?:is\s+|was\s+)?successful|\s*[.;,(]|\s+-|$)"#

    /// Tokens that introduce a payee. Order matters: a UPI handle and the
    /// structured `UPI/<ref>/<payee>` field are exact, `to` is more reliable
    /// than the very general `for`.
    private static let merchantPatterns = [
        #"(?:\bvpa\b|\bto\b|\bfrom\b|\bupi\s+id\b|upi/[a-z]*/)\s*[:\-]?\s*([a-zA-Z0-9._-]+@[a-zA-Z]+)"#,
        // Axis, Canara, ICICI: "UPI/P2M/434512345678/SWIGGY".
        #"\bupi/(?:[a-z0-9]{2,4}/)?\d{9,14}/([A-Za-z][A-Za-z0-9 .&_-]{1,40}?)(?=/|\s+not\b|\s*[.;,]|\s|$)"#,
        // ICICI card email: "... Info: AMAZON."
        #"\binfo\s*[:.\-]\s*([A-Za-z][A-Za-z0-9 .*&'/_-]{2,40}?)"# + merchantTerminator,
        // ICICI UPI SMS: "debited for Rs 120.00 on 10-Dec-26; SWIGGY credited."
        #";\s*([A-Za-z][A-Za-z0-9 .&'_-]{1,40}?)\s+credited\b"#,
        #"\bat\s+([A-Za-z0-9][A-Za-z0-9 .*&'/_-]{2,40}?)"# + merchantTerminator,
        #"\bto\s+([A-Za-z0-9][A-Za-z0-9 .*&'/_-]{2,40}?)"# + merchantTerminator,
        #"\btowards\s+([A-Za-z0-9][A-Za-z0-9 .*&'/_-]{2,40}?)"# + merchantTerminator,
        // ICICI and others write "... on 28-Aug-26 on ATHER ENERGY LI."
        // The capture must start with a *letter* so the date after the first
        // "on" cannot match; the regex then moves on to the real payee.
        #"\bon\s+([A-Za-z][A-Za-z0-9 .*&'/_-]{2,40}?)"# + merchantTerminator,
        #"\bfor\s+([A-Za-z0-9][A-Za-z0-9 .*&'/_-]{2,40}?)"# + merchantTerminator,
    ]

    private static func extractMerchant(from text: String) -> String? {
        for pattern in merchantPatterns {
            let found = matches(of: pattern, in: text, options: [.caseInsensitive])
            for match in found where match.numberOfRanges > 1 {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let candidate = String(text[range])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if isPlausibleMerchant(candidate) { return candidate }
            }
        }
        return nil
    }

    // MARK: - Credit counterparty

    /// Where a sender's name stops on a credit alert.
    private static let creditTerminator =
        #"(?=\s+(?:on|ref|upi|via|in|to|at|avl|not|info|for)\b|\s*[.;,(/]|\s+-|\s+\d|$)"#

    /// Ordered most exact first. Names are letters, spaces and dots only, so
    /// "from A/c XX1234" and "by Rs500" can never read as a person.
    private static let creditCounterpartyPatterns = [
        #"(?:\bvpa\b|\bfrom\b|\bby\b)\s*[:\-]?\s*([a-zA-Z0-9._-]+@[a-zA-Z]+)"#,
        #"\bupi/(?:[a-z0-9]{2,4}/)?\d{9,14}/([A-Za-z][A-Za-z .]{1,40}?)(?=\s*/|\s*[;,]|\s+(?:not|ref|upi)\b|$)"#,
        #"\bfrom\s+([A-Za-z][A-Za-z .]{2,40}?)"# + creditTerminator,
        #"\bby\s+([A-Za-z][A-Za-z .]{2,40}?)"# + creditTerminator,
    ]

    /// First words that are banking vocabulary, not a sender.
    private static let creditStopWords: Set<String> = [
        "your", "the", "a", "an", "account", "acct", "ac", "bank", "card", "upi",
        "neft", "imps", "rtgs", "mobile", "net", "netbanking", "branch", "atm",
        "cash", "rs", "inr", "us", "self", "linked", "sbi", "hdfc", "icici", "axis",
        "kotak", "yes", "idfc", "indusind", "pnb", "canara", "bob", "union",
        "federal", "rbl", "paytm", "phonepe", "gpay", "google", "transfer",
    ]

    /// The sender named on a credit alert, as written.
    static func extractCreditCounterparty(from text: String) -> String? {
        for pattern in creditCounterpartyPatterns {
            let found = matches(of: pattern, in: text, options: [.caseInsensitive])
            for match in found where match.numberOfRanges > 1 {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let candidate = String(text[range])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
                let firstWord = candidate.lowercased()
                    .split(whereSeparator: { !$0.isLetter }).first.map(String.init) ?? ""
                guard candidate.filter(\.isLetter).count >= 3,
                      !creditStopWords.contains(firstWord)
                else { continue }
                return candidate
            }
        }
        return nil
    }

    /// Rejects fragments that are grammar rather than a payee — "your account",
    /// "the transaction" — and anything that is only digits or a date.
    private static let merchantStopWords: Set<String> = [
        "your", "the", "a", "an", "this", "that", "account", "acct", "card",
        "bank", "transaction", "txn", "payment", "you", "us", "be", "avoid",
        "block", "report", "call", "know", "more", "info", "details",
        "date", "ref", "refno", "mobile", "sms", "using", "rs", "inr",
    ]

    /// "on Dec 10, 2026" reads as a payee to the `on` pattern.
    private static let leadingDatePattern =
        #"^(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s*\d"#

    private static func isPlausibleMerchant(_ candidate: String) -> Bool {
        guard candidate.count >= 3 else { return false }
        let letters = candidate.filter { $0.isLetter }
        guard letters.count >= 3 else { return false }

        let firstWord = candidate
            .lowercased()
            .components(separatedBy: .whitespaces)
            .first ?? ""
        guard matches(of: leadingDatePattern, in: candidate, options: [.caseInsensitive]).isEmpty
        else { return false }
        return !merchantStopWords.contains(firstWord)
    }

    /// Turns a machine merchant string into something a human recognises.
    ///
    /// `PAYTM*UBER` → `Uber`. `SWIGGY BANGALORE IND` → `Swiggy`.
    /// `zomato@ybl` → `Zomato`. The aggregator prefix and the trailing
    /// location noise carry no meaning for categorisation and make the
    /// expense list unreadable.
    nonisolated static func normalizeMerchant(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // UPI handle: keep the name, drop the PSP.
        if let atIndex = value.firstIndex(of: "@") {
            value = String(value[value.startIndex..<atIndex])
        }

        // Aggregator prefixes: the segment after the separator is the actual
        // merchant.
        for separator in ["*", "/"] where value.contains(separator) {
            let parts = value
                .components(separatedBy: separator)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.count >= 3 }
            if let last = parts.last, !last.isEmpty { value = last }
        }

        value = value.replacingOccurrences(of: "_", with: " ")
        value = value.replacingOccurrences(of: ".", with: " ")

        // Trailing-only, so a brand that merely *starts* with one of these is
        // untouched. "li" and "lt" appear because banks truncate the merchant
        // field mid-word — "ATHER ENERGY LI" is "…LIMITED" cut short.
        let noise: Set<String> = [
            "li", "lt", "ltd", "limited", "llp", "co",
            "ind", "india", "in", "pvt", "private", "bangalore",
            "bengaluru", "mumbai", "delhi", "chennai", "hyderabad", "pune",
            "kolkata", "gurgaon", "noida", "payment", "payments", "pay",
        ]
        var words = value
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }

        // IndusInd and others write "at UPI <payee>": the rail, not the payee.
        while words.count > 1, words[0].lowercased() == "upi" {
            words.removeFirst()
        }

        // A QR merchant code carries no name to tidy. Upper case keeps it
        // reading as a code, and keeps it stable as a merchant-rule pattern.
        if words.count == 1, isOpaqueMerchantCode(words[0]) {
            return words[0].uppercased()
        }

        // Trailing noise only — a leading token is usually the brand itself.
        while let last = words.last, noise.contains(last.lowercased()), words.count > 1 {
            words.removeLast()
        }

        let cleaned = words
            .map { word -> String in
                let lowered = word.lowercased()
                guard let first = lowered.first else { return lowered }
                return String(first).uppercased() + lowered.dropFirst()
            }
            .joined(separator: " ")

        return cleaned.isEmpty ? raw : cleaned
    }

    /// Whether `value` is a payment-app merchant code rather than a name:
    /// `MLDVOGGQA`, `MLCH5O22Q`, `M22hpljckvuy0`.
    ///
    /// UPI QR payments to small shops reach the bank as the PSP's merchant
    /// id. No parser or model can turn that into a shop name, so callers
    /// treat it as an identifier — stable per shop, meaningless to read.
    /// A single token of 6+ letters and digits counts when it mixes in a
    /// digit or has a run of four consonants, which real brand names
    /// ("Starbucks", "Instamart", "Myntra") don't.
    nonisolated static func isOpaqueMerchantCode(_ value: String) -> Bool {
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (6...32).contains(token.count),
              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return false }
        guard token.filter(\.isLetter).count >= 3 else { return false }
        if token.contains(where: \.isNumber) { return true }

        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        var run = 0
        for char in token.lowercased() {
            run = vowels.contains(char) ? 0 : run + 1
            if run >= 4 { return true }
        }
        return false
    }

    // MARK: - Reference

    /// References are only accepted when a keyword introduces them.
    ///
    /// An earlier version also matched any bare 12-digit run. That looked
    /// harmless and was the most dangerous line in this file: every alert from
    /// a given bank carries the same dispute helpline number, so two unrelated
    /// purchases both "referenced" 180012345678 and the second was silently
    /// discarded as a duplicate. Real spending disappearing with no error is
    /// far worse than a missed deduplication — without a reference the caller
    /// falls back to amount plus account inside a short window, which is safe.
    ///
    /// A captured reference must also contain digits: "Your UPI transaction
    /// reference number is 1234567890" otherwise yields the reference
    /// "NUMBER", and every HDFC email would then deduplicate against every
    /// other.
    private static let referencePatterns = [
        #"\b(?:upi\s*)?(?:ref(?:erence)?|rrn|utr)\.?\s*(?:no\.?|number|num|id|#)?\s*(?:is)?\s*[:.\-]?\s*([A-Za-z0-9]{6,25})"#,
        // ICICI: "UPI:434512345678".
        #"\bupi\s*[:\-]\s*(\d{9,14})\b"#,
        // Axis, Canara: "UPI/P2M/434512345678/SWIGGY".
        #"\bupi/(?:[a-z0-9]{2,4}/)?(\d{9,14})\b"#,
        #"\btxn\s*(?:no\.?|id|#)?\s*[:.\-]?\s*([A-Za-z0-9]{6,25})"#,
    ]

    private static let minimumReferenceDigits = 4

    static func extractReference(from text: String) -> String? {
        for pattern in referencePatterns {
            let found = matches(of: pattern, in: text, options: [.caseInsensitive])
            for match in found where match.numberOfRanges > 1 {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let value = String(text[range])
                let digitCount = value.filter(\.isNumber).count
                if value.count >= 6, digitCount >= minimumReferenceDigits {
                    return value.uppercased()
                }
            }
        }
        return nil
    }

    // MARK: - Date

    /// An alert for an earlier day came late, so when it came says nothing about when the money was spent.
    private static func date(in text: String, receivedAt: Date?) -> Date? {
        guard let date = extractDate(from: text) else { return nil }
        guard let receivedAt, extractTime(from: text) == nil, Calendar.current.isDate(date, inSameDayAs: receivedAt) else { return date }
        return receivedAt
    }

    /// The day an alert gives for the payment, at noon unless it also gives a time.
    static func statedDate(in message: String) -> Date? { extractDate(from: oneLine(message)) }

    static func statesTime(_ message: String) -> Bool {
        let text = oneLine(message)
        return extractTime(from: text) != nil && extractDate(from: text) != nil
    }

    private static func oneLine(_ message: String) -> String {
        message.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    private static func extractDate(from text: String) -> Date? {
        // HDFC cards: "On 2026-12-10:18:20:15". Handled first and with its own
        // clock, because the generic time pattern reads "10:18" out of it.
        let iso = #"\b(\d{4})-(\d{2})-(\d{2})(?:[:T\s](\d{2}):(\d{2}))?"#
        if let match = matches(of: iso, in: text, options: []).first {
            let parts = (1...5).map { index -> Int? in
                guard let range = Range(match.range(at: index), in: text) else { return nil }
                return Int(text[range])
            }
            if let year = parts[0], let month = parts[1], let day = parts[2] {
                let clock = parts[3].flatMap { hour in parts[4].map { (hour, $0) } }
                let time = clock ?? extractTime(from: text)
                if let date = makeDate(day: day, month: month, year: year, time: time) {
                    return date
                }
            }
        }

        let time = extractTime(from: text)

        let numeric = #"\b(\d{1,2})[-/](\d{1,2})[-/](\d{2,4})\b"#
        for match in matches(of: numeric, in: text, options: []) where match.numberOfRanges > 3 {
            let parts = (1...3).compactMap { index -> Int? in
                guard let range = Range(match.range(at: index), in: text) else { return nil }
                return Int(text[range])
            }
            if parts.count == 3,
               let date = makeDate(day: parts[0], month: parts[1], year: parts[2], time: time) {
                return date
            }
        }

        // "25-Aug-2026", "25 Aug 26", and SBI's unseparated "10Dec26".
        let alpha = #"\b(\d{1,2})[-\s]?([A-Za-z]{3})[a-z]*[-\s,]?\s*(\d{2,4})\b"#
        for match in matches(of: alpha, in: text, options: [.caseInsensitive])
        where match.numberOfRanges > 3 {
            guard let dayRange = Range(match.range(at: 1), in: text),
                  let monthRange = Range(match.range(at: 2), in: text),
                  let yearRange = Range(match.range(at: 3), in: text),
                  let day = Int(text[dayRange]),
                  let year = Int(text[yearRange]),
                  let month = monthNumber(String(text[monthRange]))
            else { continue }
            if let date = makeDate(day: day, month: month, year: year, time: time) {
                return date
            }
        }

        // Card emails: "Dec 10, 2026".
        let monthFirst = #"\b([A-Za-z]{3})[a-z]*\.?\s+(\d{1,2}),?\s+(\d{4})\b"#
        for match in matches(of: monthFirst, in: text, options: [.caseInsensitive])
        where match.numberOfRanges > 3 {
            guard let monthRange = Range(match.range(at: 1), in: text),
                  let dayRange = Range(match.range(at: 2), in: text),
                  let yearRange = Range(match.range(at: 3), in: text),
                  let month = monthNumber(String(text[monthRange])),
                  let day = Int(text[dayRange]),
                  let year = Int(text[yearRange])
            else { continue }
            if let date = makeDate(day: day, month: month, year: year, time: time) {
                return date
            }
        }

        return nil
    }

    /// Clock time from the alert, when present.
    ///
    /// Worth extracting rather than defaulting every transaction to noon:
    /// `UserLearningEngine` learns which categories occur at which hour, so a
    /// whole day of purchases stamped 12:00 teaches it nothing and quietly
    /// degrades category suggestions.
    private static func extractTime(from text: String) -> (hour: Int, minute: Int)? {
        let pattern = #"\b(\d{1,2}):(\d{2})(?::\d{2})?\s*([ap]\.?m\.?)?"#
        let found = matches(of: pattern, in: text, options: [.caseInsensitive])
        guard let match = found.first, match.numberOfRanges > 2 else { return nil }

        guard let hourRange = Range(match.range(at: 1), in: text),
              let minuteRange = Range(match.range(at: 2), in: text),
              var hour = Int(text[hourRange]),
              let minute = Int(text[minuteRange])
        else { return nil }

        var meridiem: String?
        if match.numberOfRanges > 3, let range = Range(match.range(at: 3), in: text) {
            meridiem = String(text[range]).lowercased()
        }

        if let meridiem, meridiem.hasPrefix("p"), hour < 12 { hour += 12 }
        if let meridiem, meridiem.hasPrefix("a"), hour == 12 { hour = 0 }

        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }

    private static let monthNames = [
        "jan", "feb", "mar", "apr", "may", "jun",
        "jul", "aug", "sep", "oct", "nov", "dec",
    ]

    private static func monthNumber(_ name: String) -> Int? {
        guard let index = monthNames.firstIndex(of: name.lowercased()) else { return nil }
        return index + 1
    }

    /// Rejects a parse that lands in the future — a two-digit year read the
    /// wrong way round, or a DD/MM message misread as MM/DD, should fall back
    /// to "now" rather than filing the expense in next year.
    private static func makeDate(
        day: Int,
        month: Int,
        year: Int,
        time: (hour: Int, minute: Int)?
    ) -> Date? {
        guard (1...31).contains(day), (1...12).contains(month) else { return nil }
        var components = DateComponents()
        components.day = day
        components.month = month
        components.year = year < 100 ? 2000 + year : year
        // Noon when the alert carried no clock time — a neutral point that
        // cannot slip into the neighbouring day across a DST shift.
        components.hour = time?.hour ?? 12
        components.minute = time?.minute ?? 0
        guard let date = Calendar.current.date(from: components) else { return nil }
        return date > Date.now.addingTimeInterval(86_400) ? nil : date
    }

    // MARK: - Regex helper

    private static func matches(
        of pattern: String,
        in text: String,
        options: NSRegularExpression.Options
    ) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options)
        else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, options: [], range: range)
    }
}
