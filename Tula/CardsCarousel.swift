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
    /// Called with the centred card's ID each time the carousel comes to
    /// rest.
    var onSettle: (UUID?) -> Void = { _ in }
    /// The currently centered card. Updated by the system as the user
    /// swipes; can also be set programmatically to scroll to a card.
    @Binding var activeID: UUID?
    /// Balances from the Accounts snapshot; a missing entry falls back to
    /// the model's own (slower) computation.
    var balances: [UUID: Double] = [:]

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
                    AccountCardView(
                        account: account,
                        isActive: account.id == (activeID ?? accounts.first?.id),
                        balance: balances[account.id]
                    )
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
        .onScrollPhaseChange { _, newPhase in
            if newPhase == .idle { onSettle(activeID) }
        }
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
/// (85.6 × 54 mm):
///
///     ┌──────────────────────────────────┐
///     │ HDFC Regalia              )))    │  issuer · contactless
///     │ CREDIT                    तुला   │  type · watermark
///     │                                  │
///     │ ₹12,340                          │  balance / amount owed
///     │ OUTSTANDING                      │
///     │ •••• 4321          ◔ 42% of ₹1L  │  last 4 · utilisation
///     └──────────────────────────────────┘
///
/// Surface, bottom up: the account colour (deepened by `cardified()`),
/// corner shading and a bevelled rim light. At rest the face is matte.
/// Only the centred card (`isActive`) tilts with the phone, and a faint
/// highlight crosses it while it tilts, as on Apple Wallet; the rest stay
/// still so off-centre cards cost nothing per motion tick. Motion effects
/// are off with Reduce Motion.
struct AccountCardView: View {
    let account: Account
    var isActive: Bool = true
    var balance: Double? = nil
    @PrimaryCurrency private var currencyCode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motionEnabled: Bool { isActive && !reduceMotion }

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

    /// Every kind shows its balance (or amount owed) here, so the hero
    /// number means the same thing on each card. Month spend lives in the
    /// panel below the carousel.
    private var resolvedBalance: Double { balance ?? account.derivedBalance }
    private var cardAmount: Double { abs(resolvedBalance) }
    private var cardLabel: String { account.displayLabel(forBalance: resolvedBalance) }

    private var limit: Double? {
        guard isCredit, let limit = account.creditLimit, limit > 0 else { return nil }
        return limit
    }

    /// Used / limit for credit cards, 0…1. Nil without a limit.
    private var utilization: Double? {
        guard let limit else { return nil }
        return min(1, max(0, resolvedBalance / limit))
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
            TulaWatermark()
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
        .modifier(CardMotionTilt(enabled: motionEnabled))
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
        }
        // No painted highlight: a fixed glossy patch reads as cheap
        // plastic. Light shows only as a response to tilt.
        .overlay { CardSheen(animated: motionEnabled) }
        .accessibilityHidden(true)
    }

    // MARK: - Content

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            topRow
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
                    .font(.tula(.headline, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                // 0.85 alpha clears 4.5:1 on the deepest cardified tones.
                Text(accountTypeLabel)
                    .textCase(.uppercase)
                    .font(.tula(.caption2, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(.white.opacity(0.85))
            }
            Spacer(minLength: Spacing.sm)
            Image(systemName: isCredit ? "wave.3.right" : account.iconKey)
                .font(.tula(.title3, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
        }
    }

    private var amountBlock: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(Currency.format(cardAmount, code: currencyCode))
                .font(.tulaSystem(.title, design: .rounded, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                .contentTransition(.numericText(value: cardAmount))
                .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: cardAmount)

            Text(cardLabel)
                .textCase(.uppercase)
                .font(.tula(.caption2, weight: .bold))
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
                        .font(.tula(.caption, weight: .bold))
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
            if let utilization, let limit {
                UtilizationPill(
                    fraction: utilization,
                    limitText: Currency.compact(limit, code: currencyCode)
                )
            }
        }
    }
}

// MARK: - Card parts

/// Ring + "42% of ₹3L" for credit utilisation. Turns amber past 50%
/// and red past 70% — the bands lenders and credit scores care about.
private struct UtilizationPill: View {
    let fraction: Double
    let limitText: String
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
            Text("\(Int((fraction * 100).rounded()))% of \(limitText)")
                .font(.tula(.caption, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.18), in: Capsule())
    }
}

/// Tula's mark as a faint, static watermark in the card's open right-hand
/// area. Decorative, so it stays out of the way of the figures.
private struct TulaWatermark: View {
    var body: some View {
        Text("तुला")
            .font(.system(size: 40, weight: .bold))
            .foregroundStyle(.white.opacity(0.10))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .padding(.trailing, Spacing.lg)
            .offset(y: -14)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Diagonal highlight that exists only while the phone is tilting: it
/// fades in with the roll and slides across the card, then fades out as
/// the phone comes to rest. Reads motion itself so only this layer
/// updates at 30 Hz, not the card's content.
private struct CardSheen: View {
    let animated: Bool
    private var motion: MotionManager { MotionManager.shared }

    var body: some View {
        if animated {
            // A ±0.15 roll change sweeps the band most of the way across.
            let shift = max(-0.45, min(0.45, motion.rollDelta * 3))
            let strength = min(1, abs(motion.rollDelta) * 8)
            LinearGradient(
                stops: [
                    .init(color: .clear, location: max(0, 0.30 + shift)),
                    .init(color: .white.opacity(0.10), location: min(1, max(0, 0.48 + shift))),
                    .init(color: .white.opacity(0.03), location: min(1, max(0, 0.56 + shift))),
                    .init(color: .clear, location: min(1, 0.72 + shift)),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .opacity(Double(strength))
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
        }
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
            // Ease back to flat when the card leaves the centre.
            .animation(.smooth(duration: 0.25), value: enabled)
    }
}
