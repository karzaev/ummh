import AppKit
import Carbon.HIToolbox
import XCTest
@testable import ummh

final class PasteVerificationTests: XCTestCase {
    private let element = AXUIElementCreateApplication(getpid())
    private func snapshot(_ value: String? = "", count: Int? = 0, caret: CFRange? = CFRange(location: 0, length: 0), element: AXUIElement? = nil) -> PasteVerifier.Snapshot {
        .init(element: element ?? self.element, pid: getpid(), role: "AXTextArea", value: value, characterCount: count, caret: caret)
    }

    func testLatePasteIsConfirmedWithoutRetrying() async {
        let before = snapshot(), inserted = snapshot("hello", count: 5, caret: CFRange(location: 5, length: 0))
        var reads = 0, waits: [Double] = []
        let result = await PasteVerifier.verify(before: before, pastedText: "hello", capture: {
            reads += 1; return reads == 3 ? inserted : before
        }, wait: { waits.append($0); return true })
        XCTAssertEqual(result, .confirmed(method: "value"))
        XCTAssertEqual(waits, [0.15, 0.35, 1.5])
        XCTAssertEqual(reads, 3)
    }

    func testDefiniteFailureRequiresUnchangedReadableFieldThroughAllChecks() async {
        let before = snapshot()
        var reads = 0
        let result = await PasteVerifier.verify(before: before, pastedText: "hello", capture: { reads += 1; return before }, wait: { _ in true })
        XCTAssertEqual(result, .notLanded(reason: "value_count_caret_unchanged"))
        XCTAssertEqual(reads, 3)
    }

    func testTransientUnreadableFieldDoesNotProveFailureButCanStillConfirm() async {
        let before = snapshot()
        var reads = 0
        let unknown = await PasteVerifier.verify(before: before, pastedText: "hello", capture: { reads += 1; return reads == 1 ? nil : before }, wait: { _ in true })
        XCTAssertEqual(unknown, .unknown(reason: "intermittent_read_failure"))
        reads = 0
        let confirmed = await PasteVerifier.verify(before: before, pastedText: "hello", capture: {
            reads += 1; return reads == 1 ? nil : self.snapshot("hello", count: 5)
        }, wait: { _ in true })
        XCTAssertEqual(confirmed, .confirmed(method: "value"))
    }

    func testChangedFocusOrUnrelatedEditsRemainUnverified() async {
        let before = snapshot()
        let moved = await PasteVerifier.verify(before: before, pastedText: "hello", capture: { self.snapshot(element: AXUIElementCreateSystemWide()) }, wait: { _ in true })
        XCTAssertEqual(moved, .unknown(reason: "focus_moved"))
        let changed = await PasteVerifier.verify(before: before, pastedText: "hello", capture: { self.snapshot("other", count: 5, caret: CFRange(location: 2, length: 0)) }, wait: { _ in true })
        XCTAssertEqual(changed, .unknown(reason: "changed_without_text"))
    }

    func testNewSessionOrUserInputDuringAXReadDiscardsResult() async {
        let before = snapshot()
        var valid = true
        let result = await PasteVerifier.verify(before: before, pastedText: "hello", capture: {
            valid = false; return self.snapshot("hello", count: 5)
        }, isCurrent: { valid }, wait: { _ in true })
        XCTAssertEqual(result, .unknown(reason: "cancelled"))
    }

    func testCancellationAndEmptyInputDoNotReadFields() async {
        let before = snapshot()
        let cancelled = await PasteVerifier.verify(before: before, pastedText: "hello", capture: { XCTFail("Cancelled work read AX"); return nil }, wait: { _ in false })
        XCTAssertEqual(cancelled, .unknown(reason: "cancelled"))
        let empty = await PasteVerifier.verify(before: before, pastedText: "", capture: { XCTFail("Empty input read AX"); return nil })
        XCTAssertEqual(empty, .unknown(reason: "empty_text"))
    }

