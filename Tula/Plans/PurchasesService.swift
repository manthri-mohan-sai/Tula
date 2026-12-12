//
//  PurchasesService.swift
//  Tula
//
//  RevenueCat wrapper. Views see only `PlanPackage` values; RevenueCat types
//  never leave this file (RevenueCatScreens.swift hosts the RevenueCatUI
//  views). Without the SDK or without `RevenueCatAPIKey` in Info.plist,
//  `isAvailable` is false and the custom paywall says purchases are
//  unavailable.
//

import Foundation
import Observation
import UIKit
#if canImport(RevenueCat)
import RevenueCat
#endif

// MARK: - Value types for the UI

nonisolated enum PlanTerm: String, Sendable {
    case monthly, yearly
}

/// One purchasable option. Custom package ids from CONTRACT.md.
nonisolated struct PlanPackage: Identifiable, Equatable, Sendable {
    nonisolated enum Kind: String, CaseIterable, Sendable {
        case plusMonthly = "plus_monthly"
        case plusYearly = "plus_yearly"
        case proMonthly = "pro_monthly"
        case proYearly = "pro_yearly"

        var plan: PlanTier {
            switch self {
            case .plusMonthly, .plusYearly: return .plus
            case .proMonthly, .proYearly: return .pro
            }
        }

        var term: PlanTerm {
            switch self {
            case .plusMonthly, .proMonthly: return .monthly
            case .plusYearly, .proYearly: return .yearly
            }
        }

        static func kind(plan: PlanTier, term: PlanTerm) -> Kind? {
            allCases.first { $0.plan == plan && $0.term == term }
        }
    }

    nonisolated struct IntroOffer: Equatable, Sendable {
        var price: Decimal
        var localizedPrice: String
        /// Number of billing periods the intro price applies to.
        var periods: Int
    }

    var kind: Kind
    var price: Decimal
    var localizedPrice: String
    var currencyCode: String?
    /// Present only when the store offers an intro price AND this Apple ID
    /// is eligible for it — the struck-through anchor shows only then.
    var intro: IntroOffer?

    var id: String { kind.rawValue }

    /// Contract prices, shown when the store can't be reached so the paywall
    /// still explains the plans (purchase is disabled in that state).
    static let contractFallback: [PlanPackage] = [
        PlanPackage(kind: .plusMonthly, price: 59, localizedPrice: "₹59", currencyCode: "INR", intro: nil),
        PlanPackage(kind: .plusYearly, price: 499, localizedPrice: "₹499", currencyCode: "INR", intro: nil),
        PlanPackage(kind: .proMonthly, price: 99, localizedPrice: "₹99", currencyCode: "INR", intro: nil),
        PlanPackage(kind: .proYearly, price: 1299, localizedPrice: "₹1,299", currencyCode: "INR", intro: nil),
    ]
}

nonisolated enum PurchaseOutcome: Equatable, Sendable {
    case purchased
    case cancelled
}

nonisolated enum PurchaseFailure: Error, LocalizedError, Equatable, Sendable {
    case unavailable
    case packageMissing
    case store(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Purchases aren't available right now."
        case .packageMissing: return "This plan isn't available in your region yet."
        case .store(let message): return message
        }
    }
}

/// Per-day framing used on the paywall (CONTRACT.md "Prices").
nonisolated enum PerDayFraming {
    /// "about ₹1.4/day" — rounded to one decimal.
    static func about(yearlyPrice: Decimal, currencyCode: String?) -> String {
        let perDay = (yearlyPrice as NSDecimalNumber).doubleValue / 365
        let rounded = (perDay * 10).rounded() / 10
        return "about \(format(rounded, currencyCode: currencyCode))/day"
    }

    /// "under ₹2.5/day" — rounded *up* to one decimal so it stays true.
    static func under(yearlyPrice: Decimal, currencyCode: String?) -> String {
        let perDay = (yearlyPrice as NSDecimalNumber).doubleValue / 365
        let ceiled = (perDay * 10).rounded(.up) / 10
        return "under \(format(ceiled, currencyCode: currencyCode))/day"
    }

    private static func format(_ value: Double, currencyCode: String?) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode ?? "INR"
        if (currencyCode ?? "INR") == "INR" {
            formatter.locale = Locale(identifier: "en_IN")
        }
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.1f", value)
    }
}

// MARK: - Service

