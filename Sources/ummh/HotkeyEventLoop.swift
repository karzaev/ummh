import CoreGraphics
import Foundation
import Synchronization

// Dedicated event-tap run-loop ownership follows FluidVoice e40db323; see NOTICE.md.
final class HotkeyEventLoop: @unchecked Sendable {
    private final class Startup: Sendable {
        let loop = Mutex<CFRunLoop?>(nil)
    }
    let runLoop: CFRunLoop

    init() {
        let startup = Startup()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            let loop = CFRunLoopGetCurrent()!
            let keepAlive = NSMachPort()
            RunLoop.current.add(keepAlive, forMode: .common)
            startup.loop.withLock { $0 = loop }
            ready.signal()
            CFRunLoopRun()
            keepAlive.invalidate()
        }
        thread.name = "xyz.karzaev.ummh.hotkey"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        // The worker publishes its loop before signalling readiness.
        runLoop = startup.loop.withLock { $0! }
    }
    func perform(_ action: @escaping () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, action)
        CFRunLoopWakeUp(runLoop)
    }
    deinit {
        CFRunLoopStop(runLoop)
        CFRunLoopWakeUp(runLoop)
    }
}

struct HotkeyInput: Sendable {
    let type: CGEventType
    let code: UInt16
    let flags: CGEventFlags
    let autorepeat: Bool
    let source: Int64

    init(_ type: CGEventType, _ event: CGEvent) {
        self.type = type
        code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        flags = event.flags
        autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        source = event.getIntegerValueField(.eventSourceUserData)
    }
    var disabled: Bool { type == .tapDisabledByTimeout || type == .tapDisabledByUserInput }
}

// Snapshot only the fields needed for shortcut handling. No characters are retained or logged.
final class HotkeyEventRelay: Sendable {
    private struct State { var active = true; var generation = 0 }
    private let state = Mutex(State())
    private let clock: @Sendable () -> ContinuousClock.Instant
    private let deliver: @MainActor @Sendable (HotkeyInput) -> Void
    private let cancel: @MainActor @Sendable () -> Void

    init(clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         cancel: @escaping @MainActor @Sendable () -> Void,
         deliver: @escaping @MainActor @Sendable (HotkeyInput) -> Void) {
        self.clock = clock
        self.cancel = cancel
        self.deliver = deliver
    }
    func receive(_ input: HotkeyInput) {
        guard input.source != AutoPaste.eventMarker else { return }
        guard let generation = state.withLock({ $0.active ? $0.generation : nil }) else { return }
        let receivedAt = clock()
        DispatchQueue.main.async { [self] in
            guard state.withLock({ $0.active && (input.disabled || $0.generation == generation) }) else { return }
            // Delayed key presses must never start a recording after the user released the key.
            if !input.disabled, !(input.type == .keyDown && input.code == 53),
               receivedAt.duration(to: clock()) > .seconds(1) {
                cancel()
                return
            }
            deliver(input)
        }
    }
    func discardPending() { state.withLock { $0.generation += 1 } }
    func invalidate() { state.withLock { $0.active = false; $0.generation += 1 } }
}

// The native callback always returns the original event, without waiting for the UI thread.
final class HotkeyEventTap {
    private let tap: CFMachPort
    private let source: CFRunLoopSource
    private let loop: HotkeyEventLoop
    private let relay: HotkeyEventRelay
    var enabled: Bool { CGEvent.tapIsEnabled(tap: tap) }

    init?(cancel: @escaping @MainActor @Sendable () -> Void,
          deliver: @escaping @MainActor @Sendable (HotkeyInput) -> Void) {
        let relay = HotkeyEventRelay(cancel: cancel, deliver: deliver)
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                let relay = Unmanaged<HotkeyEventRelay>.fromOpaque(context).takeUnretainedValue()
                relay.receive(HotkeyInput(type, event))
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(relay).toOpaque()) else { return nil }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return nil
        }
        self.tap = tap
        self.source = source
        self.relay = relay
        loop = HotkeyEventLoop()
        CFRunLoopAddSource(loop.runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        CFRunLoopWakeUp(loop.runLoop)
    }
    func enable() { CGEvent.tapEnable(tap: tap, enable: true) }
    func discardPending() { relay.discardPending() }
    deinit {
        relay.invalidate()
        let tap = tap, source = source, loop = loop, relay = relay
        // The context remains alive until the callback loop has retired its native source.
        loop.perform {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            CFRunLoopRemoveSource(loop.runLoop, source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            withExtendedLifetime(relay) { }
        }
    }
}
