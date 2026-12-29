import SwiftUI
import SwiftData

/// First run, as designed on the "Tula onboarding redesign" canvas: three
/// intro scenes, five setup steps under one header (back, a 5-segment bar,
/// Skip), then "You're in balance". The step survives the app being closed.
/// Finishing sets `onboardingComplete`; opened again from Settings, it closes
/// itself instead.
struct OnboardingView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("primaryCurrencyCode") private var currencyCode: String = "INR"
    @AppStorage("onboardingComplete") private var onboardingComplete: Bool = false
    /// Where setup was left; -1 while the intro plays.
    @AppStorage("onboarding.step") private var savedStep: Int = -1
    @AppStorage("budgetAlertsEnabled") private var budgetAlertsEnabled: Bool = false
    @AppStorage("summaryEnabled") private var summaryEnabled: Bool = false
    @AppStorage("summaryHour") private var summaryHour: Int = 21
    @AppStorage("summaryMinute") private var summaryMinute: Int = 0
    /// The choice made on the alerts step. Bank alerts on iPhone run through a Shortcuts automation the user adds.
    @AppStorage("bankAlertsWanted") private var bankAlertsOn: Bool = true

    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var accounts: [Account]

    @State private var scene = 0
    @State private var step: Step = .money
    @State private var inIntro = true
    @State private var forward = true
    @State private var budget: Double = 0
    @State private var firstExpense: String?
    @State private var lockMode: AppLockMode = .off
    @State private var nudgesOn = true
    @State private var finishing = false
    @State private var isReplay = false

    enum Step: Int, CaseIterable {
        case money, firstSpend, budget, alerts, keepItYours

        /// Accounts are needed to log anything; everything else can wait.
        var skippable: Bool { self != .money }
    }

    var body: some View {
        ZStack {
            if finishing {
                OnboardingFinish(accounts: accounts, budget: budget, currencyCode: currencyCode,
                                 firstExpense: firstExpense, lockMode: lockMode, onOpen: complete)
                    .transition(.opacity)
            } else if inIntro {
                OnboardingIntro(scene: $scene, onStart: startSetup)
                    .transition(.opacity)
            } else {
                setup.transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : OBMotion.spring, value: inIntro)
        .animation(reduceMotion ? nil : OBMotion.spring, value: finishing)
        .interactiveDismissDisabled()
        .onAppear {
            isReplay = onboardingComplete
            if !isReplay, savedStep >= 0, let resumed = Step(rawValue: savedStep) {
                step = resumed
                inIntro = false
            }
        }
    }

    // MARK: Setup

    private var setup: some View {
        VStack(spacing: 0) {
            OnboardingSetupHeader(index: step.rawValue, count: Step.allCases.count,
                                  showsSkip: step.skippable, onBack: back, onSkip: advance)
            ZStack {
                stepView(step)
                    .id(step)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .offset(x: forward ? 60 : -60).combined(with: .opacity),
                        removal: .offset(x: forward ? -60 : 60).combined(with: .opacity).combined(with: .scale(scale: 0.98))))
            }
            .frame(maxHeight: .infinity)
        }
        .background(OB.ground.ignoresSafeArea())
    }

    @ViewBuilder
    private func stepView(_ step: Step) -> some View {
        switch step {
        case .money:
            MoneyStep(currencyCode: $currencyCode, onContinue: advance)
        case .firstSpend:
            FirstSpendStep(onSaved: { label in firstExpense = label; advance() }, onSkip: advance)
        case .budget:
            BudgetStep(amount: $budget, currencyCode: currencyCode, onContinue: advance)
        case .alerts:
            AlertsStep(currencyCode: currencyCode, bankAlertsOn: $bankAlertsOn, nudgesOn: $nudgesOn,
                       onTurnOn: turnOnNudges, onSkip: { bankAlertsOn = false; advance() })
        case .keepItYours:
            KeepItYoursStep(lockMode: $lockMode, onContinue: advance)
        }
    }

    // MARK: Navigation

    private func startSetup() {
        Haptics.tap()
        inIntro = false
        savedStep = step.rawValue
    }

    private func advance() {
        forward = true
        if let next = Step(rawValue: step.rawValue + 1) {
            withAnimation(reduceMotion ? nil : OBMotion.spring) { step = next }
            savedStep = next.rawValue
        } else {
            Haptics.success()
            finishing = true
        }
    }

    private func back() {
        Haptics.tap()
        forward = false
        if let previous = Step(rawValue: step.rawValue - 1) {
            withAnimation(reduceMotion ? nil : OBMotion.spring) { step = previous }
            savedStep = previous.rawValue
        } else {
            scene = OnboardingIntro.sceneCount - 1
            inIntro = true
            savedStep = -1
        }
    }

    /// Asks for notifications, then turns on what the switch covers: budget
    /// alerts and the daily recap.
    private func turnOnNudges() {
        guard nudgesOn else { return advance() }
        Task {
            let granted = await NotificationManager.requestAuthorization()
            if granted {
                budgetAlertsEnabled = true
                summaryEnabled = true
                NotificationManager.scheduleDailySummary(at: summaryHour, minute: summaryMinute, context: context)
                Haptics.success()
            }
            advance()
        }
    }

    private func complete() {
        if budget > 0 {
            context.insert(Budget(amount: budget, category: nil, period: .monthly))
            context.safeSave()
        }
        if lockMode != .off {
            PrivacySession.shared.setLockMode(lockMode)
            // Setting the PIN just now counts as entering it.
            if lockMode.usesPIN { PrivacySession.shared.didResetPIN() }
        }
        TulaLegal.recordAcceptance()
        savedStep = -1
        if isReplay {
            dismiss()
        } else {
            // First run: flipping the flag closes the cover; dismiss() would fight its binding.
            onboardingComplete = true
        }
    }
}

