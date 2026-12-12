import Foundation

// MARK: - Watch Sync Payload
//
// Wire format between the iPhone app and the Apple Watch app. Both sides
// speak JSON-encoded copies of these structs inside WatchConnectivity
// dictionaries, so the only thing that has to agree across the two
// processes (on two different devices) is this file.
//
// XCODE TARGET MEMBERSHIP (critical):
//   ☑ Tula
//   ☑ TulaWatch Watch App
//
// Keep this file free of SwiftData, UIKit and WatchKit — it must compile
// unchanged on both platforms.

/// What the watch shows at a glance. Built on the iPhone from the SwiftData
/// store (`WatchSyncManager.buildSnapshot`) and delivered via
/// `updateApplicationContext`, which keeps only the latest value — exactly
/// the semantics "today's spending" wants.
///
/// All payload types are `nonisolated` so their Codable conformances can be
/// used from WCSession's background delegate queue and from the
/// complication's timeline provider under MainActor default isolation.
nonisolated struct WatchSnapshot: Codable, Equatable {
    var currencyCode: String
    var todayTotal: Double
    var monthTotal: Double

    /// Last 7 days of daily totals, oldest-first (index 6 is today).
    var dailyTotals: [Double]

    /// Today's expenses, newest first. Capped so the payload stays small.
    var todayExpenses: [Entry]

    /// Active categories the watch offers as one-tap chips.
    var categories: [Chip]

    /// Active accounts. The watch logs against `defaultAccountID` unless
    /// the user picks another.
    var accounts: [Chip]
    var defaultAccountID: UUID?

    /// IDs of watch log requests the iPhone has already committed. Lets
    /// the watch clear its optimistic "pending" rows even when the commit
    /// happened via the background queue rather than an interactive reply.
    var processedRequestIDs: [UUID]

    var generatedAt: Date

    /// Hex of the iPhone's selected theme accent (dark-appearance variant,
    /// e.g. "F59E0B" for Saffron) so the watch can match the phone's
    /// theme. Optional and defaulted for wire compatibility: older phones
    /// omit it and the watch falls back to Saffron.
    var accentHex: String? = nil

    /// The iPhone's Hide numbers setting. Optional for wire compatibility.
    var hideNumbers: Bool? = nil

    /// Spend that can't be itemised on the watch (private expenses and the
    /// vault). Already included in the totals; never listed.
    var privateTodayTotal: Double? = nil

    struct Entry: Codable, Equatable, Identifiable {
        var id: UUID
        var amount: Double
        var title: String
        var colorHex: String
        var iconKey: String
        var date: Date
    }

    struct Chip: Codable, Equatable, Identifiable {
        var id: UUID
        var name: String
        var colorHex: String
        var iconKey: String
    }

    static let empty = WatchSnapshot(
        currencyCode: "INR",
        todayTotal: 0,
        monthTotal: 0,
        dailyTotals: Array(repeating: 0, count: 7),
        todayExpenses: [],
        categories: [],
        accounts: [],
        defaultAccountID: nil,
        processedRequestIDs: [],
        generatedAt: .distantPast
    )

    /// True until the iPhone has sent at least one real snapshot.
    var isPlaceholder: Bool { generatedAt == .distantPast }
}

/// A quick-log request from the watch. Either a structured amount + chips,
/// or dictated free text the iPhone runs through `ExpenseInterpreter`.
nonisolated struct WatchLogRequest: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var amount: Double? = nil
    var text: String? = nil
    var categoryID: UUID? = nil
    var accountID: UUID? = nil
    var date: Date = .now
}

/// A swipe-to-delete from the watch. Identified separately from the
/// expense so the phone can dedup a retried request.
nonisolated struct WatchDeleteRequest: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var expenseID: UUID
    var date: Date = .now
}

/// The iPhone's answer to a `WatchLogRequest` or `WatchDeleteRequest`.
/// Carries a fresh snapshot so the watch can reconcile in one hop.
nonisolated struct WatchLogResponse: Codable, Equatable {
    var requestID: UUID
    var success: Bool
    var message: String
    var snapshot: WatchSnapshot?
}

/// Dictionary keys used in WatchConnectivity payloads. `nonisolated` so the
/// WCSession delegate callbacks (background queue) can read them without
/// hopping to the main actor under the targets' MainActor default isolation.
nonisolated enum WatchSyncKeys {
    /// `Data` — JSON `WatchSnapshot`. Used in application context and replies.
    static let snapshot = "snapshot"
    /// `Data` — JSON `WatchLogRequest`. Sent watch → phone.
    static let logRequest = "logRequest"
    /// `Data` — JSON `WatchDeleteRequest`. Sent watch → phone.
    static let deleteRequest = "deleteRequest"
    /// `Data` — JSON `WatchLogResponse`. Sent phone → watch.
    static let logResponse = "logResponse"
    /// `Bool` — watch asks the phone for a fresh snapshot.
    static let refreshRequest = "refreshRequest"
}

/// JSON codec with a fixed date strategy so both platforms agree.
nonisolated enum WatchSyncCodec {
    static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try? encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(type, from: data)
    }
}
