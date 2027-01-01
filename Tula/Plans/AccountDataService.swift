//
//  AccountDataService.swift
//  Tula
//
//  "Export all my data" (ZIP: records JSON, expenses CSV, receipt images,
//  server account JSON, README) and "Delete account" (App Store 5.1.1(v)):
//  server deletion, RevenueCat / Firebase sign-out, full local wipe.
//

import Foundation
import SwiftData
import UserNotifications
import WidgetKit

// MARK: - Manifest (pure)

nonisolated struct ExportManifest: Equatable, Sendable {
    nonisolated struct ReceiptInput: Equatable, Sendable {
        let id: UUID
        let date: Date
    }

    static let recordsFile = "tula-data.json"
    static let csvFile = "expenses.csv"
    static let accountFile = "account.json"
    static let readmeFile = "README.txt"

    var files: [String]
    var receiptFiles: [UUID: String]
    var readme: String

    /// Every receipt gets a unique, filesystem-safe name:
    /// `receipts/2026-12-11_1A2B3C4D.jpg`.
    static func receiptFileName(id: UUID, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        let shortID = id.uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        return "receipts/\(formatter.string(from: date))_\(shortID).jpg"
    }

    static func make(includesRecords: Bool,
                     receipts: [ReceiptInput],
                     sharedReceiptFiles: [String],
                     includesServerData: Bool,
                     tulaID: String?,
                     exportedAt: Date) -> ExportManifest {
        var files: [String] = [readmeFile]
        if includesRecords { files.append(recordsFile) }
        files.append(csvFile)
        if includesServerData { files.append(accountFile) }

        var receiptFiles: [UUID: String] = [:]
        for receipt in receipts {
            let name = receiptFileName(id: receipt.id, date: receipt.date)
            receiptFiles[receipt.id] = name
            files.append(name)
        }
        let shared = sharedReceiptFiles.map { "receipts/shared/\($0)" }
        files.append(contentsOf: shared)

        var lines: [String] = [
            "Tula — all my data",
            "Exported: \(ISO8601DateFormatter().string(from: exportedAt))",
        ]
        if let tulaID { lines.append("Tula ID: \(tulaID)") }
        lines.append("")
        lines.append("Contents")
        lines.append("- \(csvFile): every expense, readable in Excel or Numbers.")
        if includesRecords {
            lines.append("- \(recordsFile): every account, category, expense, transfer, budget and rule, as JSON.")
        }
        if includesServerData {
            lines.append("- \(accountFile): what Tula's servers hold about you (plan, trial, usage).")
        } else {
            lines.append("- No server data: this device wasn't connected to a Tula account.")
        }
        lines.append("- receipts/: \(receipts.count + shared.count) receipt image(s).")
        lines.append("")
        lines.append("Your data stays yours. Export, backup and delete are free on every plan.")

        return ExportManifest(files: files, receiptFiles: receiptFiles, readme: lines.joined(separator: "\n"))
    }
}

// MARK: - Export

enum AccountDataExporter {
    /// Builds the export and returns the ZIP's URL (in the temp directory).
    /// Private expenses and the vault are left out unless `includePrivate`.
    static func export(context: ModelContext, currencyCode: String, includePrivate: Bool = false) async throws -> URL {
        let services = AppServices.shared
        var serverData: Data?
        if services.backend.isConfigured {
            serverData = try? await services.backend.exportAccount()
        }

        let fm = FileManager.default
        let stamp = Date.now.formatted(.iso8601.year().month().day())
        let root = fm.temporaryDirectory.appendingPathComponent("Tula Export \(stamp)", isDirectory: true)
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("receipts/shared", isDirectory: true),
                               withIntermediateDirectories: true)

