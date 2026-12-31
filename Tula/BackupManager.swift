import Foundation
import SwiftData
import CryptoKit

/// Encrypted backup & restore for Tula's entire data set.
///
/// The export produces a single `.tulabackup` file that's:
/// - JSON-encoded for portability
/// - AES-GCM encrypted with a user-provided passphrase (PBKDF2-derived key)
/// - safely round-trippable: re-importing yields an identical database
///
/// Pattern lifted from Loan Tracker's BackupManager. Two key changes:
/// - More entities (Account, Category, Expense, Transfer, RecurringRule, MerchantRule)
/// - References between entities preserved via stable UUID lookups on restore

// MARK: - DTOs

struct BackupBundle: Codable {
    var schemaVersion: Int = 3
    var exportedAt: Date = .now
    var accounts: [AccountDTO]
    var categories: [CategoryDTO]
    var expenses: [ExpenseDTO]
    var transfers: [TransferDTO]
    var recurringRules: [RecurringRuleDTO]
    var merchantRules: [MerchantRuleDTO]
    /// Added in schema v2. Optional so v1 backups still decode.
    var budgets: [BudgetDTO]?
    /// Lend & borrow ledgers. Optional so older backups still decode.
    var debts: [DebtDTO]? = nil
    /// Shared data model (docs/DATA_MODEL.md): written by both apps since v3.
    var balanceAdjustments: [BalanceAdjustmentDTO]? = nil
    /// Remembered item categories. Optional so older backups still decode.
    var itemRules: [ItemRuleDTO]? = nil
    /// Daily deliveries (milk, newspaper, house help). Optional so older backups still decode.
    var suppliers: [SupplierDTO]? = nil
    /// Insurance, warranties, documents and memberships. Optional so older backups still decode.
    var renewals: [RenewalDTO]? = nil
    /// Files kept with renewals. Optional so older backups still decode; Android ignores it.
    var renewalAttachments: [RenewalAttachmentDTO]? = nil
    /// Records sync hadn't sent when this was made: lowercase id → edit time
    /// (epoch ms). Read when a restore is followed by joining sync.
    var editTimes: [String: Int64]? = nil
}

struct AccountDTO: Codable {
    let id: UUID
    let name: String
    let kind: String
    let currencyCode: String
    let iconKey: String
    let colorHex: String
    let isArchived: Bool
    let sortOrder: Int
    let createdAt: Date
    let creditLimit: Double?
    let openingBalance: Double
    let last4Digits: String?     // Added in schema v2
    var isVault: Bool? = nil     // Privacy fields: optional so older backups decode
    var isPayLater: Bool? = nil  // Optional so older backups decode
}

struct CategoryDTO: Codable {
    let id: UUID
    let name: String
    let iconKey: String
    let colorHex: String
    let isArchived: Bool
    let sortOrder: Int
    let createdAt: Date
    var isPrivate: Bool? = nil
    /// The person's own subcategories and the removed ones; written when not empty.
    var customSubcategories: [String]? = nil
    var removedSubcategories: [String]? = nil
}

struct ExpenseDTO: Codable {
    let id: UUID
    let amount: Double
    let date: Date
    let merchant: String?
    let note: String?
    let rawInput: String?
    let source: String
    let createdAt: Date
    let categoryID: UUID?
    let accountID: UUID?
    let recurringRuleID: UUID?
    /// Receipt image JPEG data. Optional so v1 backups (without images) decode.
    let receiptImageData: Data?
    var isPrivate: Bool? = nil
    /// Optional so older backups decode; nil there means "not accepted".
    var reviewedAt: Date? = nil
    var tax: Double? = nil
    var discount: Double? = nil
    var lineItems: [LineItemDTO]? = nil
    /// Sync only: the photo synced through Cloud Storage (contract v3.0). Backups carry the bytes instead.
    var receipt: ReceiptRefDTO? = nil
    /// Money coming back for the bill; nil when none.
    var reimbursement: ReimbursementDTO? = nil
}

/// `kind`: "work" | "refund". `expected` nil = the whole amount. `received`,
/// `receivedAt` and `accountID` are set once the money came back.
struct ReimbursementDTO: Codable, Equatable {
    let kind: String
    var payer: String? = nil
    var expected: Double? = nil
    var received: Double? = nil
    var receivedAt: Date? = nil
    var accountID: UUID? = nil

    @MainActor
    static func from(_ e: Expense) -> ReimbursementDTO? {
        guard let kind = e.reimburseKind else { return nil }
        return ReimbursementDTO(kind: kind, payer: e.reimbursePayer, expected: e.reimburseExpected,
                                received: e.reimbursedAmount, receivedAt: e.reimbursedAt,
                                accountID: e.reimbursedToAccountID)
    }

    @MainActor
    static func apply(_ dto: ReimbursementDTO?, to e: Expense) {
        e.reimburseKind = dto?.kind
        e.reimbursePayer = dto?.payer
        e.reimburseExpected = dto?.expected
        e.reimbursedAmount = dto?.received
        e.reimbursedAt = dto?.receivedAt
        e.reimbursedToAccountID = dto?.accountID
    }
}

struct LineItemDTO: Codable {
    let id: UUID
    let name: String
    let price: Double?
    let createdAt: Date
    /// Written only when more than 1; older versions don't have it and read 1.
    var quantity: Int? = nil
    /// The item's own category when not the expense's; nil = the expense's.
    var categoryID: UUID? = nil
    var subcategory: String? = nil
}

