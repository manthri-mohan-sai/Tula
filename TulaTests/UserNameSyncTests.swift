import Testing
@testable import Tula

@Suite("Profile name sync")
struct UserNameSyncTests {

    @Test("same name on both sides is in sync")
    func inSync() {
        #expect(UserName.reconcile(local: "Asha Rao", account: "Asha Rao", lastSynced: nil) == .inSync)
        #expect(UserName.reconcile(local: nil, account: nil, lastSynced: "Asha Rao") == .inSync)
    }

    @Test("no name here takes the account's")
    func emptyAdopts() {
        #expect(UserName.reconcile(local: nil, account: "Asha Rao", lastSynced: nil) == .adopt("Asha Rao"))
        #expect(UserName.reconcile(local: nil, account: "Asha Rao", lastSynced: "Asha") == .adopt("Asha Rao"))
    }

    @Test("first sync keeps the name typed here")
    func firstSyncPushes() {
        #expect(UserName.reconcile(local: "Asha", account: "Asha Rao", lastSynced: nil) == .push("Asha"))
        #expect(UserName.reconcile(local: "Asha", account: nil, lastSynced: nil) == .push("Asha"))
    }

    @Test("an edit here is pushed")
    func localEdit() {
        #expect(UserName.reconcile(local: "Asha R", account: "Asha Rao", lastSynced: "Asha Rao") == .push("Asha R"))
    }

    @Test("an edit on another phone is adopted")
    func remoteEdit() {
        #expect(UserName.reconcile(local: "Asha Rao", account: "Asha R", lastSynced: "Asha Rao") == .adopt("Asha R"))
    }

    @Test("when both changed, the edit here wins")
    func conflict() {
        #expect(UserName.reconcile(local: "Asha K", account: "Asha R", lastSynced: "Asha Rao") == .push("Asha K"))
    }
}
