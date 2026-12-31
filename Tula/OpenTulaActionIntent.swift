import AppIntents
import Foundation

/// Opens Tula on the Add, Scan or Voice flow from the Quick Add widget.
///
/// WidgetKit only honours `Link` in medium and large families; in a small
/// widget every `Link` collapses to the widget's single `widgetURL`, so the
/// small Quick Add widget uses `Button(intent:)` for its three tap targets.
///
/// This file is compiled into **both** the app and the widget extension.
/// With `openAppWhenRun`, the system launches the app and runs `perform()`
/// in the app process, which hands the `tula://` URL to the normal
/// deep-link handler. (Returning `OpenURLIntent` doesn't work here: it only
/// opens universal links, not the custom `tula://` scheme.)
///
/// `isDiscoverable` is false so the intent never shows up in Shortcuts or
/// Spotlight as a stray action — it exists purely to serve the widget.
struct OpenTulaActionIntent: AppIntent {
    static var title: LocalizedStringResource { "Open Tula" }
    static var description: IntentDescription? {
        IntentDescription("Opens Tula to add, scan, or dictate an expense.")
    }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { true }

    /// `add`, `scan` or `voice` — the host of the `tula://` URL.
    @Parameter(title: "Action")
    var action: String

    init() {
        self.action = "add"
    }

    init(action: String) {
        self.action = action
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let allowed: Set<String> = ["add", "scan", "voice"]
        let host = allowed.contains(action) ? action : "add"
        if let url = URL(string: "tula://\(host)") {
            QuickActionRouter.open(url)
        }
        return .result()
    }
}

/// Hand-off between `OpenTulaActionIntent` and the app's deep-link handler.
///
/// On a cold launch the intent can run before the root view has subscribed
/// to the notification, so the URL is also parked in `pending` for the root
/// view to pick up once it appears.
@MainActor
enum QuickActionRouter {
    nonisolated static let notification = Notification.Name("tula.quickAction")

    private(set) static var pending: URL?

    static func open(_ url: URL) {
        pending = url
        NotificationCenter.default.post(name: notification, object: url)
    }

    /// Returns and clears the parked URL.
    static func consumePending() -> URL? {
        defer { pending = nil }
        return pending
    }
}

/// Asks for the amount of a recurring item that varies, from a notification or the widget.
/// The link reaches the root view first; the request waits here until Home takes it.
@MainActor
enum RecurringAmountRouter {
    struct Request {
        let ruleID: UUID
        /// Nil for whichever is due.
        let due: Date?
    }

    nonisolated static let host = "recurring-amount"
    nonisolated static let notification = Notification.Name("tula.recurringAmount")
    private static var pending: Request?

    nonisolated static func url(ruleID: UUID, due: Date?) -> URL {
        var parts = URLComponents()
        parts.scheme = "tula"
        parts.host = host
        parts.queryItems = [URLQueryItem(name: "rule", value: ruleID.uuidString)]
        if let due { parts.queryItems?.append(URLQueryItem(name: "due", value: String(Int(due.timeIntervalSince1970)))) }
        return parts.url ?? URL(string: "tula://home")!
    }

    static func open(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let ruleID = value("rule").flatMap(UUID.init(uuidString:)) else { return }
        pending = Request(ruleID: ruleID, due: value("due").flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)))
        NotificationCenter.default.post(name: notification, object: nil)
    }

    static func consume() -> Request? {
        defer { pending = nil }
        return pending
    }
}
