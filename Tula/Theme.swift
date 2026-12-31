import SwiftUI

// MARK: - Brand
//
// Color(hex:), Color(light:dark:), and Color.tulaBrandFallback live in
// SharedAppearance.swift so both the main app and widget extension can
// share them. This file keeps only main-app-specific surfaces.

extension Color {
    /// Primary surface for cards, lists.
    static let tulaCardSurface = Color(uiColor: .secondarySystemGroupedBackground)

    /// Page background, slightly cooler than the cards.
    static let tulaBackground = Color(uiColor: .systemGroupedBackground)

    /// Transforms a vibrant brand color into a sophisticated card-surface
    /// tone. Caps brightness ≤ 0.50 and saturation ≤ 0.75 so any input —
    /// even a neon primary — emerges as a deep, refined hue rather than a
    /// cartoony Material-design swatch. Greys and yellows at that brightness
    /// are still too light for white text, so they step darker until it clears
    /// WCAG AA. Android's `cardified` is the same, so cards match across platforms.
    func cardified() -> Color {
        let ui = UIColor(self)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        var tone = UIColor(hue: h, saturation: min(s, 0.75), brightness: min(b, 0.50), alpha: a)
        for _ in 0..<10 where Self.contrastWithWhite(tone) < 4.5 {
            tone = Self.darkened(tone, by: 0.08)
        }
        return Color(uiColor: tone)
    }

    /// The colour as an icon tint that reads in both appearances: in dark mode, deep colours (navy, maroon)
    /// are lightened until they're bright enough to see on a dark row; light mode keeps the colour as is.
    func legibleTint() -> Color {
        let base = UIColor(self)
        return Color(uiColor: UIColor { traits in
            guard traits.userInterfaceStyle == .dark else { return base }
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            base.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            return UIColor(hue: h, saturation: min(s, 0.7), brightness: max(b, 0.82), alpha: a)
        })
    }

    /// The colour as small text on a light wash of itself: light mode darkens it until it reads, dark mode is `legibleTint()`.
    func legibleInk() -> Color {
        var light = UIColor(self)
        for _ in 0..<12 where Self.contrastWithWhite(light) < 5.4 { light = Self.darkened(light, by: 0.08) }
        let dark = UIColor(legibleTint()), ink = light
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark.resolvedColor(with: $0) : ink })
    }

    /// WCAG contrast ratio of white text on `color`.
    private static func contrastWithWhite(_ color: UIColor) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linear(_ c: CGFloat) -> Double {
            let v = Double(c)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        return 1.05 / (luminance + 0.05)
    }

    private static func darkened(_ color: UIColor, by amount: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: r * (1 - amount), green: g * (1 - amount), blue: b * (1 - amount), alpha: a)
    }
}

/// The page behind Home and Voice: the brand colour, faint at the very top and gone by the middle.
struct TulaGlow: View {
    var body: some View {
        LinearGradient(
            colors: [
                Color.tulaBrandFallback.opacity(0.18),
                Color.tulaBrandFallback.opacity(0.06),
                Color.tulaBackground
            ],
            startPoint: .top,
            endPoint: UnitPoint(x: 0.5, y: 0.45)
        )
        .background(Color.tulaBackground)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

// MARK: - Typed amounts

/// A number as typed on this phone's number pad. Where the comma is the decimal point, "12,50" is twelve and a half;
/// everywhere else commas only group. Nil when it isn't a number.
nonisolated func typedAmount(_ text: String, locale: Locale = .current) -> Double? {
    let text = text.trimmingCharacters(in: .whitespaces)
    guard locale.decimalSeparator == ",", text.contains(",") else { return Double(text.replacingOccurrences(of: ",", with: "")) }
    return Double(text.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "."))
}

// MARK: - Spacing (committed 4pt grid)

/// Strict 4pt grid. Use only these values for vertical/horizontal layout —
/// any custom value usually means the design isn't aligned with the system.
enum Spacing {
    static let xs: CGFloat = 4         // hairline gaps
    static let sm: CGFloat = 8         // intra-element
    static let md: CGFloat = 12        // inter-element within section
    static let lg: CGFloat = 16        // section internal padding
    static let xl: CGFloat = 20        // screen edge padding
    static let xxl: CGFloat = 24       // between major sections
    static let xxxl: CGFloat = 32      // generous breathing room
}

enum CornerRadius {
    static let small: CGFloat = 10
    static let medium: CGFloat = 16        // cards
    static let large: CGFloat = 22         // hero / featured surfaces
    static let xLarge: CGFloat = 28        // sheets, large containers
}

// MARK: - Adaptive Layout

/// iPad-aware layout constants. On compact (iPhone, iPad Slide Over),
/// content fills as before. On regular (iPad full-screen, large split),
/// content is constrained to a comfortable reading width and centered.
enum AdaptiveLayout {
    /// Maximum content width for main scrollable areas.
    /// ~58% of iPad Pro 12.9" landscape, ~78% portrait.
    static let maxContentWidth: CGFloat = 800

