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

import PhotosUI
import QuickLook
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

    /// The days-before choices the form offers for each of its two reminders.
    static let reminderChoices = [1, 2, 7, 14, 30, 90, 180]

    static func choiceLabel(_ days: Int) -> String {
        switch days {
        case 1: "1 day before"
        case 7: "1 week before"
        case 14: "2 weeks before"
        case 30: "1 month before"
        case 90: "3 months before"
        case 180: "6 months before"
        default: "\(days) days before"
        }
    }

    /// What a new renewal of this type starts with: at most two, each one of `reminderChoices`.
    static func defaultChoices(kind: RenewalKind) -> [Int] {
        switch kind {
        case .insurance, .other: [30, 7]
        case .warranty: [30]
        case .document: [90, 14]
        case .membership: [7]
        }
    }

    /// The offsets a renewal reminds on: the person's choice once they have made one, else the
    /// type's rule. A grace-period reminder follows the type and goes only when every reminder is off.
    static func offsets(kind: RenewalKind, cover: InsuranceCover?, chosen: [Int]?) -> [Int] {
        let rule = offsets(kind: kind, cover: cover)
        guard let chosen else { return rule }
        let before = Set(chosen.filter { $0 > 0 }).map { -$0 }
        return before.isEmpty ? [] : before + rule.filter { $0 > 0 }
    }

    static func daysLeft(until end: Date, today: Date = .now, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: end)).day ?? 0
    }

    /// Reminder times still ahead of `now`, earliest first.
    static func reminders(kind: RenewalKind, cover: InsuranceCover?, endDate: Date, chosen: [Int]? = nil,
                          now: Date = .now, calendar: Calendar = .current) -> [(date: Date, offset: Int)] {
        let end = calendar.startOfDay(for: endDate)
        return offsets(kind: kind, cover: cover, chosen: chosen).compactMap { offset -> (date: Date, offset: Int)? in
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

    /// How long cover runs: a step on the ladder, or a custom number of days, months or years.
    struct Term: Hashable, Sendable {
        var amount: Int
        var unit: TermUnit

        /// The common lengths the form steps through, shortest first.
        static let ladder: [Term] = [.init(amount: 1, unit: .months), .init(amount: 3, unit: .months),
                                     .init(amount: 6, unit: .months), .init(amount: 1, unit: .years),
                                     .init(amount: 2, unit: .years), .init(amount: 3, unit: .years),
                                     .init(amount: 5, unit: .years), .init(amount: 10, unit: .years)]
        static let year = Term(amount: 1, unit: .years)

        /// Only for ordering terms against each other and against a picked date.
        var approximateDays: Int {
            switch unit {
            case .days: amount
            case .months: amount * 30
            case .years: amount * 365
            }
        }

        /// The next ladder step shorter (`delta` below zero) or longer than `days`; nil at either end.
        /// Works from a length in days so a custom term or a picked date can step onto the ladder too.
        static func step(from days: Int, by delta: Int) -> Term? {
            delta < 0 ? ladder.last(where: { $0.approximateDays < days }) : ladder.first(where: { $0.approximateDays > days })
        }

        var label: String { "\(amount) \(unit.name(for: amount))" }

        func end(from start: Date, calendar: Calendar = .current) -> Date {
            calendar.date(byAdding: unit.component, value: max(amount, 1), to: calendar.startOfDay(for: start)) ?? start
        }
    }

    enum TermUnit: String, CaseIterable, Hashable, Sendable {
        case days, months, years

        var label: String { rawValue.capitalized }

        /// "month" for one, "months" otherwise.
        func name(for amount: Int) -> String { amount == 1 ? String(rawValue.dropLast()) : rawValue }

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
            case .vehicle: title = "Vehicle Insurance"
            case .health: title = "Health Insurance"
            case .life: title = "Life Insurance"
            default: title = "Insurance"
            }
        case .document: title = "Vehicle Papers"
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
        case 2...60: "Ends in \(days) days"
        case 61..<365: "Ends in \(days / 30) months"
        default: "Ends in \(days / 365) \(days / 365 == 1 ? "year" : "years")"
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

extension RenewalKind {
    var tint: Color {
        switch self {
        case .insurance: .indigo
        case .warranty: .teal
        case .document: .blue
        case .membership: .pink
        case .other: .gray
        }
    }

    var namePlaceholder: String {
        switch self {
        case .insurance: "Car insurance"
        case .warranty: "Washing machine"
        case .document: "Passport"
        case .membership: "Gym membership"
        case .other: "Domain name"
        }
    }

    var providerPlaceholder: String {
        switch self {
        case .insurance: "Insurance company"
        case .warranty: "Store name"
        case .document: "Issuing office"
        case .membership: "Gym name"
        case .other: "Provider"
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
    static func notifications(for r: Renewal, now: Date) -> [PlannedNotification] {
        guard r.isActive else { return [] }
        return RenewalRules.reminders(kind: r.kindValue, cover: r.coverValue, endDate: r.endDate,
                                      chosen: r.reminderOffsets, now: now).map { reminder in
            let words = copy(title: r.title, provider: r.provider, offset: reminder.offset, endDate: r.endDate)
            let text = NotificationPrivacy.resolve(title: words.title, body: words.body, kind: .bill,
                                                   containsPrivate: false, detail: PrivacySettings.notificationDetail)
            return PlannedNotification(id: "tula.renewal.\(r.id.uuidString).\(reminder.offset)", kind: .renewal,
                                       fireAt: reminder.date, title: text.title, body: text.body, threadID: "tula.renewal")
        }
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

private struct RenewalFormRequest: Identifiable, Hashable {
    let id = UUID()
    let existing: Renewal?
    let offer: RenewalOfferCenter.Offer?

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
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

    /// "3 active · 1 ends this month".
    private var summary: String {
        guard !active.isEmpty else { return "" }
        let cal = Calendar.current
        let thisMonth = active.filter { $0.endDate >= .now && cal.isDate($0.endDate, equalTo: .now, toGranularity: .month) }.count
        return "\(active.count) active" + (thisMonth > 0 ? " · \(thisMonth) ends this month" : "")
    }

    private func add() {
        if canAdd { form = .init(existing: nil, offer: nil) } else { showPaywall = true }
    }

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
            if renewals.isEmpty && found.isEmpty {
                FeatureHero(intro: .renewals, actionTitle: "Add a Renewal", action: add)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            } else {
                Section { FeatureIntroCard(intro: .renewals, framed: false) }
            }
            if !found.isEmpty {
                Section {
                    ForEach(found) { o in suggestionRow(o) }
                } header: {
                    sectionHeader("Suggested")
                }
            }
            if !active.isEmpty {
                Section {
                    ForEach(active) { r in
                        Button { form = .init(existing: r, offer: nil) } label: { RenewalRow(renewal: r, currencyCode: currencyCode) }
                            .buttonStyle(.plain)
                    }
                } header: {
                    sectionHeader("Active")
                }
            }
            if !ended.isEmpty {
                Section {
                    ForEach(ended) { r in
                        Button { form = .init(existing: r, offer: nil) } label: { RenewalRow(renewal: r, currencyCode: currencyCode) }
                            .buttonStyle(.plain)
                    }
                } header: {
                    sectionHeader("Not Renewing")
                }
            }
            if !plus {
                Section {
                    Text("Free keeps \(RenewalRules.freeActive) at a time. Warranties and attachments need Plus.")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .countsUse(.renewals)
        .tulaSettingsList("Renewals")
        .tulaNavigationSubtitle(summary)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(action: add) {
                    Image(systemName: canAdd ? "plus" : "lock.fill")
                }
                .accessibilityLabel(canAdd ? "Add a renewal" : "Add a renewal, needs Plus")
            }
        }
        // Pushed, not a sheet: from Home this list is already a sheet.
        .navigationDestination(item: $form) { request in
            RenewalFormView(existing: request.existing, offer: request.offer, pushed: true)
        }
        .paywallSheet(isPresented: $showPaywall)
    }

    /// The count of what's ending soon rides on the Active header instead of a line of its own.
    private func sectionHeader(_ title: String, note: String? = nil) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let note {
                Text(note).foregroundStyle(.orange)
            }
        }
        .font(.tula(.subheadline, weight: .medium))
        .textCase(nil)
    }

    private func suggestionRow(_ o: RenewalOfferCenter.Offer) -> some View {
        let merchant = recent.first { $0.id == o.expenseID }?.merchant ?? o.suggestion.provider
        let extends = o.suggestion.extend != nil
        // One row like the active ones: details on the left, a compact Add and a dismiss × on the right.
        return HStack(spacing: Spacing.md) {
            RenewalIconTile(kind: o.suggestion.kind)
            VStack(alignment: .leading, spacing: 2) {
                Text(merchant)
                    .font(.tula(.subheadline, weight: .semibold))
                    .lineLimit(1)
                Text("\(Currency.format(o.amount.rounded(), code: currencyCode)) · \(o.date.formatted(.dateTime.day().month(.abbreviated)))")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Spacing.sm)
            Button(extends ? "Renewed" : "Add") { accept(o, extends: extends) }
                .buttonStyle(.tulaLink)
                .font(.tula(.footnote, weight: .semibold))
                .accessibilityLabel(extends ? "Mark \(merchant) renewed" : "Add \(merchant) as a renewal")
            Button { offers.decline(o) } label: {
                Image(systemName: "xmark")
                    .font(.tula(.caption, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Not a renewal")
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Not a renewal") { offers.decline(o) }
        }
    }

    private func accept(_ o: RenewalOfferCenter.Offer, extends: Bool) {
        if extends || canAdd {
            let existing = o.suggestion.extend.flatMap { e in renewals.first { $0.id == e.id } }
            form = .init(existing: existing, offer: o)
        } else {
            showPaywall = true
        }
    }
}

/// The type's icon on its tint, leading every row on the Renewals screen.
struct RenewalIconTile: View {
    let kind: RenewalKind

    var body: some View {
        Image(systemName: RenewalRules.icon(kind))
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(kind.tint)
            .frame(width: 36, height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(kind.tint.opacity(0.16)))
            .accessibilityHidden(true)
    }
}

struct RenewalRow: View {
    let renewal: Renewal
    let currencyCode: String

    var body: some View {
        let days = renewal.daysLeft
        let soon = renewal.isActive && days <= 30
        let urgent = renewal.isActive && days <= 7
        // Amount first: a long provider name is what gets cut off, not the amount.
        let meta = [renewal.amount.map { Currency.format($0, code: currencyCode) }, renewal.provider].compactMap { $0 }.joined(separator: " · ")
        let _ = RenewalAttachmentRevision.shared.value
        let attached = RenewalAttachments.count(for: renewal.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: Spacing.md) {
                RenewalIconTile(kind: renewal.kindValue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(renewal.title)
                        .font(.tula(.subheadline, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: Spacing.xs) {
                        Text(meta.isEmpty ? renewal.kindLabel : meta)
                            .lineLimit(1)
                        if attached > 0 {
                            Label("\(attached)", systemImage: "paperclip")
                                .labelStyle(.titleAndIcon)
                                .fixedSize()
                                .accessibilityLabel(attached == 1 ? "1 attachment" : "\(attached) attachments")
                        }
                    }
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: Spacing.sm)
                // Days left only when it needs attention; otherwise the date says enough.
                VStack(alignment: .trailing, spacing: 2) {
                    if !renewal.isActive {
                        Text("Ended \(renewal.endDate.formatted(.dateTime.day().month(.abbreviated)))")
                            .font(.tula(.footnote, weight: .semibold))
                            .foregroundStyle(.secondary)
                    } else if soon {
                        Text(RenewalRules.leftText(days))
                            .font(.tula(.footnote, weight: .semibold))
                            .foregroundStyle(urgent ? Color.red : Color.orange)
                    }
                    if renewal.isActive {
                        // Within a month the exact day matters; further out the month and year say enough.
                        Text(soon
                             ? "Ends \(renewal.endDate.formatted(.dateTime.day().month(.abbreviated)))"
                             : "Until \(renewal.endDate.formatted(.dateTime.month(.abbreviated).year()))")
                            .font(.tula(.footnote))
                            .foregroundStyle(soon ? HierarchicalShapeStyle.tertiary : HierarchicalShapeStyle.secondary)
                    }
                }
                .fixedSize()
            }
            if soon, (0...30).contains(days) {
                // How much of the last year of cover is used.
                let used = min(1, max(0.02, 1 - Double(days) / 365))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(.tertiarySystemFill))
                        Capsule().fill(soon ? Color.orange : renewal.kindValue.tint).frame(width: geo.size.width * used)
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
    /// True when pushed onto the renewals list's stack instead of presented as its own sheet.
    let pushed: Bool

    @State private var kind: RenewalKind
    @State private var cover: InsuranceCover
    @State private var title: String
    @State private var provider: String
    /// The chosen term; nil once an exact end date is picked.
    @State private var term: RenewalRules.Term?
    @State private var showExactLength = false
    @State private var customAmount = ""
    @State private var customUnit: RenewalRules.TermUnit = .months
    @State private var typeName: String
    @FocusState private var focused: Bool
    @State private var end: Date
    @State private var amount: Double
    @State private var note: String
    /// Days before the end; nil is "None".
    @State private var firstReminder: Int?
    @State private var secondReminder: Int?
    /// Once the person picks a reminder, changing the type no longer resets them to its defaults.
    @State private var remindersEdited: Bool
    @State private var showPaywall = false
    @State private var openBill: Expense?
    @State private var confirmDelete = false
    @State private var deletePending = false
    /// Files are kept under this id; a new renewal takes it when saved.
    @State private var attachmentID: UUID
    @State private var attachments: [RenewalAttachments.File] = []
    @State private var showCamera = false
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var previewURL: URL?
    @State private var attachError: String?

    /// A payment for something already tracked moves its end date on.
    private var renewing: Bool { offer != nil && existing != nil }

    init(existing: Renewal?, offer: RenewalOfferCenter.Offer?, pushed: Bool = false) {
        self.existing = existing
        self.offer = offer
        self.pushed = pushed
        _attachmentID = State(initialValue: existing?.id ?? UUID())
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
        _amount = State(initialValue: offer?.amount ?? existing?.amount ?? 0)
        _note = State(initialValue: existing?.note ?? "")
        let reminders = (existing?.reminderOffsets ?? RenewalRules.defaultChoices(kind: existing?.kindValue ?? s?.kind ?? .insurance))
            .sorted(by: >)
        _firstReminder = State(initialValue: reminders.first)
        _secondReminder = State(initialValue: reminders.dropFirst().first)
        _remindersEdited = State(initialValue: existing?.reminderOffsets != nil)
    }

    private var plus: Bool { RenewalOfferCenter.plusGranted }
    private var warrantyLocked: Bool { kind == .warranty && !plus }
    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !trimmedTitle.isEmpty && !warrantyLocked }
    private var customTerm: RenewalRules.Term? {
        Int(customAmount).flatMap { $0 > 0 ? RenewalRules.Term(amount: min($0, 999), unit: customUnit) : nil }
    }

    private var heading: String {
        if renewing { return "Renewed?" }
        if offer != nil { return "Remind before it ends?" }
        return existing != nil ? "Edit" : "New renewal"
    }

    private var endsLine: String {
        let date = end.formatted(.dateTime.day().month(.abbreviated).year())
        return "\(RenewalRules.leftText(RenewalRules.daysLeft(until: end))) · \(date)"
    }

    var body: some View {
        SheetOrPushed(pushed: pushed) {
            ScrollView {
                VStack(spacing: Spacing.xl) {
                    TulaFormHero(icon: RenewalRules.icon(kind), tint: kind.tint,
                                 title: trimmedTitle, placeholder: kind.namePlaceholder, subtitle: endsLine)
                    if let offer {
                        Text(renewing
                             ? "\(Currency.format(offer.amount, code: currencyCode)) to \(offer.suggestion.provider). Move \(existing?.title ?? "it") on to the new end date?"
                             : "\(Currency.format(offer.amount, code: currencyCode)) to \(offer.suggestion.provider) looks like a renewal. Tula can remind you before it runs out.")
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if !renewing { detailsCard }
                    coverSection
                    if !renewing { optionalCard }
                    if !renewing { attachmentsSection }
                    if !renewing, trimmedTitle.isEmpty {
                        TulaFormHint(text: "Add a name to save.")
                    }
                    if let existing, offer == nil { editActions(existing) }
                }
                .padding(.horizontal, Spacing.lg)
                .padding(.top, Spacing.sm)
                .padding(.bottom, Spacing.xxl)
                .animation(AppAnimation.adaptive(AppAnimation.gentle), value: kind)
            }
            .background(Color.tulaBackground)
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
                        if existing == nil { RenewalAttachments.removeAll(for: attachmentID) }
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
                    deletePending = true
                    dismiss()
                }
            }
            .paywallSheet(isPresented: $showPaywall)
            .navigationDestination(item: $openBill) { expense in AddExpenseView(existingExpense: expense, pushed: true) }
            .onChange(of: kind) { _, new in
                Haptics.selection()
                guard !remindersEdited else { return }
                let defaults = RenewalRules.defaultChoices(kind: new)
                firstReminder = defaults.first
                secondReminder = defaults.dropFirst().first
            }
            .onDisappear(perform: finishPendingDelete)
            .onAppear { attachments = RenewalAttachments.files(for: attachmentID) }
            .fullScreenCover(isPresented: $showCamera) {
                ReceiptPicker(source: .camera) { pages in
                    showCamera = false
                    addImages(pages)
                }
                .ignoresSafeArea()
            }
            .photosPicker(isPresented: $showPhotos, selection: $photoItems,
                          maxSelectionCount: max(1, RenewalAttachments.maxCount - attachments.count), matching: .images)
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                photoItems = []
                Task { await addPhotos(items) }
            }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true, onCompletion: importFiles)
            .quickLookPreview($previewURL, in: previewURLs)
            .alert("Couldn't add the file", isPresented: Binding(get: { attachError != nil }, set: { if !$0 { attachError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(attachError ?? "")
            }
        }
    }

    // MARK: Attachments

    /// The receipt on the bill this renewal came from.
    private var billExpenseID: UUID? { existing?.expenseID ?? offer?.expenseID }

    /// The bill's photo, written out so Quick Look can open it.
    private var billPhotoURL: URL? {
        guard let id = billExpenseID, let data = fetchExpense(id)?.receiptImageData else { return nil }
        let url = FileManager.default.temporaryDirectory.appending(path: "bill-\(id.uuidString).jpg")
        if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try? data.write(to: url, options: .atomic)
        }
        return url
    }

    private var previewURLs: [URL] {
        [billPhotoURL].compactMap { $0 } + attachments.map(\.url)
    }

    private var attachmentsSection: some View {
        let bill = billPhotoURL
        let full = attachments.count >= RenewalAttachments.maxCount
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "Attachments") {
                if !attachments.isEmpty {
                    Text("\(attachments.count) of \(RenewalAttachments.maxCount)")
                        .font(.tula(.caption))
                        .foregroundStyle(.tertiary)
                }
            }
            TulaFormCard {
                if bill != nil || !attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Spacing.sm) {
                            if let bill {
                                Button { previewURL = bill } label: { RenewalAttachmentTile(url: bill, badge: "Bill") }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Photo from the bill")
                            }
                            ForEach(attachments) { file in
                                Button { previewURL = file.url } label: {
                                    RenewalAttachmentTile(url: file.url, badge: file.isPDF ? "PDF" : nil)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(file.isPDF ? file.name : "Photo")
                                .contextMenu {
                                    Button(role: .destructive) { removeAttachment(file) } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, Spacing.lg)
                        .padding(.vertical, Spacing.md)
                    }
                    if !full { TulaFormDivider() }
                }
                if !full { addAttachmentRow }
            }
            TulaFormHint(text: "Kept on this iPhone and in backups.",
                         icon: "paperclip")
        }
    }

    @ViewBuilder
    private var addAttachmentRow: some View {
        let label = TulaFormRow(icon: "paperclip", label: "Add a file") {
            Image(systemName: plus ? "plus" : "lock.fill")
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(plus ? Color.tulaBrandFallback : Color.secondary)
        }
        .contentShape(Rectangle())
        if plus {
            Menu {
                Button { showCamera = true } label: { Label("Take photo", systemImage: "camera") }
                Button { showPhotos = true } label: { Label("Choose photo", systemImage: "photo.on.rectangle") }
                Button { showFiles = true } label: { Label("Choose file or PDF", systemImage: "folder") }
            } label: { label }
            .buttonStyle(.plain)
        } else {
            Button { showPaywall = true } label: { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Add a file, Plus")
        }
    }

    private func addImages(_ images: [UIImage]) {
        let id = attachmentID
        let steps: [() throws -> RenewalAttachments.File] = images.map { image in
            { try RenewalAttachments.addImage(image, to: id) }
        }
        addAttachments(steps)
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else {
            attachError = RenewalAttachments.AddError.unreadable.localizedDescription
            return
        }
        let id = attachmentID
        let steps: [() throws -> RenewalAttachments.File] = urls.map { url in
            { try RenewalAttachments.addFile(at: url, to: id) }
        }
        addAttachments(steps)
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        var images: [UIImage] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                images.append(image)
            }
        }
        if images.count < items.count { attachError = RenewalAttachments.AddError.unreadable.localizedDescription }
        addImages(images)
    }

    /// Stops at the first failure so one alert explains it.
    private func addAttachments(_ steps: [() throws -> RenewalAttachments.File]) {
        for step in steps {
            do { _ = try step() } catch {
                attachError = error.localizedDescription
                break
            }
        }
        if !steps.isEmpty { Haptics.selection() }
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
            attachments = RenewalAttachments.files(for: attachmentID)
        }
    }

    private func removeAttachment(_ file: RenewalAttachments.File) {
        RenewalAttachments.remove(file)
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
            attachments = RenewalAttachments.files(for: attachmentID)
        }
    }

    private var detailsCard: some View {
        TulaFormCard {
            TulaFormRow(icon: "square.grid.2x2", label: "Type") {
                Menu {
                    Picker("Type", selection: $kind) {
                        ForEach(RenewalKind.allCases, id: \.self) { option in
                            Label(option == .warranty && !plus ? "\(option.label) (Plus)" : option.label,
                                  systemImage: RenewalRules.icon(option))
                                .tag(option)
                        }
                    }
                } label: {
                    TulaMenuValue(text: kind.label)
                }
            }
            if warrantyLocked {
                TulaFormDivider()
                HStack {
                    Text("Warranties are part of Plus.")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("See Plus") { showPaywall = true }
                        .font(.tula(.footnote, weight: .semibold))
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, Spacing.lg)
            }
            if kind == .insurance {
                TulaFormDivider()
                TulaFormRow(icon: "umbrella", label: "Cover") {
                    Menu {
                        Picker("Cover", selection: $cover) {
                            ForEach(InsuranceCover.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    } label: {
                        TulaMenuValue(text: cover.label)
                    }
                }
            }
            if kind == .other {
                TulaFormDivider()
                TulaFormTextRow(icon: "tag", label: "Type name", placeholder: "e.g. Domain, gas cylinder", text: $typeName)
                    .focused($focused)
            }
            TulaFormDivider()
            TulaFormTextRow(icon: "text.alignleft", label: "Name", placeholder: "e.g. \(kind.namePlaceholder)", text: $title)
                .focused($focused)
            TulaFormDivider()
            TulaFormTextRow(icon: "building.2", label: "Provider", placeholder: "e.g. \(kind.providerPlaceholder)",
                            text: $provider, capitalization: .words)
                .focused($focused)
        }
    }

    private var coverSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: renewing || existing == nil ? "Covered for" : "Renewed for")
            TulaFormCard {
                TulaFormStepper(
                    title: term?.label ?? "Exact date",
                    note: showExactLength ? "Type a length below" : "Tap to type an exact length",
                    canStepBack: RenewalRules.Term.step(from: currentLengthDays, by: -1) != nil,
                    canStepForward: RenewalRules.Term.step(from: currentLengthDays, by: 1) != nil,
                    backLabel: "Shorter",
                    forwardLabel: "Longer",
                    onStep: stepLength,
                    onTapTitle: {
                        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { showExactLength.toggle() }
                    }
                )
                Divider()
                if showExactLength {
                    exactLengthRow
                    TulaFormDivider()
                }
                TulaFormRow(icon: "calendar", label: "Ends") {
                    DatePicker("Ends",
                               selection: Binding(get: { end }, set: { end = $0; term = nil; customAmount = "" }),
                               displayedComponents: .date)
                        .labelsHidden()
                }
                .padding(.vertical, Spacing.sm)
                TulaFormDivider()
                reminderRow(icon: "bell", label: "Reminder", selection: $firstReminder)
                TulaFormDivider()
                reminderRow(icon: "bell.badge", label: "Second reminder", selection: $secondReminder)
            }
            TulaFormHint(text: remindersSummary, icon: "bell")
        }
    }

    private func reminderRow(icon: String, label: String, selection: Binding<Int?>) -> some View {
        TulaFormRow(icon: icon, label: label) {
            Menu {
                Picker(label, selection: Binding(get: { selection.wrappedValue },
                                                 set: { selection.wrappedValue = $0; remindersEdited = true })) {
                    Text("None").tag(Int?.none)
                    Divider()
                    ForEach(RenewalRules.reminderChoices, id: \.self) { days in
                        Text(RenewalRules.choiceLabel(days)).tag(Int?.some(days))
                    }
                }
            } label: {
                TulaMenuValue(text: selection.wrappedValue.map(RenewalRules.choiceLabel) ?? "None")
            }
        }
    }

    /// The two menus as stored: days before, longest first, without a repeat.
    private var chosenReminders: [Int] {
        Set([firstReminder, secondReminder].compactMap { $0 }).sorted(by: >)
    }

    /// The dates the choices come to for this end date, so a choice that has already passed shows as such.
    private var remindersSummary: String {
        guard !chosenReminders.isEmpty else { return "No reminders for this one." }
        let dates = RenewalRules.reminders(kind: kind, cover: kind == .insurance ? cover : nil, endDate: end,
                                           chosen: chosenReminders)
            .map { $0.date.formatted(.dateTime.day().month(.abbreviated)) }
        guard !dates.isEmpty else { return "Those dates have already passed for this end date." }
        return "Reminders on \(dates.formatted(.list(type: .and)))."
    }

    private var exactLengthRow: some View {
        TulaFormRow(icon: "slider.horizontal.3", label: "Exact length") {
            HStack(spacing: Spacing.sm) {
                TextField("0", text: $customAmount)
                    .keyboardType(.numberPad)
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 52, height: 44)
                    .focused($focused)
                    .accessibilityLabel("Exact length")
                Menu {
                    Picker("Unit", selection: $customUnit) {
                        ForEach(RenewalRules.TermUnit.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                } label: {
                    TulaMenuValue(text: customUnit.name(for: Int(customAmount) ?? 0))
                }
            }
        }
        .onChange(of: customAmount) { _, _ in applyCustom() }
        .onChange(of: customUnit) { _, _ in applyCustom() }
    }

    private var optionalCard: some View {
        TulaFormCard {
            TulaFormRow(icon: "banknote", label: "Paid") {
                FormattedAmountField(value: $amount, currencyCode: currencyCode, placeholder: "Optional",
                                     font: .tula(.subheadline, weight: .semibold), accessibilityLabel: "Amount paid")
                    .frame(minHeight: 44)
                    .focused($focused)
            }
            TulaFormDivider()
            TulaFormTextRow(icon: "note.text", label: "Note", placeholder: "e.g. policy or model number",
                            text: $note, limit: TextLimits.note)
                .focused($focused)
        }
    }

    private func editActions(_ existing: Renewal) -> some View {
        VStack(spacing: Spacing.sm) {
            // Hidden once the bill is deleted.
            if let id = existing.expenseID, fetchExpense(id) != nil {
                TulaFormCard {
                    Button { openBill = fetchExpense(id) } label: {
                        TulaFormRow(icon: "doc.text", label: "Open the bill") {
                            Image(systemName: "chevron.right")
                                .font(.tula(.caption, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Button(existing.isActive ? "Stop reminders" : "Track again") {
                setClosed(existing, closed: existing.isActive)
            }
            .font(.tula(.subheadline, weight: .semibold))
            .frame(minHeight: 44)
            Button("Delete", role: .destructive) { confirmDelete = true }
                .font(.tula(.subheadline, weight: .semibold))
                .frame(minHeight: 44)
        }
    }

    private func applyCustom() {
        guard let customTerm else { return }
        pick(customTerm)
    }

    /// The length the stepper moves from: the chosen term, or the days to a picked date.
    private var currentLengthDays: Int {
        term?.approximateDays ?? RenewalRules.daysLeft(until: end)
    }

    private func stepLength(_ delta: Int) {
        guard let next = RenewalRules.Term.step(from: currentLengthDays, by: delta) else { return }
        customAmount = ""
        showExactLength = false
        pick(next)
    }

    /// Runs once the sheet has gone: deleting while it is on screen re-renders it from a deleted model.
    private func finishPendingDelete() {
        guard deletePending, let existing else { return }
        deletePending = false
        RenewalAttachments.removeAll(for: existing.id)
        context.delete(existing)
        context.safeSave()
        NotificationPlanner.requestPlan()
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
        NotificationPlanner.requestPlan()
        dismiss()
    }

    private func save() {
        let target: Renewal
        if let existing {
            target = existing
        } else {
            target = Renewal(kind: kind, title: title, endDate: end)
            target.id = attachmentID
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
            target.amount = amount > 0 ? amount : nil
        } else if let offer {
            target.amount = offer.amount
        }
        let newEnd = Calendar.current.startOfDay(for: end)
        // A closed renewal stays closed through an edit, unless it was renewed (its end moved on).
        if existing == nil || renewing || newEnd > target.endDate { target.closedAt = nil }
        target.endDate = newEnd
        target.reminderOffsets = chosenReminders
        if let offer { target.expenseID = offer.expenseID }
        target.updatedAt = .now
        context.safeSave()
        Task {
            _ = await NotificationManager.requestAuthorization()
            NotificationPlanner.requestPlan()
        }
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
                NavigationStack {
                    RenewalsView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Done") { open = false } }
                        }
                }
            }
        }
    }
}