// MARK: - Look

/// The onboarding palette: warm paper, ink, one saffron accent; deepened for Dark Mode.
enum OB {
    static let ground = Color(light: Color(hex: "#F6F1E9"), dark: Color(hex: "#14120F"))
    static let surface = Color(light: .white, dark: Color(hex: "#1E1B17"))
    static let ink = Color(light: Color(hex: "#1C1A17"), dark: Color(hex: "#F3EEE6"))
    static let onInk = Color(light: Color(hex: "#F6F1E9"), dark: Color(hex: "#14120F"))
    static let muted = Color(light: Color(hex: "#6B645A"), dark: Color(hex: "#A79F93"))
    static let hairline = Color(light: Color(hex: "#E0D7C9"), dark: Color(hex: "#36312B"))
    static let soft = Color(light: Color(hex: "#EFE6D8"), dark: Color(hex: "#26221D"))
    static let track = Color(light: Color(hex: "#DDD3C4"), dark: Color(hex: "#3A352E"))
    static let accent = Color(light: Color(hex: "#B45309"), dark: Color(hex: "#F5A54A"))

    /// Manrope at a size, scaling with Dynamic Type like `style`.
    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .tulaSans(size: size, weight: weight, relativeTo: style)
    }
}

/// A serif headline with one accented word, marked `*like this*`: the accent
/// word is italic and saffron.
struct AccentHeadline: View {
    let text: String
    var size: CGFloat = 42
    var alignment: TextAlignment = .leading

    var body: some View {
        Self.render(text, size: size)
            .foregroundStyle(OB.ink)
            .multilineTextAlignment(alignment)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    static func render(_ text: String, size: CGFloat, accent: Color = OB.accent) -> Text {
        var out = AttributedString()
        for (index, piece) in text.split(separator: "*", omittingEmptySubsequences: false).enumerated() {
            var run = AttributedString(String(piece))
            if index.isMultiple(of: 2) {
                run.font = .tulaDisplay(size: size)
            } else {
                run.font = .tulaDisplay(size: size, italic: true)
                run.foregroundColor = accent
            }
            out += run
        }
        return Text(out)
    }
}

/// Back, a 5-segment bar and Skip, shared by the setup steps.
struct OnboardingSetupHeader: View {
    let index: Int
    let count: Int
    let showsSkip: Bool
    let onBack: () -> Void
    let onSkip: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(OB.ink)
                    .frame(width: 44, height: 44)
                    .background(OB.surface, in: Circle())
                    .overlay(Circle().strokeBorder(OB.hairline))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")

