//
//  Renewals.swift
//  Tula
//
//  Insurance, warranties, documents and memberships. Tula asks once after a
//  payment that looks like one, reminds before it ends, and renewing moves
//  the end date on. Free: insurance, documents and memberships, up to 3
//  active; warranties and more need Plus. Android has the same rules
//  (RenewalRules.kt) and wording (feature/renewals/Renewals.kt).
//

import SwiftUI
import SwiftData
import UserNotifications

// MARK: - Rules

nonisolated enum RenewalRules {
    /// Free keeps this many active renewals; more needs Plus.
    static let freeActive = 3
    static let minAmount: Double = 300
    static let warrantyMinAmount: Double = 3000
    static let maxDeclines = 2
    static let remindHour = 9
    static let remindMinute = 30

    /// Days from the end date a reminder fires on: negative before, positive after (grace period).
    static func offsets(kind: RenewalKind, cover: InsuranceCover?) -> [Int] {
        switch kind {
        case .insurance:
            switch cover {
            case .vehicle: return [-30, -7, -1]
            case .health, .life: return [-30, -7, 25]
            default: return [-30, -7]
            }
        case .warranty: return [-30]
        case .document: return [-60, -14]
        case .membership: return [-7]
        case .other: return [-30, -7]
        }
    }

    static func daysLeft(until end: Date, today: Date = .now, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: end)).day ?? 0
    }

    /// Reminder times still ahead of `now`, earliest first.
    static func reminders(kind: RenewalKind, cover: InsuranceCover?, endDate: Date, now: Date = .now,
                          calendar: Calendar = .current) -> [(date: Date, offset: Int)] {
        let end = calendar.startOfDay(for: endDate)
        return offsets(kind: kind, cover: cover).compactMap { offset -> (date: Date, offset: Int)? in
            guard let day = calendar.date(byAdding: .day, value: offset, to: end),
                  let at = calendar.date(bySettingHour: remindHour, minute: remindMinute, second: 0, of: day),
                  at > now else { return nil }
            return (at, offset)
        }
        .sorted { $0.date < $1.date }
    }

    /// The end date `months` on from the later of the current end and `paidOn`.
    static func renewedEnd(from end: Date, paidOn: Date, months: Int, calendar: Calendar = .current) -> Date {
        renewedEnd(from: end, paidOn: paidOn, term: Term(amount: months, unit: .months), calendar: calendar)
    }

    /// The end date one `term` on from the later of the current end and `paidOn`.
    static func renewedEnd(from end: Date, paidOn: Date, term: Term, calendar: Calendar = .current) -> Date {
        let from = max(calendar.startOfDay(for: end), calendar.startOfDay(for: paidOn))
        return term.end(from: from, calendar: calendar)
    }

    /// How long cover runs: the chips plus a custom number of days, months or years.
    struct Term: Hashable, Sendable {
        var amount: Int
        var unit: TermUnit

        static let presets: [Term] = [.init(amount: 1, unit: .months), .init(amount: 3, unit: .months),
                                      .init(amount: 6, unit: .months), .init(amount: 1, unit: .years)]
        static let year = Term(amount: 1, unit: .years)

        var label: String {
            let one = amount == 1
            switch unit {
            case .days: return "\(amount) \(one ? "day" : "days")"
            case .months: return "\(amount) \(one ? "month" : "months")"
            case .years: return "\(amount) \(one ? "year" : "years")"
            }
        }

        func end(from start: Date, calendar: Calendar = .current) -> Date {
            calendar.date(byAdding: unit.component, value: max(amount, 1), to: calendar.startOfDay(for: start)) ?? start
        }
    }

    enum TermUnit: String, CaseIterable, Hashable, Sendable {
        case days, months, years

        var label: String { rawValue.capitalized }
        var component: Calendar.Component {
            switch self {
            case .days: .day
            case .months: .month
            case .years: .year
            }
        }
    }

    // MARK: Asking after a payment

    /// What Tula needs of an active renewal to offer extending it.
    struct Active: Sendable {
        let id: UUID
        let title: String
        let provider: String?
        let endDate: Date
    }

    struct Suggestion: Sendable {
        let kind: RenewalKind
        let cover: InsuranceCover?
        let title: String
        let provider: String
        /// An active renewal from the same provider: offer to move its end date instead.
        let extend: Active?
    }

    private static let insurers = [
        "icici lombard", "hdfc ergo", "star health", "niva bupa", "tata aig", "bajaj allianz", "care health", "new india assurance",
        "united india", "oriental insurance", "sbi general", "sbi life", "hdfc life", "icici prudential", "max life", "policybazaar",
        "go digit", "digit insurance", "acko", "lic",
    ]
    private static let vehicleDocs = ["parivahan", "rto"]
    private static let keywords = ["insurance", "premium", "policy", "renewal", "mediclaim"]
    private static let skip = ["emi", "sip", "mutual fund", "loan"]
    private static let warrantyCategories = ["electronic", "appliance", "gadget"]

    static func norm(_ text: String?) -> String {
        (text ?? "").lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func has(_ text: String, _ term: String) -> Bool {
        (" " + norm(text) + " ").contains(" \(term) ")
    }

    static func cover(for text: String) -> InsuranceCover {
        if ["car", "bike", "motor", "vehicle", "two wheeler", "acko", "digit"].contains(where: { has(text, $0) }) { return .vehicle }
        if ["health", "mediclaim", "star health", "niva bupa", "care health"].contains(where: { has(text, $0) }) { return .health }
        if ["life", "lic", "term"].contains(where: { has(text, $0) }) { return .life }
        return .other
    }

    /// Whether to ask "remind you before this ends?" after a payment, and what
    /// to prefill. Nil when it doesn't look like a renewal, is small or an
    /// EMI/SIP, or the person has said no twice for this provider.
    static func suggest(amount: Double, merchant: String?, note: String?, categoryName: String?,
                        active: [Active], declines: [String: Int], warrantyAllowed: Bool) -> Suggestion? {
        guard amount >= minAmount else { return nil }
        let text = [merchant, note].compactMap { $0 }.joined(separator: " ")
        if skip.contains(where: { has(text, $0) }) { return nil }
        let category = (categoryName ?? "").lowercased()
        let insurer = insurers.first { has(text, $0) }
        let trimmed = merchant?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let provider: String = trimmed.isEmpty ? insurer.map { titleCase($0) } : Optional(trimmed) else { return nil }
        let key = norm(provider)
        if (declines[key] ?? 0) >= maxDeclines { return nil }
        let existing = active.first { norm($0.provider ?? $0.title) == key }
        let kind: RenewalKind
        if vehicleDocs.contains(where: { has(text, $0) }) {
            kind = .document
        } else if insurer != nil || category.contains("insurance") || keywords.contains(where: { has(text, $0) }) {
            kind = .insurance
        } else if has(text, "membership") || has(text, "gym") {
            kind = .membership
        } else if warrantyAllowed, warrantyCategories.contains(where: { category.contains($0) }), amount >= warrantyMinAmount {
            kind = .warranty
        } else {
            return nil
        }
        let cover: InsuranceCover? = kind == .insurance ? cover(for: "\(text) \(category)") : nil
        let title: String
        switch kind {
        case .insurance:
            switch cover {
            case .vehicle: title = "Vehicle insurance"
            case .health: title = "Health insurance"
            case .life: title = "Life insurance"
            default: title = "Insurance"
            }
        case .document: title = "Vehicle papers"
        case .membership: title = "Membership"
        case .warranty:
            let n = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = n.isEmpty ? provider : n
        case .other: title = provider
        }
        return Suggestion(kind: kind, cover: cover, title: existing?.title ?? title, provider: provider, extend: existing)
    }

    private static func titleCase(_ s: String) -> String {
        s.split(separator: " ").map { w in w.count <= 3 ? w.uppercased() : w.prefix(1).uppercased() + w.dropFirst() }.joined(separator: " ")
    }

    static func leftText(_ days: Int) -> String {
        switch days {
        case ..<0: "Ended \(-days) \(days == -1 ? "day" : "days") ago"
        case 0: "Ends today"
        case 1: "Ends tomorrow"
        case 2...60: "\(days) days left"
        case 61..<365: "\(days / 30) months left"
        default: "\(days / 365) \(days / 365 == 1 ? "year" : "years") left"
        }
    }

    static func remindersLine(kind: RenewalKind, cover: InsuranceCover?) -> String {
        let all = offsets(kind: kind, cover: kind == .insurance ? cover : nil)
        let before = all.filter { $0 < 0 }.map { String(-$0) }.joined(separator: ", ")
        let grace = all.contains { $0 > 0 } ? ", and near the end of the grace period" : ""
        return "reminders \(before) days before\(grace)"
    }

    static func icon(_ kind: RenewalKind) -> String {
        switch kind {
        case .insurance: "shield.fill"
        case .warranty: "checkmark.seal.fill"
        case .document: "person.text.rectangle.fill"
        case .membership: "wallet.pass.fill"
        case .other: "calendar.badge.clock"
        }
    }
}

