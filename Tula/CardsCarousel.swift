import SwiftUI

/// Horizontal page-snapping carousel of account cards.
///
/// **Why horizontal:** vertical stacking with drag-to-reorder always
/// fought the parent ScrollView (both wanted the vertical axis). Sliding
/// the browse axis to horizontal makes scroll and swipe **orthogonal** —
/// they can never compete, no matter how aggressive either gesture is.
///
/// **How it works:**
/// - Each card occupies ~85% of the visible width, neighbors peek on the
///   edges signaling "more to swipe through."
/// - `scrollTargetBehavior(.viewAligned)` snaps each card to center
///   when the user releases.
/// - `scrollPosition(id:)` exposes the centered card as a binding so the
///   parent can drive related UI (the active-card transactions section).
/// - `scrollTransition` softly dims/scales off-center cards so the
///   focused one reads as the hero.
///
/// **Gestures:**
/// - Horizontal swipe → switch focused card (native, no custom code).
/// - Tap any card → opens detail.
/// - No drag-to-reorder, no expanded mode, no thresholds, no state.
struct CardsCarousel: View {
    let accounts: [Account]
    let namespace: Namespace.ID
    let onTap: (Account) -> Void
    /// Long-press context menu actions. Default no-ops keep older
    /// CardsCarousel call sites compiling without forcing them to
    /// supply the new handlers immediately.
    var onEdit: (Account) -> Void = { _ in }
    var onArchive: (Account) -> Void = { _ in }
    /// The currently centered card. Updated by the system as the user
    /// swipes; can also be set programmatically to scroll to a card.
    @Binding var activeID: UUID?

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motionStarted = false

    /// Dynamic Type multiplier for the card. Relative to `.title` so the
    /// card grows with the hero amount it carries; capped so an AX5 card
    /// still fits the viewport (width is additionally clamped below).
    @ScaledMetric(relativeTo: .title) private var typeScale: CGFloat = 1

    /// Card height scales up on iPad for proportional fit and with the
    /// user's text size.
    private var cardHeight: CGFloat {
        (sizeClass == .regular ? 260 : 200) * min(typeScale, 1.6)
    }
    /// Real-world card aspect (85.6mm × 54mm ≈ 1.586).
    private let cardAspect: CGFloat = 1.586
    /// Minimum margin on each side, so a neighbour card always peeks.
    private var minEdgeInset: CGFloat { sizeClass == .regular ? 60 : 28 }
    /// Measured width of the carousel, for sizing and centring the cards.
    @State private var containerWidth: CGFloat = 0

    /// ISO-proportioned width, capped so the card plus minimum margins
    /// fits the screen.
    private var cardWidth: CGFloat {
        let ideal = cardHeight * cardAspect
        guard containerWidth > 0 else { return ideal }
        return max(160, min(ideal, containerWidth - minEdgeInset * 2))
    }

    /// Side margin that puts a snapped card exactly in the centre.
    private var edgeInset: CGFloat {
        guard containerWidth > 0 else { return minEdgeInset }
        return max(minEdgeInset, (containerWidth - cardWidth) / 2)
    }
    /// Spacing between adjacent cards in the HStack.
    private let interCardSpacing: CGFloat = 14

