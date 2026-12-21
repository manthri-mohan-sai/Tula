import SwiftUI

/// Three intro scenes: Welcome, "Say it. Snap it. Share it." and "Private by
/// design.". Swipe or tap through; the last one starts setup.
struct OnboardingIntro: View {
    static let sceneCount = 3

    @Binding var scene: Int
    let onStart: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingRestore = false

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 28)
                .frame(height: 44)

            TabView(selection: $scene) {
                IntroScene(title: "Know where every rupee *goes.*",
                           lead: "A few seconds a day keeps your spending in balance. No bank logins, no spreadsheets.",
                           active: scene == 0) {
                    WeighingScale(active: scene == 0)
                }
                .tag(0)
                IntroScene(title: "Say it. Snap it. *Share it.*",
                           lead: "Speak a spend, scan a bill, or share a UPI screenshot or bank SMS. Tula fills in the rest.",
                           active: scene == 1) {
                    CaptureCards(active: scene == 1)
                }
                .tag(1)
                IntroScene(title: "Private by *design.*",
                           lead: "Your spending stays on your phone. Backups are locked with your passphrase before they leave it.",
                           active: scene == 2) {
                    PrivateVault(active: scene == 2)
                }
                .tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .onChange(of: scene) { _, _ in Haptics.selection() }

            footer
                .padding(.horizontal, 28)
                .padding(.bottom, 8)
        }
        .background(OB.ground.ignoresSafeArea())
        .sheet(isPresented: $showingRestore) { BackupRestoreView() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if scene == 0 { Spacer() }
            Text("तुला")
                .font(.tulaDisplay(size: 26, relativeTo: .title3))
                .foregroundStyle(OB.accent)
                .accessibilityLabel("Tula")
            if scene == 0 {
                Text("TULA")
                    .font(OB.sans(13, .semibold, relativeTo: .footnote))
                    .tracking(2.3)
                    .foregroundStyle(OB.muted)
                    .accessibilityHidden(true)
            }
            Spacer()
            if scene > 0 {
                Button("Skip") { Haptics.tap(); onStart() }
                    .font(OB.sans(15, .medium))
                    .foregroundStyle(OB.muted)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(0..<Self.sceneCount, id: \.self) { i in
                    Capsule()
                        .fill(i == scene ? OB.ink : Color(hex: "#D6CCBD"))
                        .frame(width: i == scene ? 22 : 6, height: 6)
                }
                Spacer()
            }
            .animation(reduceMotion ? nil : OBMotion.spring, value: scene)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Scene \(scene + 1) of \(Self.sceneCount)")
            .padding(.bottom, 24)

            // The button never moves between scenes: only its label changes,
            // and the line under it cross-fades in a fixed-height slot.
            OnboardingPrimaryButton(title: primaryTitle, action: primaryAction)
                .contentTransition(.opacity)
            ZStack(alignment: .top) {
                VStack(spacing: 6) {
                    Button("I already use Tula · Restore") { showingRestore = true }
                        .font(OB.sans(15, .medium))
                        .foregroundStyle(OB.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                    Text(termsLine)
                        .font(OB.sans(12, relativeTo: .caption))
                        .foregroundStyle(OB.muted)
                        .tint(OB.accent)
                        .multilineTextAlignment(.center)
                }
                .opacity(scene == 0 ? 1 : 0)
                .allowsHitTesting(scene == 0)
                .accessibilityHidden(scene != 0)
                Text("Takes about a minute")
                    .font(OB.sans(13, relativeTo: .footnote))
                    .foregroundStyle(OB.muted)
                    .frame(minHeight: 44)
                    .opacity(scene == Self.sceneCount - 1 ? 1 : 0)
                    .accessibilityHidden(scene != Self.sceneCount - 1)
            }
            .padding(.top, 10)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: scene)
        }
    }

    private var primaryTitle: String {
        switch scene {
        case 0: "Get started"
        case Self.sceneCount - 1: "Set up Tula"
        default: "Next"
        }
    }

    private func primaryAction() {
        if scene == Self.sceneCount - 1 { onStart() } else { go(to: scene + 1) }
    }

    private func go(to index: Int) {
        withAnimation(reduceMotion ? nil : AppAnimation.gentle) { scene = index }
    }

    private var termsLine: AttributedString {
        let markdown = "By continuing you agree to the [Terms](\(TulaLegal.termsURL.absoluteString)) and [Privacy Policy](\(TulaLegal.privacyURL.absoluteString))."
        return (try? AttributedString(markdown: markdown)) ?? AttributedString("By continuing you agree to the Terms and Privacy Policy.")
    }
}

/// Art in a 296pt band, then the headline and lead, which rise in each time
/// the scene comes on screen.
private struct IntroScene<Art: View>: View {
    let title: String
    let lead: String
    let active: Bool
    @ViewBuilder let art: Art

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                art
                    .frame(maxWidth: .infinity)
                    .frame(height: 296)
                    .padding(.top, 12)
                AccentHeadline(text: title, size: 54)
                    .padding(.top, 10)
                    .onboardingEntrance(active, delay: 0.12, distance: 22)
                Text(lead)
                    .font(OB.sans(16))
                    .foregroundStyle(OB.muted)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
                    .onboardingEntrance(active, delay: 0.2, distance: 22)
            }
            .padding(.horizontal, 28)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// The scale weighs a receipt against coins: the receipt's pan dips, then
