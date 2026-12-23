import AppIntents
import Foundation
import WidgetKit

/// "Mark paid" on the Upcoming widget: logs a recurring occurrence without
/// opening Tula.
///
/// Compiled into both the app and the widget extension. A `LiveActivityIntent`
/// runs in the app's process (launched in the background if needed), which is
/// where the store lives; the widget extension can't open it. The app installs
/// `logOccurrence` at launch, so the extension never needs the app's code.
struct LogRecurringIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Log Recurring Expense" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Rule") var ruleID: String
    @Parameter(title: "Due date") var dueDate: Date

    init() {
        ruleID = ""
        dueDate = .now
    }

    init(ruleID: UUID, dueDate: Date) {
        self.ruleID = ruleID.uuidString
        self.dueDate = dueDate
    }

    /// Set by the app at launch; nil in the widget extension.
    nonisolated(unsafe) static var logOccurrence: ((UUID, Date) async -> Void)?

    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: ruleID), let log = Self.logOccurrence {
            await log(id, dueDate)
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

