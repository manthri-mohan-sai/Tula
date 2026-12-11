import SwiftUI

// Minimal colour helpers for the watch target. `SharedAppearance.swift`
// isn't shared here because it depends on UIKit trait-based dynamic
// colours, which watchOS doesn't have.

extension Color {

    /// Tula's saffron accent — matches the default iOS theme preset's
    /// dark-appearance hex (the watch is always dark). Used as the fallback
    /// when the iPhone hasn't told us which theme it is using; prefer
    /// `WatchSnapshot.accentColor` where a snapshot is at hand.
    static let tulaAccent = Color(hex: "#F59E0B")

    /// Initialize from a hex string like "#FF6B6B" or "FF6B6B". Falls back
    /// to gray for malformed input so a bad stored colour never crashes.
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "#", with: "")
        var rgb: UInt64 = 0
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&rgb) else {
            self = .gray
            return
        }
        self = Color(
            red: Double((rgb & 0xFF0000) >> 16) / 255,
            green: Double((rgb & 0x00FF00) >> 8) / 255,
            blue: Double(rgb & 0x0000FF) / 255
        )
    }
}

extension WatchSnapshot {
    /// Accent colour carried over from the iPhone's theme, falling back to
    /// Saffron when the phone hasn't sent one (older app, or never synced).
    var accentColor: Color {
        guard let hex = accentHex?.trimmingCharacters(in: .whitespaces),
              hex.replacingOccurrences(of: "#", with: "").count == 6 else {
            return .tulaAccent
        }
        return Color(hex: hex)
    }
}
