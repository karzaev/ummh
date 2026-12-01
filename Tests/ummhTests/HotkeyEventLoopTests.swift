import Foundation
import CoreGraphics
import Synchronization
import XCTest
@testable import ummh

final class HotkeyEventLoopTests: XCTestCase {
    @MainActor
    func testNativeLoopRemainsResponsiveWhileMainThreadIsBusy() {
        let loop = HotkeyEventLoop()
        let completed = DispatchSemaphore(value: 0)
        loop.perform { completed.signal() }
        // A system event tap must return while UI/model work occupies the main thread.
        XCTAssertEqual(completed.wait(timeout: .now() + 0.2), .success)
    }
}

extension HotkeyEventLoopTests {
    private func key(_ flags: CGEventFlags = .maskCommand, source: Int64 = 0,
                     type: CGEventType = .flagsChanged, code: UInt16 = 54) -> HotkeyInput {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: source)
        return HotkeyInput(type, event)
    }
    @MainActor private func drain() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
    @MainActor
    func testNativeDeliveryDoesNotWaitForMainAndPreservesOrder() async {
        let loop = HotkeyEventLoop()
        let completed = DispatchSemaphore(value: 0)
        var flags: [CGEventFlags] = []
        let relay = HotkeyEventRelay(cancel: {}, deliver: { flags.append($0.flags) })
        let down = key(.maskCommand), up = key([])
        loop.perform {
            relay.receive(down)
            relay.receive(up)
            completed.signal()
        }
        XCTAssertEqual(completed.wait(timeout: .now() + 0.2), .success)
        XCTAssertTrue(flags.isEmpty)
        await drain()
        XCTAssertEqual(flags, [.maskCommand, []])
    }
    @MainActor
    func testInvalidatedTapDropsQueuedEvents() async {
        var delivered = 0
        let relay = HotkeyEventRelay(cancel: {}, deliver: { _ in delivered += 1 })
        relay.receive(key())
        relay.invalidate()
        relay.receive(key())
        await drain()
        XCTAssertEqual(delivered, 0)
    }
    @MainActor
    func testReconfigurationDropsOldGenerationAndAllowsFreshEvents() async {
        var delivered: [CGEventFlags] = []
        let relay = HotkeyEventRelay(cancel: {}, deliver: { delivered.append($0.flags) })
        relay.receive(key(.maskCommand))
        relay.discardPending()
        relay.receive(key(.maskShift))
        await drain()
        XCTAssertEqual(delivered, [.maskShift])
    }
    @MainActor
    func testDelayedKeysCancelInsteadOfStartingRecordingAndKeepRecoveryEvents() async {
        let time = RelayClock()
        var cancelled = 0, delivered: [CGEventType] = []
        let relay = HotkeyEventRelay(clock: { time.now() }, cancel: { cancelled += 1 }, deliver: { delivered.append($0.type) })
        relay.receive(key())
        relay.receive(key([], type: .keyUp))
        relay.receive(key(type: .tapDisabledByTimeout))
        time.advance()
        await drain()
        XCTAssertEqual(cancelled, 2)
        XCTAssertEqual(delivered, [.tapDisabledByTimeout])
        relay.receive(key())
        await drain()
        XCTAssertEqual(delivered, [.tapDisabledByTimeout, .flagsChanged])
    }
    @MainActor
    func testDelayedEscapeStillCancelsAfterRelease() async {
        let time = RelayClock()
        var delivered: [UInt16] = []
        let relay = HotkeyEventRelay(clock: { time.now() }, cancel: {}, deliver: { delivered.append($0.code) })
        relay.receive(key([], type: .keyDown, code: 53))
        time.advance()
        await drain()
        XCTAssertEqual(delivered, [53])
    }
    @MainActor
    func testDelayedSyntheticPasteCannotCancelRecording() async {
        let time = RelayClock()
        var cancelled = 0, delivered = 0
        let relay = HotkeyEventRelay(clock: { time.now() }, cancel: { cancelled += 1 }, deliver: { _ in delivered += 1 })
        relay.receive(key(source: AutoPaste.eventMarker))
        time.advance()
        await drain()
        XCTAssertEqual(cancelled, 0)
        XCTAssertEqual(delivered, 0)
    }
}

private final class RelayClock: Sendable {
    private let start = ContinuousClock.now
    private let elapsed = Synchronization.Mutex(Duration.zero)
    func now() -> ContinuousClock.Instant { start.advanced(by: elapsed.withLock { $0 }) }
    func advance() { elapsed.withLock { $0 += .seconds(2) } }
}