    /// Whether the device is an iPad, regardless of size class.
    /// Useful inside sheets where `horizontalSizeClass` is compact
    /// even on iPad.
    static let isIPad: Bool = UIDevice.current.userInterfaceIdiom == .pad

    /// Category grid columns: 4 on iPhone, 6 on iPad.
    /// Uses device idiom (not size class) so it works correctly
    /// inside sheets where iPad has compact size class.
    static func categoryGridColumns(isRegular: Bool) -> Int {
        (isRegular || isIPad) ? 6 : 4
    }
}

/// Constrains content to `AdaptiveLayout.maxContentWidth` on regular
/// horizontal size class, centering it. On compact, applies standard
/// horizontal padding unchanged.
struct AdaptiveContentWidth: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    var compactPadding: CGFloat = Spacing.xl

    func body(content: Content) -> some View {
        if sizeClass == .regular {
            content
                .frame(maxWidth: AdaptiveLayout.maxContentWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Spacing.xxl)
        } else {
            content
                .padding(.horizontal, compactPadding)
        }
    }
}

extension View {
    /// Constrains width to a comfortable reading size on iPad,
    /// preserving full-width layout on iPhone.
    func adaptiveContentWidth(compactPadding: CGFloat = Spacing.xl) -> some View {
        modifier(AdaptiveContentWidth(compactPadding: compactPadding))
    }
}

// MARK: - Physics Animations

/// How things move. Every one is a spring, so a movement can be interrupted and carries its speed on, and each is named for
/// what is moving. All of them answer a touch at once and are done in about a third of a second; heavier things only
/// overshoot a little more before they rest.
/// Fades keep an ease; only position and size have weight.
enum AppAnimation {
    // Each gives way to a short fade under Reduce Motion, so no screen has to remember to ask.

    /// Light and close at hand: a chip, a toggle, a number that rolls.
    static var snappy: Animation { adaptive(.spring(duration: 0.24, bounce: 0.12)) }

    /// A sheet of paper sliding: sections that open, content that moves over.
    static var gentle: Animation { adaptive(.spring(duration: 0.34, bounce: 0.05)) }

    /// Something that arrives and comes to rest.
    static var bouncy: Animation { adaptive(.spring(duration: 0.4, bounce: 0.25)) }

    /// A card: heavier than a chip, and the ones around it move with it.
    static var cardPhysics: Animation { adaptive(.spring(duration: 0.34, bounce: 0.16)) }

    /// Picking something up with a finger.
    static var lift: Animation { adaptive(.spring(duration: 0.28, bounce: 0.18)) }

    /// Only for hints, where nothing was touched: slow enough to be noticed without asking for attention.
    static var hint: Animation { adaptive(.spring(duration: 0.7, bounce: 0.12)) }

    /// Let go of just above its place. It touches down after `touchdown` seconds, bounces once and rests.
    static var settle: Animation { adaptive(.spring(duration: 0.36, bounce: 0.26)) }
    static let touchdown: Double = 0.17

    /// Dropped: slow at first, fastest when it lands.
    static var fall: Animation { adaptive(.timingCurve(0.45, 0.05, 0.85, 0.6, duration: 0.17)) }