    var body: some View {
        // Captured as a value: `scrollTransition` closures are Sendable and
        // may not read main-actor view state directly.
        let reduceMotion = self.reduceMotion
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: interCardSpacing) {
                ForEach(accounts, id: \.id) { account in
                    AccountCardView(account: account)
                        // ISO width (85.6 × 54 mm) unless the screen is too
                        // narrow; margins below centre it exactly.
                        .frame(width: cardWidth, height: cardHeight)
                        .matchedTransitionSource(id: account.id, in: namespace)
                        // Off-center cards dim & scale down slightly. As
                        // the user swipes, .interactive lets this happen
                        // continuously rather than only at snap points.
                        .scrollTransition(.interactive) { content, phase in
                            content
                                .scaleEffect(reduceMotion ? 1.0 : (phase.isIdentity ? 1.0 : 0.92))
                                .opacity(phase.isIdentity ? 1.0 : 0.55)
                        }
                        .onTapGesture {
                            Haptics.tap()
                            onTap(account)
                        }
                        // Long-press → standard iOS context menu with
                        // Edit and Archive. Matches the gesture pattern
                        // of Photos / Mail thumbnails — primary tap
                        // navigates, long-press surfaces secondary
                        // actions without cluttering the visible UI.
                        .contextMenu {
                            Button {
                                Haptics.tap()
                                onEdit(account)
                            } label: {
                                Label("Edit Account", systemImage: "pencil")
                            }

                            Button(role: .destructive) {
                                Haptics.warning()
                                onArchive(account)
                            } label: {
                                Label("Archive", systemImage: "archivebox")
                            }
                        }
                        .id(account.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $activeID, anchor: .center)
        .contentMargins(.horizontal, edgeInset, for: .scrollContent)
        // Let card drop shadows render outside the carousel's vertical
        // bounds — otherwise the bottom shadow gets clipped at the frame
        // edge, which reads as a hard line instead of soft depth.
        .scrollClipDisabled()
        .frame(height: cardHeight)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        // Reserve extra space below for the shadow to "land" without
        // colliding with the page indicator that follows.
        .padding(.bottom, 18)
        .accessibilityHint("Swipe left or right to see other accounts")
        // Drives the cards' tilt and sheen; sensors run only while the
        // carousel is on screen.
        .onAppear {
            guard !reduceMotion, !motionStarted else { return }
            MotionManager.shared.start()
            motionStarted = true
        }
        .onDisappear {
            // Balanced against our own start(), even if Reduce Motion was
            // toggled while the carousel was visible.
            guard motionStarted else { return }
            MotionManager.shared.stop()
            motionStarted = false
        }
    }
}


// MARK: - Real-World Card View

/// Designed to read as a physical payment card, ISO proportions
/// (85.6 × 54 mm), laid out the way real cards are printed:
///
///     ┌──────────────────────────────────┐
///     │ HDFC Regalia              )))    │  issuer · contactless
///     │ CREDIT                           │
///     │ ▣ chip                           │  EMV chip (credit cards)
///     │                                  │
///     │ ₹12,340                          │  amount owed / balance
///     │ OUTSTANDING · ₹1L LIMIT          │
///     │ •••• 4321                 ◔ 42%  │  last 4 · utilisation ring
///     └──────────────────────────────────┘
///
/// Surface, bottom up: the account colour (deepened by `cardified()`),
/// corner shading, a top-left light source, a specular sheen that sweeps
/// across with device tilt, and a bevelled rim light. The whole card also
/// tilts a few degrees with the phone, as Apple Wallet does. Motion
/// effects are off with Reduce Motion.
struct AccountCardView: View {
    let account: Account
    @PrimaryCurrency private var currencyCode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let cornerRadius: CGFloat = 20

    /// The card's surface color, deepened via `cardified()` so user-picked
    /// brights become refined card tones. Bright blue → deep navy, bright
    /// yellow → ochre, etc. Matches the language of real premium cards.
    private var color: Color { Color(hex: account.colorHex).cardified() }

    private var isCredit: Bool { account.kind == .creditCard }

    private var accountTypeLabel: String {
        switch account.kind {
        case .creditCard: return "Credit"
        case .bank:       return "Bank"
        case .cash:       return "Cash"
        case .wallet:     return "Wallet"
        }
    }

    /// For bank accounts the card surfaces this month's spend instead of the
    /// all-time net flow — that's the number users actually care about when
    /// glancing at a bank card. Other account types keep their existing
    /// display semantics (outstanding, on hand, balance, etc.).
    private var monthSpend: Double {
        let cal = Calendar.current
        guard let monthStart = cal.dateInterval(of: .month, for: .now)?.start else { return 0 }
        let expenseTotal = account.expenses
            .filter { $0.date >= monthStart }
            .reduce(0) { $0 + $1.amount }
        let outgoing = account.outgoingTransfers
            .filter { $0.date >= monthStart }
            .reduce(0) { $0 + $1.amount }
        return expenseTotal + outgoing
    }

    private var cardAmount: Double {
        account.kind == .bank ? monthSpend : account.displayAmount
    }

    private var cardLabel: String {
        account.kind == .bank ? "Spent this month" : account.displayLabel
    }

    private var limit: Double? {
        guard isCredit, let limit = account.creditLimit, limit > 0 else { return nil }
        return limit
    }

    /// Used / limit for credit cards, 0…1. Nil without a limit.
    private var utilization: Double? {
        guard let limit else { return nil }
        return min(1, max(0, account.derivedBalance / limit))
    }