extension Renewal {
    var kindValue: RenewalKind { RenewalKind(rawValue: kind) ?? .insurance }
    var coverValue: InsuranceCover? { cover.flatMap(InsuranceCover.init(rawValue:)) }
    var isActive: Bool { closedAt == nil }
    /// The person's own type for "Other", else the kind's name.
    var kindLabel: String {
        guard kindValue == .other, let typeName, !typeName.isEmpty else { return kindValue.label }
        return typeName
    }
    var daysLeft: Int { RenewalRules.daysLeft(until: endDate) }
    var snapshot: RenewalRules.Active { .init(id: id, title: title, provider: provider, endDate: endDate) }
}

// MARK: - Reminders

/// Local notifications for every reminder still ahead, re-added whenever a
/// renewal changes and at launch (renewals synced from another phone too).
enum RenewalNotifications {
    private static let allOffsets = [-60, -30, -14, -7, -1, 25]

    private static func identifier(_ id: UUID, _ offset: Int) -> String { "tula.renewal.\(id.uuidString).\(offset)" }

    static func cancel(_ id: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: allOffsets.map { identifier(id, $0) })
    }

    static func schedule(_ r: Renewal) {
        cancel(r.id)
        guard r.isActive else { return }
        let calendar = Calendar.current
        for reminder in RenewalRules.reminders(kind: r.kindValue, cover: r.coverValue, endDate: r.endDate) {
            let text = copy(title: r.title, provider: r.provider, offset: reminder.offset, endDate: r.endDate)
            let content = UNMutableNotificationContent()
            content.title = text.title
            content.body = text.body
            content.threadIdentifier = "tula.renewal"
            NotificationPrivacy.apply(to: content, kind: .bill)
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier(r.id, reminder.offset), content: content, trigger: trigger))
        }
    }

    static func rescheduleAll(context: ModelContext) {
        for r in (try? context.fetch(FetchDescriptor<Renewal>())) ?? [] { schedule(r) }
    }

    /// Same words as Android's `NotificationCopy.renewalReminder`.
    static func copy(title: String, provider: String?, offset: Int, endDate: Date) -> (title: String, body: String) {
        let who = provider.map { " · \($0)" } ?? ""
        let date = endDate.formatted(.dateTime.day().month(.abbreviated))
        if offset > 0 { return ("\(title): grace period ends soon", "It ended on \(date). Renew in the next few days to stay covered\(who).") }
        if offset == -1 { return ("\(title) ends tomorrow", "Ends \(date)\(who). Renew today to stay covered.") }
        return ("\(title) ends in \(-offset) days", "Ends \(date)\(who).")
    }
}