/// Shared data model `supplier`: `marks` and `priceChanges` are keyed by `yyyy-MM-dd`.
struct SupplierDTO: Codable {
    let id: UUID
    let name: String
    var item: String? = nil
    let price: Double
    var billing: String? = nil
    var weekdaysMask: Int? = nil
    let startDate: Date
    var isPaused: Bool? = nil
    var categoryID: UUID? = nil
    var subcategory: String? = nil
    var accountID: UUID? = nil
    var marks: [String: Int]? = nil
    var priceChanges: [String: Double]? = nil
    var settledThrough: Date? = nil
    var iconKey: String? = nil
    var colorHex: String? = nil
    // Timing, kind and leaves (optional: older builds send none and ignore them).
    var kind: String? = nil
    var timing: String? = nil
    var fixedTime: Int? = nil
    var windowStart: Int? = nil
    var windowEnd: Int? = nil
    var checkInEnabled: Bool? = nil
    var allowedLeaves: Int? = nil
    var leaveDeduction: Double? = nil
    /// `yyyy-MM-dd` → when that day was marked.
    var markTimes: [String: Date]? = nil
    /// `yyyy-MM-dd`; empty when it settles up, absent from a build that doesn't know daily logging.
    var loggedFrom: String? = nil
    let createdAt: Date
    let updatedAt: Date

    @MainActor
    static func from(_ s: Supplier) -> SupplierDTO {
        SupplierDTO(id: s.id, name: s.name, item: s.item.isEmpty ? nil : s.item, price: s.price, billing: s.billing,
                    weekdaysMask: s.weekdaysMask, startDate: s.startDate, isPaused: s.isPaused ? true : nil,
                    categoryID: s.categoryID, subcategory: s.subcategory, accountID: s.accountID,
                    marks: s.marks.isEmpty ? nil : s.marks, priceChanges: s.priceChanges.isEmpty ? nil : s.priceChanges,
                    settledThrough: s.settledThrough, iconKey: s.iconKey, colorHex: s.colorHex,
                    kind: s.kind, timing: s.timing, fixedTime: s.fixedTime, windowStart: s.windowStart, windowEnd: s.windowEnd,
                    checkInEnabled: s.checkInEnabled, allowedLeaves: s.allowedLeaves, leaveDeduction: s.leaveDeduction,
                    markTimes: s.markTimes.isEmpty ? nil : s.markTimes, loggedFrom: s.loggedFrom ?? "",
                    createdAt: s.createdAt, updatedAt: s.updatedAt)
    }

    @MainActor
    func apply(to s: Supplier) {
        s.name = name
        s.item = item ?? ""
        s.price = price
        s.billing = billing ?? SupplierBilling.perDelivery.rawValue
        s.weekdaysMask = weekdaysMask ?? 127
        s.startDate = startDate
        s.isPaused = isPaused ?? false
        s.categoryID = categoryID
        s.subcategory = subcategory
        s.accountID = accountID
        s.marks = marks ?? [:]
        s.priceChanges = priceChanges ?? [:]
        s.settledThrough = settledThrough
        // A record from a build that doesn't know icons or colours carries none: keep what was picked here.
        if let iconKey { s.iconKey = iconKey }
        if let colorHex { s.colorHex = colorHex }
        // `kind` marks a build that knows timing and leaves: only then are its
        // nils real (a cleared time), else keep what was set here.
        if let kind {
            s.kind = kind
            s.timing = timing ?? SupplierTiming.varies.rawValue
            s.fixedTime = fixedTime
            s.windowStart = windowStart
            s.windowEnd = windowEnd
            s.checkInEnabled = checkInEnabled ?? true
            s.allowedLeaves = allowedLeaves
            s.leaveDeduction = leaveDeduction
            s.markTimes = markTimes ?? [:]
        }
        if let loggedFrom { s.loggedFrom = loggedFrom.isEmpty ? nil : loggedFrom }
        s.createdAt = createdAt
        s.updatedAt = updatedAt
    }
}

/// Same keys as Android's `RenewalDto`.
struct RenewalDTO: Codable {
    let id: UUID
    var kind: String = RenewalKind.insurance.rawValue
    let title: String
    var provider: String? = nil
    var cover: String? = nil
    let endDate: Date
    var amount: Double? = nil
    var expenseID: UUID? = nil
    var note: String? = nil
    var closedAt: Date? = nil
    let createdAt: Date
    var updatedAt: Date? = nil
    var typeName: String? = nil
    var reminderOffsets: [Int]? = nil

    @MainActor
    static func from(_ r: Renewal) -> RenewalDTO {
        RenewalDTO(id: r.id, kind: r.kind, title: r.title, provider: r.provider, cover: r.cover, endDate: r.endDate,
                   amount: r.amount, expenseID: r.expenseID, note: r.note, closedAt: r.closedAt,
                   createdAt: r.createdAt, updatedAt: r.updatedAt, typeName: r.typeName,
                   reminderOffsets: r.reminderOffsets)
    }

    @MainActor
    func apply(to r: Renewal) {
        r.kind = kind
        r.title = title
        r.provider = provider
        r.cover = cover
        r.endDate = endDate
        r.amount = amount
        r.expenseID = expenseID
        r.note = note
        r.closedAt = closedAt
        r.typeName = typeName
        // A record without the field comes from an app that doesn't know it yet (Android, older
        // backups); it must not wipe a choice made here.
        if let reminderOffsets { r.reminderOffsets = reminderOffsets }
        r.createdAt = createdAt
        r.updatedAt = updatedAt ?? createdAt
    }
}

