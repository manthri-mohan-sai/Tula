//
//  AILimitCopy.swift
//  Tula
//
//  What the user reads about AI limits: the toast when a limit is reached
//  and the usage lines in Plans and AI settings. One place, so the toast,
//  the meters and the plans screen never disagree.
//

import Foundation

enum AILimitCopy {
    /// Toast shown once when the server reports a limit.
    static func notice(task: TulaAITask, error: TulaAIError, limits: PlanLimits) -> String {
        let scans = task == .receipt
        switch error {
        case .dailyLimit:
            return scans
                ? "Today's \(limits.scanPerDay) receipt scans are used · more tomorrow"
                : "Today's \(limits.aiPerDay) AI entries are used · more tomorrow"
        case .fairUseReached:
            return "You've used this month's AI allowance. Resets on the 1st. Add your own key to keep going."
        default:
            if scans {
                return "\(limits.scanPerMonth) receipt scans used · resets on the 1st"
            }
            return "\(limits.aiCreditsPerMonth) AI entries used · resets on the 1st"
        }
    }

    /// "12 of 30 this month · 1 of 3 today".
    static func scansLine(_ e: Entitlements) -> String {
        let today = dailyPart(used: e.usage.today.scans, cap: e.limits.scanPerDay)
        guard e.limits.scanPerMonth >= 0 else {
            return ["\(e.usage.scans) scanned this month", today].compactMap { $0 }.joined(separator: " · ")
        }
        return ["\(e.usage.scans) of \(e.limits.scanPerMonth) this month", today].compactMap { $0 }.joined(separator: " · ")
    }

    static func entriesLine(_ e: Entitlements) -> String {
        let today = dailyPart(used: e.usage.today.aiCredits, cap: e.limits.aiPerDay)
        return ["\(e.usage.aiCredits) of \(e.limits.aiCreditsPerMonth) this month", today].compactMap { $0 }.joined(separator: " · ")
    }

    /// Shown only from 70%, as a percentage: the rupee budget stays internal.
    static func fairUseLine(_ e: Entitlements) -> String? {
        guard e.usage.showsFairUseMeter else { return nil }
        return "\(e.usage.fairUsePct)% of this month's AI allowance used · resets on the 1st"
    }

    /// Plans screen, in full: the counts are ceilings, and the allowance
    /// behind them can end the month's AI first.
    static let fairUseNote = "Scan and entry counts are monthly maximums. A fair-use allowance sits behind them, so an unusually heavy month can pause Tula AI early, until the 1st. Settings › AI shows what's left, and your own AI key is never limited."

    /// Decided but not shipped; one line instead of rows of "Soon".
    static let comingSoon = "Coming soon: extra scan packs, a monthly AI review on Pro, and encrypted cloud backup."

    /// Plans screen, next to the headline numbers.
    static let fairUseShort = "Monthly maximums · fair use applies"

    private static func dailyPart(used: Int, cap: Int) -> String? {
        cap > 0 ? "\(min(used, cap)) of \(cap) today" : nil
    }

    /// Plan card copy: what each plan's AI includes, in the user's terms.
    static func scansOffer(_ limits: PlanLimits) -> String {
        switch limits.scanPerMonth {
        case 0: return "Not included"
        case ..<0: return "Up to \(limits.scanPerDay) a day"
        default: return "\(limits.scanPerMonth) a month, \(limits.scanPerDay) a day"
        }
    }

    static func entriesOffer(_ limits: PlanLimits) -> String {
        limits.aiCreditsPerMonth == 0
            ? "Not included"
            : "\(limits.aiCreditsPerMonth) a month, \(limits.aiPerDay) a day"
    }
}