// MARK: - After a payment

/// The pending "remind you before this ends?" offer and the "Not now" counts
/// (kept on this phone only). Presented from the root, over any screen.
@Observable @MainActor
final class RenewalOfferCenter {
    static let shared = RenewalOfferCenter()

    struct Offer: Identifiable {
        let id = UUID()
        let expenseID: UUID
        let amount: Double
        let date: Date
        let suggestion: RenewalRules.Suggestion
    }

    var pending: Offer?
    private(set) var declines: [String: Int]
    private static let declinesKey = "renewalPromptDeclines"

    private init() {
        declines = UserDefaults.standard.dictionary(forKey: Self.declinesKey) as? [String: Int] ?? [:]
    }

    static var plusGranted: Bool { EntitlementsStore.shared.access(.renewals).isGranted }

    /// After a new expense is saved: offer to track it when it looks like a renewal.
    func consider(_ expense: Expense, context: ModelContext) {
        let active = ((try? context.fetch(FetchDescriptor<Renewal>(predicate: #Predicate { $0.closedAt == nil }))) ?? []).map(\.snapshot)
        let plus = Self.plusGranted
        guard let suggestion = RenewalRules.suggest(amount: expense.amount, merchant: expense.merchant, note: expense.note,
                                                    categoryName: expense.category?.name, active: active,
                                                    declines: declines, warrantyAllowed: plus) else { return }
        // Free covers 3 active; a 4th waits for Plus, so don't ask (extending one is always fine).
        if suggestion.extend == nil && !plus && active.count >= RenewalRules.freeActive { return }
        let offer = Offer(expenseID: expense.id, amount: expense.amount, date: expense.date, suggestion: suggestion)
        // After the expense sheet has gone, so the two sheets don't collide.
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            pending = offer
        }
    }

    func decline(_ offer: Offer) {
        let key = RenewalRules.norm(offer.suggestion.provider)
        declines[key, default: 0] += 1
        UserDefaults.standard.set(declines, forKey: Self.declinesKey)
        if pending?.id == offer.id { pending = nil }
    }
}

// MARK: - List

private struct RenewalFormRequest: Identifiable {
    let id = UUID()
    let existing: Renewal?
    let offer: RenewalOfferCenter.Offer?
}

struct RenewalsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Renewal.endDate) private var renewals: [Renewal]
    @Query private var recent: [Expense]
    @PrimaryCurrency private var currencyCode
    @State private var form: RenewalFormRequest?
    @State private var showPaywall = false
    private var offers = RenewalOfferCenter.shared

    init() {
        let from = Calendar.current.date(byAdding: .day, value: -60, to: .now) ?? .now
        _recent = Query(filter: #Predicate<Expense> { $0.date >= from }, sort: \Expense.date, order: .reverse)
    }

    private var plus: Bool { RenewalOfferCenter.plusGranted }
    private var active: [Renewal] { renewals.filter(\.isActive) }
    private var ended: [Renewal] { renewals.filter { !$0.isActive }.sorted { $0.endDate > $1.endDate } }
    private var soon: [Renewal] { active.filter { $0.daysLeft <= 30 } }
    private var canAdd: Bool { plus || active.count < RenewalRules.freeActive }

    /// Recent payments that look like renewals and aren't tracked yet (bank-alert ones included).
    private var suggestions: [RenewalOfferCenter.Offer] {
        let linked = Set(renewals.compactMap(\.expenseID))
        let snapshots = active.map(\.snapshot)
        var seen = Set<String>()
        var out: [RenewalOfferCenter.Offer] = []
        for x in recent where !linked.contains(x.id) {
            guard let s = RenewalRules.suggest(amount: x.amount, merchant: x.merchant, note: x.note, categoryName: x.category?.name,
                                               active: snapshots, declines: offers.declines, warrantyAllowed: plus) else { continue }
            if let e = s.extend, e.endDate >= x.date.addingTimeInterval(300 * 86_400) { continue }
            guard seen.insert(RenewalRules.norm(s.provider)).inserted else { continue }
            out.append(.init(expenseID: x.id, amount: x.amount, date: x.date, suggestion: s))
            if out.count == 3 { break }
        }
        return out
    }

    var body: some View {
        let found = suggestions
        List {
            Section {
                Text("\(active.count) active\(soon.isEmpty ? "" : " · \(soon.count) ending soon")")
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 0))
            }
            if renewals.isEmpty && found.isEmpty {
                ContentUnavailableView {
                    Label("Nothing to renew yet", systemImage: "shield")
                } description: {
                    Text("Insurance, warranties, licences and memberships. Tula reminds you before they end, and keeps the receipt a tap away.")
                }
            }
            if !found.isEmpty {
                Section("Looks like a renewal") {
                    ForEach(found) { o in suggestionRow(o) }
                }
            }
            if !active.isEmpty {
                Section("Active") {
                    ForEach(active) { r in
                        Button { form = .init(existing: r, offer: nil) } label: { RenewalRow(renewal: r, currencyCode: currencyCode) }
                            .buttonStyle(.plain)
                    }
                }
            }
            if !ended.isEmpty {
                Section("Not renewing") {
                    ForEach(ended) { r in
                        Button { form = .init(existing: r, offer: nil) } label: { RenewalRow(renewal: r, currencyCode: currencyCode) }
                            .buttonStyle(.plain)
                    }
                }
            }
            if !plus {
                Section {
                    Text("Free tracks insurance, documents and memberships, up to \(RenewalRules.freeActive) at a time. Warranties and more need Plus.")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle("Renewals")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    if canAdd { form = .init(existing: nil, offer: nil) } else { showPaywall = true }
                } label: {
                    Image(systemName: canAdd ? "plus" : "lock.fill")
                }
                .accessibilityLabel(canAdd ? "Add a renewal" : "Add a renewal, needs Plus")
            }
        }
        .sheet(item: $form) { request in
            RenewalFormView(existing: request.existing, offer: request.offer)
        }
        .paywallSheet(isPresented: $showPaywall)
    }