    private var last4: String? {
        guard let digits = account.last4Digits?.trimmingCharacters(in: .whitespaces),
              !digits.isEmpty else { return nil }
        return digits
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            cardSurface
            // Tula's own card mark: an embossed, holographic "तुला" that
            // catches the light as the phone tilts.
            TulaHoloMark(animated: !reduceMotion)
            cardContent
        }
        .clipShape(shape)
        // Bevelled rim: brighter along the top-left edge (facing the
        // light), fading out toward the bottom-right.
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.35), .white.opacity(0.06), .black.opacity(0.18)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
        }
        .modifier(CardMotionTilt(enabled: !reduceMotion))
        // Coloured bloom for atmosphere, plus a tight contact shadow for
        // the sense of a physical object resting above the page.
        .shadow(color: color.opacity(0.30), radius: 18, x: 0, y: 12)
        .shadow(color: .black.opacity(0.25), radius: 4, x: 0, y: 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(account.name), \(accountTypeLabel)")
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Double tap to view account details")
    }

    private var accessibilityValue: String {
        var parts = ["\(cardLabel): \(Currency.format(cardAmount, code: currencyCode))"]
        if let limit, let utilization {
            parts.append("\(Int((utilization * 100).rounded())) percent of \(Currency.format(limit, code: currencyCode)) limit used")
        }
        if let digits = account.last4Digits, !digits.isEmpty {
            parts.append("ending in \(digits)")
        }
        return parts.joined(separator: ", ")
    }

    // MARK: - Surface

    private var cardSurface: some View {
        ZStack {
            color

            // Corner shading for dimension; the cardified base is already
            // deep, so this stays mild.
            LinearGradient(
                colors: [.clear, Color.black.opacity(0.22)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Top-left light source.
            RadialGradient(
                colors: [.white.opacity(0.24), .clear],
                center: UnitPoint(x: 0.12, y: 0.05),
                startRadius: 0,
                endRadius: 280
            )

        }
        // Specular sheen that sweeps across with the phone's tilt. No
        // printed wave pattern underneath: the band passing over curved
        // line-work is what read as cloth folds.
        .overlay { CardSheen(animated: !reduceMotion) }
        .accessibilityHidden(true)
    }

    // MARK: - Content

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            topRow
            if isCredit {
                EMVChip()
                    .padding(.top, Spacing.sm)
            }
            Spacer(minLength: Spacing.xs)
            amountBlock
            bottomRow
                .padding(.top, Spacing.sm)
        }
        .padding(.top, Spacing.md + 2)
        .padding(.horizontal, Spacing.lg + 2)
        .padding(.bottom, Spacing.md + 2)
        .foregroundStyle(.white)
    }

    private var topRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                Text(account.name)
                    .font(.headline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                // 0.85 alpha clears 4.5:1 on the deepest cardified tones.
                Text(accountTypeLabel)
                    .textCase(.uppercase)
                    .font(.caption2.weight(.bold))
                    .tracking(1.5)
                    .foregroundStyle(.white.opacity(0.85))
            }
            Spacer(minLength: Spacing.sm)
            Image(systemName: isCredit ? "wave.3.right" : account.iconKey)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
        }
    }

    private var amountBlock: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(Currency.format(cardAmount, code: currencyCode))
                .font(.system(.title, design: .rounded, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                .contentTransition(.numericText(value: cardAmount))
                .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: cardAmount)

            Group {
                if let limit {
                    Text("\(cardLabel) · \(Currency.compact(limit, code: currencyCode)) limit")
                } else {
                    Text(cardLabel)
                }
            }
            .textCase(.uppercase)
            .font(.caption2.weight(.bold))
            .tracking(1.2)
            .foregroundStyle(.white.opacity(0.85))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }

    private var bottomRow: some View {
        HStack(alignment: .center) {
            if let last4 {
                // Masked number as printed on cards: small, tight bullets
                // set slightly lower and lighter than the digits.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("••••")
                        .font(.caption.weight(.bold))
                        .tracking(0.5)
                        .foregroundStyle(.white.opacity(0.7))
                    Text(last4)
                        .font(.system(.callout, design: .monospaced, weight: .semibold))
                        .tracking(1)
                        .foregroundStyle(.white.opacity(0.92))
                }
                .shadow(color: .black.opacity(0.25), radius: 0.5, y: 0.5)
            }
            Spacer(minLength: 0)
            if let utilization {
                UtilizationRing(fraction: utilization)
            }
        }
    }
}

// MARK: - Card parts