struct ItemRuleDTO: Codable {
    let id: UUID
    let pattern: String
    let categoryID: UUID?
    let subcategory: String?
    let createdAt: Date
    let updatedAt: Date
}

struct BalanceAdjustmentDTO: Codable {
    let id: UUID
    let accountID: UUID
    let delta: Double
    let resultingBalance: Double
    let date: Date
    let note: String?
    let source: String
    let createdAt: Date
}

struct TransferDTO: Codable {
    let id: UUID
    let amount: Double
    let date: Date
    let note: String?
    let kind: String
    let createdAt: Date
    let fromAccountID: UUID?
    let toAccountID: UUID?
    let recurringRuleID: UUID?
}

struct RecurringRuleDTO: Codable {
    let id: UUID
    let name: String
    let amount: Double
    let kind: String
    let frequency: String?     // Optional for backward compatibility with old backups
    let dayOfMonth: Int
    let startDate: Date
    let endDate: Date?
    let isPaused: Bool
    let note: String?
    let createdAt: Date
    let lastGeneratedDate: Date?
    let categoryID: UUID?
    let accountID: UUID?
    let fromAccountID: UUID?
    let toAccountID: UUID?
    // v2 fields — optional so v1 backups decode cleanly
    let weekdaysMask: Int?
    let customInterval: Int?
    let customUnitRaw: String?
    let pausedUntil: Date?
    let merchant: String?
    let hasSpecificTime: Bool?
    let confirmationRequired: Bool?
    let isVariable: Bool?
    // Bill fields — optional so pre-bill backups decode cleanly
    let isBill: Bool?
    let dueDayOfMonth: Int?
    let reminderDaysBefore: Int?
    let lastPaidDate: Date?
    var isEMI: Bool? = nil
    var installmentTotal: Int? = nil
    var notify: Bool? = nil
}

struct MerchantRuleDTO: Codable {
    let id: UUID
    let pattern: String
    let isUserDefined: Bool
    let createdAt: Date
    let categoryID: UUID?
    let accountID: UUID?
    var isPrivate: Bool? = nil
}

struct DebtDTO: Codable {
    let id: UUID
    let person: String
    let direction: String
    let note: String?
    let createdAt: Date
    let settledAt: Date?
    let remindAt: Date?
    let matchKeys: [String]
    let entries: [DebtEntryDTO]
}

struct DebtEntryDTO: Codable {
    let id: UUID
    let amount: Double
    let date: Date
    let kind: String
    let note: String?
    let createdAt: Date
    let rawInput: String?
    let accountID: UUID?
}

struct BudgetDTO: Codable {
    let id: UUID
    let amount: Double
    let periodRaw: String
    let startDate: Date
    let isActive: Bool
    let createdAt: Date
    let categoryID: UUID?
    var isVault: Bool? = nil
}

// MARK: - Backup Manager

nonisolated enum BackupError: LocalizedError, Equatable {
    case noData
    case encryptionFailed
    case decryptionFailed
    case malformedBackup
    case wrongPassphrase

    var errorDescription: String? {
        switch self {
        case .noData: return "No data to back up."
        case .encryptionFailed: return "Could not encrypt the backup."
        case .decryptionFailed: return "Could not decrypt the backup."
        case .malformedBackup: return "This file isn't a valid Tula backup."
        case .wrongPassphrase: return "Wrong passphrase. Try again."
        }
    }
}

enum BackupManager {

    // MARK: - Auto Backup

    private static let autoBackupDir = "AutoBackups"
    private static let maxAutoBackups = 7
    private static let lastAutoBackupKey = "lastAutoBackupDate"
    private static let customBackupBookmarkKey = "autoBackupBookmarkData"