    private func suggestionRow(_ o: RenewalOfferCenter.Offer) -> some View {
        let merchant = recent.first { $0.id == o.expenseID }?.merchant ?? o.suggestion.provider
        return HStack(spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(merchant).font(.tula(.subheadline, weight: .semibold))
                Text("\(Currency.format(o.amount, code: currencyCode)) · \(o.date.formatted(.dateTime.day().month(.abbreviated).year()))")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("No") { offers.decline(o) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            Button(o.suggestion.extend != nil ? "Renewed" : "Track") {
                if o.suggestion.extend != nil || canAdd {
                    let existing = o.suggestion.extend.flatMap { e in renewals.first { $0.id == e.id } }
                    form = .init(existing: existing, offer: o)
                } else {
                    showPaywall = true
                }
            }
            .buttonStyle(.borderless)
            .font(.tula(.subheadline, weight: .bold))
            .foregroundStyle(Color.tulaBrandFallback)
        }
    }
}

struct RenewalRow: View {
    let renewal: Renewal
    let currencyCode: String

    var body: some View {
        let days = renewal.daysLeft
        let soon = renewal.isActive && days <= 30
        let urgent = renewal.isActive && days <= 7
        let meta = [renewal.provider, renewal.amount.map { Currency.format($0, code: currencyCode) }].compactMap { $0 }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: Spacing.md) {
                Image(systemName: RenewalRules.icon(renewal.kindValue))
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color(.tertiarySystemFill)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(renewal.title).font(.tula(.subheadline, weight: .semibold))
                    Text(meta.isEmpty ? renewal.kindLabel : meta)
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(renewal.isActive ? RenewalRules.leftText(days) : "Closed")
                        .font(.tula(.caption, weight: .semibold))
                        .foregroundStyle(urgent ? Color.red : soon ? Color.orange : Color.primary)
                    Text("until \(renewal.endDate.formatted(.dateTime.day().month(.abbreviated).year()))")
                        .font(.tula(.caption))
                        .foregroundStyle(.tertiary)
                }
            }
            if renewal.isActive, (0...365).contains(days) {
                // How much of the last year of cover is used.
                let used = min(1, max(0.02, 1 - Double(days) / 365))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(.tertiarySystemFill))
                        Capsule().fill(soon ? Color.orange : Color(.systemGray3)).frame(width: geo.size.width * used)
                    }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Add, edit, renew

