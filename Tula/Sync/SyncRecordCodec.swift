//
//  SyncRecordCodec.swift
//  Tula
//
//  One synced record = one backup DTO (docs/DATA_MODEL.md) inside
//  {"type": ..., "record": ...}. Applying updates the existing model in place
//  (so relationships pointing at it survive) or inserts a new one.
//

import Foundation
import SwiftData

@MainActor
enum SyncRecordCodec {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: Envelope

    static func envelope(type: String, record: Data?) throws -> Data {
        let object: Any = try record.map { try JSONSerialization.jsonObject(with: $0) } ?? NSNull()
        return try JSONSerialization.data(withJSONObject: ["type": type, "record": object])
    }

    static func parseEnvelope(_ data: Data) -> (String, Data?)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        guard let record = object["record"], !(record is NSNull) else { return (type, nil) }
        guard let recordData = try? JSONSerialization.data(withJSONObject: record) else { return nil }
        return (type, recordData)
    }

    // MARK: Encode

    /// nil when the record no longer exists here (it's then sent as a delete).
    static func encode(type: String, id: String, in context: ModelContext) throws -> Data? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        switch type {
        case "account": return try one(Account.self, uuid, context).map { try encoder.encode(AccountDTO.from($0)) }
        case "category": return try one(Category.self, uuid, context).map { try encoder.encode(CategoryDTO.from($0)) }
        case "expense": return try one(Expense.self, uuid, context).map {
            var dto = ExpenseDTO.from($0, includeAttachment: false)
            dto.receipt = ReceiptSyncCenter.shared.ref(for: id)
            return try encoder.encode(dto)
        }
        case "transfer": return try one(Transfer.self, uuid, context).map { try encoder.encode(TransferDTO.from($0)) }
        case "balanceAdjustment": return try one(BalanceAdjustment.self, uuid, context).flatMap(BalanceAdjustmentDTO.from).map { try encoder.encode($0) }
        case "recurringRule": return try one(RecurringRule.self, uuid, context).map { try encoder.encode(RecurringRuleDTO.from($0)) }
        case "merchantRule": return try one(MerchantRule.self, uuid, context).map { try encoder.encode(MerchantRuleDTO.from($0)) }
        case "itemRule": return try one(ItemRule.self, uuid, context).map { try encoder.encode(ItemRuleDTO.from($0)) }
        case "supplier": return try one(Supplier.self, uuid, context).map { try encoder.encode(SupplierDTO.from($0)) }
        case "renewal": return try one(Renewal.self, uuid, context).map { try encoder.encode(RenewalDTO.from($0)) }
        case "budget": return try one(Budget.self, uuid, context).map { try encoder.encode(BudgetDTO.from($0)) }
        case "debt": return try one(Debt.self, uuid, context).map { try encoder.encode(DebtDTO.from($0)) }
        case OwnKeyRecord.type: return try OwnKeyRecord.encode()
        case SettingsRecord.type: return try SettingsRecord.encode()
        default: return nil
        }
    }

    // MARK: Apply

    /// Stores a synced record. True when what's stored differs from what
    /// arrived (combined subcategory lists), so it must be sent back.
    @discardableResult
    static func apply(type: String, json: Data, in context: ModelContext) throws -> Bool {
        switch type {
        case "account":
            let d = try decoder.decode(AccountDTO.self, from: json)
            let m = try one(Account.self, d.id, context) ?? insert(Account(name: d.name, kind: .bank), id: d.id, context)
            m.name = d.name
            m.kind = AccountKind(rawValue: d.kind) ?? .bank
            m.currencyCode = d.currencyCode
            m.iconKey = d.iconKey
            m.colorHex = d.colorHex
            m.isArchived = d.isArchived
            m.sortOrder = d.sortOrder
            m.createdAt = d.createdAt
            m.creditLimit = d.creditLimit
            m.openingBalance = d.openingBalance
            m.last4Digits = d.last4Digits
            m.isVault = d.isVault ?? false
            // Absent from an app that doesn't know it yet: keep what this phone has.
            if let isPayLater = d.isPayLater { m.isPayLater = isPayLater }
        case "category":
            let d = try decoder.decode(CategoryDTO.self, from: json)
            let m = try one(Category.self, d.id, context)
                ?? insert(Category(name: d.name, iconKey: d.iconKey, colorHex: d.colorHex), id: d.id, context)
            m.name = d.name
            m.iconKey = d.iconKey
            m.colorHex = d.colorHex
            m.isArchived = d.isArchived
            m.sortOrder = d.sortOrder
            m.createdAt = d.createdAt
            m.isPrivate = d.isPrivate ?? false
            // Subcategory lists combine rather than overwrite: a name either phone
            // added stays unless either removed it. When both added different
            // ones, the person reviews them; this phone sends the combined lists back.
            let incoming = Subcategories.Lists(custom: d.customSubcategories ?? [], removed: d.removedSubcategories ?? [])
            let local = Subcategories.Lists(custom: m.customSubcategories, removed: m.removedSubcategories)
            let (merged, conflict) = Subcategories.merge(local: local, incoming: incoming)
            m.customSubcategories = merged.custom
            m.removedSubcategories = merged.removed
            if !conflict.isEmpty { SubcategoryReview.flag(m.id, names: conflict) }
            return merged != incoming
        case "expense":
            let d = try decoder.decode(ExpenseDTO.self, from: json)
            let m = try one(Expense.self, d.id, context) ?? insert(Expense(amount: d.amount), id: d.id, context)
            m.amount = d.amount
            m.date = d.date
            m.merchant = d.merchant
            m.note = d.note
            m.rawInput = d.rawInput
            m.source = ExpenseSource(rawValue: d.source) ?? .manual
            m.createdAt = d.createdAt
            m.category = try d.categoryID.flatMap { try one(Category.self, $0, context) }
            m.account = try d.accountID.flatMap { try one(Account.self, $0, context) }
            m.recurringRule = try d.recurringRuleID.flatMap { try one(RecurringRule.self, $0, context) }
            m.isPrivate = d.isPrivate ?? false
            m.reviewedAt = d.reviewedAt
            m.tax = d.tax
            m.discount = d.discount
            ReimbursementDTO.apply(d.reimbursement, to: m)
            // The photo syncs on its own (contract v3.0): track its ref; the record's items replace what's here.
            ReceiptSyncCenter.shared.applyRemote(id: d.id, ref: d.receipt, expense: m)
            for item in m.items { context.delete(item) }
            for itemDTO in d.lineItems ?? [] {
                let item = LineItem(name: itemDTO.name, price: itemDTO.price, quantity: itemDTO.quantity ?? 1)
                item.id = itemDTO.id
                item.createdAt = itemDTO.createdAt
                item.categoryID = itemDTO.categoryID
                item.subcategory = itemDTO.subcategory
                item.expense = m
                context.insert(item)
            }
        case "transfer":
            let d = try decoder.decode(TransferDTO.self, from: json)
            let m = try one(Transfer.self, d.id, context)
                ?? insert(Transfer(amount: d.amount, fromAccount: nil, toAccount: nil), id: d.id, context)
            m.amount = d.amount
            m.date = d.date
            m.note = d.note
            m.kind = TransferKind(rawValue: d.kind) ?? .generic
            m.createdAt = d.createdAt
            m.fromAccount = try d.fromAccountID.flatMap { try one(Account.self, $0, context) }
            m.toAccount = try d.toAccountID.flatMap { try one(Account.self, $0, context) }
            m.recurringRule = try d.recurringRuleID.flatMap { try one(RecurringRule.self, $0, context) }
        case "balanceAdjustment":
            let d = try decoder.decode(BalanceAdjustmentDTO.self, from: json)
            guard let account = try one(Account.self, d.accountID, context) else { return false }
            let m = try one(BalanceAdjustment.self, d.id, context)
                ?? insert(BalanceAdjustment(delta: d.delta, resultingBalance: d.resultingBalance, account: account), id: d.id, context)
            m.delta = d.delta
            m.resultingBalance = d.resultingBalance
            m.account = account
            m.date = d.date
            m.note = d.note
            m.source = AdjustmentSource(rawValue: d.source) ?? .manual
            m.createdAt = d.createdAt
        case "recurringRule":
            let d = try decoder.decode(RecurringRuleDTO.self, from: json)
            let kind = RecurringKind(rawValue: d.kind) ?? .expense
            let frequency = d.frequency.flatMap { RecurringFrequency(rawValue: $0) } ?? .monthly
            let m = try one(RecurringRule.self, d.id, context)
                ?? insert(RecurringRule(name: d.name, amount: d.amount, kind: kind, dayOfMonth: d.dayOfMonth,
                                        frequency: frequency, startDate: d.startDate), id: d.id, context)
            m.name = d.name
            m.amount = d.amount
            m.kind = kind
            m.frequency = frequency
            m.dayOfMonth = d.dayOfMonth
            m.startDate = d.startDate
            m.endDate = d.endDate
            m.isPaused = d.isPaused
            m.note = d.note
            m.createdAt = d.createdAt
            m.lastGeneratedDate = d.lastGeneratedDate
            m.category = try d.categoryID.flatMap { try one(Category.self, $0, context) }
            m.account = try d.accountID.flatMap { try one(Account.self, $0, context) }
            m.fromAccount = try d.fromAccountID.flatMap { try one(Account.self, $0, context) }
            m.toAccount = try d.toAccountID.flatMap { try one(Account.self, $0, context) }
            m.weekdaysMask = d.weekdaysMask ?? 0
            m.customInterval = d.customInterval ?? 1
            m.customUnitRaw = d.customUnitRaw ?? CustomIntervalUnit.month.rawValue
            m.pausedUntil = d.pausedUntil
            m.merchant = d.merchant
            m.hasSpecificTime = d.hasSpecificTime ?? false
            m.confirmationRequired = d.confirmationRequired ?? false
            m.isVariable = d.isVariable ?? false
            m.isBill = d.isBill ?? false
            m.dueDayOfMonth = d.dueDayOfMonth ?? 0
            m.reminderDaysBefore = d.reminderDaysBefore ?? 3
            m.lastPaidDate = d.lastPaidDate
            m.isEMI = d.isEMI ?? false
            m.installmentTotal = d.installmentTotal ?? 0
            m.notify = d.notify ?? !m.isDaily
        case "merchantRule":
            let d = try decoder.decode(MerchantRuleDTO.self, from: json)
            let m = try one(MerchantRule.self, d.id, context)
                ?? insert(MerchantRule(pattern: d.pattern, category: nil), id: d.id, context)
            m.pattern = d.pattern
            m.isUserDefined = d.isUserDefined
            m.createdAt = d.createdAt
            m.category = try d.categoryID.flatMap { try one(Category.self, $0, context) }
            m.account = try d.accountID.flatMap { try one(Account.self, $0, context) }
            m.isPrivate = d.isPrivate ?? false
        case "supplier":
            let d = try decoder.decode(SupplierDTO.self, from: json)
            let m = try one(Supplier.self, d.id, context) ?? insert(Supplier(name: d.name, price: d.price), id: d.id, context)
            d.apply(to: m)
        case "renewal":
            let d = try decoder.decode(RenewalDTO.self, from: json)
            let m = try one(Renewal.self, d.id, context)
                ?? insert(Renewal(kind: RenewalKind(rawValue: d.kind) ?? .insurance, title: d.title, endDate: d.endDate), id: d.id, context)
            d.apply(to: m)
        case "itemRule":
            let d = try decoder.decode(ItemRuleDTO.self, from: json)
            let m = try one(ItemRule.self, d.id, context)
                ?? insert(ItemRule(pattern: d.pattern, categoryID: nil, subcategory: nil), id: d.id, context)
            m.pattern = d.pattern
            m.categoryID = d.categoryID
            m.subcategory = d.subcategory
            m.createdAt = d.createdAt
            m.updatedAt = d.updatedAt
        case "budget":
            let d = try decoder.decode(BudgetDTO.self, from: json)
            let m = try one(Budget.self, d.id, context) ?? insert(Budget(amount: d.amount), id: d.id, context)
            m.amount = d.amount
            m.periodRaw = d.periodRaw
            m.startDate = d.startDate
            m.isActive = d.isActive
            m.createdAt = d.createdAt
            m.category = try d.categoryID.flatMap { try one(Category.self, $0, context) }
            m.isVault = d.isVault ?? false
        case "debt":
            let d = try decoder.decode(DebtDTO.self, from: json)
            let direction = DebtDirection(rawValue: d.direction) ?? .lent
            let m = try one(Debt.self, d.id, context) ?? insert(Debt(person: d.person, direction: direction), id: d.id, context)
            m.person = d.person
            m.personKey = DebtMath.personKey(d.person)
            m.direction = direction
            m.note = d.note
            m.createdAt = d.createdAt
            m.settledAt = d.settledAt
            m.remindAt = d.remindAt
            m.matchKeys = d.matchKeys
            for entry in m.entries { context.delete(entry) }
            for e in d.entries {
                let entry = DebtEntry(amount: e.amount, kind: DebtEntryKind(rawValue: e.kind) ?? .principal, date: e.date,
                                      account: try e.accountID.flatMap { try one(Account.self, $0, context) }, note: e.note)
                entry.id = e.id
                entry.createdAt = e.createdAt
                entry.rawInput = e.rawInput
                entry.debt = m
                context.insert(entry)
            }
        case OwnKeyRecord.type:
            try OwnKeyRecord.apply(json)
        case SettingsRecord.type:
            // Merged field by field; true sends the merged copy back out.
            return try SettingsRecord.apply(json)
        default:
            break
        }
        return false
    }

    static func delete(type: String, id: String, in context: ModelContext) throws {
        guard let uuid = UUID(uuidString: id) else { return }
        switch type {
        case "account":
            if let account = try one(Account.self, uuid, context) { ModelDeletion.delete(account, in: context) }
            return
        case "category":
            if let category = try one(Category.self, uuid, context) { ModelDeletion.delete(category, in: context) }
            return
        case "recurringRule":
            if let rule = try one(RecurringRule.self, uuid, context) { ModelDeletion.delete(rule, in: context) }
            return
        default:
            break
        }
        let model: (any PersistentModel)? = switch type {
        case "expense": try one(Expense.self, uuid, context)
        case "transfer": try one(Transfer.self, uuid, context)
        case "balanceAdjustment": try one(BalanceAdjustment.self, uuid, context)
        case "merchantRule": try one(MerchantRule.self, uuid, context)
        case "itemRule": try one(ItemRule.self, uuid, context)
        case "supplier": try one(Supplier.self, uuid, context)
        case "renewal": try one(Renewal.self, uuid, context)
        case "budget": try one(Budget.self, uuid, context)
        case "debt": try one(Debt.self, uuid, context)
        default: nil
        }
        if let model { context.delete(model) }
    }

    // MARK: Helpers

    private static func insert<T: PersistentModel>(_ model: T, id: UUID, _ context: ModelContext) -> T {
        setID(model, id)
        context.insert(model)
        return model
    }

    private static func setID(_ model: some PersistentModel, _ id: UUID) {
        switch model {
        case let m as Account: m.id = id
        case let m as Category: m.id = id
        case let m as Expense: m.id = id
        case let m as Transfer: m.id = id
        case let m as BalanceAdjustment: m.id = id
        case let m as RecurringRule: m.id = id
        case let m as MerchantRule: m.id = id
        case let m as ItemRule: m.id = id
        case let m as Supplier: m.id = id
        case let m as Renewal: m.id = id
        case let m as Budget: m.id = id
        case let m as Debt: m.id = id
        default: break
        }
    }

    private static func one<T: PersistentModel>(_ type: T.Type, _ id: UUID, _ context: ModelContext) throws -> T? {
        var descriptor: FetchDescriptor<T>
        switch type {
        case is Account.Type: descriptor = FetchDescriptor<Account>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is Category.Type: descriptor = FetchDescriptor<Category>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is Expense.Type: descriptor = FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is Transfer.Type: descriptor = FetchDescriptor<Transfer>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is BalanceAdjustment.Type: descriptor = FetchDescriptor<BalanceAdjustment>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is RecurringRule.Type: descriptor = FetchDescriptor<RecurringRule>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is MerchantRule.Type: descriptor = FetchDescriptor<MerchantRule>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is ItemRule.Type: descriptor = FetchDescriptor<ItemRule>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is Supplier.Type: descriptor = FetchDescriptor<Supplier>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is Renewal.Type: descriptor = FetchDescriptor<Renewal>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is Budget.Type: descriptor = FetchDescriptor<Budget>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        case is Debt.Type: descriptor = FetchDescriptor<Debt>(predicate: #Predicate { $0.id == id }) as! FetchDescriptor<T>
        default: return nil
        }
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}
