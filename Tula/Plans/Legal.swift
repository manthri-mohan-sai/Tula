//
//  Legal.swift
//  Tula
//
//  Terms / Privacy links (one base URL) and the accepted-terms version.
//

import Foundation

enum TulaLegal {
    /// Change here to move the legal pages.
    static let baseURLString = "https://tula-balance-spend.web.app"
    /// Bump when the Terms change; users who accepted an older version see
    /// a one-time "We've updated our Terms" sheet.
    static let currentTermsVersion = "2027-01-01"

    static let acceptedVersionKey = "legal.acceptedTermsVersion"

    static var termsURL: URL { url(path: "/terms") }
    static var privacyURL: URL { url(path: "/privacy") }

    /// "Learn more" help pages for features, on the same site.
    static var recurringHelpURL: URL { url(path: "/help/recurring") }
    static var renewalsHelpURL: URL { url(path: "/help/renewals") }
    static var deliveriesHelpURL: URL { url(path: "/help/deliveries") }
    static var lendBorrowHelpURL: URL { url(path: "/help/lend-borrow") }
    static var moneyBackHelpURL: URL { url(path: "/help/money-back") }
    static var bankAlertsHelpURL: URL { url(path: "/help/bank-alerts") }
    static var vaultHelpURL: URL { url(path: "/help/vault") }
    static var budgetsHelpURL: URL { url(path: "/help/budgets") }
    static var catchUpHelpURL: URL { url(path: "/help/catch-up") }
    static var accountsHelpURL: URL { url(path: "/help/accounts") }
    static var privacyHelpURL: URL { url(path: "/help/privacy") }

    private static func url(path: String) -> URL {
        URL(string: baseURLString + path) ?? URL(fileURLWithPath: "/")
    }

    static var acceptedVersion: String? {
        UserDefaults.standard.string(forKey: acceptedVersionKey)
    }

    static func recordAcceptance() {
        UserDefaults.standard.set(currentTermsVersion, forKey: acceptedVersionKey)
    }

    /// The Terms that explained usage counts.
    private static let usageCountsVersion = "2027-01-01"

    /// Versions are dates, so a later one includes it.
    static var hasAcceptedUsageCounts: Bool { (acceptedVersion ?? "") >= usageCountsVersion }

    /// Existing users (onboarding done) who haven't seen this version yet.
    static func needsUpdatedTermsNotice(onboardingComplete: Bool) -> Bool {
        onboardingComplete && acceptedVersion != currentTermsVersion
    }
}