    /// Saves a security-scoped bookmark for the user-selected backup folder.
    static func setCustomBackupDirectory(_ url: URL) -> Bool {
        guard url.startAccessingSecurityScopedResource() else { return false }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let bookmarkData = try url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmarkData, forKey: customBackupBookmarkKey)
            return true
        } catch {
            return false
        }
    }

    /// Clears the custom backup directory, reverting to the default Documents path.
    static func clearCustomBackupDirectory() {
        UserDefaults.standard.removeObject(forKey: customBackupBookmarkKey)
    }

    /// Returns the display name of the custom backup directory, if set.
    static var customBackupDirectoryName: String? {
        guard let bookmarkData = UserDefaults.standard.data(forKey: customBackupBookmarkKey) else {
            return nil
        }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmarkData,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        return url.lastPathComponent
    }

    @MainActor
    static func autoBackupIfNeeded(context: ModelContext) {
        let lastBackup = UserDefaults.standard.object(forKey: lastAutoBackupKey) as? Date ?? .distantPast
        guard !Calendar.current.isDateInToday(lastBackup) else { return }
        // Best-effort: a failed daily backup is retried on the next launch.
        try? writeAutoBackup(from: context)
    }

    /// Writes today's auto-backup now, whether or not one already ran today
    /// (Backup & sync › Export & restore › Save a copy now).
    @MainActor
    static func autoBackupNow(context: ModelContext) throws {
        try writeAutoBackup(from: context)
    }

    @MainActor
    private static func writeAutoBackup(from context: ModelContext) throws {
        let dir = try autoBackupDirectory()
        let bundle = try buildBundle(from: context)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(bundle)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let filename = "tula-auto-\(formatter.string(from: .now)).json"
        try data.write(to: dir.appendingPathComponent(filename), options: .atomic)

        UserDefaults.standard.set(Date.now, forKey: lastAutoBackupKey)
        pruneOldBackups(in: dir)
    }

    static var lastAutoBackupDate: Date? {
        UserDefaults.standard.object(forKey: lastAutoBackupKey) as? Date
    }

    /// A daily copy saved on this phone (Export & restore › On this phone).
    struct AutoBackupFile: Identifiable, Hashable {
        let url: URL
        let date: Date
        let size: Int64
        var id: URL { url }
    }

    /// The daily copies in the backup folder, newest first.
    static func recentAutoBackups() -> [AutoBackupFile] {
        guard let dir = try? autoBackupDirectory(),
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey], options: .skipsHiddenFiles
              ) else { return [] }
        return files
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("tula-auto-") }
            .compactMap { url in
                let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
                return AutoBackupFile(url: url, date: values?.creationDate ?? .distantPast, size: Int64(values?.fileSize ?? 0))
            }
            .sorted { $0.date > $1.date }
    }

    private static func autoBackupDirectory() throws -> URL {
        // Use custom backup directory if a bookmark was saved
        if let bookmarkData = UserDefaults.standard.data(forKey: customBackupBookmarkKey) {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: bookmarkData,
                bookmarkDataIsStale: &isStale
            ) {
                if url.startAccessingSecurityScopedResource() {
                    // Don't call stopAccessingSecurityScopedResource here —
                    // the caller needs the URL to remain accessible for writing.
                    // The auto-release handles it at the end of the scope.
                    if !FileManager.default.fileExists(atPath: url.path) {
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    }
                    return url
                }
            }
        }

        // Default: Documents/AutoBackups
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent(autoBackupDir)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static func pruneOldBackups(in dir: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles
        ) else { return }

        let sorted = files
            .filter { $0.pathExtension == "json" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                return da > db
            }

        for file in sorted.dropFirst(maxAutoBackups) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    @MainActor
    private static func buildBundle(from context: ModelContext, includeAttachments: Bool = true) throws -> BackupBundle {
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        let transfers = (try? context.fetch(FetchDescriptor<Transfer>())) ?? []
        let recurringRules = (try? context.fetch(FetchDescriptor<RecurringRule>())) ?? []
        let merchantRules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        let budgets = (try? context.fetch(FetchDescriptor<Budget>())) ?? []
        let debts = (try? context.fetch(FetchDescriptor<Debt>())) ?? []
        let adjustments = (try? context.fetch(FetchDescriptor<BalanceAdjustment>())) ?? []
        let itemRules = (try? context.fetch(FetchDescriptor<ItemRule>())) ?? []
        let suppliers = (try? context.fetch(FetchDescriptor<Supplier>())) ?? []
        let renewals = (try? context.fetch(FetchDescriptor<Renewal>())) ?? []

        guard !accounts.isEmpty || !expenses.isEmpty || !debts.isEmpty else {
            throw BackupError.noData
        }

        return BackupBundle(
            accounts: accounts.map(AccountDTO.from),
            categories: categories.map(CategoryDTO.from),
            expenses: expenses.map { ExpenseDTO.from($0, includeAttachment: includeAttachments) },
            transfers: transfers.map(TransferDTO.from),
            recurringRules: recurringRules.map(RecurringRuleDTO.from),
            merchantRules: merchantRules.map(MerchantRuleDTO.from),
            budgets: budgets.map(BudgetDTO.from),
            debts: debts.map(DebtDTO.from),
            balanceAdjustments: adjustments.compactMap(BalanceAdjustmentDTO.from),
            itemRules: itemRules.map(ItemRuleDTO.from),
            suppliers: suppliers.isEmpty ? nil : suppliers.map(SupplierDTO.from),
            renewals: renewals.isEmpty ? nil : renewals.map(RenewalDTO.from),
            renewalAttachments: includeAttachments && !renewals.isEmpty ? renewalAttachmentEntries() : nil
        )
    }

    @MainActor
    private static func renewalAttachmentEntries() -> [RenewalAttachmentDTO]? {
        let entries = RenewalAttachments.backupEntries()
        return entries.isEmpty ? nil : entries
    }

    // MARK: - Export

    @MainActor
    static func exportBackup(from context: ModelContext, passphrase: String, includeAttachments: Bool = true) throws -> Data {
        var bundle = try buildBundle(from: context, includeAttachments: includeAttachments)
        bundle.editTimes = CloudSyncCenter.shared.unsyncedEditTimes(container: context.container)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(bundle)
        return try encrypt(jsonData, passphrase: passphrase)
    }

    /// Unencrypted JSON of every record for "Export all my data". Receipt
    /// images are left out here — the account export writes them as files.
    /// With `excluding`, private items and the vault are left out.
    @MainActor
    static func exportPlainJSON(from context: ModelContext, excluding scope: PrivacyScope? = nil) throws -> Data {
        var bundle = try buildBundle(from: context, includeAttachments: false)
        if let scope { bundle = bundle.excludingPrivate(scope) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(bundle)
    }

    /// Deletes every SwiftData record. Used by account deletion.
    @MainActor
    static func deleteAllRecords(in context: ModelContext) throws {
        try wipeAll(in: context)
        RenewalAttachments.removeEverything()
    }

    // MARK: - Import

    /// Daily auto-backups are plain JSON (no passphrase); exported backups are encrypted.
    nonisolated static func isPlainBackup(_ data: Data) -> Bool {
        data.prefix(64).first { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09) } == UInt8(ascii: "{")
    }

    /// Decrypts off the main actor: deriving the key takes long enough to
    /// freeze an animation. The result goes to `importBackup` as is.
    @concurrent
    nonisolated static func unlock(_ data: Data, passphrase: String) async throws -> Data {
        isPlainBackup(data) ? data : try decrypt(data, passphrase: passphrase)
    }

    /// Restore from a backup file. The strategy is destructive: existing data
    /// is wiped and replaced.
    @MainActor
    @discardableResult
    static func importBackup(_ data: Data, into context: ModelContext, passphrase: String) throws -> RestoredBackup {
        let jsonData = isPlainBackup(data) ? data : try decrypt(data, passphrase: passphrase)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let bundle: BackupBundle
        do {
            bundle = try decoder.decode(BackupBundle.self, from: jsonData)
        } catch {
            throw BackupError.malformedBackup
        }

        // Wipe existing data.
        try wipeAll(in: context)

        // Insert in dependency order: Accounts → Categories → MerchantRules
        // → RecurringRules → Expenses → Transfers. Each pass builds up an
        // ID-keyed lookup so subsequent passes can resolve references.

        var accountByID: [UUID: Account] = [:]
        for dto in bundle.accounts {
            let kind = AccountKind(rawValue: dto.kind) ?? .bank
            let account = Account(
                name: dto.name,
                kind: kind,
                currencyCode: dto.currencyCode,
                iconKey: dto.iconKey,
                colorHex: dto.colorHex,
                openingBalance: dto.openingBalance,
                creditLimit: dto.creditLimit,
                sortOrder: dto.sortOrder
            )
            account.id = dto.id
            account.isArchived = dto.isArchived
            account.createdAt = dto.createdAt
            account.last4Digits = dto.last4Digits
            account.isVault = dto.isVault ?? false
            account.isPayLater = dto.isPayLater ?? false
            context.insert(account)
            accountByID[dto.id] = account
        }

        var categoryByID: [UUID: Category] = [:]
        for dto in bundle.categories {
            let cat = Category(
                name: dto.name,
                iconKey: dto.iconKey,
                colorHex: dto.colorHex,
                sortOrder: dto.sortOrder
            )
            cat.id = dto.id
            cat.isArchived = dto.isArchived
            cat.createdAt = dto.createdAt
            cat.isPrivate = dto.isPrivate ?? false
            cat.customSubcategories = dto.customSubcategories ?? []
            cat.removedSubcategories = dto.removedSubcategories ?? []
            context.insert(cat)
            categoryByID[dto.id] = cat
        }

        for dto in bundle.merchantRules {
            let rule = MerchantRule(
                pattern: dto.pattern,
                category: dto.categoryID.flatMap { categoryByID[$0] },
                account: dto.accountID.flatMap { accountByID[$0] },
                isUserDefined: dto.isUserDefined
            )
            rule.id = dto.id
            rule.createdAt = dto.createdAt
            rule.isPrivate = dto.isPrivate ?? false
            context.insert(rule)
        }

        for dto in bundle.suppliers ?? [] {
            let supplier = Supplier(name: dto.name, price: dto.price)
            dto.apply(to: supplier)
            supplier.id = dto.id
            context.insert(supplier)
        }

        for dto in bundle.renewals ?? [] {
            let renewal = Renewal(kind: RenewalKind(rawValue: dto.kind) ?? .insurance, title: dto.title, endDate: dto.endDate)
            dto.apply(to: renewal)
            renewal.id = dto.id
            context.insert(renewal)
        }
        RenewalAttachments.restore(bundle.renewalAttachments ?? [])

        for dto in bundle.itemRules ?? [] {
            let rule = ItemRule(pattern: dto.pattern, categoryID: dto.categoryID, subcategory: dto.subcategory)
            rule.id = dto.id
            rule.createdAt = dto.createdAt
            rule.updatedAt = dto.updatedAt
            context.insert(rule)
        }

        var ruleByID: [UUID: RecurringRule] = [:]
        for dto in bundle.recurringRules {
            let kind = RecurringKind(rawValue: dto.kind) ?? .expense
            let frequency = dto.frequency.flatMap { RecurringFrequency(rawValue: $0) } ?? .monthly
            let rule = RecurringRule(
                name: dto.name,
                amount: dto.amount,
                kind: kind,
                dayOfMonth: dto.dayOfMonth,
                frequency: frequency,
                startDate: dto.startDate
            )
            rule.id = dto.id
            rule.endDate = dto.endDate
            rule.isPaused = dto.isPaused
            rule.note = dto.note
            rule.createdAt = dto.createdAt
            rule.lastGeneratedDate = dto.lastGeneratedDate
            rule.category = dto.categoryID.flatMap { categoryByID[$0] }
            rule.account = dto.accountID.flatMap { accountByID[$0] }
            rule.fromAccount = dto.fromAccountID.flatMap { accountByID[$0] }
            rule.toAccount = dto.toAccountID.flatMap { accountByID[$0] }
            // v2 fields — fall back to defaults for v1 backups
            rule.weekdaysMask = dto.weekdaysMask ?? 0
            rule.customInterval = dto.customInterval ?? 1
            rule.customUnitRaw = dto.customUnitRaw ?? CustomIntervalUnit.month.rawValue
            rule.pausedUntil = dto.pausedUntil
            rule.merchant = dto.merchant
            rule.hasSpecificTime = dto.hasSpecificTime ?? false
            rule.confirmationRequired = dto.confirmationRequired ?? false
            rule.isVariable = dto.isVariable ?? false
            rule.isBill = dto.isBill ?? false
            rule.dueDayOfMonth = dto.dueDayOfMonth ?? 0
            rule.reminderDaysBefore = dto.reminderDaysBefore ?? 3
            rule.lastPaidDate = dto.lastPaidDate
            rule.isEMI = dto.isEMI ?? false
            rule.installmentTotal = dto.installmentTotal ?? 0
            rule.notify = dto.notify ?? !rule.isDaily
            context.insert(rule)
            ruleByID[dto.id] = rule
        }

        for dto in bundle.expenses {
            let source = ExpenseSource(rawValue: dto.source) ?? .manual
            let expense = Expense(
                amount: dto.amount,
                date: dto.date,
                merchant: dto.merchant,
                note: dto.note,
                source: source,
                category: dto.categoryID.flatMap { categoryByID[$0] },
                account: dto.accountID.flatMap { accountByID[$0] }
            )
            expense.id = dto.id
            expense.rawInput = dto.rawInput
            expense.createdAt = dto.createdAt
            expense.recurringRule = dto.recurringRuleID.flatMap { ruleByID[$0] }
            expense.setReceipt(dto.receiptImageData)
            expense.isPrivate = dto.isPrivate ?? false
            expense.reviewedAt = dto.reviewedAt
            expense.tax = dto.tax
            expense.discount = dto.discount
            ReimbursementDTO.apply(dto.reimbursement, to: expense)
            context.insert(expense)
            for itemDTO in dto.lineItems ?? [] {
                let item = LineItem(name: itemDTO.name, price: itemDTO.price, quantity: itemDTO.quantity ?? 1)
                item.id = itemDTO.id
                item.createdAt = itemDTO.createdAt
                item.categoryID = itemDTO.categoryID
                item.subcategory = itemDTO.subcategory
                item.expense = expense
                context.insert(item)
            }
        }

        for dto in bundle.transfers {
            let kind = TransferKind(rawValue: dto.kind) ?? .generic
            let transfer = Transfer(
                amount: dto.amount,
                fromAccount: dto.fromAccountID.flatMap { accountByID[$0] },
                toAccount: dto.toAccountID.flatMap { accountByID[$0] },
                date: dto.date,
                kind: kind,
                note: dto.note
            )
            transfer.id = dto.id
            transfer.createdAt = dto.createdAt
            transfer.recurringRule = dto.recurringRuleID.flatMap { ruleByID[$0] }
            context.insert(transfer)
        }

        // Budgets (v2) — absent in v1 backups, so default to empty.
        for dto in bundle.budgets ?? [] {
            let period = BudgetPeriod(rawValue: dto.periodRaw) ?? .monthly
            let budget = Budget(
                amount: dto.amount,
                category: dto.categoryID.flatMap { categoryByID[$0] },
                period: period,
                startDate: dto.startDate
            )
            budget.id = dto.id
            budget.isActive = dto.isActive
            budget.createdAt = dto.createdAt
            budget.isVault = dto.isVault ?? false
            context.insert(budget)
        }

        for dto in bundle.balanceAdjustments ?? [] {
            guard let account = accountByID[dto.accountID] else { continue }
            let adjustment = BalanceAdjustment(delta: dto.delta, resultingBalance: dto.resultingBalance,
                                               account: account, date: dto.date,
                                               source: AdjustmentSource(rawValue: dto.source) ?? .manual,
                                               note: dto.note)
            adjustment.id = dto.id
            adjustment.createdAt = dto.createdAt
            context.insert(adjustment)
        }

        for dto in bundle.debts ?? [] {
            let debt = Debt(person: dto.person,
                            direction: DebtDirection(rawValue: dto.direction) ?? .lent)
            debt.id = dto.id
            debt.note = dto.note
            debt.createdAt = dto.createdAt
            debt.settledAt = dto.settledAt
            debt.remindAt = dto.remindAt
            debt.matchKeys = dto.matchKeys
            context.insert(debt)
            for entryDTO in dto.entries {
                let entry = DebtEntry(
                    amount: entryDTO.amount,
                    kind: DebtEntryKind(rawValue: entryDTO.kind) ?? .principal,
                    date: entryDTO.date,
                    account: entryDTO.accountID.flatMap { accountByID[$0] },
                    note: entryDTO.note
                )
                entry.id = entryDTO.id
                entry.createdAt = entryDTO.createdAt
                entry.rawInput = entryDTO.rawInput
                entry.debt = debt
                context.insert(entry)
            }
        }

        try context.save()
        WidgetRefresh.refresh(using: context, upcomingRecurrings: buildUpcomingRecurrings(in: context))
        return RestoredBackup(date: bundle.exportedAt, editTimes: bundle.editTimes ?? [:])
    }

    // MARK: - Wipe (used by restore)

    @MainActor
    private static func wipeAll(in context: ModelContext) throws {
        ImportHistory.erase()
        // Entries cascade with their ledger.
        for debt in (try? context.fetch(FetchDescriptor<Debt>())) ?? [] {
            context.delete(debt)
        }
        for expense in (try? context.fetch(FetchDescriptor<Expense>())) ?? [] {
            context.delete(expense)
        }
        for transfer in (try? context.fetch(FetchDescriptor<Transfer>())) ?? [] {
            context.delete(transfer)
        }
        for budget in (try? context.fetch(FetchDescriptor<Budget>())) ?? [] {
            context.delete(budget)
        }
        for rule in (try? context.fetch(FetchDescriptor<RecurringRule>())) ?? [] {
            context.delete(rule)
        }
        for mRule in (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? [] {
            context.delete(mRule)
        }
        for category in (try? context.fetch(FetchDescriptor<Category>())) ?? [] {
            context.delete(category)
        }
        for account in (try? context.fetch(FetchDescriptor<Account>())) ?? [] {
            context.delete(account)
        }
        for renewal in (try? context.fetch(FetchDescriptor<Renewal>())) ?? [] {
            context.delete(renewal)
        }
        for supplier in (try? context.fetch(FetchDescriptor<Supplier>())) ?? [] {
            context.delete(supplier)
        }
        for rule in (try? context.fetch(FetchDescriptor<ItemRule>())) ?? [] {
            context.delete(rule)
        }
        try context.save()
    }

    // MARK: - Crypto

    /// Byte-compatible with Android's `BackupCrypto`. AES-256-GCM, key from
    /// PBKDF2-HMAC-SHA256 over the passphrase's UTF-8 bytes.
    /// - v2 (written): `"TULB"[0x02][iterations u32 BE][16B salt][12B nonce][ciphertext+tag]`.
    ///   The 9-byte header is GCM associated data, so the iteration count can't be
    ///   lowered without breaking the tag.
    /// - v1 (read only): `[16B salt][12B nonce][ciphertext+tag]`, 100k iterations.
    nonisolated private static let magic = Data("TULB".utf8)
    nonisolated private static let formatVersion: UInt8 = 2
    nonisolated private static let headerSize = 9
    nonisolated private static let saltSize = 16
    nonisolated private static let nonceSize = 12
    nonisolated private static let tagSize = 16
    /// OWASP's 2023 guidance for PBKDF2-HMAC-SHA256.
    nonisolated static let iterations: UInt32 = 600_000
    nonisolated static let legacyIterations: UInt32 = 100_000
    /// Bounds on a v2 file's stated count, so a crafted file can't stall the phone.
    nonisolated private static let maxIterations: UInt32 = 10_000_000

    private static func randomBytes(_ count: Int) throws -> Data {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw BackupError.encryptionFailed }
        return bytes
    }

    private static func encrypt(_ plaintext: Data, passphrase: String) throws -> Data {
        var header = magic
        header.append(formatVersion)
        withUnsafeBytes(of: iterations.bigEndian) { header.append(contentsOf: $0) }

        let salt = try randomBytes(saltSize)
        let key = try deriveKey(from: passphrase, salt: salt, iterations: iterations)
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: header)
        // sealed.combined = nonce + ciphertext + tag.
        guard let combined = sealed.combined else { throw BackupError.encryptionFailed }

        var output = header
        output.append(salt)
        output.append(combined)
        return output
    }

    nonisolated private static func decrypt(_ data: Data, passphrase: String) throws -> Data {
        let bytes = Data(data)   // zero-based indices
        if bytes.count > headerSize, bytes.prefix(magic.count) == magic, bytes[magic.count] == formatVersion {
            guard bytes.count > headerSize + saltSize + nonceSize + tagSize else { throw BackupError.malformedBackup }
            let header = bytes.prefix(headerSize)
            let stated = bytes[(magic.count + 1)..<headerSize].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            guard (legacyIterations...maxIterations).contains(stated) else { throw BackupError.malformedBackup }
            let salt = bytes.dropFirst(headerSize).prefix(saltSize)
            let combined = bytes.dropFirst(headerSize + saltSize)
            return try open(Data(combined), key: deriveKey(from: passphrase, salt: Data(salt), iterations: stated),
                            authenticating: Data(header))
        }
        guard bytes.count > saltSize + nonceSize + tagSize else { throw BackupError.malformedBackup }
        let salt = bytes.prefix(saltSize)
        let combined = bytes.dropFirst(saltSize)
        return try open(Data(combined), key: deriveKey(from: passphrase, salt: Data(salt), iterations: legacyIterations),
                        authenticating: nil)
    }

    /// `combined` is nonce + ciphertext + tag.
    nonisolated private static func open(_ combined: Data, key: SymmetricKey, authenticating header: Data?) throws -> Data {
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.SealedBox(combined: combined)
        } catch {
            throw BackupError.malformedBackup
        }
        do {
            if let header { return try AES.GCM.open(box, using: key, authenticating: header) }
            return try AES.GCM.open(box, using: key)
        } catch {
            throw BackupError.wrongPassphrase
        }
    }

    nonisolated private static func deriveKey(from passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let passwordData = Data(passphrase.utf8)
        var derivedKeyData = Data(count: 32)

        let status = derivedKeyData.withUnsafeMutableBytes { derivedBytes -> Int32 in
            salt.withUnsafeBytes { saltBytes in
                passwordData.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.baseAddress, passwordData.count,
                        saltBytes.baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        derivedBytes.baseAddress, 32
                    )
                }
            }
        }

        guard status == kCCSuccess else { throw BackupError.encryptionFailed }
        return SymmetricKey(data: derivedKeyData)
    }
}

