//
//  PaywallView.swift (PlansPaywallView)
//  Tula
//
//  Tula's plans screen, the only paywall: what Plus and Pro add, monthly or
//  yearly packages from the RevenueCat `default` offering (prices come from
//  the store), and a Free / Plus / Pro comparison. Restore, App Store offer
//  codes and Tula promo codes. No store free trial: the 14-day trial is
//  automatic.
//

import SwiftUI

struct PlansPaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var plan: PlanTier
    @State private var term: PlanTerm = .yearly
    @State private var isPurchasing = false
    @State private var isRestoring = false
    @State private var errorMessage: String?
    @State private var errorTitle = "Purchase didn’t go through"
    @State private var infoMessage: String?
    @State private var showingRedeem = false
    @State private var showingComparison = false

    private var purchases: PurchasesService { PurchasesService.shared }
    private var store: EntitlementsStore { EntitlementsStore.shared }

    init(initialPlan: PlanTier = .pro) {
        _plan = State(initialValue: initialPlan == .free ? .pro : initialPlan)
    }

    private var selectedKind: PlanPackage.Kind {
        PlanPackage.Kind.kind(plan: plan, term: term) ?? .proYearly
    }

    private var selectedPackage: PlanPackage? { purchases.package(selectedKind) }

    /// Already on this plan or higher through the store.
    private var alreadyOwned: Bool {
        guard let storePlan = purchases.storePlan else { return false }
        return storePlan >= plan
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    header
                    planPicker
                    planTagline
                    benefitsCard
                    termCards
                    ctaSection
                    compareLink
                    footer
                }
                .padding(.bottom, Spacing.xxxl)
                .adaptiveContentWidth()
            }
            .background {
                LinearGradient(
                    colors: [Color.tulaBrandFallback.opacity(0.14), Color.tulaBackground],
                    startPoint: .top, endPoint: .center
                )
                .ignoresSafeArea()
            }
            .navigationTitle("Plans")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Restore") { restore() }
                        .disabled(isRestoring || !purchases.isAvailable)
                }
            }
            .task { await purchases.loadOfferings() }
            .alert(errorTitle, isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .alert(infoMessage ?? "", isPresented: Binding(
                get: { infoMessage != nil },
                set: { if !$0 { infoMessage = nil } }
            )) {
                Button("OK", role: .cancel) { infoMessage = nil }
            }
            .sheet(isPresented: $showingRedeem) {
                RedeemCodeSheet()
            }
            .sheet(isPresented: $showingComparison) {
                PlanComparisonView(selection: $plan, current: store.current.plan)
            }
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("Spend less time tracking.")
                .font(.tula(.largeTitle))
                .fixedSize(horizontal: false, vertical: true)
            Text("Logging, bank alerts and Catch Up stay free forever. Plus and Pro add Tula AI and encrypted backup; Pro also syncs your phones.")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Spacing.md)
    }

    private var planPicker: some View {
        Picker("Plan", selection: $plan) {
            Text("Plus").tag(PlanTier.plus)
            Text("Pro").tag(PlanTier.pro)
        }
        .pickerStyle(.segmented)
        .onChange(of: plan) { _, _ in Haptics.selection() }
    }

    /// Who the selected plan is for, in one line.
    private var planTagline: some View {
        Text(plan == .pro
             ? "For people on more than one phone who scan most bills and keep some spending private."
             : "The full picture, backed up, with Tula AI for the odd receipt.")
            .font(.tula(.callout))
            .fixedSize(horizontal: false, vertical: true)
    }

    private struct Benefit: Identifiable {
        let icon: String
        let title: String
        let detail: String
        var id: String { title }
    }

    private var benefits: [Benefit] {
        switch plan {
        case .pro:
            let pro = PlanLimits.pro
            return [
                Benefit(icon: "arrow.triangle.2.circlepath", title: "Sync across your phones",
                        detail: "iPhone and Android, end-to-end encrypted, receipt photos included (up to 1 GB)"),
                Benefit(icon: "doc.text.viewfinder", title: "Up to \(pro.scanPerMonth) receipt scans a month",
                        detail: "\(pro.scanPerDay) a day, with line items"),
                Benefit(icon: "sparkles", title: "Up to \(pro.aiCreditsPerMonth) AI entries a month",
                        detail: "\"chai 40, auto 120 yesterday\" typed or spoken, \(pro.aiPerDay) a day"),
                Benefit(icon: "eye.slash.fill", title: "Private expenses and merchants",
                        detail: "Hidden from lists, widgets, reports and AI"),
                Benefit(icon: "lock.fill", title: "Private vault",
                        detail: "Its own accounts and budgets, opened only after unlock"),
                Benefit(icon: "checkmark.seal.fill", title: "Everything in Plus",
                        detail: "Encrypted cloud backup, unlimited budgets, full history, PDF reports, lend & borrow, your own AI key"),
            ]
        default:
            let plus = PlanLimits.plus
            return [
                Benefit(icon: "chart.pie.fill", title: "Unlimited budgets & accounts",
                        detail: "And unlimited recurring rules and bills"),
                Benefit(icon: "clock.arrow.circlepath", title: "Full history & PDF reports",
                        detail: "Every month, not just the last three"),
                Benefit(icon: "person.2.fill", title: "Lend & borrow",
                        detail: "Who owes what, kept out of your spending"),
                Benefit(icon: "lock.icloud.fill", title: "Encrypted cloud backup",
                        detail: "Daily and automatic; only your passphrase opens it, not even Tula"),
                Benefit(icon: "doc.text.viewfinder", title: "Up to \(plus.scanPerMonth) receipt scans a month",
                        detail: "With line items, \(plus.scanPerDay) a day"),
                Benefit(icon: "sparkles", title: "Up to \(plus.aiCreditsPerMonth) AI entries a month",
                        detail: "Typed or spoken in plain words, \(plus.aiPerDay) a day"),
                Benefit(icon: "key.fill", title: "Unlimited with your own AI key",
                        detail: "Connect a Gemini or OpenAI key; your provider bills you directly"),
            ]
        }
    }

    private var benefitsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                ForEach(benefits) { benefit in
                    HStack(alignment: .top, spacing: Spacing.md) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.tulaBrandFallback.opacity(0.14))
                                .frame(width: 34, height: 34)
                            Image(systemName: benefit.icon)
                                .font(.tula(.subheadline, weight: .semibold))
                                .foregroundStyle(Color.tulaBrandFallback)
                        }
                        .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(benefit.title)
                                .font(.tula(.subheadline, weight: .semibold))
                            Text(benefit.detail)
                                .font(.tula(.footnote))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
                Text(AILimitCopy.fairUseShort)
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var termCards: some View {
        VStack(spacing: Spacing.md) {
            termCard(.yearly)
            termCard(.monthly)
        }
    }

    private func termCard(_ cardTerm: PlanTerm) -> some View {
        let kind = PlanPackage.Kind.kind(plan: plan, term: cardTerm) ?? .proYearly
        let package = purchases.package(kind)
        let isSelected = term == cardTerm
        return Button {
            Haptics.selection()
            withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { term = cardTerm }
        } label: {
            HStack(alignment: .center, spacing: Spacing.md) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.tula(.title3))
                    .foregroundStyle(isSelected ? Color.tulaBrandFallback : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Spacing.sm) {
                        Text(cardTerm == .yearly ? "Yearly" : "Monthly")
                            .font(.tula(.headline))
                        if let badge = savingsBadge(for: cardTerm) {
                            PlanPill(text: badge, prominent: true)
                        }
                    }
                    Text(package.map { termSubtitle($0) } ?? "")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Spacing.sm)
                if let package {
                    priceStack(package)
                } else {
                    // Only the store's own price may be shown; never a guess.
                    Text("Price unavailable")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(Spacing.lg)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                    .fill(Color.tulaCardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                    .strokeBorder(isSelected ? Color.tulaBrandFallback : Color.secondary.opacity(0.15),
                                  lineWidth: isSelected ? 2 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func priceStack(_ package: PlanPackage) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            if let intro = package.intro {
                Text(package.localizedPrice)
                    .font(.tula(.caption))
                    .strikethrough()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Regular price \(package.localizedPrice)")
                Text(intro.localizedPrice)
                    .font(.tula(.title3, weight: .bold))
            } else {
                Text(package.localizedPrice)
                    .font(.tula(.title3, weight: .bold))
            }
            Text(package.kind.term == .yearly ? "/year" : "/month")
                .font(.tula(.caption2))
                .foregroundStyle(.secondary)
        }
    }

    private func termSubtitle(_ package: PlanPackage) -> String {
        switch (package.kind.term, package.intro) {
        case (.yearly, .some(let intro)):
            return "First year \(PerDayFraming.under(yearlyPrice: intro.price, currencyCode: package.currencyCode)) · then \(PerDayFraming.under(yearlyPrice: package.price, currencyCode: package.currencyCode))"
        case (.yearly, .none):
            let framing = package.kind.plan == .plus
                ? PerDayFraming.about(yearlyPrice: package.price, currencyCode: package.currencyCode)
                : PerDayFraming.under(yearlyPrice: package.price, currencyCode: package.currencyCode)
            return "Billed yearly · \(framing)"
        case (.monthly, .some(let intro)):
            return "\(intro.localizedPrice)/month for \(intro.periods) months · cancel anytime"
        case (.monthly, .none):
            return "Cancel anytime"
        }
    }

    /// "SAVE 30%" from the regular yearly vs 12 × monthly price.
    private func savingsBadge(for cardTerm: PlanTerm) -> String? {
        guard cardTerm == .yearly,
              let yearly = purchases.package(PlanPackage.Kind.kind(plan: plan, term: .yearly) ?? .proYearly),
              let monthly = purchases.package(PlanPackage.Kind.kind(plan: plan, term: .monthly) ?? .proMonthly)
        else { return nil }
        let yearlyPrice = ((yearly.intro?.price ?? yearly.price) as NSDecimalNumber).doubleValue
        let monthlyAnnual = (monthly.price as NSDecimalNumber).doubleValue * 12
        guard monthlyAnnual > 0 else { return nil }
        let saving = Int(((1 - yearlyPrice / monthlyAnnual) * 100).rounded())
        return saving >= 5 ? "SAVE \(saving)%" : nil
    }

    private var ctaSection: some View {
        VStack(spacing: Spacing.sm) {
            Button {
                purchase()
            } label: {
                Group {
                    if isPurchasing {
                        ProgressView().tint(Color.onBrand)
                    } else {
                        Text(ctaTitle)
                            .font(.tula(.body, weight: .semibold))
                            .foregroundStyle(Color.onBrand)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(
                    (purchases.isAvailable && !alreadyOwned) ? Color.tulaBrandFallback : Color.gray,
                    in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                )
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            .disabled(isPurchasing || !purchases.isAvailable || alreadyOwned)

            Text(legalLine)
                .font(.tula(.caption2))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var ctaTitle: String {
        if alreadyOwned { return "You're on \(plan.displayName)" }
        if !purchases.isAvailable { return "Purchases unavailable" }
        return "Continue"
    }

    private var legalLine: String {
        guard purchases.isAvailable else {
            return "Purchases aren't available in this build. Your plan and data are unaffected."
        }
        guard let package = selectedPackage else { return "" }
        let unit = package.kind.term == .yearly ? "year" : "month"
        let renewal = "Renews automatically at \(package.localizedPrice)/\(unit). Cancel anytime in Settings › Apple Account › Subscriptions."
        if let intro = package.intro {
            let introSpan = package.kind.term == .yearly
                ? "for the first year"
                : "/month for the first \(intro.periods) months"
            return "\(intro.localizedPrice) \(introSpan), then \(package.localizedPrice)/\(unit). \(renewal)"
        }
        return renewal
    }

    /// The full table lives in its own sheet; the plan picked there comes back here.
    private var compareLink: some View {
        VStack(spacing: Spacing.sm) {
            Button {
                Haptics.tap()
                showingComparison = true
            } label: {
                HStack {
                    Text("Compare all plans")
                        .font(.tula(.body, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.tula(.footnote, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(Spacing.lg)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                        .fill(Color.tulaCardSurface)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            .foregroundStyle(.primary)

            Text(AILimitCopy.comingSoon)
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var footer: some View {
        HStack(spacing: Spacing.sm) {
            Link("Terms", destination: TulaLegal.termsURL)
            Text("·").foregroundStyle(.tertiary).accessibilityHidden(true)
            Link("Privacy", destination: TulaLegal.privacyURL)
            Text("·").foregroundStyle(.tertiary).accessibilityHidden(true)
            Button("Have a code?") { showingRedeem = true }
        }
        .font(.tula(.footnote, weight: .medium))
        .foregroundStyle(Color.tulaBrandFallback)
        .opensLegalPagesInApp()
        .frame(maxWidth: .infinity)
    }

    // MARK: Actions

    private func purchase() {
        Haptics.tap()
        isPurchasing = true
        let kind = selectedKind
        Task {
            defer { isPurchasing = false }
            do {
                switch try await purchases.purchase(kind) {
                case .purchased:
                    Haptics.success()
                    await AppServices.shared.refreshEntitlements(force: true)
                    dismiss()
                case .cancelled:
                    break
                }
            } catch {
                Haptics.error()
                errorTitle = "Purchase didn’t go through"
                errorMessage = error.localizedDescription
            }
        }
    }

    private func restore() {
        isRestoring = true
        Task {
            defer { isRestoring = false }
            do {
                let found = try await purchases.restore()
                await AppServices.shared.refreshEntitlements(force: true)
                infoMessage = found ? "Purchases restored." : "No active subscription found for this Apple Account."
            } catch {
                errorTitle = "Couldn’t restore purchases"
                errorMessage = error.localizedDescription
            }
        }
    }
}
