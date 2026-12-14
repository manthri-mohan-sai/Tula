import SwiftUI

/// Longest text each kind of field keeps. Generous for real names, but a
/// pasted paragraph can't become an account name that breaks every row,
/// widget and export it appears in.
enum TextLimits {
    static let name = 40
    static let merchant = 60
    static let note = 200
    /// Free text Tula parses into expenses ("chai 40, auto 120 …").
    static let entry = 500
}

private struct TextLimitModifier: ViewModifier {
    @Binding var text: String
    let limit: Int

    func body(content: Content) -> some View {
        content.onChange(of: text) { _, newValue in
            if newValue.count > limit { text = String(newValue.prefix(limit)) }
        }
    }
}

extension View {
    /// Trims `text` to `limit` characters as it is typed or pasted.
    func limitText(_ text: Binding<String>, to limit: Int) -> some View {
        modifier(TextLimitModifier(text: text, limit: limit))
    }
}