import CommonCrypto

// MARK: - DTO Conversions

/// These all read @Model properties, which are MainActor-isolated.
/// The DTO conversion itself runs on MainActor since callers (BackupManager)
/// are MainActor too.

extension AccountDTO {
    @MainActor
    static func from(_ a: Account) -> AccountDTO {
        AccountDTO(
            id: a.id, name: a.name, kind: a.kind.rawValue,
            currencyCode: a.currencyCode, iconKey: a.iconKey, colorHex: a.colorHex,
            isArchived: a.isArchived, sortOrder: a.sortOrder, createdAt: a.createdAt,
            creditLimit: a.creditLimit, openingBalance: a.openingBalance,
            last4Digits: a.last4Digits,
            isVault: a.isVault,
            isPayLater: a.isPayLater
        )
    }
}

extension CategoryDTO {
    @MainActor
    static func from(_ c: Category) -> CategoryDTO {
        CategoryDTO(
            id: c.id, name: c.name, iconKey: c.iconKey, colorHex: c.colorHex,
            isArchived: c.isArchived, sortOrder: c.sortOrder, createdAt: c.createdAt,
            isPrivate: c.isPrivate,
            customSubcategories: c.customSubcategories.isEmpty ? nil : c.customSubcategories,
            removedSubcategories: c.removedSubcategories.isEmpty ? nil : c.removedSubcategories
        )
    }
}

