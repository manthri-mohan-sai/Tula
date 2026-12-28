import CryptoKit
import Foundation

/// Ids every device derives the same way, so two phones creating "the same"
/// record on their own end up with one: default categories and merchant rules,
/// and recurring occurrences. SHA-256 of the key, first 16 bytes, shaped as a
/// version 5 style UUID. Android's `StableId` computes the same value (it
/// spells it lowercase; the sync layer matches either case).
nonisolated enum StableID {
    static func make(_ key: String) -> UUID {
        var b = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    static func category(_ name: String) -> UUID { make("tula.category.\(name.lowercased())") }

    static func merchantRule(_ pattern: String) -> UUID { make("tula.merchantRule.\(pattern.lowercased())") }

    /// A remembered item choice, by `ItemTaxonomy.key`: two phones learning the same item share one rule.
    static func itemRule(_ pattern: String) -> UUID { make("tula.itemRule.\(pattern.lowercased())") }

    /// One occurrence of a recurring rule, by its scheduled day in this device's
    /// zone (never the day it was logged). Gregorian and fixed-format on purpose:
    /// `Calendar.current` can be Buddhist or Japanese, and a DateFormatter follows the locale.
    static func occurrence(ruleID: UUID, scheduled: Date) -> UUID {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let d = calendar.dateComponents([.year, .month, .day], from: scheduled)
        let day = String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
        return make("tula.occurrence.\(ruleID.uuidString.lowercased()).\(day)")
    }

    /// What one day of a delivery cost, logged to its account. `day` is a `DayKey`.
    static func delivery(supplierID: UUID, day: String) -> UUID {
        make("tula.delivery.\(supplierID.uuidString.lowercased()).\(day)")
    }
}