    /// Press feedback — subtle scale + opacity on tap.
    static let press: Animation = .snappy(duration: 0.18, extraBounce: 0)

    /// True when the user has enabled Settings → Accessibility → Reduce Motion.
    ///
    /// Tracks the live system value: the first read registers for
    /// `reduceMotionStatusDidChangeNotification` so toggling the setting
    /// while the app is running is honoured on the next render. Views that
    /// need to *re-render* when it changes should read
    /// `@Environment(\.accessibilityReduceMotion)` instead; this static is
    /// for `withAnimation` call sites and non-view helpers.
    nonisolated static var reduceMotion: Bool {
        _ = motionObserver
        return _reduceMotion
    }

    nonisolated(unsafe) private static var _reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled

    nonisolated private static let motionObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
        object: nil,
        queue: .main
    ) { _ in
        MainActor.assumeIsolated {
            _reduceMotion = UIAccessibility.isReduceMotionEnabled
        }
    }

    /// Returns a minimal crossfade when Reduce Motion is on, otherwise the
    /// full spring. Every `withAnimation(AppAnimation.adaptive(.bouncy))`
    /// call automatically respects the setting with zero per-site logic.
    static func adaptive(_ animation: Animation) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : animation
    }
}

// MARK: - Reduce Motion View Modifier

/// Conditionally applies an animation only when Reduce Motion is off.
/// When Reduce Motion is on, the content transition is instant (no
/// animation at all) or uses a minimal crossfade.
extension View {
    /// Wraps `.animation(_:value:)` with a Reduce Motion check.
    func motionSafeAnimation<V: Equatable>(_ animation: Animation, value: V) -> some View {
        self.animation(AppAnimation.reduceMotion ? nil : animation, value: value)
    }
}

// MARK: - Liquid Glass

/// Standard glass background. Uses iOS 26's `.glassEffect()` modifier for
/// true Liquid Glass — proper background refraction, dynamic light
/// response, and edge highlights rendered by the system. Falls back to
/// a hand-crafted material + border approximation on iOS 18 and below.
struct LiquidGlass: ViewModifier {
    var cornerRadius: CGFloat = CornerRadius.medium

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            // Native iOS 26 — single line, system-rendered glass.
            content
                .glassEffect(
                    .regular,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
        } else {
            // Backport: material + soft top-edge highlight to suggest the
            // refraction band Liquid Glass renders natively. The 0.15→0.02
            // gradient mimics the brighter top edge of true glass.
            content
                .background(.regularMaterial)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.15), .white.opacity(0.02)],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 0.5
                        )
                )
        }
    }
}

extension View {
    func tulaGlass(cornerRadius: CGFloat = CornerRadius.medium) -> some View {
        modifier(LiquidGlass(cornerRadius: cornerRadius))
    }

    /// Hero card surface — Liquid Glass on iOS 26, standard card background
    /// on older systems. Use this for top-level summary cards (HomeView
    /// hero, StatsView hero, OverallBudgetCard) to get glass when available
    /// without breaking the existing look on older iOS.
    @ViewBuilder
    func tulaHeroSurface(cornerRadius: CGFloat = CornerRadius.large) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(
                .regular,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            self.background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.tulaCardSurface)
            )
        }
    }
}

// MARK: - Surfaces

/// Standard card container. Default padding is generous (lg = 16pt) and
/// honor the 4pt grid. Use `padding: 0` for list containers and apply
/// padding to inner rows instead.
struct Card<Content: View>: View {
    var padding: CGFloat = Spacing.lg
    var cornerRadius: CGFloat = CornerRadius.medium
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.tulaCardSurface)
            )
    }
}

// MARK: - Section Header (refined)

/// Section title used throughout the app. Uppercase, tracked, secondary —
/// quiet enough to defer to the content. Optionally accepts a trailing
/// action (typically "See all" link).
struct SectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    init(title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .textCase(.uppercase)
                .font(.tula(.caption, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing
        }
        .padding(.horizontal, 4)
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String) {
        self.init(title: title) { EmptyView() }
    }
}