extension ExpenseDTO {
    @MainActor
    static func from(_ e: Expense, includeAttachment: Bool = true) -> ExpenseDTO {
        ExpenseDTO(
            id: e.id, amount: e.amount, date: e.date,
            merchant: e.merchant, note: e.note, rawInput: e.rawInput,
            source: e.source.rawValue, createdAt: e.createdAt,
            categoryID: e.category?.id, accountID: e.account?.id,
            recurringRuleID: e.recurringRule?.id,
            receiptImageData: includeAttachment ? e.receiptImageData : nil,
            isPrivate: e.isPrivate,
            reviewedAt: e.reviewedAt,
            tax: e.tax,
            discount: e.discount,
            lineItems: e.items.isEmpty ? nil : e.items.map {
                LineItemDTO(id: $0.id, name: $0.name, price: $0.price, createdAt: $0.createdAt,
                            quantity: $0.quantity > 1 ? $0.quantity : nil,
                            categoryID: $0.categoryID, subcategory: $0.subcategory)
            },
            reimbursement: ReimbursementDTO.from(e)
        )
    }
}

extension TransferDTO {
    @MainActor
    static func from(_ t: Transfer) -> TransferDTO {
        TransferDTO(
            id: t.id, amount: t.amount, date: t.date,
            note: t.note, kind: t.kind.rawValue, createdAt: t.createdAt,
            fromAccountID: t.fromAccount?.id, toAccountID: t.toAccount?.id,
            recurringRuleID: t.recurringRule?.id
        )
    }
}