            HStack(spacing: 5) {
                ForEach(0..<count, id: \.self) { i in
                    Capsule().fill(i <= index ? OB.ink : OB.track).frame(height: 4)
                }
            }
            .animation(reduceMotion ? nil : OBMotion.spring, value: index)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(index + 1) of \(count)")

            Button("Skip") { Haptics.tap(); onSkip() }
                .font(OB.sans(15, .medium))
                .foregroundStyle(OB.muted)
                .frame(width: 44, height: 44, alignment: .trailing)
                .opacity(showsSkip ? 1 : 0)
                .disabled(!showsSkip)
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }
}

/// Headline, lead and content, with the actions pinned at the bottom.
struct StepScaffold<Content: View>: View {
    let title: String
    let lead: String
    var primary: String = "Continue"
    var primaryEnabled = true
    var secondary: String?
    let onPrimary: () -> Void
    var onSecondary: (() -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                AccentHeadline(text: title)
                    .padding(.top, 32)
                    .onboardingEntrance(delay: 0.06)
                Text(lead)
                    .font(OB.sans(15))
                    .foregroundStyle(OB.muted)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                    .onboardingEntrance(delay: 0.12)
                VStack(alignment: .leading, spacing: 14) { content }
                    .padding(.top, 24)
                    .onboardingEntrance(delay: 0.2, distance: 24)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                OnboardingPrimaryButton(title: primary, enabled: primaryEnabled, action: onPrimary)
                if let secondary, let onSecondary {
                    Button(secondary, action: onSecondary)
                        .font(OB.sans(15, .medium))
                        .foregroundStyle(OB.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .background(OB.ground)
        }
    }
}

/// The ink pill every screen ends with.
struct OnboardingPrimaryButton: View {
    let title: String
    var enabled = true
    var inverted = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title)
                .font(OB.sans(17, .semibold))
                .foregroundStyle(inverted ? OB.ink : OB.onInk)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(enabled ? (inverted ? OB.onInk : OB.ink) : OB.track, in: Capsule())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
        .disabled(!enabled)
    }
}

/// Onboarding's motion: one spring for entrances and step changes, and a
/// looser one for physical things (the scale's beam, landing coins).
enum OBMotion {
    static let spring = Animation.spring(response: 0.55, dampingFraction: 0.84)
    static let wobble = Animation.spring(response: 0.9, dampingFraction: 0.38)
    static let pop = Animation.spring(response: 0.42, dampingFraction: 0.62)
}

/// Rises, fades and settles into place once `active`, after `delay`; resets
/// when it goes inactive so a scene replays when it comes back. Still under
/// Reduce Motion.
struct OnboardingEntrance: ViewModifier {
    let active: Bool
    let delay: Double
    var distance: CGFloat = 18
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : distance)
            .scaleEffect(shown || reduceMotion ? 1 : 0.97, anchor: .bottom)
            .onAppear { update(active) }
            .onChange(of: active) { _, now in update(now) }
    }

    private func update(_ now: Bool) {
        guard !reduceMotion else { return }
        if now {
            withAnimation(OBMotion.spring.delay(delay)) { shown = true }
        } else {
            shown = false
        }
    }
}

extension View {
    func onboardingEntrance(_ active: Bool = true, delay: Double = 0, distance: CGFloat = 18) -> some View {
        modifier(OnboardingEntrance(active: active, delay: delay, distance: distance))
    }
}

