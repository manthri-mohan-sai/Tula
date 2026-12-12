//
//  PlanComponents.swift
//  Tula
//
//  Reusable plan UI: the limit sheet (BudgetLimitSheet mockup), the create-
//  form gate, "Paused · Plus" badges and banner, locked pills, the blurred
//  preview used by Stats, and the sensitive-data notice.
//

import SwiftUI

// MARK: - Paywall presentation

extension View {
    /// Presents the plans paywall from wherever the user hit a gate: the
    /// RevenueCat paywall (designed in the dashboard) when the SDK is live,
    /// the custom paywall otherwise.
    func paywallSheet(isPresented: Binding<Bool>, highlight: PlanTier = .plus) -> some View {
        sheet(isPresented: isPresented) {
            if PurchasesService.shared.usesStoreUI {
                StorePaywall()
            } else {
                PlansPaywallView(initialPlan: highlight)
            }
        }
    }
}

// MARK: - Small badges

/// Capsule label like "PRO" or "Paused · Plus".
struct PlanPill: View {
    let text: String
    var systemImage: String? = nil
    var prominent: Bool = false

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.bold))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption2.weight(.bold))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(prominent ? Color.onBrand : Color.tulaBrandFallback)
        .background(
            Capsule().fill(prominent ? Color.tulaBrandFallback : Color.tulaBrandFallback.opacity(0.14))
        )
    }
}

/// Lock pill naming the plan that unlocks something: "🔒 PLUS".
struct LockedPlanPill: View {
    let plan: PlanTier

    var body: some View {
        PlanPill(text: plan.displayName.uppercased(), systemImage: "lock.fill")
            .accessibilityLabel("Requires \(plan.displayName)")
    }
}

/// Marks an item beyond a Free cap after a downgrade.
struct PausedPlanBadge: View {
    var body: some View {
        PlanPill(text: "Paused · Plus", systemImage: "pause.fill")
            .accessibilityLabel("Paused. Editable with Plus.")
    }
}

/// Banner for edit forms of paused items: explains read-only, offers Plus.
struct PausedPlanBanner: View {
    let resource: LimitedResource
    @State private var showingPaywall = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.sm) {
                PausedPlanBadge()
                Spacer()
            }
            Text("This \(resource.singularNoun) is beyond the Free limit. It keeps tracking and stays visible, but it can't be edited on Free. You can still delete it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("See Plus") {
                Haptics.tap()
                showingPaywall = true
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.tulaBrandFallback)
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaBrandFallback.opacity(0.08))
        )
        .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
    }
}

extension LimitedResource {
    var singularNoun: String {
        switch self {
        case .accounts: return "account"
        case .budgets: return "budget"
        case .recurring: return "recurring rule"
        }
    }

    var pluralNoun: String {
        switch self {
        case .accounts: return "accounts"
        case .budgets: return "budgets"
        case .recurring: return "recurring rules"
        }
    }

    var systemImage: String {
        switch self {
        case .accounts: return "creditcard.fill"
        case .budgets: return "chart.pie.fill"
        case .recurring: return "arrow.clockwise.circle.fill"
        }
    }
}

// MARK: - Limit sheet (BudgetLimitSheet mockup)

struct PlanLimitSheet: View {
    let resource: LimitedResource
    let used: Int
    let max: Int

    @Environment(\.dismiss) private var dismiss
    @State private var showingPaywall = false

    private var plusYearlyPrice: String {
        PurchasesService.shared.package(.plusYearly)?.localizedPrice ?? "₹499"
    }