/// Secondary action drawn as brand text on a light brand tint, so it reads as a button without an arrow.
/// Chevrons stay for whole rows that open a screen.
struct TulaLinkButtonStyle: ButtonStyle {
    /// Stretch to the container's width, for footer actions like "View all and manage".
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(TulaLinkLook(fullWidth: fullWidth))
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The look of `TulaLinkButtonStyle`, for labels a button style can't reach, such as a `Menu`'s.
struct TulaLinkLook: ViewModifier {
    var fullWidth = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let brand = Color.tulaBrandFallback
        // Light mode darkens the text so it keeps 4.5:1 on the tint.
        let ink = scheme == .dark ? brand : brand.mix(with: .black, by: 0.25)
        content
            .font(.tula(fullWidth ? .subheadline : .caption, weight: .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, fullWidth ? Spacing.lg : 12)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: fullWidth ? 44 : 30)
            .background(
                brand.opacity(scheme == .dark ? 0.14 : 0.10),
                in: RoundedRectangle(cornerRadius: fullWidth ? 12 : 15, style: .continuous)
            )
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == TulaLinkButtonStyle {
    static var tulaLink: TulaLinkButtonStyle { TulaLinkButtonStyle() }
    static var tulaLinkFull: TulaLinkButtonStyle { TulaLinkButtonStyle(fullWidth: true) }
}

/// "See all" trailing action for section headers.
///
/// Pass `sectionName` so VoiceOver hears "See all recent" rather than a
/// context-free "See all" repeated for every section.
struct SeeAllLink: View {
    var sectionName: String? = nil
    let action: () -> Void

    init(sectionName: String? = nil, action: @escaping () -> Void) {
        self.sectionName = sectionName
        self.action = action
    }

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text("See all")
        }
        .buttonStyle(.tulaLink)
        // Keeps a 44pt tap target without making the section header taller.
        .padding(.vertical, -7)
        .contentShape(Rectangle().inset(by: -7))
        .accessibilityLabel(sectionName.map { "See all \($0)" } ?? "See all")
    }
}

// MARK: - Press Effect

/// Apple-quality press feedback. Scale + opacity, spring-animated.
/// Reads Reduce Motion from the environment so it updates live.
struct PressableScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? scale : 1))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduceMotion ? nil : AppAnimation.press, value: configuration.isPressed)
    }
}

// MARK: - Typography Helpers

/// Reusable hero amount style — the biggest number on a screen. Rounded,
/// bold, and scaled with Dynamic Type relative to `.largeTitle`; shrinks
/// only as a last resort to avoid truncation.
struct HeroAmountText: View {
    let amount: Double
    let currencyCode: String
    @ScaledMetric private var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(amount: Double, currencyCode: String, size: CGFloat = 48) {
        self.amount = amount
        self.currencyCode = currencyCode
        _size = ScaledMetric(wrappedValue: size, relativeTo: .largeTitle)
    }

    var body: some View {
        Text(Currency.format(amount, code: currencyCode))
            .font(.tulaSystem(size: size, weight: .bold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            // value-bound transition so SwiftUI can interpolate digits
            // when the amount changes. Pairing with an explicit
            // .animation(value:) ensures the rolling actually happens
            // (without it, transitions need an outer withAnimation).
            // Proportional figures, tightened: tabular ones gap at this size.
            .tracking(-size * 0.02)
            .contentTransition(.numericText(value: amount))
            .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: amount)
    }
}

// MARK: - Availability-Safe Navigation Modifiers
//
// SwiftUI's `.navigationSubtitle(_:)` modifier was added in iOS 26. To
// keep the codebase compatible with iOS 17+ (the project's current
// minimum), we route calls through a wrapper that applies the modifier
// only when running on iOS 26 or later. On older systems the subtitle
// is silently skipped — the screen still shows its main title, just
// without the supplementary line.
//
// Usage: replace `.navigationSubtitle(text)` call sites with
// `.tulaNavigationSubtitle(text)`. Same surface area, but compiles
// against earlier deployment targets.
extension View {
    /// Prominent Liquid Glass button on iOS 26; filled capsule before.
    @ViewBuilder
    func tulaProminentButtonStyle() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
    }

