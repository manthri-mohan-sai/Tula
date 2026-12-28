import Foundation
import Testing
@testable import Tula

@Suite("People in Lend & Borrow")
@MainActor
struct PersonNameTests {
    @Test("should read and write the nickname")
    func label() {
        #expect(PersonName("Kiran (Office)") == PersonName(base: "Kiran", nickname: "Office"))
        #expect(PersonName("Kiran (Office)").stored == "Kiran (Office)")
        #expect(PersonName("Kiran Marni").nickname == nil)
        #expect(PersonName(base: "Kiran", nickname: "  ").stored == "Kiran")
        #expect(PersonName("(Office)").base == "(Office)")
    }

    @Test("should show the nickname, and keep the full name beside it")
    func shown() {
        let ravi = PersonName("Ravi Kumar (Chintu)")
        #expect(ravi.shown == "Chintu")
        #expect(ravi.realName == "Ravi Kumar")
        #expect(PersonName("Ravi Kumar").shown == "Ravi Kumar")
        #expect(PersonName("Ravi Kumar").short == "Ravi")
        #expect(PersonName("Ravi Kumar").realName == nil)
    }

    @Test("should keep two Kirans on separate ledgers")
    func separateKeys() {
        #expect(DebtMath.personKey("Kiran (Office)") != DebtMath.personKey("Kiran"))
        #expect(DebtMath.personKey("Kiran (Office)") == DebtMath.personKey("kiran office"))
    }

    @Test("should find who a spoken name means, and ask when it could be several")
    func matching() {
        #expect(PersonName.match("Kiran", among: ["Kiran", "Kiran (Office)"]) == .one("Kiran"))
        #expect(PersonName.match("Kiran", among: ["Kiran (Office)", "Ravi"]) == .one("Kiran (Office)"))
        #expect(PersonName.match("Kiran", among: ["Kiran (Office)", "Kiran (Cricket)"])
                == .several(["Kiran (Office)", "Kiran (Cricket)"]))
        #expect(PersonName.match("Kiran", among: ["Kiran Marni"]) == .none)
        #expect(PersonName.match("Chintu", among: ["Ravi Kumar (Chintu)", "Ravi"]) == .one("Ravi Kumar (Chintu)"))
    }

    @Test("should start the open loan after the last time it was settled")
    func openLoan() {
        #expect(DebtMath.openLoanStart([(.principal, 3000), (.principal, 1000), (.repayment, 1500)]) == 0)
        #expect(DebtMath.openLoanStart([(.principal, 500), (.repayment, 500), (.principal, 200)]) == 2)
        #expect(DebtMath.openLoanStart([(.principal, 500), (.writeOff, 500)]) == nil)
    }
}