    var body: some View {
        VStack(spacing: Spacing.xl) {
            VStack(spacing: Spacing.sm) {
                Image(systemName: resource.systemImage)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(width: 56, height: 56)
                    .background(Color.tulaBrandFallback.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                Text("Unlimited \(resource.pluralNoun) with Plus")
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                Text("You're tracking \(used) \(resource.pluralNoun) — the Free limit. Plus adds unlimited accounts, budgets and recurring rules, full history and PDF reports.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .firstTextBaseline, spacing: Spacing.md) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text("Your \(min(used, max)) \(resource.pluralNoun) keep working on Free. Nothing is ever locked or deleted.")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(Spacing.lg)
            .background(Color.tulaBackground,
                        in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))

            VStack(spacing: Spacing.sm) {
                Button {
                    Haptics.tap()
                    showingPaywall = true
                } label: {
                    Text("See Plus · \(plusYearlyPrice)/yr")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.tulaBrandFallback,
                                    in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))

                Button("Not now") { dismiss() }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.top, Spacing.xxl)
        .padding(.bottom, Spacing.lg)
        .fittedSheet()
        .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
    }
}

// MARK: - Create-form gate

/// Wraps a "new item" form. When the Free cap is already reached it shows
/// `PlanLimitSheet` instead of the form. The decision is taken once, when
/// the form opens, so saving the item that reaches the cap doesn't swap the
/// form out mid-dismiss.
struct PlanLimitGate<Content: View>: View {
    let resource: LimitedResource
    @State private var decision: PlanAccess
    private let content: () -> Content

    init(resource: LimitedResource, currentCount: Int, isCreating: Bool,
         @ViewBuilder content: @escaping () -> Content) {
        self.resource = resource
        self.content = content
        _decision = State(initialValue: isCreating
            ? EntitlementsStore.shared.limit(resource, current: currentCount)
            : .granted)
    }

    var body: some View {
        if case .softLimit(let used, let max) = decision {
            PlanLimitSheet(resource: resource, used: used, max: max)
        } else {
            content()
        }
    }
}

// MARK: - Blurred preview (Stats history on Free)

struct PlanPreviewLock: ViewModifier {
    let access: PlanAccess
    let title: String
    let message: String
    @State private var showingPaywall = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if let plan = access.requiredPlan, case .preview = access {
            content
                .blur(radius: 8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .overlay(alignment: .top) {
                    VStack(spacing: Spacing.sm) {
                        Image(systemName: "lock.fill")
                            .font(.title3)
                            .foregroundStyle(Color.tulaBrandFallback)
                            .accessibilityHidden(true)
                        Text(title)
                            .font(.headline)
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            Haptics.tap()
                            showingPaywall = true
                        } label: {
                            Text("See \(plan.displayName)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.onBrand)
                                .padding(.horizontal, Spacing.xl)
                                .frame(minHeight: 44)
                                .background(Color.tulaBrandFallback, in: Capsule())
                        }
                        .buttonStyle(PressableScaleStyle(scale: 0.97))
                    }
                    .padding(Spacing.xl)
                    .frame(maxWidth: .infinity)
                    .tulaGlass(cornerRadius: CornerRadius.large)
                    .padding(.top, Spacing.xxl)
                    .padding(.horizontal, Spacing.lg)
                }
                .paywallSheet(isPresented: $showingPaywall, highlight: plan)
        } else {
            content
        }
    }
}

extension View {
    func planPreviewLock(_ access: PlanAccess, title: String, message: String) -> some View {
        modifier(PlanPreviewLock(access: access, title: title, message: message))
    }
}

// MARK: - Sensitive data notice

/// First time: a dismissible card with the full message. Afterwards: one
/// quiet info line, so the reminder stays without nagging.
struct SensitiveDataNotice: View {
    @AppStorage("sensitiveDataNoticeSeen") private var seen = false

    var body: some View {
        if seen {
            Label(SensitiveDataCopy.short, systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(alignment: .top, spacing: Spacing.sm) {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(Color.tulaBrandFallback)
                    .accessibilityHidden(true)
                Text(SensitiveDataCopy.message)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { seen = true }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(Spacing.md)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                    .fill(Color.tulaBrandFallback.opacity(0.08))
            )
        }
    }
}
