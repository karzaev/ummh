// Adapted from FluidVoice e40db323 (GPL-3.0); see NOTICE.md.
import AppKit
import ApplicationServices
import Foundation

/// Reads the focused element back after a paste to learn whether the text
/// landed. `notLanded` requires an unchanged caret plus an unchanged readable
/// value or character count in the same element through the final check.
/// Every other situation is `unknown`; it never triggers an automatic retry.
enum PasteVerifier {
    nonisolated struct Snapshot: @unchecked Sendable {
        let element: AXUIElement
        let pid: pid_t
        let role: String
        let value: String?
        let characterCount: Int?
        let caret: CFRange?
    }

    enum Verdict: Equatable {
        case confirmed(method: String)
        case notLanded(reason: String)
        case unknown(reason: String)
    }

    /// Value reads are skipped above this size; count and caret still work.
    private nonisolated static let maxReadableCharacters = 60_000

    nonisolated static func captureForDelivery() async -> Snapshot? {
        await Task.detached(priority: .utility) { Self.capture() }.value
    }

    nonisolated static func capture() -> Snapshot? {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.1
        guard AXIsProcessTrusted() else { return nil }
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let app = frontmostPID.map { AXUIElementCreateApplication($0) }
        let system = AXUIElementCreateSystemWide()
        let focused = self.element(system, kAXFocusedUIElementAttribute as CFString, deadline: deadline)
        if let focused, self.isSecureTextElement(focused, deadline: deadline) { return self.secureSnapshot(focused) }
        if let focused, self.eligibleTextElement(focused, deadline: deadline) {
            var pid: pid_t = 0
            if AXUIElementGetPid(focused, &pid) == .success, pid == frontmostPID {
                return self.snapshot(focused, deadline: deadline)
            }
        }
        let appFocused = app.flatMap { self.element($0, kAXFocusedUIElementAttribute as CFString, deadline: deadline) }
        let window = app.flatMap { self.element($0, kAXFocusedWindowAttribute as CFString, deadline: deadline) }
        let windowFocused = window.flatMap { self.element($0, kAXFocusedUIElementAttribute as CFString, deadline: deadline) }
        if let secure = [appFocused, windowFocused].compactMap({ $0 }).first(where: { self.isSecureTextElement($0, deadline: deadline) }) {
            return self.secureSnapshot(secure)
        }
        let roots = [focused, appFocused, windowFocused, window].compactMap { $0 }.filter { element in
            var pid: pid_t = 0
            return AXUIElementGetPid(element, &pid) == .success && pid == frontmostPID
        }
        guard let element = PasteVerificationTargetSearch.find(
            roots: roots,
            isText: { self.eligibleTextElement($0, deadline: deadline) },
            isFocused: { self.number($0, kAXFocusedAttribute as CFString, deadline: deadline) == 1 },
            children: { element in
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { return [] }
                AXUIElementSetMessagingTimeout(element, Float(min(0.025, remaining)))
                if let focused = self.element(element, kAXFocusedUIElementAttribute as CFString, deadline: deadline), !CFEqual(focused, element) { return [focused] }
                var count: CFIndex = 0
                guard ProcessInfo.processInfo.systemUptime < deadline,
                      AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success,
                      count > 0 else { return [] }
                var values: CFArray?
                guard ProcessInfo.processInfo.systemUptime < deadline,
                      AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, min(count, 64), &values) == .success else { return [] }
                return values as? [AXUIElement] ?? []
            },
            shouldContinue: { ProcessInfo.processInfo.systemUptime < deadline }
        ) else { return nil }
        return self.snapshot(element, deadline: deadline)
    }

    nonisolated static func isSecureRole(_ role: String) -> Bool { role == "AXSecureTextField" }

    private nonisolated static func isSecureTextElement(_ element: AXUIElement, deadline: TimeInterval) -> Bool {
        self.string(element, kAXSubroleAttribute as CFString, deadline: deadline) == kAXSecureTextFieldSubrole as String
    }

    private nonisolated static func secureSnapshot(_ element: AXUIElement) -> Snapshot {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return Snapshot(element: element, pid: pid, role: "AXSecureTextField", value: nil, characterCount: nil, caret: nil)
    }

    private nonisolated static func eligibleTextElement(_ element: AXUIElement, deadline: TimeInterval) -> Bool {
        self.isTextRole(self.string(element, kAXRoleAttribute as CFString, deadline: deadline) ?? "") &&
            self.string(element, kAXSubroleAttribute as CFString, deadline: deadline) != kAXSecureTextFieldSubrole as String
    }

    private nonisolated static func snapshot(_ element: AXUIElement, deadline: TimeInterval) -> Snapshot? {
        guard self.eligibleTextElement(element, deadline: deadline) else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let role = self.string(element, kAXRoleAttribute as CFString, deadline: deadline) ?? "unknown"
        let count = self.number(element, kAXNumberOfCharactersAttribute as CFString, deadline: deadline)
        let value: String? = count.map { $0 <= self.maxReadableCharacters } == true
            ? self.string(element, kAXValueAttribute as CFString, deadline: deadline)
            : nil
        return Snapshot(
            element: element,
            pid: pid,
            role: role,
            value: value,
            characterCount: count,
            caret: self.range(element, kAXSelectedTextRangeAttribute as CFString, deadline: deadline)
        )
    }

    nonisolated static func isTextRole(_ role: String) -> Bool {
        // Generic containers can expose dummy zero counts/ranges. They do not
        // establish what happened inside their web editor. Never read passwords.
        ["AXTextField", "AXTextArea", "AXComboBox"].contains(role)
    }

    private nonisolated static func read(_ parent: AXUIElement, _ attribute: CFString, deadline: TimeInterval) -> CFTypeRef? {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return nil }
        AXUIElementSetMessagingTimeout(parent, Float(min(0.025, remaining)))
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute, &value) == .success else { return nil }
        return value
    }

    private nonisolated static func element(_ parent: AXUIElement, _ attribute: CFString, deadline: TimeInterval) -> AXUIElement? {
        guard let value = read(parent, attribute, deadline: deadline), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    /// Bounded read-back grace for slow editors.
    /// A late paste inside this window does not produce a failure verdict.
    nonisolated static let firstCheckDelay: TimeInterval = 0.15
    nonisolated static let secondCheckDelay: TimeInterval = 0.35
    nonisolated static let finalCheckDelay: TimeInterval = 1.5

    /// A key press or click after the paste means the user acted on the field
    /// (typically Return to send), so an unchanged field proves nothing.
    nonisolated static func userActedAfterPaste(secondsSinceLastInput: TimeInterval, secondsSincePaste: TimeInterval) -> Bool {
        // Our own synthesized V key lands at the paste instant; ignore that window.
        secondsSinceLastInput < secondsSincePaste - 0.05
    }

    nonisolated static func secondsSinceLastUserInput() -> TimeInterval {
        min(
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown),
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDown),
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .rightMouseDown),
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .otherMouseDown)
        )
    }

    /// Call off the main thread after the paste command was posted.
    nonisolated static func verify(
        before: Snapshot,
        pastedText: String,
        capture: () async -> Snapshot? = { await Self.captureForDelivery() },
        isCurrent: () async -> Bool = { !Task.isCancelled },
        wait: (TimeInterval) async -> Bool = { delay in
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                return !Task.isCancelled
            } catch {
                return false
            }
        }
    ) async -> Verdict {
        let needle = self.normalize(pastedText)
        guard !needle.isEmpty else { return .unknown(reason: "empty_text") }
        guard before.value != nil || before.characterCount != nil || before.caret != nil else {
            return .unknown(reason: "before_unreadable")
        }

        guard Self.isTextRole(before.role) else { return .unknown(reason: "before_not_text_editor") }
        var unreadable = false
        for (index, delay) in [self.firstCheckDelay, self.secondCheckDelay, self.finalCheckDelay].enumerated() {
            guard await isCurrent(), await wait(delay), await isCurrent() else { return .unknown(reason: "cancelled") }
            let captured = await capture()
            guard await isCurrent() else { return .unknown(reason: "cancelled") }
            guard let after = captured else {
                unreadable = true
                continue
            }
            guard CFEqual(after.element, before.element) else { return .unknown(reason: "focus_moved") }
            if let verdict = self.confirmation(before: before, after: after, needle: needle) { return verdict }
            if let verdict = self.unchangedVerdict(before: before, after: after) { return verdict }
            if index == 2 {
                // A missing sample could hide an edit/send between reads.
                return unreadable ? .unknown(reason: "intermittent_read_failure") : .notLanded(reason: "value_count_caret_unchanged")
            }
        }
        return .unknown(reason: "after_unreadable")
    }

    /// `unknown` when the signals are incomplete or something other than the
    /// pasted text changed; nil when everything is exactly as before.
    private nonisolated static func unchangedVerdict(before: Snapshot, after: Snapshot) -> Verdict? {
        let valueKnown = before.value != nil && after.value != nil
        let countKnown = before.characterCount != nil && after.characterCount != nil
        let caretKnown = before.caret != nil && after.caret != nil
        guard valueKnown || countKnown, caretKnown else {
            return .unknown(reason: "signals_incomplete value=\(valueKnown) count=\(countKnown) caret=\(caretKnown)")
        }
        guard !valueKnown || before.value == after.value,
              !countKnown || before.characterCount == after.characterCount,
              before.caret?.location == after.caret?.location,
              before.caret?.length == after.caret?.length
        else { return .unknown(reason: "changed_without_text") }
        return nil
    }

    private nonisolated static func confirmation(before: Snapshot, after: Snapshot, needle: String) -> Verdict? {
        if let afterValue = after.value {
            let beforeCount = before.value.map { self.occurrences(of: needle, in: self.normalize($0)) } ?? 0
            if self.occurrences(of: needle, in: self.normalize(afterValue)) > beforeCount {
                return .confirmed(method: "value")
            }
            if let beforeValue = before.value, beforeValue != afterValue {
                // A readable contradictory value overrides weaker count/caret evidence.
                return .unknown(reason: "changed_without_text")
            }
        }
        let insertedLength = needle.utf16.count
        let countDelta = insertedLength - (before.caret?.length ?? 0)
        if let beforeCount = before.characterCount, let afterCount = after.characterCount,
           afterCount != beforeCount,
           afterCount - beforeCount == countDelta || afterCount - beforeCount == countDelta + 1
        {
            return .confirmed(method: "count")
        }
        if let beforeCaret = before.caret, let afterCaret = after.caret,
           afterCaret.location - beforeCaret.location == insertedLength,
           afterCaret.length == 0
        {
            return .confirmed(method: "caret")
        }
        return nil
    }

    private nonisolated static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func occurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        return haystack.components(separatedBy: needle).count - 1
    }

    private nonisolated static func string(_ element: AXUIElement, _ attribute: CFString, deadline: TimeInterval) -> String? {
        read(element, attribute, deadline: deadline) as? String
    }

    private nonisolated static func number(_ element: AXUIElement, _ attribute: CFString, deadline: TimeInterval) -> Int? {
        (read(element, attribute, deadline: deadline) as? NSNumber)?.intValue
    }

    private nonisolated static func range(_ element: AXUIElement, _ attribute: CFString, deadline: TimeInterval) -> CFRange? {
        guard let ref = read(element, attribute, deadline: deadline), CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(unsafeBitCast(ref, to: AXValue.self), .cfRange, &range) else { return nil }
        return range
    }
}

/// Bounded search only accepts a directly focused text control or a descendant
/// explicitly marked focused. A nearby but unfocused composer is never selected.
enum PasteVerificationTargetSearch {
    nonisolated static func find<Node: Equatable>(
        roots: [Node], isText: (Node) -> Bool, isFocused: (Node) -> Bool,
        children: (Node) -> [Node], maxNodes: Int = 64,
        shouldContinue: () -> Bool = { true }
    ) -> Node? {
        var pending = roots.map { ($0, true) }
        var visited: [Node] = []
        var index = 0
        while index < pending.count, visited.count < maxNodes, shouldContinue() {
            let (node, direct) = pending[index]
            index += 1
            guard !visited.contains(node) else { continue }
            visited.append(node)
            if isText(node), direct || isFocused(node) { return node }
            pending.append(contentsOf: children(node).prefix(max(0, maxNodes - pending.count)).map { ($0, false) })
        }
        return nil
    }
}
