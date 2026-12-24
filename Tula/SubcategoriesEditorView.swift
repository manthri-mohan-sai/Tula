//
//  SubcategoriesEditorView.swift
//  Tula
//
//  A category's subcategories: add your own, rename or delete them, hide the
//  fixed ones, and review names merged from another phone. Changes apply
//  straight away (they move items and remembered choices with them).
//  Android's `SubcategoriesScreen` follows the same rules.
//

import SwiftUI
import SwiftData

/// Changes to a category's subcategories, with the items and remembered
/// choices that use them.
@MainActor
enum SubcategoryEditing {
    /// Items and remembered choices that end up in `category` under a subcategory.
    private static func items(in category: Category, context: ModelContext) -> [LineItem] {
        let id = category.id
        let all = (try? context.fetch(FetchDescriptor<LineItem>(predicate: #Predicate { $0.subcategory != nil }))) ?? []
        return all.filter { ($0.categoryID ?? $0.expense?.category?.id) == id }
    }

    private static func rules(in category: Category, context: ModelContext) -> [ItemRule] {
        let id = category.id
        return ((try? context.fetch(FetchDescriptor<ItemRule>(predicate: #Predicate { $0.subcategory != nil }))) ?? [])
            .filter { $0.categoryID == id }
    }

    /// How many items sit under each subcategory, by lowercased name.
    static func usage(of category: Category, context: ModelContext) -> [String: Int] {
        items(in: category, context: context).reduce(into: [:]) { counts, item in
            if let sub = item.subcategory { counts[sub.lowercased(), default: 0] += 1 }
        }
    }

    /// Moves items and remembered choices from `old` to `new` (nil = no subcategory).
    private static func move(_ old: String, to new: String?, in category: Category, context: ModelContext) {
        let key = old.lowercased()
        for item in items(in: category, context: context) where item.subcategory?.lowercased() == key {
            item.subcategory = new
        }
        for rule in rules(in: category, context: context) where rule.subcategory?.lowercased() == key {
            rule.subcategory = new
            rule.updatedAt = .now
        }
    }

    /// Why a name can't be used, or nil when it can.
    static func problem(with name: String, in category: Category, except current: String? = nil) -> String? {
        guard let clean = Subcategories.clean(name) else { return "Enter a name." }
        let taken = category.subcategoryNames.contains {
            $0.caseInsensitiveCompare(clean) == .orderedSame && $0.caseInsensitiveCompare(current ?? "") != .orderedSame
        }
        return taken ? "\(category.name) already has \(clean)." : nil
    }

    static func add(_ name: String, to category: Category, context: ModelContext) {
        category.addSubcategory(name)
        context.safeSave()
    }

    /// Only the person's own can be renamed; a fixed one is hidden instead.
    static func rename(_ old: String, to name: String, in category: Category, context: ModelContext) {
        guard let clean = Subcategories.clean(name), problem(with: clean, in: category, except: old) == nil,
              let index = category.customSubcategories.firstIndex(where: { $0.caseInsensitiveCompare(old) == .orderedSame })
        else { return }
        category.customSubcategories[index] = clean
        // Another phone may still have the old name: removing it keeps a merge from bringing it back.
        if old.caseInsensitiveCompare(clean) != .orderedSame { category.removedSubcategories.append(old) }
        category.removedSubcategories.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        move(old, to: clean, in: category, context: context)
        context.safeSave()
    }

    /// The person's own: gone, its items to "Other" (no subcategory).
    static func delete(_ name: String, from category: Category, context: ModelContext) {
        category.customSubcategories.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        if !category.removedSubcategories.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            category.removedSubcategories.append(name)
        }
        move(name, to: nil, in: category, context: context)
        context.safeSave()
    }

    /// A fixed one: hidden from pickers and new sorting. Its items keep the
    /// name (they show as Other), so showing it again brings them back.
    static func hide(_ name: String, in category: Category, context: ModelContext) {
        guard !category.removedSubcategories.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        category.removedSubcategories.append(name)
        context.safeSave()
    }

    static func show(_ name: String, in category: Category, context: ModelContext) {
        category.removedSubcategories.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        context.safeSave()
    }
}

struct SubcategoriesEditorView: View {
    @Environment(\.modelContext) private var context
    @Bindable var category: Category

    @State private var usage: [String: Int] = [:]
    @State private var review: [String]?
    @State private var adding = false
    @State private var renaming: String?
    @State private var draft = ""
    @State private var deleting: String?

    private var fixed: [String] { ItemTaxonomy.subcategories(of: category.name) }
    private var hidden: [String] {
        fixed.filter { name in category.removedSubcategories.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
    }
    private func isOwn(_ name: String) -> Bool {
        category.customSubcategories.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    var body: some View {
        List {
            if let review { reviewSection(review) }

            Section {
                ForEach(category.subcategoryNames, id: \.self) { name in
                    row(name)
                }
                Button {
                    draft = ""
                    adding = true
                } label: {
                    Label("Add subcategory", systemImage: "plus.circle.fill")
                        .font(.tula(.subheadline, weight: .semibold))
                }
            } footer: {
                Text("Items on your bills are sorted into these. Deleting one of yours moves its items to Other.")
                    .font(.tula(.footnote))
            }

            if !hidden.isEmpty {
                Section {
                    ForEach(hidden, id: \.self) { name in
                        HStack {
                            Text(name)
                                .font(.tula(.subheadline))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Show") { SubcategoryEditing.show(name, in: category, context: context); refresh() }
                                .font(.tula(.subheadline, weight: .semibold))
                                .buttonStyle(.borderless)
                        }
                    }
                } header: {
                    Text("Hidden")
                } footer: {
                    Text("Hidden ones aren't offered or used for sorting. Items already in them show as Other.")
                        .font(.tula(.footnote))
                }
            }
        }
        .navigationTitle("Subcategories")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: refresh)
        .alert("New subcategory", isPresented: $adding) {
            TextField("Name", text: $draft).textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) {}
            Button("Add") { SubcategoryEditing.add(draft, to: category, context: context); refresh() }
                .disabled(SubcategoryEditing.problem(with: draft, in: category) != nil)
        } message: {
            Text(SubcategoryEditing.problem(with: draft, in: category).flatMap { draft.isEmpty ? nil : $0 } ?? "In \(category.name).")
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $draft).textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let old = renaming { SubcategoryEditing.rename(old, to: draft, in: category, context: context) }
                refresh()
            }
            .disabled(SubcategoryEditing.problem(with: draft, in: category, except: renaming) != nil)
        } message: {
            Text("Items and remembered choices move to the new name.")
        }
        .confirmationDialog(
            deleting.map { "Delete \($0)?" } ?? "",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let name = deleting { SubcategoryEditing.delete(name, from: category, context: context) }
                refresh()
            }
        } message: {
            if let name = deleting, let count = usage[name.lowercased()], count > 0 {
                Text("\(count) \(count == 1 ? "item moves" : "items move") to Other.")
            }
        }
    }

    private func row(_ name: String) -> some View {
        let count = usage[name.lowercased()] ?? 0
        let own = isOwn(name)
        return HStack(spacing: Spacing.sm) {
            Text(name)
                .font(.tula(.subheadline))
            if own {
                Text("Yours")
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.tulaBrandFallback.opacity(0.12)))
            }
            Spacer()
            if count > 0 {
                Text("\(count)")
                    .font(.tula(.footnote))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(count) items")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if own {
                Button("Delete", role: .destructive) { deleting = name }
                Button("Rename") { draft = name; renaming = name }
                    .tint(.blue)
            } else {
                Button("Hide") { SubcategoryEditing.hide(name, in: category, context: context); refresh() }
                    .tint(.orange)
            }
        }
        .contextMenu {
            if own {
                Button { draft = name; renaming = name } label: { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive) { deleting = name } label: { Label("Delete", systemImage: "trash") }
            } else {
                Button { SubcategoryEditing.hide(name, in: category, context: context); refresh() } label: {
                    Label("Hide", systemImage: "eye.slash")
                }
            }
        }
    }

    /// Names that arrived from two phones at once: keep them, or remove the ones not wanted.
    private func reviewSection(_ names: [String]) -> some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Label("Merged from your other device", systemImage: "arrow.triangle.merge")
                    .font(.tula(.subheadline, weight: .semibold))
                Text("Both devices added subcategories here, so Tula kept them all. Remove any you don't want. If you leave them, they stay.")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            ForEach(names.filter { name in category.subcategoryNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }, id: \.self) { name in
                HStack {
                    Text(name).font(.tula(.subheadline))
                    Spacer()
                    Button("Remove", role: .destructive) {
                        SubcategoryEditing.delete(name, from: category, context: context)
                        refresh()
                    }
                    .font(.tula(.subheadline, weight: .semibold))
                    .buttonStyle(.borderless)
                }
            }
            Button("Keep all") {
                SubcategoryReview.resolve(category.id)
                refresh()
            }
            .font(.tula(.subheadline, weight: .semibold))
        }
    }

    private func refresh() {
        usage = SubcategoryEditing.usage(of: category, context: context)
        review = SubcategoryReview.pending(category.id).flatMap { names in
            let live = names.filter { name in category.subcategoryNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
            if live.isEmpty { SubcategoryReview.resolve(category.id); return nil }
            return live
        }
    }
}
