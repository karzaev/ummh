import AppKit
import CoreGraphics

// A small subset of VoiceInk's event-tap shortcut handling; see NOTICE.md.
@MainActor
final class HotkeyMonitor {
    var shortcut = HoldShortcut() {
        didSet {
            guard shortcut != oldValue else { return }
            tap?.discardPending()
            interrupt()
            recovery.cancel()
            if running, !tapEnabled { recovery.recover() }
        }
    }
    var suspended = false {
        didSet {
            tap?.discardPending()
            if suspended { interrupt(); recovery.cancel() }
            else if running, !tapEnabled { recovery.recover() }
        }
    }
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    var onCancel: (() -> Void)?
    var onAvailabilityChanged: ((Bool) -> Void)?
    private var tap: HotkeyEventTap?
    private var pressed = false
    private var running = false
    private var tapEnabled: Bool { tap?.enabled ?? false }
    private lazy var recovery = HotkeyRecovery(
        permitted: { [weak self] in self?.running == true && self?.suspended == false && Permissions.accessibilityTrusted },
        enable: { [weak self] in
            guard let self, let tap else { return false }
            tap.enable()
            return tapEnabled
        },
        recreate: { [weak self] in self?.installTap() ?? false },
        availability: { [weak self] available in self?.onAvailabilityChanged?(available) }
    )

    func start() -> Bool {
        stop()
        // Check the running code's permission, not the toggle for an older build.
        guard Permissions.accessibilityTrusted else { return false }
        running = true
        let available = installTap()
        onAvailabilityChanged?(available)
        return available
    }

    private func installTap() -> Bool {
        removeTap()
        tap = HotkeyEventTap(cancel: { [weak self] in self?.discardDelayedHold() },
                             deliver: { [weak self] input in self?.handle(input) })
        return tapEnabled
    }

    func stop() {
        recovery.cancel()
        running = false
        removeTap()
        pressed = false
        onAvailabilityChanged?(false)
    }

    private func removeTap() { tap = nil }

    private func interrupt() {
        pressed = false
        onCancel?()
    }

    func discardDelayedHold() {
        guard pressed else { return }
        interrupt()
    }

    func handle(_ type: CGEventType, _ event: CGEvent) { handle(HotkeyInput(type, event)) }

    private func handle(_ input: HotkeyInput) {
        guard input.source != AutoPaste.eventMarker else { return }
        let type = input.type
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            interrupt()
            recovery.recover()
            return
        }
        guard !suspended else { return }
        let code = input.code
        if type == .keyDown, code == 53 { interrupt(); return }
        if shortcut.modifierOnly {
            if type == .keyDown, pressed { interrupt(); return } // Command+C must not become dictation.
            guard type == .flagsChanged else { return }
            guard code == shortcut.keyCode else {
                if pressed, !shortcut.matches(input.flags) { interrupt() }
                return
            }
            let down = Self.modifierIsDown(code, flags: input.flags)
            if down, !pressed, shortcut.matches(input.flags) { pressed = true; onDown?() }
            else if !down, pressed { pressed = false; onUp?() }
        } else {
            if type == .flagsChanged, pressed, !shortcut.matches(input.flags) { interrupt(); return }
            guard code == shortcut.keyCode else { return }
            if type == .keyDown, !input.autorepeat,
               !pressed, shortcut.matches(input.flags) { pressed = true; onDown?() }
            else if type == .keyUp, pressed { pressed = false; onUp?() }
        }
    }

    nonisolated static func modifierIsDown(_ code: UInt16, flags: CGEventFlags) -> Bool {
        // Device-specific NX modifier bits distinguish left/right keys even when both are held.
        let bits: [UInt16: UInt64] = [54: 0x10, 55: 0x8, 56: 0x2, 60: 0x4, 58: 0x20, 61: 0x40, 59: 0x1, 62: 0x2000]
        if let bit = bits[code] { return flags.rawValue & bit != 0 }
        return code == 63 && flags.contains(.maskSecondaryFn)
    }
}
