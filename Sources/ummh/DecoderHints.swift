import AppKit
import ApplicationServices
import Carbon

enum DecoderHints {
    @MainActor static func capture(for pid: pid_t?) async -> [String] {
        guard let pid, pid != ProcessInfo.processInfo.processIdentifier,
              !IsSecureEventInputEnabled(), AXIsProcessTrusted() else { return [] }
        let terms = await Task.detached(priority: .userInitiated) { readWindow(pid: pid) }.value
        guard !Task.isCancelled, !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return [] }
        return terms
    }

    private static func readWindow(pid: pid_t) -> [String] {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.1
        let app = AXUIElementCreateApplication(pid)
        if let focused = PasteVerifier.element(app, kAXFocusedUIElementAttribute as CFString, deadline: deadline),
           PasteVerifier.string(focused, kAXSubroleAttribute as CFString, deadline: deadline) == kAXSecureTextFieldSubrole as String {
            return []
        }
        guard let window = PasteVerifier.element(app, kAXFocusedWindowAttribute as CFString, deadline: deadline) else {
            return []
        }
        var text = PasteVerifier.string(window, kAXTitleAttribute as CFString, deadline: deadline) ?? ""
        guard let windowFrame = frame(window, deadline: deadline) else { return terms(in: text) }
        var queue = [window]
        var offset = 0
        while offset < queue.count, offset < 96, text.count < 2_000,
              ProcessInfo.processInfo.systemUptime < deadline {
            let item = queue[offset]
            offset += 1
            let role = PasteVerifier.string(item, kAXRoleAttribute as CFString, deadline: deadline) ?? ""
            switch role {
            case "AXStaticText", "AXHeading":
                if let bounds = frame(item, deadline: deadline), windowFrame.intersects(bounds),
                   let value = PasteVerifier.string(item, kAXValueAttribute as CFString, deadline: deadline)
                            ?? PasteVerifier.string(item, kAXTitleAttribute as CFString, deadline: deadline) {
                    text += "\n" + String(value.prefix(512))
                }
            case "AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField":
                continue
            default:
                if queue.count < 96 {
                    queue.append(contentsOf: children(item, attribute: "AXVisibleChildren" as CFString, deadline: deadline)
                        ?? children(item, attribute: kAXChildrenAttribute as CFString, deadline: deadline) ?? [])
                }
            }
        }
        return terms(in: text)
    }

    private static func children(_ item: AXUIElement, attribute: CFString, deadline: TimeInterval) -> [AXUIElement]? {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return nil }
        AXUIElementSetMessagingTimeout(item, Float(min(0.025, remaining)))
        var values: CFArray?
        guard AXUIElementCopyAttributeValues(item, attribute, 0, 32, &values) == .success else { return nil }
        return values as? [AXUIElement]
    }

    private static func frame(_ item: AXUIElement, deadline: TimeInterval) -> CGRect? {
        guard let location = PasteVerifier.read(item, kAXPositionAttribute as CFString, deadline: deadline),
              let dimensions = PasteVerifier.read(item, kAXSizeAttribute as CFString, deadline: deadline),
              CFGetTypeID(location) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(location, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(dimensions, to: AXValue.self), .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func terms(in source: String) -> [String] {
        let text = String(source.prefix(2_000))
        let pattern = #"(?<![A-Za-z0-9_@/.-])[A-Za-z][A-Za-z0-9+_-]{2,}(?:[ \t]+[A-Za-z][A-Za-z0-9+_-]{1,}){0,2}(?![A-Za-z0-9_@/-])"#
        let regex = try! NSRegularExpression(pattern: pattern)
        var seen = Set<String>()
        var result: [String] = []
        for line in text.split(separator: "\n") {
            let value = String(line)
            let hasCyrillic = value.range(of: #"\p{Cyrillic}"#, options: .regularExpression) != nil
            let shortLabel = value.split(whereSeparator: \.isWhitespace).count <= 3
            for match in regex.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
                guard let range = Range(match.range, in: value) else { continue }
                let candidate = String(value[range])
                let quoted = range.lowerBound > value.startIndex && value[value.index(before: range.lowerBound)] == "`"
                let terms = hasCyrillic || shortLabel || quoted ? [candidate] : candidate.split(whereSeparator: \.isWhitespace)
                    .map(String.init).filter {
                        $0.dropFirst().contains(where: \.isUppercase)
                            || $0.contains("_") || $0.contains("-") || $0.contains(where: \.isNumber)
                    }
                for term in terms where (3...45).contains(term.count) && seen.insert(term.lowercased()).inserted {
                    result.append(term)
                    if result.count == 20 { return result }
                }
            }
        }
        return result
    }
}