/// each coin lands with a tap and the beam swings until it settles level.
private struct WeighingScale: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tilt: Double = -14
    @State private var coins = 0

    var body: some View {
        ZStack {
            Circle().fill(OB.soft).frame(width: 256, height: 256)
            BalanceScale(tilt: tilt, rightCoins: coins).frame(width: 280, height: 243)
        }
        .accessibilityElement()
        .accessibilityLabel("A balance scale, level, with a receipt on one pan and coins on the other")
        .task(id: active) {
            if reduceMotion { coins = 3; tilt = 0; return }
            // Reset off screen, so coming back replays from the start without a jump.
            guard active else { coins = 0; tilt = -14; return }
            for landed in 1...3 {
                try? await Task.sleep(for: .milliseconds(landed == 1 ? 650 : 380))
                guard !Task.isCancelled else { return }
                coins = landed
                Haptics.selection()
                withAnimation(OBMotion.wobble) { tilt = [-4, 2, 0][landed - 1] }
            }
        }
    }
}

/// Three ways in, as slightly tilted cards; the shared one is in ink. They
/// fall from above one at a time, bottom card first, and land with a bounce.
private struct CaptureCards: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = 0

    var body: some View {
        VStack(spacing: 12) {
            card(icon: "mic", caption: "“chai forty at Sharma's”", title: "Sharma's · Food", amount: "₹40")
                .modifier(Falling(shown: landed > 2, rotation: -1.5, spin: 6))
            card(icon: "doc.viewfinder", caption: "Receipt photo", title: "D-Mart · Groceries", amount: "₹1,284")
                .modifier(Falling(shown: landed > 1, rotation: 1, spin: -5))
                .padding(.leading, 12)
            card(icon: "square.and.arrow.up", caption: "UPI screenshot, shared", title: "Uber · Transport", amount: "₹236", dark: true)
                .modifier(Falling(shown: landed > 0, rotation: -0.5, spin: 4))
        }
        .task(id: active) {
            if reduceMotion { landed = 3; return }
            guard active else { landed = 0; return }
            for n in 1...3 {
                try? await Task.sleep(for: .milliseconds(n == 1 ? 200 : 260))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.5, dampingFraction: 0.58)) { landed = n }
                Haptics.selection()
            }
        }
    }

    /// A card dropped from above the scene: it falls tilted, bounces on
    /// landing and straightens to its resting angle.
    private struct Falling: ViewModifier {
        let shown: Bool
        let rotation: Double
        let spin: Double
        func body(content: Content) -> some View {
            content
                .rotationEffect(.degrees(shown ? rotation : rotation + spin))
                .offset(y: shown ? 0 : -320)
                .opacity(shown ? 1 : 0)
        }
    }

    private func card(icon: String, caption: String, title: String, amount: String, dark: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(dark ? .white : OB.ink)
                .frame(width: 40, height: 40)
                .background(dark ? OB.accent : OB.ground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(caption).font(OB.sans(13, relativeTo: .footnote)).foregroundStyle(dark ? Color(hex: "#CFC6B8") : OB.muted)
                Text(title).font(OB.sans(15, .semibold, relativeTo: .subheadline))
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            Text(amount).font(OB.sans(16, .semibold)).monospacedDigit()
        }
        .foregroundStyle(dark ? OB.onInk : OB.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(dark ? OB.ink : OB.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            if !dark { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(hex: "#E6DED2")) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// An open vault that locks shut, then three promises pop out around it.
private struct PrivateVault: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var locked = false
    @State private var badges = 0

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color(hex: "#CFC4B3"), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(width: 256, height: 256)
            Circle().fill(OB.soft).frame(width: 196, height: 196)
                .scaleEffect(locked ? 1 : 0.9)
            Image(systemName: locked ? "lock" : "lock.open")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(OB.onInk)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 112, height: 112)
                .background(OB.ink, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
                .scaleEffect(locked ? 1 : 0.94)
                .accessibilityLabel("Locked")
            badge("On your phone")
                .modifier(Pop(shown: badges > 0))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.top, 34)
            badge("Encrypted backup")
                .modifier(Pop(shown: badges > 1))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, 214)
            badge("Not even Tula can read it", accent: true)
                .modifier(Pop(shown: badges > 2))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.leading, 8).padding(.bottom, 4)
        }
        .task(id: active) {
            if reduceMotion { locked = true; badges = 3; return }
            // Reset off screen, so it always opens on an unlocked vault.
            guard active else { locked = false; badges = 0; return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            withAnimation(OBMotion.pop) { locked = true }
            Haptics.success()
            for n in 1...3 {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                withAnimation(OBMotion.pop) { badges = n }
            }
        }
    }

    private struct Pop: ViewModifier {
        let shown: Bool
        func body(content: Content) -> some View {
            content.scaleEffect(shown ? 1 : 0.6).opacity(shown ? 1 : 0)
        }
    }

    private func badge(_ text: String, accent: Bool = false) -> some View {
        Text(text)
            .font(OB.sans(13, accent ? .semibold : .medium, relativeTo: .footnote))
            .foregroundStyle(accent ? .white : OB.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(accent ? OB.accent : OB.surface, in: Capsule())
            .overlay { if !accent { Capsule().strokeBorder(Color(hex: "#E6DED2")) } }
    }
}