        let scope = PrivacyScope.make(in: context)
        let allExpenses = (try? context.fetch(FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
        let expenses = ExportPrivacy.filter(allExpenses, includePrivate: includePrivate) { scope.isPrivate($0) }
        let records = try? BackupManager.exportPlainJSON(from: context, excluding: includePrivate ? nil : scope)
        let receiptExpenses = expenses.filter { $0.receiptImageData != nil }
        let sharedDir = SharedStorage.receiptsDirectoryURL
        let sharedFiles = sharedDir.flatMap { try? fm.contentsOfDirectory(atPath: $0.path) } ?? []

        let manifest = ExportManifest.make(
            includesRecords: records != nil,
            receipts: receiptExpenses.map { ExportManifest.ReceiptInput(id: $0.id, date: $0.date) },
            sharedReceiptFiles: sharedFiles,
            includesServerData: serverData != nil,
            tulaID: services.tulaID,
            exportedAt: .now
        )

        try Data(manifest.readme.utf8).write(to: root.appendingPathComponent(ExportManifest.readmeFile))
        if let records {
            try records.write(to: root.appendingPathComponent(ExportManifest.recordsFile))
        }
        let csvURL = try ExportManager.export(expenses: expenses, range: .allTime, format: .csv,
                                              currencyCode: currencyCode)
        try fm.copyItem(at: csvURL, to: root.appendingPathComponent(ExportManifest.csvFile))
        if let serverData {
            try serverData.write(to: root.appendingPathComponent(ExportManifest.accountFile))
        }
        for expense in receiptExpenses {
            guard let data = expense.receiptImageData,
                  let name = manifest.receiptFiles[expense.id] else { continue }
            try data.write(to: root.appendingPathComponent(name))
        }
        if let sharedDir {
            for file in sharedFiles {
                try? fm.copyItem(at: sharedDir.appendingPathComponent(file),
                                 to: root.appendingPathComponent("receipts/shared/\(file)"))
            }
        }

        let zipURL = fm.temporaryDirectory.appendingPathComponent("Tula Export \(stamp).zip")
        try zip(folder: root, to: zipURL)
        try? fm.removeItem(at: root)
        return zipURL
    }

    /// Zips a folder with Foundation only: a coordinated read with
    /// `.forUploading` hands back a temporary ZIP of the directory.
    static func zip(folder: URL, to destination: URL) throws {
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading],
                                       error: &coordinationError) { zippedURL in
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: zippedURL, to: destination)
            } catch {
                copyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
    }
}

// MARK: - Deletion

enum AccountDeletion {
    /// Deletes the server account (if any), signs out everywhere and wipes
    /// this device. The caller returns the user to onboarding.
    static func deleteEverything(context: ModelContext) async throws {
        let services = AppServices.shared
        if services.backend.isConfigured {
            // Must succeed first: if RevenueCat deletion fails the server
            // deletes nothing and answers `unavailable` — safe to retry.
            try await services.backend.deleteAccount()
        }
        await PushCenter.shared.forget()
        await services.purchases.logOut()
        try? services.backend.signOut()
        try wipeLocalData(context: context)
        await services.restartAfterDeletion()
    }

    static func wipeLocalData(context: ModelContext) throws {
        try BackupManager.deleteAllRecords(in: context)

        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()

        removeFiles()
        KeychainStore.wipeAllItems()

        if let bundleID = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
        }
        UserDefaults(suiteName: SharedStorage.appGroupID)?.removePersistentDomain(forName: SharedStorage.appGroupID)

        // Fresh install state: default categories back, onboarding held
        // until the caller has dismissed Settings (it flips this to false).
        SeedData.installIfNeeded(into: context)
        UserDefaults.standard.set(true, forKey: "seedDataInstalled")
        UserDefaults.standard.set(true, forKey: "onboardingComplete")

        WidgetRefresh.refresh(using: context)
        WidgetCenter.shared.reloadAllTimelines()
    }

    private static func removeFiles() {
        let fm = FileManager.default
        var directories: [URL] = [fm.temporaryDirectory]
        directories += fm.urls(for: .documentDirectory, in: .userDomainMask)
        directories += fm.urls(for: .cachesDirectory, in: .userDomainMask)
        for directory in directories {
            let items = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for item in items { try? fm.removeItem(at: item) }
        }
        // App Group: everything except the live SwiftData store (emptied
        // above through the context) and the preferences folder.
        guard let group = SharedStorage.sharedContainerURL else { return }
        let items = (try? fm.contentsOfDirectory(at: group, includingPropertiesForKeys: nil)) ?? []
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix("Tula.store") || name == "Library" { continue }
            try? fm.removeItem(at: item)
        }
        let groupCaches = group.appendingPathComponent("Library/Caches", isDirectory: true)
        let cached = (try? fm.contentsOfDirectory(at: groupCaches, includingPropertiesForKeys: nil)) ?? []
        for item in cached { try? fm.removeItem(at: item) }
    }
}
