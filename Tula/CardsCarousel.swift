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
/// - Horizontal swipe → next card, one at a time (native). `CardPageDots` runs through many.
/// - Tap any card → opens detail.
/// - No drag-to-reorder, no expanded mode, no thresholds, no state.
struct CardsCarousel: View {
    let accounts: [Account]
    let namespace: Namespace.ID
    /// True while a card is zooming to or from its detail: tilt and sheen hold still, so the zoom starts and
    /// ends on a flat, settled card.
    var transitioning: Bool = false
    let onTap: (Account) -> Void
    /// Long-press context menu actions. Default no-ops keep older
    /// CardsCarousel call sites compiling without forcing them to
    /// supply the new handlers immediately.
    var onEdit: (Account) -> Void = { _ in }
    var onArchive: (Account) -> Void = { _ in }
    /// Called with the centred card's ID each time the carousel comes to
    /// rest.
    var onSettle: (UUID?) -> Void = { _ in }
    /// Whether the cards are moving.
    var onMoving: (Bool) -> Void = { _ in }
    /// Opens the update-balance sheet, from the long-press menu or a credit card's "Add amount due".
    var onUpdateBalance: (Account) -> Void = { _ in }
    var onPaid: (Account) -> Void = { _ in }
    /// The currently centered card. Updated by the system as the user
    /// swipes; can also be set programmatically to scroll to a card.
    @Binding var activeID: UUID?
    /// Balances from the Accounts snapshot; a missing entry falls back to
    /// the model's own (slower) computation.
    var balances: [UUID: Double] = [:]
    /// This month's spend per account: the big number on each card.
    var monthSpent: [UUID: Double] = [:]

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
                        balance: balances[account.id],
                        monthSpent: monthSpent[account.id] ?? 0,
                        onUpdateBalance: { onUpdateBalance(account) },
                        onPaid: { onPaid(account) },
                        transitionID: account.id,
                        transitionNamespace: namespace,
                        frozen: transitioning
                    )
                        // ISO width (85.6 × 54 mm) unless the screen is too
                        // narrow; margins below centre it exactly.
                        .frame(width: cardWidth, height: cardHeight)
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

                            Button {
                                Haptics.tap()
                                onUpdateBalance(account)
                            } label: {
                                Label("Update Balance", systemImage: "slider.horizontal.3")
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
        // One card per swipe, however hard. The page dots are the fast way through.
        .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
        .scrollPosition(id: $activeID, anchor: .center)
        .onScrollPhaseChange { _, newPhase in
            // Hold the tilt still mid-swipe: 30 Hz tilt redraws on every card compete with the scroll.
            MotionManager.shared.isPaused = newPhase != .idle
            onMoving(newPhase != .idle)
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
            MotionManager.shared.isPaused = false
            MotionManager.shared.stop()
            motionStarted = false
        }
    }
}


// MARK: - Page dots

/// Page dots that also move the cards, as on the iOS home screen: slide along them to run through
/// the accounts, or tap either side to step by one.
struct CardPageDots: View {
    let ids: [UUID]
    @Binding var activeID: UUID?
    /// While the cards move, the dots show their track: a hint that they can be slid too.
    var cardsAreMoving = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isSliding = false
    @State private var showsTrack = false
    /// Where the slide began. Each step counts from here, not from wherever the cards have got to.
    @State private var slideStart: Int?
    @State private var width: CGFloat = 0

    /// Finger travel for one card.
    private static let step: CGFloat = 14

    private var index: Int { ids.firstIndex { $0 == activeID } ?? 0 }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ids, id: \.self) { id in
                let isActive = id == activeID
                Capsule()
                    .fill(isActive ? Color.tulaBrandFallback : Color.secondary.opacity(0.28))
                    .frame(width: isActive ? 22 : 6, height: 6)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: activeID)
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        .background(Color(uiColor: .tertiarySystemFill).opacity(isSliding || showsTrack ? 1 : 0), in: Capsule())
        .scaleEffect(isSliding && !reduceMotion ? 1.12 : 1)
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: isSliding)
        .animation(.easeInOut(duration: 0.25), value: showsTrack)
        .task(id: cardsAreMoving) {
            if cardsAreMoving {
                showsTrack = ids.count > 1
            } else if showsTrack {
                // Stays long enough to reach for.
                try? await Task.sleep(for: .seconds(1.2))
                if !Task.isCancelled { showsTrack = false }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(Rectangle().inset(by: -14))
        .gesture(slide)
        .simultaneousGesture(
            SpatialTapGesture().onEnded { tap in
                show(index + (tap.location.x < width / 2 ? -1 : 1))
            }
        )
        .onChange(of: isSliding) { _, sliding in
            // Also covers a slide the system cancelled, which never reaches `onEnded`.
            if !sliding { slideStart = nil }
        }
        .accessibilityElement()
        .accessibilityLabel("Accounts")
        .accessibilityValue("\(index + 1) of \(ids.count)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: show(index + 1)
            case .decrement: show(index - 1)
            @unknown default: break
            }
        }
    }

    private var slide: some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($isSliding) { _, state, _ in state = true }
            .onChanged { drag in
                let start = slideStart ?? index
                slideStart = start
                show(start + Int((drag.translation.width / Self.step).rounded()))
            }
    }

    private func show(_ target: Int) {
        guard !ids.isEmpty else { return }
        let id = ids[min(max(target, 0), ids.count - 1)]
        guard id != activeID else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { activeID = id }
    }
}

