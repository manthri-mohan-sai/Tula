import SwiftUI
import SwiftData

/// Everyone in Lend & Borrow, searchable, with a way to add someone new.
struct ChoosePersonView: View {
    let title: String
    var selected = ""
    var excludedKey: String? = nil
    var allowsNew = true
    /// The stored name, nickname included.
    let onPick: (String) -> Void

    @Query(sort: \Debt.createdAt) private var allDebts: [Debt]
    @PrimaryCurrency private var currencyCode
    @State private var query = ""
    @State private var addingNew = false

    private var people: [PersonBalance] {
        PersonBalance.group(allDebts.filter { !$0.touchesVault }).filter { $0.key != excludedKey }
    }

    private var typedName: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            if allowsNew {
                Section {
                    Button {
                        addingNew = true
                    } label: {
                        Label(typedName.isEmpty ? "Add New Person" : "Add \u{201C}\(typedName)\u{201D} as someone new",
                              systemImage: "person.badge.plus")
                            .font(.tula(.body, weight: .medium))
                    }
                    .tint(Color.tulaBrandFallback)
                }
            }
            Section {
                ForEach(people.filter { $0.matches(query) }) { person in
                    Button {
                        Haptics.selection()
                        onPick(person.name)
                    } label: {
                        HStack {
                            PersonRow(name: person.name, detail: person.status(code: currencyCode))
                            Spacer(minLength: Spacing.sm)
                            if person.name == selected {
                                Image(systemName: "checkmark")
                                    .font(.tula(.body, weight: .semibold))
                                    .foregroundStyle(Color.tulaBrandFallback)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: allowsNew ? "Search or type a new name" : "Search people")
        .autocorrectionDisabled()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $addingNew) {
            PersonNameForm(title: "New Person", action: "Add", typed: typedName, onDone: onPick)
        }
    }
}

/// A name and an optional nickname, for someone new or someone already in the list.
struct PersonNameForm: View {
    let title: String
    let action: String
    /// The stored name being changed; nil for someone new.
    let editing: String?
    let onDone: (String) -> Void

    @Query(sort: \Debt.createdAt) private var allDebts: [Debt]
    @State private var name: String
    @State private var nickname: String
    @FocusState private var focus: Field?

    private enum Field { case name, nickname }

    init(title: String, action: String, typed: String = "", editing: String? = nil,
         onDone: @escaping (String) -> Void) {
        self.title = title
        self.action = action
        self.editing = editing
        self.onDone = onDone
        let current = PersonName(editing ?? typed)
        _name = State(initialValue: current.base)
        _nickname = State(initialValue: current.nickname ?? "")
    }

    private var person: PersonName { PersonName(base: name, nickname: nickname) }

    /// Everyone else.
    private var known: [String] {
        let ownKey = editing.map(DebtMath.personKey)
        return PersonBalance.group(allDebts.filter { !$0.touchesVault }).filter { $0.key != ownKey }.map(\.name)
    }

    private var isTaken: Bool {
        let key = DebtMath.personKey(person.stored)
        return known.contains { DebtMath.personKey($0) == key }
    }

    /// People sharing the first name: maybe the same person, maybe not.
    private var similar: [String] {
        let first = DebtMath.personKey(person.firstName)
        guard editing == nil, !first.isEmpty else { return [] }
        return known.filter { DebtMath.personKey(PersonName($0).firstName) == first }
    }

    private var canSave: Bool { !DebtMath.personKey(person.base).isEmpty && !isTaken }

    var body: some View {
        Form {
            Section {
                LabeledContent("Name") {
                    TextField("Ravi Kumar", text: $name)
                        .limitText($name, to: TextLimits.name)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .focused($focus, equals: .name)
                }
                LabeledContent("Nickname") {
                    TextField(isTaken ? "Needed" : "Optional", text: $nickname)
                        .limitText($nickname, to: TextLimits.name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .focused($focus, equals: .nickname)
                }
            } footer: {
                if isTaken {
                    Text("\(person.shown) is already in your list. Add a different nickname, like \u{201C}\(person.firstName) Office\u{201D}.")
                        .font(.tula(.footnote))
                        .foregroundStyle(.red)
                } else {
                    Text("Tula shows the nickname. The full name still matches bank messages.")
                        .font(.tula(.footnote))
                }
            }
            if !similar.isEmpty {
                Section {
                    ForEach(similar, id: \.self) { name in
                        Button {
                            onDone(name)
                        } label: {
                            PersonRow(name: name, detail: "Use this person")
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Already in your list")
                        .font(.tula(.subheadline, weight: .medium))
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(action) {
                    Haptics.success()
                    onDone(person.stored)
                }
                .fontWeight(.semibold)
                .disabled(!canSave)
            }
        }
        .onAppear {
            focus = name.isEmpty ? .name : (isTaken || editing != nil ? .nickname : nil)
        }
    }
}
