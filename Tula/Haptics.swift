import UIKit

/// Centralized haptic feedback. Use these throughout instead of instantiating
/// UIImpactFeedbackGenerator directly so the whole app speaks with one voice,
/// and so Settings › General › Haptics turns every one of them off.
enum Haptics {
    static let enabledKey = "hapticsEnabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Light selection — tap a chip, pick an option, change a toggle.
    static func selection() {
        guard isEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// Medium impact — drill into a detail screen, expand a section.
    static func impact() {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Light impact — softer than .impact, for subtle confirmations.
    static func tap() {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Soft, rounded impact — the launch animation's portal opening.
    static func soft() {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    /// Something heavy landing on a table. `strength`: 0…1.
    static func thud(strength: Double) {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: strength > 0.9 ? .heavy : .rigid).impactOccurred(intensity: max(0.35, strength))
    }

    /// Soft success — save an expense, complete a transfer.
    static func success() {
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// Warning — delete confirmation, error states.
    static func warning() {
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    /// Error — failed save, validation failure.
    static func error() {
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}