@MainActor
@Observable
final class PurchasesService {
    static let shared = PurchasesService()

    static let offeringID = "default"
    static let plusEntitlement = "tula_plus"
    static let proEntitlement = "tula_pro"
    /// Customer Center needs a RevenueCat Pro/Enterprise plan and a dashboard
    /// configuration. When false, "Manage subscription" opens Apple's sheet.
    static let customerCenterEnabled = true

    private(set) var isConfigured = false
    private(set) var packages: [PlanPackage] = []
    private(set) var isLoadingOfferings = false
    /// Plan from the SDK's local CustomerInfo — instant after a purchase.
    private(set) var storePlan: PlanTier?
    private(set) var hasActiveSubscription = false
    private(set) var activeProductID: String?
    private(set) var expirationDate: Date?
    private(set) var willRenew = false
    private(set) var managementURL: URL?

    /// Forwarded to `EntitlementsStore` by `AppServices`.
    @ObservationIgnored var onStorePlanChange: ((PlanTier?) -> Void)?

    /// RevenueCat `Package` objects by kind (type-erased so no stored
    /// property depends on the SDK being linked).
    @ObservationIgnored private var rcPackages: [PlanPackage.Kind: AnyObject] = [:]
    @ObservationIgnored private var streamTask: Task<Void, Never>?

    private init() {}

