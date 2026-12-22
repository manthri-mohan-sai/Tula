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
    static let currentTermsVersion = "2026-12-11"

    static let acceptedVersionKey = "legal.acceptedTermsVersion"

    static var termsURL: URL { url(path: "/terms") }
    static var privacyURL: URL { url(path: "/privacy") }

    private static func url(path: String) -> URL {
        URL(string: baseURLString + path) ?? URL(fileURLWithPath: "/")
    }

    static var acceptedVersion: String? {
        UserDefaults.standard.string(forKey: acceptedVersionKey)
    }

    static func recordAcceptance() {
        UserDefaults.standard.set(currentTermsVersion, forKey: acceptedVersionKey)
    }

    /// Existing users (onboarding done) who haven't seen this version yet.
    static func needsUpdatedTermsNotice(onboardingComplete: Bool) -> Bool {
        onboardingComplete && acceptedVersion != currentTermsVersion
    }
}