// MARK: - Real-World Card View

/// Designed to read as a physical payment card, ISO proportions
/// (85.6 × 54 mm):
///
///     ┌──────────────────────────────────┐
///     │ HDFC Regalia              )))    │  issuer · contactless
///     │ CREDIT                    mark   │  type · watermark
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
    var monthSpent: Double = 0
    var onUpdateBalance: () -> Void = {}
    var onPaid: () -> Void = {}
    /// Where the zoom to the account's detail starts and ends; nil for a card that doesn't open one.
    var transitionID: UUID? = nil
    var transitionNamespace: Namespace.ID? = nil
    /// Holds tilt and sheen still while the zoom runs.
    var frozen: Bool = false
    @PrimaryCurrency private var currencyCode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motionEnabled: Bool { isActive && !reduceMotion && !frozen }

    nonisolated static let cornerRadius: CGFloat = 20
    private var cornerRadius: CGFloat { Self.cornerRadius }

    /// The card's surface color, deepened via `cardified()` so user-picked
    /// brights become refined card tones. Bright blue → deep navy, bright
    /// yellow → ochre, etc. Matches the language of real premium cards.
    private var color: Color { Color(hex: account.colorHex).cardified() }

    private var isCredit: Bool { account.kind == .creditCard }

    private var accountTypeLabel: String {
        if account.isPayLater { return account.type.title }
        switch account.kind {
        case .creditCard: return "Credit"
        case .bank:       return "Bank"
        case .cash:       return "Cash"
        case .wallet:     return "Wallet"
        }
    }

    /// Every card leads with this month's spend, so the big figure means the same thing on each.
    /// What the account holds or owes sits beside it, smaller.
    private var cardLabel: String { "Spent in \(Date.now.formatted(.dateTime.month(.wide)))" }

    private var standing: AccountStanding? { account.standing(balance: balance ?? account.derivedBalance) }

    private var owesMoney: Bool { standing?.kind == .leftToPay && (standing?.amount ?? 0) > 0 }

    private var limit: Double? {
        guard isCredit, let limit = account.creditLimit, limit > 0 else { return nil }
        return limit
    }

    /// Used / limit for credit cards, 0…1. Nil without a limit, or while what's owed isn't known.
    private var utilization: Double? {
        guard let limit, let standing else { return nil }
        return standing.kind == .leftToPay ? min(1, standing.amount / limit) : 0
    }

    private var last4: String? {
        guard let digits = account.last4Digits?.trimmingCharacters(in: .whitespaces),
              !digits.isEmpty else { return nil }
        return digits
    }

    var body: some View {
        // A row redraws from its model's deletion before the list drops it; never read a deleted model.
        if account.isGone {
            EmptyView()
        } else {
            liveBody
        }
    }

    @ViewBuilder private var liveBody: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            cardSurface
            TulaWatermark()
            cardContent
        }
        .clipShape(shape)
        // The zoom's source is the clipped face alone, before rim, shadows and tilt: those drawn into the snapshot
        // are what made the zoom back soft. Backed in the card colour (a clear backing renders black).
        .modifier(CardTransitionSource(id: transitionID, namespace: transitionNamespace, color: color))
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
        // Coloured bloom for atmosphere, plus a tight contact shadow for
        // the sense of a physical object resting above the page.
        .shadow(color: color.opacity(0.30), radius: 18, x: 0, y: 12)
        .shadow(color: .black.opacity(0.25), radius: 4, x: 0, y: 2)
        // Face, rim and shadows lean together, so nothing behind the card shows when it tilts.
        .modifier(CardMotionTilt(enabled: motionEnabled))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(account.name), \(accountTypeLabel)")
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Double tap to view account details")
        .accessibilityActions {
            if owesMoney { Button("I paid", action: onPaid) }
            Button("Update balance", action: onUpdateBalance)
        }
    }

    private var accessibilityValue: String {
        var parts = ["\(cardLabel): \(Currency.whole(monthSpent, code: currencyCode))"]
        if let standing { parts.append(standing.sentence(code: currencyCode)) }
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
            Image(systemName: account.type == .creditCard ? "wave.3.right" : account.iconKey)
                .font(.tula(.title3, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
        }
    }

    /// The month's spend, with what the account holds or owes at the right edge, smaller. The month
    /// steps down when the pair doesn't fit; the smaller figure stays put.
    private var amountBlock: some View {
        ViewThatFits(in: .horizontal) {
            figures(.title)
            figures(.title2)
            figures(.title3)
        }
    }

    private func figures(_ style: Font.TextStyle) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            figure(Currency.whole(monthSpent, code: currencyCode), value: monthSpent, label: cardLabel,
                   font: .tulaSystem(style, design: .rounded, weight: .bold))
            if let standing {
                Spacer(minLength: Spacing.lg)
                figure(standing.amountText(code: currencyCode), value: standing.amount, label: standing.label,
                       font: .tulaSystem(.subheadline, design: .rounded, weight: .semibold), alignment: .trailing)
            }
        }
    }

    private func figure(_ text: String, value: Double, label: String, font: Font,
                        alignment: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(text)
                .font(font)
                .lineLimit(1)
                .fixedSize()
                .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                .contentTransition(.numericText(value: value))
                .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: value)

            Text(label)
                .textCase(.uppercase)
                .font(.tula(.caption2, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var bottomRow: some View {
        // The limit gives way first when the row is tight (large text, long numbers).
        ViewThatFits(in: .horizontal) {
            bottomRow(showsLimit: true)
            bottomRow(showsLimit: false)
        }
    }

    private func bottomRow(showsLimit: Bool) -> some View {
        HStack(alignment: .center, spacing: Spacing.md) {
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
            if showsLimit, let utilization {
                HStack(spacing: 6) {
                    UtilizationRing(fraction: utilization)
                    Text("\(Int((utilization * 100).rounded()))% used")
                        .font(.tula(.caption, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize()
                }
            }
            Spacer(minLength: 0)
            if owesMoney {
                pill("I Paid", action: onPaid)
            } else if isCredit, standing == nil {
                pill("Add amount due", showsChevron: true, action: onUpdateBalance)
            }
        }
    }

    private func pill(_ title: String, showsChevron: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.tula(.caption2, weight: .bold))
                }
            }
            .font(.tula(.caption, weight: .bold))
            .foregroundStyle(.white)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.white.opacity(0.18), in: Capsule())
            .contentShape(Capsule().inset(by: -8))
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true) // offered as one of the card's own actions
    }
}
// MARK: - Card parts