    /// `RevenueCatAPIKey` from Info.plist (set via Secrets.xcconfig). An
    /// unexpanded `$(...)` or empty value counts as missing.
    static var apiKey: String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "RevenueCatAPIKey") as? String else {
            return nil
        }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.hasPrefix("$(") else { return nil }
        #if !DEBUG
        // The SDK deliberately crashes a non-DEBUG build configured with a
        // Test Store key. Run without purchases instead of crashing TestFlight.
        guard !key.hasPrefix("test_") else { return nil }
        #endif
        return key
    }

    var isAvailable: Bool { isConfigured }

    /// RevenueCatUI paywall and Customer Center need a configured SDK.
    var usesStoreUI: Bool { isConfigured }

    var opensCustomerCenter: Bool { isConfigured && Self.customerCenterEnabled }

    /// Displayable packages: store ones when loaded, contract prices otherwise.
    var displayPackages: [PlanPackage] {
        packages.isEmpty ? PlanPackage.contractFallback : packages
    }

    func package(_ kind: PlanPackage.Kind) -> PlanPackage? {
        displayPackages.first { $0.kind == kind }
    }

    // MARK: Lifecycle

    /// Configures the SDK once. `appUserID` is the Firebase uid when known;
    /// nil keeps an anonymous RevenueCat id until `logIn` is called.
    func configureIfPossible(appUserID: String?) {
        #if canImport(RevenueCat)
        guard !isConfigured, let key = Self.apiKey else { return }
        #if DEBUG
        Purchases.logLevel = .debug
        #else
        Purchases.logLevel = .warn
        #endif
        Purchases.configure(withAPIKey: key, appUserID: appUserID)
        isConfigured = true
        startCustomerInfoStream()
        #endif
    }

    /// Aligns RevenueCat's app user id with the Firebase uid.
    func logIn(_ uid: String) async {
        #if canImport(RevenueCat)
        guard isConfigured, Purchases.shared.appUserID != uid else { return }
        if let result = try? await Purchases.shared.logIn(uid) {
            apply(result.customerInfo)
        }
        #endif
    }

    func logOut() async {
        #if canImport(RevenueCat)
        guard isConfigured, !Purchases.shared.isAnonymous else { return }
        if let info = try? await Purchases.shared.logOut() {
            apply(info)
        }
        #endif
    }

    // MARK: Offerings

    func loadOfferings() async {
        #if canImport(RevenueCat)
        guard isConfigured, !isLoadingOfferings else { return }
        isLoadingOfferings = true
        defer { isLoadingOfferings = false }
        guard let offerings = try? await Purchases.shared.offerings(),
              let offering = offerings.offering(identifier: Self.offeringID) ?? offerings.current
        else { return }

        var loaded: [PlanPackage] = []
        var byKind: [PlanPackage.Kind: AnyObject] = [:]
        for kind in PlanPackage.Kind.allCases {
            guard let package = Self.package(kind, in: offering) else { continue }
            let product = package.storeProduct
            var intro: PlanPackage.IntroOffer?
            if let discount = product.introductoryDiscount, discount.paymentMode == .payAsYouGo
                || discount.paymentMode == .payUpFront {
                let eligibility = await Purchases.shared.checkTrialOrIntroDiscountEligibility(product: product)
                if eligibility == .eligible {
                    intro = PlanPackage.IntroOffer(price: discount.price,
                                                   localizedPrice: discount.localizedPriceString,
                                                   periods: discount.numberOfPeriods)
                }
            }
            loaded.append(PlanPackage(kind: kind,
                                      price: product.price,
                                      localizedPrice: product.localizedPriceString,
                                      currencyCode: product.currencyCode,
                                      intro: intro))
            byKind[kind] = package
        }
        rcPackages = byKind
        packages = loaded
        #endif
    }

    #if canImport(RevenueCat)
    /// Custom package ids first; a Pro-only offering built with the standard
    /// `$rc_monthly` / `$rc_annual` packages maps to Pro.
    private static func package(_ kind: PlanPackage.Kind, in offering: Offering) -> Package? {
        if let custom = offering.package(identifier: kind.rawValue) { return custom }
        switch kind {
        case .proMonthly: return offering.monthly
        case .proYearly: return offering.annual
        case .plusMonthly, .plusYearly: return nil
        }
    }
    #endif

    // MARK: Purchase / restore

    func purchase(_ kind: PlanPackage.Kind) async throws -> PurchaseOutcome {
        #if canImport(RevenueCat)
        guard isConfigured else { throw PurchaseFailure.unavailable }
        guard let package = rcPackages[kind] as? Package else { throw PurchaseFailure.packageMissing }
        do {
            let result = try await Purchases.shared.purchase(package: package)
            apply(result.customerInfo)
            return result.userCancelled ? .cancelled : .purchased
        } catch {
            throw PurchaseFailure.store(error.localizedDescription)
        }
        #else
        throw PurchaseFailure.unavailable
        #endif
    }

    /// Returns true when an active plan was found.
    func restore() async throws -> Bool {
        #if canImport(RevenueCat)
        guard isConfigured else { throw PurchaseFailure.unavailable }
        do {
            let info = try await Purchases.shared.restorePurchases()
            apply(info)
            return storePlan != nil
        } catch {
            throw PurchaseFailure.store(error.localizedDescription)
        }
        #else
        throw PurchaseFailure.unavailable
        #endif
    }

    /// App Store offer-code redemption sheet.
    func presentCodeRedemptionSheet() {
        #if canImport(RevenueCat)
        if isConfigured {
            Purchases.shared.presentCodeRedemptionSheet()
            return
        }
        #endif
        if let url = URL(string: "https://apps.apple.com/redeem") {
            UIApplication.shared.open(url)
        }
    }

    /// Apple's manage-subscriptions sheet, or the App Store page as fallback.
    func showManageSubscriptions() async {
        #if canImport(RevenueCat)
        if isConfigured {
            do {
                try await Purchases.shared.showManageSubscriptions()
                return
            } catch {
                // Fall through to the URL.
            }
        }
        #endif
        let url = managementURL ?? URL(string: "https://apps.apple.com/account/subscriptions")
        if let url {
            _ = await UIApplication.shared.open(url)
        }
    }

    // MARK: Customer info

    #if canImport(RevenueCat)
    /// RevenueCatUI hands back CustomerInfo after a purchase or restore; apply
    /// it at once rather than waiting for the stream.
    func handle(_ info: CustomerInfo) {
        apply(info)
    }

    private func startCustomerInfoStream() {
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            for await info in Purchases.shared.customerInfoStream {
                self?.apply(info)
            }
        }
    }

    private func apply(_ info: CustomerInfo) {
        let pro = info.entitlements[Self.proEntitlement]
        let plus = info.entitlements[Self.plusEntitlement]
        let active = (pro?.isActive == true) ? pro : ((plus?.isActive == true) ? plus : nil)
        let plan: PlanTier? = (pro?.isActive == true) ? .pro : ((plus?.isActive == true) ? .plus : nil)

        hasActiveSubscription = active != nil
        activeProductID = active?.productIdentifier
        expirationDate = active?.expirationDate
        willRenew = active?.willRenew ?? false
        managementURL = info.managementURL
        if storePlan != plan {
            storePlan = plan
            onStorePlanChange?(plan)
        }
    }
    #endif
}
