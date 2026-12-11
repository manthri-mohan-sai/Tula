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
