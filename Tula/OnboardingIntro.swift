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
                           lead: "A few seconds a day keeps your spending in balance. No bank logins, no spreadsheets.") {
                    ZStack {
                        Circle().fill(OB.soft).frame(width: 256, height: 256)
                        BalanceScale().frame(width: 280, height: 243)
                    }
                    .accessibilityElement()
                    .accessibilityLabel("A balance scale, level, with a receipt on one pan and coins on the other")
                }
                .tag(0)
                IntroScene(title: "Say it. Snap it. *Share it.*",
                           lead: "Speak a spend, scan a bill, or share a UPI screenshot or bank SMS. Tula fills in the rest.") {
                    CaptureCards()
                }
                .tag(1)
                IntroScene(title: "Private by *design.*",
                           lead: "Your spending stays on your phone. Backups are locked with your passphrase before they leave it.") {
                    PrivateVault()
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
            .animation(reduceMotion ? nil : AppAnimation.gentle, value: scene)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Scene \(scene + 1) of \(Self.sceneCount)")
            .padding(.bottom, 24)

            switch scene {
            case 0:
                OnboardingPrimaryButton(title: "Get started") { go(to: 1) }
                Button("I already use Tula · Restore") { showingRestore = true }
                    .font(OB.sans(15, .medium))
                    .foregroundStyle(OB.ink)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.top, 10)
                Text(termsLine)
                    .font(OB.sans(12, relativeTo: .caption))
                    .foregroundStyle(OB.muted)
                    .tint(OB.accent)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
            case Self.sceneCount - 1:
                OnboardingPrimaryButton(title: "Set up Tula", action: onStart)
                Text("Takes about a minute")
                    .font(OB.sans(13, relativeTo: .footnote))
                    .foregroundStyle(OB.muted)
                    .padding(.top, 12)
            default:
                OnboardingPrimaryButton(title: "Next") { go(to: scene + 1) }
            }
        }
    }

    private func go(to index: Int) {
        withAnimation(reduceMotion ? nil : AppAnimation.gentle) { scene = index }
    }

    private var termsLine: AttributedString {
        let markdown = "By continuing you agree to the [Terms](\(TulaLegal.termsURL.absoluteString)) and [Privacy Policy](\(TulaLegal.privacyURL.absoluteString))."
        return (try? AttributedString(markdown: markdown)) ?? AttributedString("By continuing you agree to the Terms and Privacy Policy.")
    }
}

/// Art in a 296pt band, then the headline and lead.
private struct IntroScene<Art: View>: View {
    let title: String
    let lead: String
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
                Text(lead)
                    .font(OB.sans(16))
                    .foregroundStyle(OB.muted)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
            }
            .padding(.horizontal, 28)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// Three ways in, as slightly tilted cards; the shared one is in ink.
private struct CaptureCards: View {
    var body: some View {
        VStack(spacing: 12) {
            card(icon: "mic", caption: "“chai forty at Sharma's”", title: "Sharma's · Food", amount: "₹40")
                .rotationEffect(.degrees(-1.5))
            card(icon: "doc.viewfinder", caption: "Receipt photo", title: "D-Mart · Groceries", amount: "₹1,284")
                .rotationEffect(.degrees(1))
                .padding(.leading, 12)
            card(icon: "square.and.arrow.up", caption: "UPI screenshot, shared", title: "Uber · Transport", amount: "₹236", dark: true)
                .rotationEffect(.degrees(-0.5))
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

/// A locked vault with three promises around it.
private struct PrivateVault: View {
    var body: some View {
        ZStack {
            Circle().strokeBorder(Color(hex: "#CFC4B3"), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(width: 256, height: 256)
            Circle().fill(OB.soft).frame(width: 196, height: 196)
            Image(systemName: "lock")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(OB.onInk)
                .frame(width: 112, height: 112)
                .background(OB.ink, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
                .accessibilityLabel("Locked")
            badge("On your phone").frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.top, 34)
            badge("Encrypted backup").frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, 214)
            badge("Not even Tula can read it", accent: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.leading, 8).padding(.bottom, 4)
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