    func testUTF16SelectionReplacementAndUnchangedCounts() async {
        let before = snapshot(nil, count: 3, caret: CFRange(location: 0, length: 3))
        let inserted = await PasteVerifier.verify(before: before, pastedText: "😀", capture: { self.snapshot(nil, count: 2, caret: CFRange(location: 2, length: 0)) }, wait: { _ in true })
        XCTAssertEqual(inserted, .confirmed(method: "count"))
        let unchanged = await PasteVerifier.verify(before: before, pastedText: "😀", capture: { before }, wait: { _ in true })
        XCTAssertEqual(unchanged, .notLanded(reason: "value_count_caret_unchanged"))
    }

    func testUnreadableFieldAndSecureRoleAreNotVerified() async {
        let unreadable = snapshot(nil, count: nil, caret: nil)
        let result = await PasteVerifier.verify(before: unreadable, pastedText: "hello", capture: { XCTFail("Unreadable input should stop early"); return nil })
        XCTAssertEqual(result, .unknown(reason: "before_unreadable"))
        XCTAssertFalse(PasteVerifier.isTextRole("AXGroup"))
        XCTAssertFalse(PasteVerifier.isTextRole("AXSecureTextField"))
        XCTAssertTrue(PasteVerifier.isSecureRole("AXSecureTextField"))
        XCTAssertTrue(PasteVerifier.userActedAfterPaste(secondsSinceLastInput: 0.1, secondsSincePaste: 0.5))
        XCTAssertFalse(PasteVerifier.userActedAfterPaste(secondsSinceLastInput: 0.5, secondsSincePaste: 0.5))
    }

    func testTargetSearchIsBoundedAndDoesNotPickUnfocusedNeighbour() {
        func find(_ focused: Set<Int>, limit: Int = 64, proceed: Bool = true) -> Int? {
            PasteVerificationTargetSearch.find(roots: [0], isText: { $0 == 1 || $0 == 3 }, isFocused: { focused.contains($0) }, children: { [0:[1,2],2:[0,3]][$0] ?? [] }, maxNodes: limit, shouldContinue: { proceed })
        }
        XCTAssertNil(find([]))
        XCTAssertEqual(find([3]), 3)
        XCTAssertNil(find([3], limit: 2))
        XCTAssertNil(find([3], proceed: false))
    }

    @MainActor
    func testCommandVRespectsInstalledLayoutsAndUnavailableFallback() {
        let sources = TISCreateInputSourceList(nil, true).takeRetainedValue() as! [TISInputSource]
        for (identifier, expected): (String, CGKeyCode) in [("US",9),("Dvorak",47),("DVORAK-QWERTYCMD",9),("French",9),("Russian",9)] {
            let source = sources.first { source in
                guard let p = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return false }
                return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String == "com.apple.keylayout." + identifier
            }!
            let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)!
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
            XCTAssertEqual(PasteKeyCodeResolver.resolve(layoutData: data, keyboardType: UInt32(LMGetKbdType())), expected, identifier)
        }
        XCTAssertEqual(PasteKeyCodeResolver.resolve(layoutData: nil, keyboardType: 0), 9)
        XCTAssertEqual(PasteKeyCodeResolver.resolve(layoutData: Data(), keyboardType: 0), 9)
    }

    @MainActor
    func testLayoutCacheRefreshesOnlyAfterNotificationAndReleasesObserver() async {
        let name = Notification.Name("ummh.tests.layout.\(UUID())")
        var key: CGKeyCode = 9, lookups = 0
        var cache: PasteKeyCodeCache? = PasteKeyCodeCache(notificationName: name) { lookups += 1; return key }
        cache!.start(); cache!.start()
        for _ in 0..<100 { XCTAssertEqual(cache!.snapshot(), 9) }
        XCTAssertEqual(lookups, 1)
        key = 47
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil, deliverImmediately: true)
        for _ in 0..<100 { if cache!.snapshot() == 47 { break }; try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(cache!.snapshot(), 47)
        weak var weakCache = cache
        cache = nil
        XCTAssertNil(weakCache)
        weakCache = nil
    }
}