/// Tula's balance scale (तुला). `tilt` is in degrees; positive dips the right
/// pan. Animatable, so the beam swings and settles under a spring.
struct BalanceScale: View, Animatable {
    var tilt: Double = 0
    var animatableData: Double {
        get { tilt }
        set { tilt = newValue }
    }
    var stroke: Color = OB.ink
    var accent: Color = OB.accent
    var leftReceipt = true
    /// A phone on the left pan in place of the receipt.
    var leftPhone = false
    var leftCoins = 0
    var rightCoins = 3
    /// Outlines where the right pan's missing coins go.
    var showsMissingCoins = false

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width / 300, size.height / 243)
            ctx.translateBy(x: (size.width - 300 * s) / 2, y: (size.height - 243 * s) / 2)
            ctx.scaleBy(x: s, y: s)
            let lineStyle = StrokeStyle(lineWidth: 3, lineCap: .round)
            // Post and foot.
            ctx.stroke(Path { p in p.move(to: .init(x: 150, y: 54)); p.addLine(to: .init(x: 150, y: 214)) }, with: .color(stroke), style: lineStyle)
            ctx.stroke(Path { p in p.move(to: .init(x: 112, y: 222)); p.addQuadCurve(to: .init(x: 188, y: 222), control: .init(x: 150, y: 206)) }, with: .color(stroke), style: lineStyle)
            // Beam, tilted about the pivot.
            let rad = tilt * .pi / 180
            let dx = cos(rad) * 94, dy = sin(rad) * 94
            let left = CGPoint(x: 150 - dx, y: 70 - dy), right = CGPoint(x: 150 + dx, y: 70 + dy)
            ctx.stroke(Path { p in p.move(to: left); p.addLine(to: right) }, with: .color(stroke), style: lineStyle)
            ctx.fill(Path(ellipseIn: CGRect(x: 143, y: 45, width: 14, height: 14)), with: .color(accent))
            pan(ctx, hook: left, receipt: leftReceipt && !leftPhone, phone: leftPhone, coins: leftCoins)
            pan(ctx, hook: right, receipt: false, coins: rightCoins, outlinesMissing: showsMissingCoins)
        }
        .accessibilityHidden(true)
    }

    private func pan(_ ctx: GraphicsContext, hook: CGPoint, receipt: Bool, phone: Bool = false, coins: Int,
                     outlinesMissing: Bool = false) {
        let rim = hook.y + 74
        let cord = StrokeStyle(lineWidth: 1.5)
        ctx.stroke(Path { p in p.move(to: hook); p.addLine(to: .init(x: hook.x - 28, y: rim)) }, with: .color(stroke), style: cord)
        ctx.stroke(Path { p in p.move(to: hook); p.addLine(to: .init(x: hook.x + 28, y: rim)) }, with: .color(stroke), style: cord)
        ctx.fill(Path { p in
            p.move(to: .init(x: hook.x - 34, y: rim)); p.addLine(to: .init(x: hook.x + 34, y: rim))
            p.addQuadCurve(to: .init(x: hook.x - 34, y: rim), control: .init(x: hook.x, y: rim + 28)); p.closeSubpath()
        }, with: .color(stroke))
        if receipt {
            let r = CGRect(x: hook.x - 14, y: rim - 40, width: 28, height: 38)
            ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(.white))
            ctx.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(stroke), style: StrokeStyle(lineWidth: 1.5))
            for (y, w, c) in [(10.0, 16.0, Color(hex: "#B8AE9F")), (17, 12, Color(hex: "#B8AE9F")), (28, 16, accent)] {
                ctx.stroke(Path { p in p.move(to: .init(x: r.minX + 6, y: r.minY + y)); p.addLine(to: .init(x: r.minX + 6 + w, y: r.minY + y)) },
                           with: .color(c), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
        if phone {
            let body = Path(roundedRect: CGRect(x: hook.x - 14, y: rim - 52, width: 28, height: 50), cornerRadius: 6)
            ctx.fill(body, with: .color(OB.surface))
            ctx.stroke(body, with: .color(stroke), style: StrokeStyle(lineWidth: 1.8))
            ctx.stroke(Path { p in p.move(to: .init(x: hook.x - 4, y: rim - 46)); p.addLine(to: .init(x: hook.x + 4, y: rim - 46)) },
                       with: .color(stroke), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        let spots: [CGPoint] = [.init(x: -10, y: -10), .init(x: 10, y: -10), .init(x: 0, y: -26)]
        for spot in spots.prefix(coins) {
            let c = CGRect(x: hook.x + spot.x - 10, y: rim + spot.y - 10, width: 20, height: 20)
            ctx.fill(Path(ellipseIn: c), with: .color(accent))
            ctx.stroke(Path(ellipseIn: c), with: .color(stroke), style: StrokeStyle(lineWidth: 1.5))
        }
        if outlinesMissing {
            for spot in spots.dropFirst(coins) {
                let c = CGRect(x: hook.x + spot.x - 9, y: rim + spot.y - 9, width: 18, height: 18)
                ctx.stroke(Path(ellipseIn: c), with: .color(accent), style: StrokeStyle(lineWidth: 1.6, dash: [3, 3]))
            }
        }
    }
}