extension RecurringRuleDTO {
    @MainActor
    static func from(_ r: RecurringRule) -> RecurringRuleDTO {
        RecurringRuleDTO(
            id: r.id, name: r.name, amount: r.amount, kind: r.kind.rawValue,
            frequency: r.frequency.rawValue,
            dayOfMonth: r.dayOfMonth, startDate: r.startDate, endDate: r.endDate,
            isPaused: r.isPaused, note: r.note, createdAt: r.createdAt,
            lastGeneratedDate: r.lastGeneratedDate,
            categoryID: r.category?.id, accountID: r.account?.id,
            fromAccountID: r.fromAccount?.id, toAccountID: r.toAccount?.id,
            weekdaysMask: r.weekdaysMask, customInterval: r.customInterval,
            customUnitRaw: r.customUnitRaw, pausedUntil: r.pausedUntil,
            merchant: r.merchant, hasSpecificTime: r.hasSpecificTime,
            confirmationRequired: r.confirmationRequired, isVariable: r.isVariable,
            isBill: r.isBill, dueDayOfMonth: r.dueDayOfMonth,
            reminderDaysBefore: r.reminderDaysBefore, lastPaidDate: r.lastPaidDate,
            isEMI: r.isEMI, installmentTotal: r.installmentTotal, notify: r.notify
        )
    }
}

