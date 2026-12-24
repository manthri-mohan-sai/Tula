//
//  AccountNameView.swift
//  Tula
//
//  Settings › Account › Name: first and last name.
//

import SwiftUI

struct AccountNameView: View {
    @AppStorage(UserName.key) private var firstName: String = ""
    @AppStorage(UserName.lastKey) private var lastName: String = ""

    var body: some View {
        List {
            Section {
                TextField("First name", text: $firstName)
                    .textContentType(.givenName)
                    .textInputAutocapitalization(.words)
                    .onChange(of: firstName) { _, new in firstName = String(new.prefix(TextLimits.name)) }
                TextField("Last name", text: $lastName)
                    .textContentType(.familyName)
                    .textInputAutocapitalization(.words)
                    .onChange(of: lastName) { _, new in lastName = String(new.prefix(TextLimits.name)) }
            } footer: {
                Text("Home greets you by your first name. Signed in, your name is saved to your account so your other phones get it too.")
                    .font(.tula(.footnote))
            }
        }
        .navigationTitle("Name")
        .navigationBarTitleDisplayMode(.inline)
        // Names save on every keystroke here; the account copy is synced once, on leaving.
        .onDisappear { Task { await AppServices.shared.syncName() } }
    }
}
