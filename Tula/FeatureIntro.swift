import SwiftUI

/// What a feature screen says about itself: the card at the top of its list, like the ones in iOS Settings.
/// The same words are in Android's `FeatureIntros`; keep the two in step.
struct FeatureIntro {
    let icon: String
    let tint: Color
    let title: String
    let text: String
    let url: URL

    static let recurring = FeatureIntro(
        icon: "repeat", tint: .orange, title: "Recurring payments",
        text: "Add rent, subscriptions, bills and EMIs once. Tula logs each payment when it's due, or asks you first, and reminds you before bills are due. Free includes 5.",
        url: TulaLegal.recurringHelpURL)

    static let renewals = FeatureIntro(
        icon: "shield.fill", tint: .indigo, title: "Renewals",
        text: "Keep track of insurance, warranties and memberships that end on a date. Tula reminds you before each one ends and keeps the policy a tap away. Free includes 3.",
        url: TulaLegal.renewalsHelpURL)

    static let deliveries = FeatureIntro(
        icon: "shippingbox.fill", tint: .brown, title: "Daily deliveries",
        text: "Track milk, newspapers and help at home without logging every day. Tula counts each day as usual, so you only change the days that differ. Settle up at month end and it's saved as one expense.",
        url: TulaLegal.deliveriesHelpURL)

    static let lendBorrow = FeatureIntro(
        icon: "person.2.fill", tint: .teal, title: "Lend & borrow",
        text: "Keep money you lend or borrow separate from your spending. Record each repayment and see who owes whom. Reminders are for you only. Included with Plus.",
        url: TulaLegal.lendBorrowHelpURL)

    static let moneyBack = FeatureIntro(
        icon: "arrow.uturn.backward.circle.fill", tint: .green, title: "Money back",
        text: "Track work claims and refunds you're waiting for. They count as spending until the money comes back. Tula reminds you after two weeks.",
        url: TulaLegal.moneyBackHelpURL)

    static let vault = FeatureIntro(
        icon: "lock.shield.fill", tint: .purple, title: "Private vault",
        text: "Keep some accounts to yourself. Elsewhere in Tula, their spending shows only as one Private total. The vault opens after you unlock Tula, and its entries are never sent to Tula AI. Included with Pro.",
        url: TulaLegal.vaultHelpURL)

    static let budgets = FeatureIntro(
        icon: "chart.pie.fill", tint: .orange, title: "Budgets",
        text: "Set a monthly limit and see how much you can safely spend each day. Add limits for categories too. Tula warns you at 85%, or at a level you choose.",
        url: TulaLegal.budgetsHelpURL)

    static let catchUp = FeatureIntro(
        icon: "calendar.badge.clock", tint: .blue, title: "Catch up",
        text: "Fill in days from the past week where nothing was logged. Add what you spent or mark the day as no spend. Tula never adds entries on its own.",
        url: TulaLegal.catchUpHelpURL)

    static let accounts = FeatureIntro(
        icon: "creditcard.fill", tint: .blue, title: "Accounts",
        text: "Add your bank accounts, cards, cash and wallets. Every expense comes from one, so balances and card bills stay up to date. Transfers between accounts aren't counted as spending.",
        url: TulaLegal.accountsHelpURL)
    /// Built when shown, so it names this phone's own unlock (Face ID, Touch ID, or the passcode without one).
    static var privacy: FeatureIntro {
        let unlock = AppLockManager.isBiometricsAvailable ? AppLockManager.biometricTypeName : "your passcode"
        return FeatureIntro(
            icon: "hand.raised.fill", tint: .blue, title: "Privacy & App Lock",
            text: "Choose who sees your spending. Hide every amount with a tap or a shake, and lock Tula with a PIN or \(unlock). Mark expenses private and they show only as one Private total. Private items never reach your widgets, watch or Tula AI.",
            url: TulaLegal.privacyHelpURL)
    }

    /// Learn more opens What's shared inside the app (see `FeatureIntroCard.learnMore`), so the URL is only a marker.
    static let tulaAI = FeatureIntro(
        icon: "sparkles", tint: Color.tulaBrandFallback, title: "Tula AI",
        text: "Log a spend the way you'd say it, or snap a receipt. Tula AI fills in the amount, shop, category and account. When it's off, your phone still reads entries on its own.",
        url: URL(string: "tula://learn-more")!)
}

/// The intro card at the top of a feature screen, as in iOS Settings: a symbol tile, a bold title and a few
/// lines that end with an inline "Learn more…" (Tula's help page, opened in the app).
/// `framed` draws the card background; leave it off inside a List row, which has its own.
struct FeatureIntroCard: View {
    let intro: FeatureIntro
    var framed = true
    /// Runs instead of opening the help page, for an in-app destination.
    var learnMore: (() -> Void)? = nil

    @ScaledMetric(relativeTo: .title) private var tile: CGFloat = 56

    var body: some View {
        if framed {
            content
                .padding(Spacing.lg)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        } else {
            content.padding(.vertical, Spacing.sm)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Image(systemName: intro.icon)
                .font(.system(size: tile * 0.46, weight: .semibold))
                .foregroundStyle(intro.tint)
                .frame(width: tile, height: tile)
                .background(Color(uiColor: .tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: tile * 0.26, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: tile * 0.26, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(intro.title)
                    .font(.tula(.title2, weight: .bold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Text(description)
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .tint(Color.tulaBrandFallback)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(LearnMoreAction(action: learnMore))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opensLegalPagesInApp()
    }

    private var description: AttributedString {
        var link = AttributedString("Learn\u{00A0}more…")
        link.link = intro.url
        link.foregroundColor = Color.tulaBrandFallback
        return AttributedString(intro.text + " ") + link
    }
}

/// An empty feature screen: the intro card, then one filled button and a hint.
struct FeatureHero: View {
    let intro: FeatureIntro
    var actionTitle: String? = nil
    var hint: String? = nil
    var framed = true
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            FeatureIntroCard(intro: intro, framed: framed)
            if let actionTitle, let action {
                Button {
                    Haptics.tap()
                    action()
                } label: {
                    Text(actionTitle)
                        .font(.tula(.body, weight: .semibold))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Capsule().fill(Color.tulaBrandFallback))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))
            }
            if let hint {
                Text(hint)
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
            }
        }
    }
}

/// Sends "Learn more…" to an in-app destination when one is given. Without one it adds nothing, so the
/// enclosing `opensLegalPagesInApp()` opens the help page in the in-app browser.
private struct LearnMoreAction: ViewModifier {
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action {
            content.environment(\.openURL, OpenURLAction { _ in
                action()
                return .handled
            })
        } else {
            content
        }
    }
}
