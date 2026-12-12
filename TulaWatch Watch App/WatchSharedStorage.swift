import Foundation
import WidgetKit

// MARK: - Watch Shared Storage
//
// App Group bridge between the watch app and its complication extension.
// The watch app is the only process that talks to the iPhone; it writes
// every snapshot it receives here and asks WidgetKit to reload, and the
// complication's timeline provider reads from here.
//
// XCODE TARGET MEMBERSHIP (critical):
//   ☑ TulaWatch Watch App
//   ☑ TulaWatchComplicationExtension
//
// Both targets must also carry the `group.com.app.tula_native` App Group
// entitlement, or `UserDefaults(suiteName:)` silently returns a private
// store and the complication never sees data.

nonisolated enum WatchSharedStorage {

    /// Same identifier as the iPhone side so there's one string to keep
    /// in sync across the project.
    static let appGroupID = "group.com.app.tula_native"

    private static let snapshotKey = "watch.snapshot.v1"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    /// Persist the latest snapshot and refresh every complication.
    static func write(_ snapshot: WatchSnapshot) {
        guard let data = WatchSyncCodec.encode(snapshot) else { return }
        defaults.set(data, forKey: snapshotKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Last snapshot written, or the placeholder if the phone has never
    /// synced.
    static func read() -> WatchSnapshot {
        guard let data = defaults.data(forKey: snapshotKey),
              let snapshot = WatchSyncCodec.decode(WatchSnapshot.self, from: data) else {
            return .empty
        }
        return snapshot
    }
}