/// Small ring + percentage for credit utilisation. Turns amber past 50%
/// and red past 70% — the bands lenders and credit scores care about.
private struct UtilizationRing: View {
    let fraction: Double
    @ScaledMetric(relativeTo: .caption2) private var side: CGFloat = 18

    private var tint: Color {
        switch fraction {
        case 0.7...: return Color(red: 1.0, green: 0.42, blue: 0.40)
        case 0.5...: return Color(red: 1.0, green: 0.78, blue: 0.35)
        default:     return .white
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            ZStack {
                Circle().stroke(.white.opacity(0.25), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: max(fraction, 0.02))
                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: side, height: side)
            Text("\(Int((fraction * 100).rounded()))%")
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.18), in: Capsule())
    }
}

/// EMV contact chip: a gold plate with the classic six-pad layout drawn
/// as engraved lines, and a soft inner highlight so it reads as metal.
private struct EMVChip: View {
    @ScaledMetric(relativeTo: .headline) private var width: CGFloat = 38

    var body: some View {
        let height = width * 0.76
        let plate = RoundedRectangle(cornerRadius: width * 0.16, style: .continuous)
        plate
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.98, green: 0.88, blue: 0.58),
                        Color(red: 0.86, green: 0.70, blue: 0.36),
                        Color(red: 0.72, green: 0.56, blue: 0.26),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                // Contact pad engraving.
                Canvas { ctx, size in
                    let w = size.width, h = size.height
                    var p = Path()
                    // Two horizontal splits across the outer columns.
                    for y in [h / 3, 2 * h / 3] {
                        p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w * 0.34, y: y))
                        p.move(to: CGPoint(x: w * 0.66, y: y)); p.addLine(to: CGPoint(x: w, y: y))
                    }
                    // Centre pad outline.
                    p.addRoundedRect(
                        in: CGRect(x: w * 0.34, y: h * 0.18, width: w * 0.32, height: h * 0.64),
                        cornerSize: CGSize(width: 2, height: 2)
                    )
                    // Vertical splits.
                    p.move(to: CGPoint(x: w * 0.34, y: 0)); p.addLine(to: CGPoint(x: w * 0.34, y: h * 0.18))
                    p.move(to: CGPoint(x: w * 0.34, y: h * 0.82)); p.addLine(to: CGPoint(x: w * 0.34, y: h))
                    p.move(to: CGPoint(x: w * 0.66, y: 0)); p.addLine(to: CGPoint(x: w * 0.66, y: h * 0.18))
                    p.move(to: CGPoint(x: w * 0.66, y: h * 0.82)); p.addLine(to: CGPoint(x: w * 0.66, y: h))
                    ctx.stroke(p, with: .color(Color(red: 0.45, green: 0.33, blue: 0.12).opacity(0.55)), lineWidth: 0.8)
                }
                .clipShape(plate)
            }
            .overlay {
                plate.strokeBorder(.white.opacity(0.45), lineWidth: 0.5)
            }
            .frame(width: width, height: height)
            .shadow(color: .black.opacity(0.30), radius: 1.5, y: 1)
            .accessibilityHidden(true)
    }
}

/// Tula's signature card element: the "तुला" mark (a balance scale, the
/// app's name) embossed into the card face with a hologram foil inside it
/// — the Tula equivalent of the security hologram on a real card.
///
/// - **Emboss.** Only edges are drawn: a lit copy and a shadow copy of the
///   glyph a point apart, with the glyph itself punched out of them, so
///   just a thin bright rim and a thin dark rim remain —
///   the letters look pressed into the material, not printed on it. The
///   rims swap sides as the light swings with the tilt.
/// - **Foil.** Narrow repeating rainbow bands inside the letters — a
///   diffraction pattern. A hint at rest; as the phone tilts the bands
///   slide through the letters, swing direction and brighten (capped so
///   the material still shows through), as holograms do off-axis.
///
/// Sits in the card's open upper-right area, fully on the card, beneath
/// the text.
private struct TulaHoloMark: View {
    let animated: Bool
    private var motion: MotionManager { MotionManager.shared }

    /// Saturated spectrum repeated many times across the (long) gradient,
    /// so the foil shows several narrow bands instead of one wash.
    private static let diffractionStops: [Gradient.Stop] = {
        let spectrum: [Color] = [
            Color(red: 1.00, green: 0.30, blue: 0.45),
            Color(red: 1.00, green: 0.70, blue: 0.20),
            Color(red: 0.55, green: 1.00, blue: 0.35),
            Color(red: 0.20, green: 0.85, blue: 1.00),
            Color(red: 0.55, green: 0.40, blue: 1.00),
        ]
        // ~1.5 spectrum cycles across the glyph width (span is 8×).
        let cycles = 12
        let count = spectrum.count * cycles
        return (0...count).map { i in
            Gradient.Stop(
                color: spectrum[i % spectrum.count],
                location: Double(i) / Double(count)
            )
        }
    }()

