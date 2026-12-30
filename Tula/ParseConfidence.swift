import Foundation

/// Per-field confidence emitted by the parsing pipeline.
///
/// The practical route to "≥90% accurate saved data" is not a smarter model
/// alone — it is *calibrated* confidence plus a one-tap human confirmation on
/// the fields the parser is unsure about. Fields scored `.low` are surfaced in
/// the UI with a review affordance so the user corrects them before saving.
/// Everything scored `.high` is trusted silently. Net effect: what lands in the
/// database is high-accuracy because uncertainty is resolved at the point of
/// capture, not discovered later as rework.
enum FieldConfidence: Int, Comparable, CaseIterable {
    case low = 0
    case medium = 1
    case high = 2

    static func < (lhs: FieldConfidence, rhs: FieldConfidence) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Normalised weight used when folding fields into an overall score.
    var weight: Double {
        switch self {
        case .low:    return 0.0
        case .medium: return 0.6
        case .high:   return 1.0
        }
    }
}

/// The structured field whose confidence a card may want to flag for review.
enum ExpenseField: String, CaseIterable {
    case amount
    case merchant
    case category
    case account
}

/// Confidence breakdown for a single parsed expense.
///
/// `overall` is a 0...1 score weighted toward the fields that matter most for
/// correctness (amount and account are load-bearing — a wrong amount or the
/// wrong account is the costliest mistake; merchant is cosmetic by comparison).
struct ParseConfidence: Equatable {
    var amount: FieldConfidence
    var merchant: FieldConfidence
    var category: FieldConfidence
    var account: FieldConfidence

    /// Field importance weights. Sum is normalised internally, so these are
    /// relative — amount and account dominate, merchant is the lightest.
    private static let weights: [ExpenseField: Double] = [
        .amount: 0.40,
        .account: 0.30,
        .category: 0.20,
        .merchant: 0.10
    ]

    /// 0...1 weighted confidence across all fields.
    var overall: Double {
        let total = Self.weights.values.reduce(0, +)
        let scored =
            Self.weights[.amount]!  * amount.weight +
            Self.weights[.account]! * account.weight +
            Self.weights[.category]! * category.weight +
            Self.weights[.merchant]! * merchant.weight
        return total > 0 ? scored / total : 0
    }

    /// True when something should be looked at before saving. An account nobody named is `.medium`: assuming the
    /// default is normal, and warning about it on every entry teaches people to ignore the warning.
    var needsReview: Bool { amount < .high || account == .low || category == .low }

    /// Fields a card should visibly flag (anything not high-confidence).
    var fieldsNeedingReview: [ExpenseField] {
        var fields: [ExpenseField] = []
        if amount   < .high { fields.append(.amount) }
        if account  == .low { fields.append(.account) }
        if category < .high { fields.append(.category) }
        if merchant < .high { fields.append(.merchant) }
        return fields
    }

    func confidence(for field: ExpenseField) -> FieldConfidence {
        switch field {
        case .amount:   return amount
        case .merchant: return merchant
        case .category: return category
        case .account:  return account
        }
    }
}
