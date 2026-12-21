//
//  PlanSettingsView.swift
//  Tula
//
//  Settings › Plan (SettingsPlan mockup): status per state (trial, promo,
//  Free, Plus, Pro, granted), usage against Free caps, the intro-offer promo
//  card, manage / restore / redeem.
//

import SwiftUI
import SwiftData

struct PlanSettingsView: View {
    @Query private var accounts: [Account]
    @Query private var budgets: [Budget]
    @Query private var recurringRules: [RecurringRule]

    @AppStorage("plans.promoCardDismissed") private var promoCardDismissed = false

    @State private var showingPaywall = false
    @State private var paywallPlan: PlanTier = .pro
    @State private var showingRedeem = false
    @State private var showingCustomerCenter = false
    @State private var isRestoring = false
    @State private var message: String?

    private var store: EntitlementsStore { EntitlementsStore.shared }
    private var purchases: PurchasesService { PurchasesService.shared }

    var body: some View {
        List {
            Section {
                statusCard
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } header: {
                Text("Your plan")
                    .font(.tula(.subheadline, weight: .medium))
            }

            if store.current.plan == .free {
                Section {
                    usageRow(.budgets, count: budgets.count)
                    usageRow(.accounts, count: accounts.filter { !$0.isArchived }.count)
                    usageRow(.recurring, count: recurringRules.count)
                } header: {
                    Text("Free limits")
                        .font(.tula(.subheadline, weight: .medium))
                }
            }

            if showsPromoCard {
                Section {
                    promoCard
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }

            Section {
                row("Compare plans", icon: "arrow.left.arrow.right") {
                    paywallPlan = store.current.plan == .plus ? .pro : .plus
                    showingPaywall = true
                }
                row("Manage subscription", icon: "arrow.up.forward.app") {
                    manageSubscription()
                }
                row("Restore purchases", icon: "arrow.clockwise", trailing: isRestoring ? AnyView(ProgressView()) : nil) {
                    restore()
                }
                .disabled(isRestoring || !purchases.isAvailable)
                row("Redeem code", icon: "gift") {
                    showingRedeem = true
                }
            } footer: {
                Text("Your data is never locked. Logging, export and backup stay free on every plan.")
                    .font(.tula(.footnote))
            }

            #if DEBUG
            Section {
                Picker("Simulate plan", selection: Binding(
                    get: { store.debugPlanOverride },
                    set: { store.setDebugPlanOverride($0) }
                )) {
                    Text("Server").tag(PlanTier?.none)
                    ForEach(PlanTier.allCases, id: \.self) { plan in
                        Text(plan.displayName).tag(PlanTier?.some(plan))
                    }
                }
            } header: {
                Text("Debug")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                Text("DEBUG builds only. Gating and AI routing follow the simulated plan; Tula AI calls still need the server to agree.")
                    .font(.tula(.footnote))
            }
            #endif
        }
        .navigationTitle("Plan")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await AppServices.shared.refreshEntitlements(force: true) }
        .task { await purchases.loadOfferings() }
        .paywallSheet(isPresented: $showingPaywall, highlight: paywallPlan)
        .sheet(isPresented: $showingRedeem) { RedeemCodeSheet() }
        .customerCenterSheet(isPresented: $showingCustomerCenter)
        .alert(message ?? "", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) { message = nil }
        }
    }

    // MARK: Status card

    private struct Status {
        var title: String
        var subtitle: String
        var progress: Double?
        var body: String
        var cta: String
        var ctaIsPrimary: Bool
        var ctaAction: CTA
    }

    private enum CTA { case keepPro, comparePlans, manage }

    private var status: Status {
        let current = store.current
        let counters = AIUsageCounters.load()
        switch current.source {
        case .trial, .promo:
            let end = current.timeBoxedGrantEnd ?? .now
            let daysLeft = max(0, Calendar.current.dateComponents([.day], from: .now, to: end).day ?? 0)
            let isPromo = current.source == .promo
            let total = 14.0
            let filled = counters.expensesFilled
            return Status(
                title: isPromo ? "Tula \(current.plan.displayName) · launch code" : "Tula Pro · free trial",
                subtitle: isPromo
                    ? "Until \(end.formatted(.dateTime.day().month(.abbreviated))) · no card needed"
                    : "\(daysLeft) of 14 days left · no card needed",
                progress: isPromo ? nil : min(1, max(0, 1 - Double(daysLeft) / total)),
                body: (filled > 0 ? "Tula AI filled \(filled) expenses for you so far. " : "")
                    + "When it ends you move to Free — nothing is lost.",
                cta: "Keep Pro · \(AppServices.proYearlyPriceLine())",
                ctaIsPrimary: true,
                ctaAction: .keepPro
            )
        case .free:
            return Status(
                title: "Tula Free",
                subtitle: "Logging, bank alerts and Catch Up included",
                progress: nil,
                body: "Plus adds unlimited budgets, full history, PDF reports and Tula AI for receipts and entries. Pro adds up to \(PlanLimits.pro.scanPerMonth) scans a month and private expenses.",
                cta: "Compare plans",
                ctaIsPrimary: false,
                ctaAction: .comparePlans
            )
        case .override:
            return Status(
                title: "Tula \(current.plan.displayName) · granted",
                subtitle: current.expiresAt.map { "Until \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "No end date",
                progress: nil,
                body: usageLine(current),
                cta: "Compare plans",
                ctaIsPrimary: false,
                ctaAction: .comparePlans
            )
        case .store:
            let term = (purchases.activeProductID?.contains("yearly") ?? false) ? "yearly" : "monthly"
            let renewal: String
            if let date = purchases.expirationDate ?? current.expiresAt {
                let verb = purchases.willRenew ? "Renews" : "Ends"
                renewal = "\(verb) \(date.formatted(date: .abbreviated, time: .omitted))"
            } else {
                renewal = "Active"
            }
            return Status(
                title: "Tula \(current.plan.displayName) · \(term)",
                subtitle: renewal,
                progress: nil,
                body: usageLine(current) + "\nManage or cancel any time in the App Store.",
                cta: "Manage subscription",
                ctaIsPrimary: false,
                ctaAction: .manage
            )
        }
    }

    private func usageLine(_ current: Entitlements) -> String {
        guard current.plan > .free else { return "" }
        let lines = ["Receipts: " + AILimitCopy.scansLine(current),
                     "AI entries: " + AILimitCopy.entriesLine(current),
                     AILimitCopy.fairUseLine(current)]
        return lines.compactMap { $0 }.joined(separator: "\n")
    }

    private var statusCard: some View {
        let status = self.status
        return Card {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(alignment: .top, spacing: Spacing.md) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.tulaBrandFallback.opacity(0.14))
                            .frame(width: 40, height: 40)
                        Image(systemName: "crown.fill")
                            .foregroundStyle(Color.tulaBrandFallback)
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status.title).font(.tula(.headline))
                        Text(status.subtitle)
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                    }
                }
                if let progress = status.progress {
                    ProgressView(value: progress)
                        .tint(Color.tulaBrandFallback)
                        .accessibilityLabel("Trial progress")
                }
                if !status.body.isEmpty {
                    Text(status.body)
                        .font(.tula(.subheadline))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    Haptics.tap()
                    switch status.ctaAction {
                    case .keepPro:
                        paywallPlan = .pro
                        showingPaywall = true
                    case .comparePlans:
                        paywallPlan = store.current.plan == .plus ? .pro : .plus
                        showingPaywall = true
                    case .manage:
                        manageSubscription()
                    }
                } label: {
                    Text(status.cta)
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(status.ctaIsPrimary ? Color.onBrand : Color.tulaBrandFallback)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                                .fill(status.ctaIsPrimary ? Color.tulaBrandFallback : Color.tulaBrandFallback.opacity(0.14))
                        )
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))
            }
        }
    }

    // MARK: Usage

    private func usageRow(_ resource: LimitedResource, count: Int) -> some View {
        let max = store.current.limits.value(for: resource)
        let atLimit = max >= 0 && count >= max
        return HStack {
            Label(resource.pluralNoun.capitalized, systemImage: resource.systemImage)
            Spacer()
            Text(max < 0 ? "\(count)" : "\(count) of \(max)")
                .monospacedDigit()
                .foregroundStyle(atLimit ? Color.tulaBrandFallback : Color.secondary)
                .fontWeight(atLimit ? .semibold : .regular)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Promo card (intro offer, caps per contract)

    private var showsPromoCard: Bool {
        guard !promoCardDismissed, purchases.storePlan != .pro, store.current.source != .override else { return false }
        return purchases.package(.proYearly)?.intro != nil
    }

    private var promoCard: some View {
        let pro = purchases.package(.proYearly)
        let introPrice = pro?.intro?.localizedPrice ?? "₹1,049"
        let regular = pro?.localizedPrice ?? "₹1,299"
        let perDay = pro.flatMap { package in
            package.intro.map { PerDayFraming.under(yearlyPrice: $0.price, currencyCode: package.currencyCode) }
        } ?? "under ₹3/day"
        return HStack(alignment: .center, spacing: Spacing.md) {
            Image(systemName: "flame.fill")
                .font(.tula(.title3))
                .foregroundStyle(Color.tulaBrandFallback)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Pro yearly · \(introPrice) for the first year")
                    .font(.tula(.subheadline, weight: .semibold))
                Text("Then \(regular)/yr · \(perDay)")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Claim") {
                paywallPlan = .pro
                showingPaywall = true
            }
            .font(.tula(.subheadline, weight: .semibold))
            .buttonStyle(.borderedProminent)
            .tint(Color.tulaBrandFallback)
            Button {
                withAnimation { promoCardDismissed = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss offer")
        }
        .padding(Spacing.lg)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaBrandFallback.opacity(0.10))
        )
    }

    // MARK: Rows / actions

    private func row(_ title: String, icon: String, trailing: AnyView? = nil,
                     action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack {
                Label(title, systemImage: icon)
                    .foregroundStyle(.primary)
                Spacer()
                if let trailing {
                    trailing
                } else {
                    Image(systemName: "chevron.right")
                        .font(.tula(.caption2, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Customer Center when available (cancel, refund, plan change in-app);
    /// Apple's manage-subscriptions sheet otherwise.
    private func manageSubscription() {
        if purchases.opensCustomerCenter {
            showingCustomerCenter = true
        } else {
            Task { await purchases.showManageSubscriptions() }
        }
    }

    private func restore() {
        isRestoring = true
        Task {
            defer { isRestoring = false }
            do {
                let found = try await purchases.restore()
                await AppServices.shared.refreshEntitlements(force: true)
                message = found ? "Purchases restored." : "No active subscription found for this Apple Account."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