struct RenewalFormView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode

    let existing: Renewal?
    let offer: RenewalOfferCenter.Offer?

    @State private var kind: RenewalKind
    @State private var cover: InsuranceCover
    @State private var title: String
    @State private var provider: String
    /// The chosen term; nil once an exact end date is picked.
    @State private var term: RenewalRules.Term?
    @State private var customOn = false
    @State private var customAmount = ""
    @State private var customUnit: RenewalRules.TermUnit = .months
    @State private var typeName: String
    @FocusState private var focused: Bool
    @State private var end: Date
    @State private var amountText: String
    @State private var note: String
    @State private var showPaywall = false
    @State private var openBill: Expense?
    @State private var confirmDelete = false

    /// A payment for something already tracked moves its end date on.
    private var renewing: Bool { offer != nil && existing != nil }

    init(existing: Renewal?, offer: RenewalOfferCenter.Offer?) {
        self.existing = existing
        self.offer = offer
        let s = offer?.suggestion
        let paidOn = offer?.date ?? .now
        _kind = State(initialValue: existing?.kindValue ?? s?.kind ?? .insurance)
        _cover = State(initialValue: existing?.coverValue ?? s?.cover ?? .vehicle)
        _title = State(initialValue: existing?.title ?? s?.title ?? "")
        _provider = State(initialValue: existing?.provider ?? s?.provider ?? "")
        let isRenewing = offer != nil && existing != nil
        _term = State(initialValue: existing == nil || isRenewing ? .year : nil)
        _typeName = State(initialValue: existing?.typeName ?? "")
        let initialEnd: Date
        if let existing, isRenewing {
            initialEnd = RenewalRules.renewedEnd(from: existing.endDate, paidOn: paidOn, term: .year)
        } else if let existing {
            initialEnd = existing.endDate
        } else {
            initialEnd = Calendar.current.date(byAdding: .month, value: 12, to: Calendar.current.startOfDay(for: paidOn)) ?? paidOn
        }
        _end = State(initialValue: initialEnd)
        let amount = offer?.amount ?? existing?.amount
        _amountText = State(initialValue: amount.map { $0.rounded() == $0 ? String(Int($0)) : String(format: "%.2f", $0) } ?? "")
        _note = State(initialValue: existing?.note ?? "")
    }

    private var plus: Bool { RenewalOfferCenter.plusGranted }
    private var warrantyLocked: Bool { kind == .warranty && !plus }
    private var valid: Bool { !title.trimmingCharacters(in: .whitespaces).isEmpty && !warrantyLocked }
    private var customTerm: RenewalRules.Term? {
        Int(customAmount).flatMap { $0 > 0 ? RenewalRules.Term(amount: min($0, 999), unit: customUnit) : nil }
    }

    private var heading: String {
        if renewing { return "Renewed?" }
        if offer != nil { return "Remind before it ends?" }
        return existing != nil ? "Edit" : "New renewal"
    }

    var body: some View {
        NavigationStack {
            Form {
                if let offer {
                    Section {
                        Text(renewing
                             ? "\(Currency.format(offer.amount, code: currencyCode)) to \(offer.suggestion.provider). Move \(existing?.title ?? "it") on to the new end date?"
                             : "\(Currency.format(offer.amount, code: currencyCode)) to \(offer.suggestion.provider) looks like a renewal. Tula can remind you before it runs out.")
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
                }
                if !renewing {
                    Section {
                        chips(RenewalKind.allCases, selected: kind, label: \.label, locked: { $0 == .warranty && !plus }) { kind = $0 }
                        if warrantyLocked {
                            HStack {
                                Text("Warranties are part of Plus.").font(.tula(.footnote)).foregroundStyle(.secondary)
                                Spacer()
                                Button("See Plus") { showPaywall = true }.font(.tula(.footnote, weight: .semibold))
                            }
                        }
                        if kind == .insurance {
                            chips(InsuranceCover.allCases, selected: cover, label: \.label, locked: { _ in false }) { cover = $0 }
                        }
                        if kind == .other {
                            TextField("Type, e.g. Domain or gas cylinder", text: $typeName)
                                .textInputAutocapitalization(.sentences)
                                .limitText($typeName, to: TextLimits.name)
                                .focused($focused)
                        }
                        TextField("What, e.g. Car insurance", text: $title)
                            .textInputAutocapitalization(.sentences)
                            .limitText($title, to: TextLimits.name)
                            .focused($focused)
                        TextField("From, e.g. ICICI Lombard", text: $provider)
                            .textInputAutocapitalization(.words)
                            .limitText($provider, to: TextLimits.name)
                            .focused($focused)
                    }
                }
                Section {
                    WrapLayout(spacing: 8, alignment: .leading) {
                        ForEach(RenewalRules.Term.presets, id: \.self) { t in
                            chip(t.label, selected: !customOn && term == t, locked: false) { customOn = false; pick(t) }
                        }
                        chip("Custom", selected: customOn, locked: false) {
                            customOn = true
                            if let customTerm { pick(customTerm) }
                        }
                    }
                    .padding(.vertical, 4)
                    if customOn {
                        HStack(spacing: Spacing.sm) {
                            TextField("Number", text: $customAmount)
                                .keyboardType(.numberPad)
                                .monospacedDigit()
                                .focused($focused)
                                .frame(maxWidth: 90)
                                .onChange(of: customAmount) { _, _ in if let customTerm { pick(customTerm) } }
                            Picker("Unit", selection: $customUnit) {
                                ForEach(RenewalRules.TermUnit.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: customUnit) { _, _ in if let customTerm { pick(customTerm) } }
                        }
                    }
                    DatePicker("Ends", selection: Binding(get: { end }, set: { end = $0; term = nil; customOn = false }), displayedComponents: .date)
                } header: {
                    Text(renewing || existing == nil ? "Covered for" : "Renewed for")
                } footer: {
                    Text("Ends \(end.formatted(.dateTime.day().month(.abbreviated).year())) · \(RenewalRules.remindersLine(kind: kind, cover: cover))")
                }
                if !renewing {
                    Section {
                        HStack {
                            Text("Paid, optional")
                            Spacer()
                            Text(Currency.symbol(for: currencyCode)).foregroundStyle(.secondary)
                            TextField("0", text: $amountText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .frame(maxWidth: 120)
                                .focused($focused)
                        }
                        TextField("Note, e.g. policy or model number", text: $note)
                            .focused($focused)
                    }
                }
                // Hidden once the bill is deleted.
                if let id = existing?.expenseID, offer == nil, fetchExpense(id) != nil {
                    Section {
                        Button("Open the bill") { openBill = fetchExpense(id) }
                    }
                }
                if let existing, offer == nil {
                    Section {
                        if existing.isActive {
                            Button("Not renewing — stop reminders") { setClosed(existing, closed: true) }
                        } else {
                            Button("Track again") { setClosed(existing, closed: false) }
                        }
                        Button("Delete", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = false }.fontWeight(.semibold)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(offer != nil ? "Not now" : "Cancel") {
                        if let offer { RenewalOfferCenter.shared.decline(offer) }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(renewing ? "Update" : "Save", action: save)
                        .disabled(!valid)
                        .font(.tula(.subheadline, weight: .semibold))
                }
            }
            .confirmationDialog("Delete \(existing?.title ?? "")?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let existing {
                        RenewalNotifications.cancel(existing.id)
                        context.delete(existing)
                        context.safeSave()
                    }
                    dismiss()
                }
            }
            .paywallSheet(isPresented: $showPaywall)
            .sheet(item: $openBill) { expense in AddExpenseView(existingExpense: expense) }
        }
    }

    private func chips<T: Hashable>(_ all: [T], selected: T, label: KeyPath<T, String>, locked: @escaping (T) -> Bool,
                                    onPick: @escaping (T) -> Void) -> some View {
        // Wraps onto a second line instead of scrolling, so no chip is cut off at the edges.
        WrapLayout(spacing: 8, alignment: .leading) {
            ForEach(all, id: \.self) { value in
                chip(value[keyPath: label], selected: value == selected, locked: locked(value)) { onPick(value) }
            }
        }
        .padding(.vertical, 4)
    }

    private func chip(_ text: String, selected: Bool, locked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if locked { Image(systemName: "lock.fill").font(.system(size: 10, weight: .bold)) }
                Text(text).font(.tula(.footnote, weight: .semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(selected ? Color.onBrand : Color.primary)
            .background(Capsule().fill(selected ? Color.tulaBrandFallback : Color(.tertiarySystemFill)))
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pick(_ t: RenewalRules.Term) {
        term = t
        if let existing, renewing {
            end = RenewalRules.renewedEnd(from: existing.endDate, paidOn: offer?.date ?? .now, term: t)
        } else if let existing {
            end = RenewalRules.renewedEnd(from: existing.endDate, paidOn: .now, term: t)
        } else {
            end = t.end(from: offer?.date ?? .now)
        }
    }

    private func fetchExpense(_ id: UUID) -> Expense? {
        var d = FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }

    private func setClosed(_ r: Renewal, closed: Bool) {
        r.closedAt = closed ? .now : nil
        r.updatedAt = .now
        context.safeSave()
        RenewalNotifications.schedule(r)
        dismiss()
    }

    private func save() {
        let target: Renewal
        if let existing {
            target = existing
        } else {
            target = Renewal(kind: kind, title: title, endDate: end)
            context.insert(target)
        }
        if !renewing {
            target.kind = kind.rawValue
            target.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let p = provider.trimmingCharacters(in: .whitespacesAndNewlines)
            target.provider = p.isEmpty ? nil : p
            target.cover = kind == .insurance ? cover.rawValue : nil
            let t = typeName.trimmingCharacters(in: .whitespacesAndNewlines)
            target.typeName = kind == .other && !t.isEmpty ? t : nil
            let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
            target.note = n.isEmpty ? nil : n
            let amount = Double(amountText.replacingOccurrences(of: ",", with: "")) ?? 0
            target.amount = amount > 0 ? amount : nil
        } else if let offer {
            target.amount = offer.amount
        }
        target.endDate = Calendar.current.startOfDay(for: end)
        if let offer { target.expenseID = offer.expenseID }
        target.closedAt = nil
        target.updatedAt = .now
        context.safeSave()
        RenewalNotifications.schedule(target)
        Haptics.success()
        if let offer, RenewalOfferCenter.shared.pending?.id == offer.id { RenewalOfferCenter.shared.pending = nil }
        dismiss()
    }
}

// MARK: - Home

/// On Home while something ends within 30 days.
struct RenewalsHomeCard: View {
    @Query(filter: #Predicate<Renewal> { $0.closedAt == nil }, sort: \Renewal.endDate) private var active: [Renewal]
    @State private var open = false

    var body: some View {
        let soon = active.filter { $0.daysLeft <= 30 }
        if let first = soon.first {
            let days = first.daysLeft
            Button { open = true } label: {
                HStack(spacing: Spacing.md) {
                    Image(systemName: RenewalRules.icon(first.kindValue))
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(days <= 7 ? Color.red : Color.orange)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(first.title) · \(RenewalRules.leftText(days).lowercased())")
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("Ends \(first.endDate.formatted(.dateTime.day().month(.abbreviated).year()))\(soon.count > 1 ? " · \(soon.count - 1) more soon" : "")")
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(Spacing.lg)
                .background(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous).fill(Color.tulaCardSurface))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $open) {
                NavigationStack { RenewalsView() }
            }
        }
    }
}
