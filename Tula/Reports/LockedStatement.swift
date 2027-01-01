//
//  LockedStatement.swift
//  Tula
//
//  The month's PDF that goes with the report email. Drawn and locked here, so the
//  server only ever holds a file it has no use for, and only until the email is sent.
//

import Foundation
import PDFKit
import SwiftData

nonisolated enum StatementLock {
    /// What the server takes (CONTRACT.md).
    static let largestFile = 3 * 1024 * 1024

    /// The Tula ID in capitals without the dash, as the email says.
    static func password(tulaID: String) -> String? {
        let password = tulaID.uppercased().filter { $0.isLetter || $0.isNumber }
        return password.count >= 8 ? password : nil
    }

    /// What the server checks before it takes a file.
    static func isLocked(_ pdf: Data) -> Bool {
        pdf.starts(with: Data("%PDF-".utf8)) && pdf.range(of: Data("/Encrypt".utf8)) != nil
    }

    /// The file as it was drawn when that locked it, or locked again by PDFKit.
    static func locked(_ pdf: Data, password: String) -> Data? {
        if isLocked(pdf) { return pdf }
        let again = PDFDocument(data: pdf)?.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption: password, PDFDocumentWriteOption.ownerPasswordOption: password,
        ])
        return again.flatMap { isLocked($0) ? $0 : nil }
    }
}

/// The month's PDF, or why there is none.
enum StatementFile {
    case ready(Data)
    case missing(String)
}

extension MonthlyReportCenter {
    func statementPDF(for report: MonthlyReport, calendar: Calendar = .current) -> StatementFile {
        guard EntitlementsStore.shared.access(.pdfExport).isGranted else { return .missing("the plan on this iPhone doesn't include it") }
        guard let password = AppServices.shared.tulaID.flatMap(StatementLock.password(tulaID:)) else { return .missing("there's no Tula ID yet") }
        guard let day = DayKey.date(from: report.month + "-15", calendar: calendar), let container,
              let all = try? ModelContext(container).fetch(FetchDescriptor<Expense>()) else { return .missing("the expenses couldn't be read") }
        // Whatever the report setting says: an email can be forwarded.
        let shown = ExportPrivacy.filter(all, includePrivate: false) { PrivacySession.shared.isPrivate($0) }
        let drawn = ExportManager.pdf(expenses: shown, range: .monthContaining(day, calendar: calendar), currencyCode: report.currency,
                                      privateLeftOut: shown.count < all.count, password: password)
        guard let data = StatementLock.locked(drawn, password: password) else { return .missing("it couldn't be locked") }
        guard data.count <= StatementLock.largestFile else { return .missing("it's too big to send (\(data.count.formatted(.byteCount(style: .file))))") }
        return .ready(data)
    }
}
