//
//  PrivacyComponents.swift
//  Tula
//
//  Marking things private (with the Pro gate and the unlock needed to
//  un-mark), the "Private" aggregate row and the expense menu items.
//

import SwiftUI
import SwiftData

extension Notification.Name {
    /// Asks `RootTabView` to show the Pro paywall (marking private on Free).
    static let tulaShowPrivacyPaywall = Notification.Name("tula.showPrivacyPaywall")
}

@MainActor
enum PrivacyActions {
    /// New private marks are Pro. Un-marking stays available after a
    /// downgrade so nothing is ever stuck hidden.
    static var canMarkPrivate: Bool {
        EntitlementsStore.shared.access(.privateExpenses).isGranted
    }

    static var canEditVault: Bool {
        EntitlementsStore.shared.access(.privateVault).isGranted
    }

    static func requestPaywall() {
        NotificationCenter.default.post(name: .tulaShowPrivacyPaywall, object: nil)
    }

    /// Gate for turning privacy on (`makePrivate == true`: Pro) or off
    /// (unlock). Returns whether the change may go ahead.
    /// `onNeedsPro` defaults to the root paywall; views presented as
    /// sheets pass their own so the paywall shows on top of them.
    static func authorize(makePrivate: Bool, reason: String,
                          onNeedsPro: @MainActor () -> Void = PrivacyActions.requestPaywall) async -> Bool {
        if makePrivate {
            guard canMarkPrivate else {
                onNeedsPro()
                return false
            }
            return true
        }
        return await PrivacySession.shared.requireUnlock(reason: reason)
    }

    static func setExpensePrivate(_ expense: Expense, _ makePrivate: Bool, context: ModelContext) async {
        guard await authorize(makePrivate: makePrivate, reason: "Unlock to make this expense visible") else { return }
        expense.isPrivate = makePrivate
        didChange(context)
    }

    static func setCategoryPrivate(_ category: Category, _ makePrivate: Bool, context: ModelContext,
                                   onNeedsPro: @MainActor () -> Void = PrivacyActions.requestPaywall) async {
        guard await authorize(makePrivate: makePrivate, reason: "Unlock to make \(category.name) visible",
                              onNeedsPro: onNeedsPro) else { return }
        category.isPrivate = makePrivate
        didChange(context)
    }

    /// Marks every expense from `merchant` private, now and later, through a
    /// user merchant rule. The rule keeps the expense's category so it
    /// doesn't change how the merchant is categorised.
    static func setMerchantPrivate(_ merchant: String, category: Category?, _ makePrivate: Bool,
                                   context: ModelContext,
                                   onNeedsPro: @MainActor () -> Void = PrivacyActions.requestPaywall) async {
        let pattern = merchant.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard pattern.count >= PrivacyScope.minimumPatternLength else { return }
        guard await authorize(makePrivate: makePrivate, reason: "Unlock to make \(merchant) visible",
                              onNeedsPro: onNeedsPro) else { return }
        let rules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        let matching = rules.filter { $0.pattern == pattern || ($0.isPrivate && pattern.contains($0.pattern)) }
        if makePrivate {
            if let rule = matching.first {
                rule.isPrivate = true
            } else {
                let rule = MerchantRule(pattern: pattern, category: category, isUserDefined: true)
                rule.isPrivate = true
                context.insert(rule)
            }
        } else {
            for rule in matching { rule.isPrivate = false }
        }
        didChange(context)
    }

    /// Saves and pushes the new scope everywhere private data can surface.
    static func didChange(_ context: ModelContext) {
        context.safeSave()
        PrivacySession.shared.refreshScope(using: context)
        WidgetRefresh.refresh(using: context)
        MonthlyReportCenter.shared.privacySettingsChanged()
    }
}

// MARK: - "Private" aggregate

/// One line standing in for everything private in a period. Tapping it
/// asks for unlock and reveals private expenses until the next lock.
struct PrivateAggregateRow: View {
    let aggregate: PrivateAggregate
    var period: String? = nil
    @PrimaryCurrency private var currencyCode

    var body: some View {
        Button {
            Haptics.tap()
            Task { await PrivacySession.shared.setPrivateRevealed(true) }
        } label: {
            HStack(spacing: Spacing.md) {
                Image(systemName: PrivateAggregate.iconKey)
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color(hex: PrivateAggregate.colorHex)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(PrivateAggregate.label)
                        .font(.tula(.subheadline, weight: .semibold))
                    Text(subtitle)
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(Currency.format(aggregate.total, code: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
            }
            .padding(Spacing.md)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                    .fill(Color.tulaCardSurface)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Unlock to show private expenses")
    }

    private var subtitle: String {
        let count = aggregate.count == 1 ? "1 expense" : "\(aggregate.count) expenses"
        return [count, period].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Expense menu

/// Context-menu items for an expense: mark / remove private, and make its
/// merchant private.
struct PrivateExpenseMenuItems: View {
    let expense: Expense
    @Environment(\.modelContext) private var context

    var body: some View {
        let session = PrivacySession.shared
        if expense.isPrivate {
            Button {
                Task { await PrivacyActions.setExpensePrivate(expense, false, context: context) }
            } label: {
                Label("Remove from private", systemImage: "lock.open")
            }
        } else if !session.isPrivate(expense) {
            Button {
                Task { await PrivacyActions.setExpensePrivate(expense, true, context: context) }
            } label: {
                Label("Mark private", systemImage: "lock")
            }
        }
        if let merchant = expense.merchant?.trimmingCharacters(in: .whitespacesAndNewlines),
           merchant.count >= PrivacyScope.minimumPatternLength {
            if session.scope.merchantIsPrivate(merchant) {
                Button {
                    Task {
                        await PrivacyActions.setMerchantPrivate(merchant, category: expense.category, false,
                                                                context: context)
                    }
                } label: {
                    Label("Make \u{201C}\(merchant)\u{201D} visible", systemImage: "lock.open")
                }
            } else {
                Button {
                    Task {
                        await PrivacyActions.setMerchantPrivate(merchant, category: expense.category, true,
                                                                context: context)
                    }
                } label: {
                    Label("Always private: \(merchant)", systemImage: "lock.shield")
                }
            }
        }
    }
}

// MARK: - "Private" slice

@MainActor
enum PrivateSlice {
    /// A detached (never inserted) category standing in for private spend
    /// in category breakdowns. Its id is `PrivateAggregate.sliceID`, so taps
    /// on it can be recognised and turned into a reveal.
    static let category: Category = {
        let category = Category(name: PrivateAggregate.label,
                                iconKey: PrivateAggregate.iconKey,
                                colorHex: PrivateAggregate.colorHex)
        category.id = PrivateAggregate.sliceID
        return category
    }()
}
