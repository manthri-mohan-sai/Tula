import SwiftUI

/// Three scenes around Tula's balance scale (तुला). They move on by themselves;
/// a tap or swipe moves them sooner. The last one starts setup.
struct OnboardingIntro: View {
    static let sceneCount = 3

    @Binding var scene: Int
    let onStart: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var autoAdvance: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("तुला")
                    .font(.tulaSystem(.title3, design: .serif, weight: .bold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .accessibilityLabel("Tula")
                Spacer()
                if scene < Self.sceneCount - 1 {
                    Button("Skip") { go(to: Self.sceneCount - 1) }
                        .font(.tula(.subheadline).weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Spacing.xl)
            .frame(height: 44)

            TabView(selection: $scene) {
                IntroScene(art: AnyView(CoinsIntoScale(active: scene == 0)),
                           title: "Know where every\nrupee *goes*.",
                           lead: "A few seconds a day keeps your spending in balance.")
                    .tag(0)
                IntroScene(art: AnyView(CaptureTrio(active: scene == 1)),
                           title: "Say it. Snap it.\n*Share* it.",
                           lead: "Speak a spend, scan a bill, or share a UPI screenshot or bank SMS. Tula fills in the rest.")
                    .tag(1)
                IntroScene(art: AnyView(PrivateVault(active: scene == 2)),
                           title: "Private by\n*design*.",
                           lead: "Your spending stays on your phone. Backups are locked with your passphrase; not even Tula can read them.")
                    .tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .onChange(of: scene) { _, _ in
                Haptics.selection()
                scheduleAdvance()
            }

            VStack(spacing: Spacing.md) {
                OnboardingBeads(count: Self.sceneCount, index: scene)
                OnboardingPrimaryButton(title: scene == Self.sceneCount - 1 ? "Get started" : "Next") {
                    if scene == Self.sceneCount - 1 { onStart() } else { go(to: scene + 1) }
                }
                Text(termsLine)
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .tint(Color.tulaBrandFallback)
                    .multilineTextAlignment(.center)
                    .opacity(scene == Self.sceneCount - 1 ? 1 : 0)
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.md)
        }
        .onAppear(perform: scheduleAdvance)
        .onDisappear { autoAdvance?.cancel() }
    }

    private func go(to index: Int) {
        withAnimation(reduceMotion ? nil : AppAnimation.gentle) { scene = index }
    }

    /// Scenes move on after a pause long enough to read them, but not under VoiceOver.
    private func scheduleAdvance() {
        autoAdvance?.cancel()
        guard scene < Self.sceneCount - 1, !UIAccessibility.isVoiceOverRunning else { return }
        let current = scene
        autoAdvance = Task {
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled, scene == current else { return }
            go(to: current + 1)
        }
    }

    private var termsLine: AttributedString {
        let markdown = "By continuing you agree to the [Terms](\(TulaLegal.termsURL.absoluteString)) and [Privacy Policy](\(TulaLegal.privacyURL.absoluteString))."
        return (try? AttributedString(markdown: markdown)) ?? AttributedString("By continuing you agree to the Terms and Privacy Policy.")
    }
}

private struct IntroScene: View {
    let art: AnyView
    let title: String
    let lead: String

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            Spacer(minLength: Spacing.md)
            art
                .frame(maxWidth: .infinity)
                .frame(height: 280)
                .accessibilityHidden(true)
            Spacer(minLength: Spacing.md)
            AccentHeadline(text: title)
            Text(lead)
                .font(.tula(.body))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Spacing.lg)
        }
        .padding(.horizontal, Spacing.xl)
    }
}

// MARK: - Scene 1: coins settle the scale

/// Tula's balance scale. `tilt` is in degrees; positive dips the right pan.
struct BalanceScale: View {
    var tilt: Double
    var leftLoad: Int = 0
    var rightLoad: Int = 0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let beam = min(w * 0.78, 300)
            let top = h * 0.22
            ZStack {
                // Post and foot
                RoundedRectangle(cornerRadius: 3).fill(Color.tulaBrandFallback.opacity(0.85))
                    .frame(width: 6, height: h * 0.6).position(x: w / 2, y: top + h * 0.3)
                Capsule().fill(Color.tulaBrandFallback.opacity(0.85))
                    .frame(width: beam * 0.38, height: 10).position(x: w / 2, y: top + h * 0.6)
                Circle().fill(Color.tulaBrandFallback).frame(width: 16, height: 16).position(x: w / 2, y: top)
                // Beam with hanging pans
                ZStack {
                    Capsule().fill(Color.tulaBrandFallback).frame(width: beam, height: 7)
                    pan(load: leftLoad).offset(x: -beam / 2, y: 0)
                    pan(load: rightLoad).offset(x: beam / 2, y: 0)
                }
                .frame(width: beam, height: 7)
                .rotationEffect(.degrees(tilt))
                .position(x: w / 2, y: top)
            }
        }
    }

    /// A pan that stays level while the beam tilts (counter-rotated), with its coins.
    private func pan(load: Int) -> some View {
        VStack(spacing: 0) {
            Path { p in
                p.move(to: CGPoint(x: 28, y: 0)); p.addLine(to: CGPoint(x: 4, y: 70))
                p.move(to: CGPoint(x: 28, y: 0)); p.addLine(to: CGPoint(x: 52, y: 70))
            }
            .stroke(Color.tulaBrandFallback.opacity(0.6), lineWidth: 1.5)
            .frame(width: 56, height: 70)
            ZStack(alignment: .bottom) {
                HStack(spacing: -6) {
                    ForEach(0..<load, id: \.self) { _ in Coin(size: 20) }
                }
                .offset(y: -10)
                PanBowl().fill(Color.tulaBrandFallback).frame(width: 84, height: 18)
            }
            .frame(width: 84, height: 34)
        }
        .rotationEffect(.degrees(-tilt))
        .offset(y: 52)
    }
}