    var body: some View {
        let roll = animated ? max(-1, min(1, motion.rollDelta * 8)) : 0
        let pitch = animated ? max(-1, min(1, motion.pitchDelta * 8)) : 0
        // How far from rest, 0…1 — drives the foil's flash.
        let angle = min(1, sqrt(roll * roll + pitch * pitch))
        // Light direction: top-left at rest, swinging with the tilt.
        // Normalised so the rims keep the same 1pt width at any tilt.
        let rawX = -0.7 + roll * 1.6, rawY = -0.7 + pitch * 1.6
        let len = max(0.001, sqrt(rawX * rawX + rawY * rawY))
        let lx = rawX / len, ly = rawY / len

        GeometryReader { geo in
            let glyph = Text("तुला")
                .font(.system(size: geo.size.height * 0.36, weight: .bold))

            // Diffraction foil: the rainbow repeats in narrow bands, and
            // tilting slides the bands through the letters (phase) and
            // swings their direction — the way a real hologram shifts.
            let phase = roll * 0.9 + pitch * 0.5
            let bandAngle = Angle.degrees(-35 + roll * 40)
            let dx = cos(bandAngle.radians), dy = sin(bandAngle.radians)
            // The gradient spans 8× the glyph so sliding it never runs
            // past an end (which would clamp to one flat colour).
            let foil = LinearGradient(
                stops: Self.diffractionStops,
                startPoint: UnitPoint(x: 0.5 - dx * 4 + phase, y: 0.5 - dy * 4),
                endPoint: UnitPoint(x: 0.5 + dx * 4 + phase, y: 0.5 + dy * 4)
            )

            ZStack {
                foil
                    .mask(glyph)
                    // Faint even at rest so the mark has a hint of foil;
                    // never above ~30% so the material shows through.
                    // Overlay tints the card's own colour rather than
                    // painting over it, so the material shows through.
                    .opacity(0.12 + angle * 0.5)
                    .blendMode(.overlay)

                // Rims on top of the foil, so the letters stay pressed-in.
                // The letter shape is punched out of the two offset
                // copies, so the real card surface shows through.
                ZStack {
                    glyph.foregroundStyle(.white.opacity(0.24))
                        .offset(x: lx, y: ly)
                    glyph.foregroundStyle(.black.opacity(0.32))
                        .offset(x: -lx, y: -ly)
                    glyph.blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .fixedSize()
            .position(x: geo.size.width * 0.70, y: geo.size.height * 0.36)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Diagonal specular band. With motion on, it slides across the card as
/// the phone rolls, like light catching laminate. Reads motion itself so
/// only this layer updates at 30 Hz, not the card's content.
private struct CardSheen: View {
    let animated: Bool
    private var motion: MotionManager { MotionManager.shared }

    var body: some View {
        // A ±0.15 roll change sweeps the band most of the way across.
        let shift = animated ? max(-0.45, min(0.45, motion.rollDelta * 3)) : 0
        LinearGradient(
            stops: [
                .init(color: .clear, location: max(0, 0.30 + shift)),
                .init(color: .white.opacity(0.16), location: min(1, max(0, 0.48 + shift))),
                .init(color: .white.opacity(0.04), location: min(1, max(0, 0.56 + shift))),
                .init(color: .clear, location: min(1, 0.72 + shift)),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}

/// A few degrees of 3D tilt following the phone's roll and pitch, as in
/// Apple Wallet. Reads motion in its own modifier so only the transform
/// updates at 30 Hz, not the card's content.
private struct CardMotionTilt: ViewModifier {
    let enabled: Bool
    private var motion: MotionManager { MotionManager.shared }

    func body(content: Content) -> some View {
        // Deltas from the current grip, so the card is flat at rest at any
        // reading angle and only tilts as the phone moves.
        let roll = enabled ? max(-6, min(6, motion.rollDelta * 40)) : 0
        let pitch = enabled ? max(-5, min(5, motion.pitchDelta * 30)) : 0
        content
            .rotation3DEffect(.degrees(roll), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(-pitch), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
    }
}