extension BalanceAdjustmentDTO {
    @MainActor
    static func from(_ a: BalanceAdjustment) -> BalanceAdjustmentDTO? {
        guard let accountID = a.account?.id else { return nil }
        return BalanceAdjustmentDTO(id: a.id, accountID: accountID, delta: a.delta,
                                    resultingBalance: a.resultingBalance, date: a.date, note: a.note,
                                    source: a.source.rawValue, createdAt: a.createdAt)
    }
}

extension ItemRuleDTO {
    @MainActor
    static func from(_ r: ItemRule) -> ItemRuleDTO {
        ItemRuleDTO(id: r.id, pattern: r.pattern, categoryID: r.categoryID, subcategory: r.subcategory,
                    createdAt: r.createdAt, updatedAt: r.updatedAt)
    }
}

extension MerchantRuleDTO {
    @MainActor
    static func from(_ m: MerchantRule) -> MerchantRuleDTO {
        MerchantRuleDTO(
            id: m.id, pattern: m.pattern, isUserDefined: m.isUserDefined,
            createdAt: m.createdAt,
            categoryID: m.category?.id, accountID: m.account?.id,
            isPrivate: m.isPrivate
        )
    }
}
extension DebtDTO {
    @MainActor
    static func from(_ d: Debt) -> DebtDTO {
        DebtDTO(
            id: d.id, person: d.person, direction: d.direction.rawValue,
            note: d.note, createdAt: d.createdAt, settledAt: d.settledAt,
            remindAt: d.remindAt, matchKeys: d.matchKeys,
            entries: d.entries.map { e in
                DebtEntryDTO(
                    id: e.id, amount: e.amount, date: e.date, kind: e.kind.rawValue,
                    note: e.note, createdAt: e.createdAt, rawInput: e.rawInput,
                    accountID: e.account?.id
                )
            }
        )
    }
}

extension BudgetDTO {
    @MainActor
    static func from(_ b: Budget) -> BudgetDTO {
        BudgetDTO(
            id: b.id, amount: b.amount, periodRaw: b.periodRaw,
            startDate: b.startDate, isActive: b.isActive,
            createdAt: b.createdAt, categoryID: b.category?.id,
            isVault: b.isVault
        )
    }
}