private struct PanBowl: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY), control: CGPoint(x: r.midX, y: r.maxY * 1.8))
        return p
    }
}

struct Coin: View {
    var size: CGFloat = 22
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(hex: "#F5B544"), Color(hex: "#D97706")], startPoint: .top, endPoint: .bottom))
            Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 1)
            Text(Currency.symbol(for: UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"))
                .font(.tulaSystem(size: size * 0.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

private struct CoinsIntoScale: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var left = 0
    @State private var right = 0
    @State private var tilt = 0.0
    @State private var falling: Int?

    var body: some View {
        ZStack {
            BalanceScale(tilt: tilt, leftLoad: left, rightLoad: right)
            if let falling {
                Coin(size: 22)
                    .offset(x: falling.isMultiple(of: 2) ? 60 : -60, y: -40)
                    .transition(.asymmetric(insertion: .offset(y: -160).combined(with: .opacity), removal: .opacity))
                    .id(falling)
            }
        }
        .task(id: active) {
            guard active else { return }
            left = 0; right = 0; tilt = 0
            if reduceMotion { left = 2; right = 2; return }
            // Coins land on alternating sides; the beam swings, then settles level.
            for i in 0..<4 {
                withAnimation(.easeIn(duration: 0.45)) { falling = i }
                try? await Task.sleep(for: .seconds(0.45))
                guard !Task.isCancelled else { return }
                falling = nil
                withAnimation(.spring(response: 0.6, dampingFraction: 0.55)) {
                    if i.isMultiple(of: 2) { right += 1 } else { left += 1 }
                    tilt = Double(right - left) * 9
                }
                Haptics.selection()
                try? await Task.sleep(for: .seconds(0.4))
            }
        }
    }
}

// MARK: - Scene 2: three ways in

private struct CaptureTrio: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0

    private let rows: [(icon: String, input: String, merchant: String, category: String, amount: Int)] = [
        ("mic.fill", "\"chai forty at Sharma's\"", "Sharma's", "Food", 40),
        ("doc.text.viewfinder", "Receipt · D-Mart", "D-Mart", "Groceries", 1_284),
        ("square.and.arrow.up", "UPI · paid to Uber", "Uber", "Transport", 236),
    ]

    var body: some View {
        VStack(spacing: Spacing.md) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index < shown {
                    HStack(spacing: Spacing.md) {
                        ZStack {
                            Circle().fill(Color.tulaBrandFallback.opacity(0.15)).frame(width: 40, height: 40)
                            Image(systemName: row.icon).foregroundStyle(Color.tulaBrandFallback)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.input).font(.tula(.caption)).foregroundStyle(.secondary).lineLimit(1)
                            Text("\(row.merchant) · \(row.category)").font(.tula(.subheadline).weight(.semibold))
                        }
                        Spacer()
                        Text(Currency.format(Double(row.amount), code: UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"))
                            .font(.tula(.subheadline).weight(.bold)).monospacedDigit()
                    }
                    .padding(Spacing.md)
                    .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.06), radius: 10, y: 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .padding(.horizontal, Spacing.xs)
        .task(id: active) {
            guard active else { return }
            shown = 0
            if reduceMotion { shown = rows.count; return }
            for i in 1...rows.count {
                try? await Task.sleep(for: .seconds(0.7))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) { shown = i }
                Haptics.selection()
            }
        }
    }
}

// MARK: - Scene 3: the vault

private struct PrivateVault: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var locked = false

    var body: some View {
        VStack(spacing: Spacing.lg) {
            ZStack {
                Circle().fill(Color.tulaBrandFallback.opacity(0.12)).frame(width: 170, height: 170)
                Circle().strokeBorder(Color.tulaBrandFallback.opacity(0.35), lineWidth: 2)
                    .frame(width: locked ? 150 : 210, height: locked ? 150 : 210)
                    .opacity(locked ? 1 : 0)
                Image(systemName: locked ? "lock.fill" : "lock.open.fill")
                    .font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .contentTransition(.symbolEffect(.replace))
            }
            HStack(spacing: Spacing.sm) {
                badge("iphone", "On your phone")
                badge("lock.icloud", "Encrypted backup")
                badge("eye.slash", "Not even Tula")
            }
            .opacity(locked ? 1 : 0.3)
        }
        .task(id: active) {
            guard active else { return }
            locked = false
            if reduceMotion { locked = true; return }
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.6)) { locked = true }
            Haptics.success()
        }
    }

    private func badge(_ icon: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.tula(.title3)).foregroundStyle(Color.tulaBrandFallback)
            Text(text).font(.tula(.caption2).weight(.semibold)).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
