import XCTest
@testable import ummh

@MainActor
private final class RecoveryClock {
    var delays: [Duration] = []
    var pending: [CheckedContinuation<Void, Never>] = []
    func sleep(_ delay: Duration) async throws {
        delays.append(delay)
        await withCheckedContinuation { pending.append($0) }
    }
    func advance() { pending.removeFirst().resume() }
}

final class HotkeyRecoveryTests: XCTestCase {
    @MainActor private func until(_ condition: () -> Bool) async {
        for _ in 0..<1000 { if condition() { return }; await Task.yield() }
        XCTFail("Recovery did not reach expected state")
    }

    @MainActor func testSuccessfulReenableDoesNotRecreate() {
        var creates = 0, states: [Bool] = []
        let recovery = HotkeyRecovery(permitted: { true }, enable: { true }, recreate: { creates += 1; return true }, availability: { states.append($0) })
        recovery.recover()
        XCTAssertEqual(states, [true]); XCTAssertEqual(creates, 0)
    }

    @MainActor func testRetriesAreBoundedAndUnavailableIsReported() async {
        let clock = RecoveryClock()
        var creates = 0, states: [Bool] = []
        let recovery = HotkeyRecovery(permitted: { true }, enable: { false }, recreate: { creates += 1; return false }, availability: { states.append($0) }, sleep: clock.sleep)
        recovery.recover()
        for step in 0..<3 {
            await until { clock.pending.count == 1 }
            clock.advance()
            await until { creates == step + 1 }
        }
        XCTAssertEqual(clock.delays, [.milliseconds(100), .milliseconds(300), .milliseconds(900)])
        XCTAssertEqual(states, [false]); XCTAssertEqual(creates, 3)
    }

    @MainActor func testSuccessfulRecreationStopsFurtherRetries() async {
        let clock = RecoveryClock()
        var creates = 0, states: [Bool] = []
        let recovery = HotkeyRecovery(permitted: { true }, enable: { false }, recreate: { creates += 1; return true }, availability: { states.append($0) }, sleep: clock.sleep)
        recovery.recover(); await until { !clock.pending.isEmpty }
        clock.advance(); await until { states.last == true }
        XCTAssertEqual(states, [false, true]); XCTAssertEqual(creates, 1)
        XCTAssertEqual(clock.delays, [.milliseconds(100)])
    }

    @MainActor func testCancellationSuppressesUncooperativeLateRecovery() async {
        let clock = RecoveryClock()
        var creates = 0
        let recovery = HotkeyRecovery(permitted: { true }, enable: { false }, recreate: { creates += 1; return true }, availability: { _ in }, sleep: clock.sleep)
        recovery.recover(); await until { !clock.pending.isEmpty }
        recovery.cancel(); clock.advance()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(creates, 0)
    }

    @MainActor func testPermissionRevocationPreventsRecreation() async {
        let clock = RecoveryClock()
        var allowed = true, creates = 0
        let recovery = HotkeyRecovery(permitted: { allowed }, enable: { false }, recreate: { creates += 1; return true }, availability: { _ in }, sleep: clock.sleep)
        recovery.recover(); await until { !clock.pending.isEmpty }
        allowed = false; clock.advance()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(creates, 0)
    }

    @MainActor func testNewGenerationInvalidatesPreviousRecovery() async {
        let clock = RecoveryClock()
        var creates = 0
        let recovery = HotkeyRecovery(permitted: { true }, enable: { false }, recreate: { creates += 1; return true }, availability: { _ in }, sleep: clock.sleep)
        recovery.recover(); await until { clock.pending.count == 1 }
        recovery.recover(); await until { clock.pending.count == 2 }
        clock.advance()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(creates, 0)
        clock.advance(); await until { creates == 1 }
    }
}