/// Credit utilisation ring beside the amount owed. Turns amber past 50%
/// and red past 70% — the bands lenders and credit scores care about.
private struct UtilizationRing: View {
    let fraction: Double
    @ScaledMetric(relativeTo: .caption2) private var side: CGFloat = 16

    private var tint: Color {
        switch fraction {
        case 0.7...: return Color(red: 1.0, green: 0.42, blue: 0.40)
        case 0.5...: return Color(red: 1.0, green: 0.78, blue: 0.35)
        default:     return .white
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(fraction, 0.02))
                .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// Tula's mark as a faint, static watermark in the card's open right-hand
/// area. Decorative, so it stays out of the way of the figures.
private struct TulaWatermark: View {
    var body: some View {
        TulaMark(style: .mono(.white.opacity(0.10)))
            .frame(height: 30)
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
            .animation(.linear(duration: MotionManager.sampleInterval), value: motion.rollDelta)
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
        }
    }
}

/// A few degrees of 3D tilt following the phone's roll and pitch, as in
/// Apple Wallet. Reads motion in its own modifier so only the transform
/// updates at 30 Hz, not the card's content.
private struct CardTransitionSource: ViewModifier {
    let id: UUID?
    let namespace: Namespace.ID?
    let color: Color

    func body(content: Content) -> some View {
        if let id, let namespace {
            content.matchedTransitionSource(id: id, in: namespace) { source in
                source
                    .background(color)
                    .clipShape(RoundedRectangle(cornerRadius: AccountCardView.cornerRadius, style: .continuous))
            }
        } else {
            content
        }
    }
}

private struct CardMotionTilt: ViewModifier {
    let enabled: Bool
    private var motion: MotionManager { MotionManager.shared }

    func body(content: Content) -> some View {
        // Deltas from the current grip, so the card is flat at rest at any
        // reading angle and only tilts as the phone moves.
        let roll = enabled ? max(-6, min(6, motion.rollDelta * 40)) : 0
        let pitch = enabled ? max(-5, min(5, motion.pitchDelta * 30)) : 0
        // Motion arrives at 30 Hz; a linear ramp over one sample lets a 120 Hz
        // display draw the in-between frames instead of stepping. Scoped to the
        // transform so the card's content never animates with it.
        content
            .animation(enabled ? .linear(duration: MotionManager.sampleInterval) : .smooth(duration: 0.25)) {
                $0
                    .rotation3DEffect(.degrees(roll), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                    .rotation3DEffect(.degrees(-pitch), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            }
    }
}
