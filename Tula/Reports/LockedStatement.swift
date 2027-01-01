//
//  LockedStatement.swift
//  Tula
//
//  The month's PDF that goes with the report email. Drawn and locked here, so the
//  server only ever holds a file it has no use for, and only until the email is sent.
//

import Foundation
import SwiftData

nonisolated enum StatementLock {
    /// What the server takes (CONTRACT.md).
    static let largestFile = 3 * 1024 * 1024

    /// The Tula ID in capitals without the dash, as the email says.
    static func password(tulaID: String) -> String? {
        let password = tulaID.uppercased().filter { $0.isLetter || $0.isNumber }
        return password.count >= 8 ? password : nil
    }
}

extension MonthlyReportCenter {
    /// Nil when the plan doesn't include it, the account has no Tula ID yet, or it came out too big to send.
    func statementPDF(for report: MonthlyReport, calendar: Calendar = .current) -> Data? {
        guard EntitlementsStore.shared.access(.pdfExport).isGranted,
              let password = AppServices.shared.tulaID.flatMap(StatementLock.password(tulaID:)),
              let day = DayKey.date(from: report.month + "-15", calendar: calendar),
              let container else { return nil }
        let context = ModelContext(container)
        guard let all = try? context.fetch(FetchDescriptor<Expense>()) else { return nil }
        // Whatever the report setting says: an email can be forwarded.
        let shown = ExportPrivacy.filter(all, includePrivate: false) { PrivacySession.shared.isPrivate($0) }
        let data = ExportManager.pdf(expenses: shown, range: .monthContaining(day, calendar: calendar), currencyCode: report.currency,
                                     privateLeftOut: shown.count < all.count, password: password)
        return data.count <= StatementLock.largestFile ? data : nil
    }
}
