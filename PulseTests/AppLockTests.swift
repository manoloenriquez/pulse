import Testing
@testable import Pulse

struct AppLockTests {
    @Test func `a cold launch is covered until the owner confirms`() {
        var lock = AppLockState(isEnabled: true)
        #expect(lock.isCovered)
        let asks = lock.becameActive()
        #expect(asks)
        #expect(lock.isCovered)
        lock.unlocked()
        #expect(!lock.isCovered)
    }

    @Test func `the app switcher shows the cover, but a short interruption does not ask again`() {
        var lock = AppLockState(isEnabled: true)
        _ = lock.becameActive()
        lock.unlocked()
        lock.resignedActive()
        #expect(lock.isCovered)
        let asks = lock.becameActive()
        #expect(!asks)
        #expect(!lock.isCovered)
    }

    @Test func `returning from the background asks once, and a refusal is not repeated`() {
        var lock = AppLockState(isEnabled: true)
        _ = lock.becameActive()
        lock.unlocked()
        lock.enteredBackground()
        let asks = lock.becameActive()
        #expect(asks)
        // The system prompt takes the focus away and gives it back.
        lock.resignedActive()
        let asksAgain = lock.becameActive()
        #expect(!asksAgain)
        #expect(lock.isCovered)
    }

    @Test func `turning the lock on does not lock out the person who did it`() {
        var lock = AppLockState(isEnabled: false)
        let asks = lock.becameActive()
        #expect(!asks)
        lock.setEnabled(true)
        #expect(!lock.isCovered)
        lock.enteredBackground()
        #expect(lock.isCovered)
    }

    @Test func `an answer that arrives after leaving does not open the app`() {
        var lock = AppLockState(isEnabled: true)
        _ = lock.becameActive()
        lock.enteredBackground()
        lock.unlocked()
        let asks = lock.becameActive()
        #expect(asks)
        #expect(lock.isCovered)
    }
}
