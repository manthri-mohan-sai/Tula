import Foundation
import Testing
@testable import Tula

@Suite("Auto-lock delay")
struct AutoLockTests {

    private let left = Date(timeIntervalSince1970: 1_800_000_000)

    private func resumes(afterSeconds seconds: TimeInterval, delay: Int = 300,
                         isLocked: Bool = true, lockOn: Bool = true,
                         unlockedThisProcess: Bool = true, backgrounded: Bool = true) -> Bool {
        PrivacySession.resumesUnlocked(
            isLocked: isLocked, lockOn: lockOn,
            backgroundedAt: backgrounded ? left : nil,
            unlockedThisProcess: unlockedThisProcess,
            autoLockSeconds: delay, now: left.addingTimeInterval(seconds)
        )
    }

    @Test("back within the delay opens without asking")
    func withinDelay() {
        #expect(resumes(afterSeconds: 1))
        #expect(resumes(afterSeconds: 299))
    }

    @Test("back after the delay asks again")
    func afterDelay() {
        #expect(!resumes(afterSeconds: 300))
        #expect(!resumes(afterSeconds: 3_600))
    }

    @Test("Immediately always asks")
    func immediately() {
        #expect(!resumes(afterSeconds: 1, delay: 0))
    }

    @Test("a fresh start, a lock that was never opened, or no background never skips the prompt")
    func neverUnlocked() {
        #expect(!resumes(afterSeconds: 1, unlockedThisProcess: false))
        #expect(!resumes(afterSeconds: 1, backgrounded: false))
        #expect(!resumes(afterSeconds: 1, lockOn: false))
    }

    @Test("a clock set backwards counts as too long")
    func clockBackwards() {
        #expect(!resumes(afterSeconds: -60))
    }
}
