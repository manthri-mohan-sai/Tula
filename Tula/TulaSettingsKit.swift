import SwiftUI

// One look for every page reached from Settings: an inset grouped list over Tula's warm glow,
// inline titles, plain rows inside pages, Title Case headers and sentence-case footers.

/// The warm glow behind Settings pages: brand tint at the top fading into the app background.
struct TulaSettingsBackground: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [Color.tulaBrandFallback.opacity(0.12), Color.tulaBrandFallback.opacity(0.05), Color.tulaBackground],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 400)
            Color.tulaBackground
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// A Settings page built from `List`: inset grouped rows over the glow, with an inline title.
    func tulaSettingsList(_ title: String) -> some View {
        self
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background { TulaSettingsBackground() }
            .environment(\.defaultMinListRowHeight, SettingsMetrics.rowMinHeight)
            // Lists start a section's height below the bar by default; drop that so the first card sits
            // just under the title, as on Activity and the scrolling pages.
            .environment(\.defaultMinListHeaderHeight, 0)
            .contentMargins(.top, SettingsMetrics.firstSectionTop, for: .scrollContent)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }

    /// A Settings page that scrolls cards instead of a `List` (Accounts, Deliveries & Help, Receipt Gallery):
    /// same glow and title, and the list's side margin so card edges line up with list pages.
    func tulaSettingsPage(_ title: String) -> some View {
        self
            .modifier(SettingsSideMargin())
            .contentMargins(.top, SettingsMetrics.firstSectionTop, for: .scrollContent)
            .background { TulaSettingsBackground() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Spacing scale

/// The one spacing scale for Settings. List pages get these from the system; scrolling pages copy them
/// through `SettingsCard`, `SettingsCardStack` and `tulaSettingsPage` so the two kinds of page line up.
enum SettingsMetrics {
    /// Corner radius of an inset grouped list section: the cards on scrolling pages match it.
    static var cardRadius: CGFloat {
        if #available(iOS 26, *) { return 26 }
        return 10
    }
    /// Row insets inside a card, the same as a list row's.
    static let rowHorizontal: CGFloat = 16
    static let rowVertical: CGFloat = 11
    static let rowMinHeight: CGFloat = 44
    /// Section header to its card, and card to the next section, on scrolling pages.
    static let headerToCard: CGFloat = 8
    static let cardGap: CGFloat = 24
    /// Inside the intro card and other padded cards.
    static let cardPadding: CGFloat = 16
    /// Gap from the navigation bar to the first card, the same on list and scrolling pages.
    static let firstSectionTop: CGFloat = 8

    /// An inset grouped list's leading and trailing margin: UIKit's minimum layout margin,
    /// 16 pt on most iPhones and 20 pt on the wide ones (414 pt and up).
    static func sideMargin(forWidth width: CGFloat) -> CGFloat {
        width >= 414 ? 20 : 16
    }

    /// Radius for a shape nested inside a card with the given padding.
    static func nestedRadius(padding: CGFloat) -> CGFloat {
        max(cardRadius - padding, 4)
    }
}

/// Applies the list's side margin to a scrolling page's content. `contentMargins` leaves the scroll
/// indicator at the screen edge, as in a list.
private struct SettingsSideMargin: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, SettingsMetrics.sideMargin(forWidth: width), for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// A card on a scrolling Settings page, shaped like a list section.
struct SettingsCard<Content: View>: View {
    var padding: CGFloat = 0
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: SettingsMetrics.cardRadius, style: .continuous)
                    .fill(Color.tulaCardSurface)
            )
            .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardRadius, style: .continuous))
    }
}

/// A section on a scrolling Settings page: optional header 8 pt above its card, laid out like a list section.
struct SettingsCardSection<Content: View>: View {
    var header: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.headerToCard) {
            if let header {
                SettingsHeader(header)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, SettingsMetrics.rowHorizontal)
                    .accessibilityAddTraits(.isHeader)
            }
            content
            if let footer {
                SettingsFooter(footer)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, SettingsMetrics.rowHorizontal)
            }
        }
    }
}

/// The column of sections on a scrolling Settings page, 24 pt apart.
struct SettingsCardStack<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.cardGap) { content }
            .padding(.vertical, Spacing.sm)
    }
}

/// Horizontal padding equal to the list's side margin, for content pinned outside a list
/// (a bottom button bar) so its edges line up with the cards above it.
private struct SettingsHorizontalMargin: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, SettingsMetrics.sideMargin(forWidth: width))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

extension View {
    func settingsHorizontalMargin() -> some View { modifier(SettingsHorizontalMargin()) }

    /// A list row that draws its own content edge to edge: hero, format cards. No background, no separator.
    func clearSettingsRow() -> some View {
        self
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    /// A `TulaFormRow` (or stepper) inside a list: the row keeps its own 16 pt inset.
    func formListRow() -> some View {
        self.listRowInsets(EdgeInsets())
    }

    /// A row inside a `SettingsCard`, inset like a list row.
    func settingsCardRow() -> some View {
        self
            .padding(.horizontal, SettingsMetrics.rowHorizontal)
            .padding(.vertical, SettingsMetrics.rowVertical)
            .frame(minHeight: SettingsMetrics.rowMinHeight)
    }
}

/// Section header: Title Case as written, never forced to capitals.
struct SettingsHeader: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.tula(.subheadline, weight: .medium))
            .textCase(nil)
    }
}

/// Section footer: one sentence-case note that adds something the rows don't say.
struct SettingsFooter: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.tula(.footnote))
    }
}

/// The one trailing chevron every Settings row uses.
struct SettingsChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.tula(.caption2, weight: .semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// A row that opens something: title, optional subtitle, value on the trailing edge, chevron.
struct SettingsNavRow: View {
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: Spacing.md) {
                SettingsRowText(title: title, subtitle: subtitle)
                Spacer(minLength: Spacing.sm)
                if let value {
                    Text(value)
                        .font(.tula(.subheadline))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                SettingsChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A read-only row: title on the leading edge, value on the trailing edge.
struct SettingsValueRow: View {
    let title: String
    var subtitle: String? = nil
    let value: String

    var body: some View {
        HStack(spacing: Spacing.md) {
            SettingsRowText(title: title, subtitle: subtitle)
            Spacer(minLength: Spacing.sm)
            Text(value)
                .font(.tula(.subheadline))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A text action: brand-coloured, or red and placed last when it removes something.
struct SettingsActionRow: View {
    let title: String
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role) {
            action()
        } label: {
            Text(title)
                .font(.tula(.body))
                .foregroundStyle(role == .destructive ? Color.red : Color.tulaBrandFallback)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Title with an optional secondary line, shared by the rows above and by toggles.
struct SettingsRowText: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.tula(.body))
                .foregroundStyle(.primary)
            if let subtitle {
                Text(subtitle)
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The one capsule on a page with a single main action (Export, Import, Settle All).
struct SettingsPrimaryButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.tula(.body, weight: .bold))
                .foregroundStyle(Color.onBrand)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Capsule().fill(enabled ? Color.tulaBrandFallback : Color.gray))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
        .disabled(!enabled)
    }
}