    @ViewBuilder
    func tulaNavigationSubtitle(_ text: String) -> some View {
        if #available(iOS 26.0, *) {
            self.navigationSubtitle(text)
        } else {
            self
        }
    }
}

/// The navigation subtitle for systems without one (before iOS 26): the same text as the first line of the
/// screen's content, under the large title. Shows nothing on iOS 26, where `tulaNavigationSubtitle` shows it.
struct LegacyNavigationSubtitle: View {
    let text: String

    var body: some View {
        if #unavailable(iOS 26.0), !text.isEmpty {
            Text(text)
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Apple Intelligence Symbol Helper
//
// The "apple.intelligence" SF Symbol is iOS 26+. On earlier OSes it
// renders as a missing-glyph rectangle. We pick a tasteful fallback —
// "sparkles" reads as "AI / magic" and is universal since iOS 13.
//
// Usage: `Image(systemName: SFSymbols.appleIntelligence)`. Keeps the
// brand-correct symbol on devices that have it; degrades cleanly
// elsewhere without ugly placeholders.
enum SFSymbols {
    static var appleIntelligence: String {
        if #available(iOS 26.0, *) {
            return "apple.intelligence"
        }
        return "sparkles"
    }
}
// MARK: - Time-of-Day Ambience

/// Computes a color temperature shift based on the hour of day. Morning
/// light is warm and golden; evening shifts cooler. Applied to the home
/// glow so the app feels subtly alive — different each time you open it.
enum TimeAmbience {
    struct Tint {
        let hueShift: Double          // added to hue (0-1 range)
        let saturationShift: Double
        let brightnessShift: Double
        let opacityMultiplier: Double // glow opacity scale
    }

    static func current(at date: Date = .now) -> Tint {
        let hour = Calendar.current.component(.hour, from: date)
        switch hour {
        case 5..<10:  return Tint(hueShift: 0.03, saturationShift: 0.05,
                                  brightnessShift: 0.08, opacityMultiplier: 1.1)
        case 10..<16: return Tint(hueShift: 0, saturationShift: 0,
                                  brightnessShift: 0, opacityMultiplier: 1.0)
        case 16..<20: return Tint(hueShift: -0.02, saturationShift: 0.05,
                                  brightnessShift: -0.03, opacityMultiplier: 0.95)
        default:      return Tint(hueShift: -0.04, saturationShift: 0.08,
                                  brightnessShift: -0.06, opacityMultiplier: 0.88)
        }
    }

    /// Applies the ambient tint to a color via HSB transform.
    static func apply(_ tint: Tint, to color: Color) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(
            hue: fmod(Double(h) + tint.hueShift + 1.0, 1.0),
            saturation: min(max(Double(s) + tint.saturationShift, 0), 1),
            brightness: min(max(Double(b) + tint.brightnessShift, 0), 1)
        )
    }
}

// MARK: - Spending Velocity

/// Computes a drift speed multiplier based on today's spending intensity.
/// Heavy spending → faster glow drift (more energetic). Quiet day →
/// slower drift (calmer). The home glow literally breathes with your habits.
enum SpendingVelocity {
    /// Returns a multiplier for drift animation durations.
    /// - 1.0 = normal pace
    /// - <1.0 = faster (heavy spending day, 2x+ daily average)
    /// - >1.0 = slower (quiet day, near zero spending)
    static func driftMultiplier(todayTotal: Double, monthAvgPerDay: Double) -> Double {
        guard monthAvgPerDay > 0 else { return 1.0 }
        let ratio = todayTotal / monthAvgPerDay
        if ratio >= 2.0 { return 0.6 }
        if ratio <= 0.1 { return 1.4 }
        // Linear: ratio 0.1→2.0 maps to 1.4→0.6
        return 1.4 - (ratio - 0.1) * (0.8 / 1.9)
    }
}

