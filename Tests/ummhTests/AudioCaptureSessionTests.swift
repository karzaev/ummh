import Foundation
import Synchronization
import XCTest
@testable import ummh

final class AudioCaptureSessionTests: XCTestCase {
    @MainActor
    func testRecoveryPreservesPCMAndSelectedInputAndServesOnlyDelta() async throws {
        for uid in ["", "monitor"] {
            let input = TestCaptureHardware()
            let capture = AudioCapture(input: input, sleep: { _ in })
            try await capture.start(deviceUID: uid)
            try await capture.waitUntilCapturing()
            input.state.withLock { $0.invalid = true }
            try await capture.validateInput(recover: true)
            XCTAssertEqual(capture.snapshot(from: 0), [1, 2, 3, 4])
            XCTAssertEqual(capture.snapshot(from: 2), [3, 4])
            XCTAssertEqual(input.state.withLock { $0.devices }, [uid, uid])
            let samples = await capture.stop()
            XCTAssertEqual(samples, [1, 2, 3, 4])
            XCTAssertFalse(capture.hasConversionFailure)
        }
    }

    @MainActor
    func testFinalValidationNeverRestartsMicrophoneAfterRelease() async throws {
        let input = TestCaptureHardware()
        let capture = AudioCapture(input: input)
        try await capture.start(deviceUID: "")
        input.state.withLock { $0.invalid = true }
        capture.requestStop()
        do { try await capture.validateInput(recover: false); XCTFail("Expected input loss") }
        catch { }
        XCTAssertEqual(input.state.withLock { $0.devices.count }, 1)
        _ = await capture.stop()
    }

    @MainActor
    func testRecoveryBudgetIsBounded() async throws {
        let input = TestCaptureHardware()
        let capture = AudioCapture(input: input, sleep: { _ in })
        try await capture.start(deviceUID: "")
        input.state.withLock { $0.invalid = true }
        try await capture.validateInput(recover: true)
        input.state.withLock { $0.invalid = true }
        do { try await capture.validateInput(recover: true); XCTFail("Expected exhausted recovery budget") }
        catch { }
        XCTAssertEqual(input.state.withLock { $0.devices.count }, 2)
        _ = await capture.stop()
    }

    @MainActor
    func testSavedAudioCannotSatisfyFirstPCMOfReplacementAttempt() async throws {
        let input = TestCaptureHardware()
        let capture = AudioCapture(input: input, sleep: { _ in })
        try await capture.start(deviceUID: "")
        input.state.withLock { $0.invalid = true; $0.withholdReplacementPCM = true }
        do { try await capture.validateInput(recover: true); XCTFail("Old PCM cannot make a replacement ready") }
        catch { }
        XCTAssertEqual(input.state.withLock { $0.devices.count }, 3)
        _ = await capture.stop()
    }

    @MainActor
    func testUnresponsiveStartupDoesNotBlockCancellationOrAdmitOverlappingInput() async throws {
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let input = TestCaptureHardware(startBarrier: release)
        let capture = AudioCapture(input: input)
        let starting = Task { try await capture.start(deviceUID: "") }
        await eventually { input.state.withLock { $0.devices.count == 1 } }
        capture.requestStop()
        starting.cancel()
        do { try await starting.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
        XCTAssertEqual(input.state.withLock { $0.stops }, 0)
        let stopping = Task { await capture.stop() }
        await Task.yield()
        XCTAssertEqual(input.state.withLock { $0.devices.count }, 1)
        release.signal()
        _ = await stopping.value
        XCTAssertFalse(capture.hasConversionFailure)
        try await capture.start(deviceUID: "monitor")
        try await capture.waitUntilCapturing()
        XCTAssertEqual(input.state.withLock { $0.devices }, ["", "monitor"])
        _ = await capture.stop()
    }

    @MainActor
    func testConversionFailureIsNotHiddenByRouteRecovery() async throws {
        let input = TestCaptureHardware()
        let capture = AudioCapture(input: input)
        try await capture.start(deviceUID: "")
        input.state.withLock { $0.failed = true; $0.invalid = true }
        do { try await capture.validateInput(recover: true); XCTFail("Expected capture failure") }
        catch { }
        XCTAssertEqual(input.state.withLock { $0.devices.count }, 1)
        _ = await capture.stop()
        XCTAssertTrue(capture.hasConversionFailure)
    }

    @MainActor
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<1000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Condition did not become true")
    }
}

private final class TestCaptureHardware: CaptureHardware, Sendable {
    struct State {
        var devices: [String] = []
        var stops = 0
        var active = false
        var invalid = false
        var failed = false
        var withholdReplacementPCM = false
        var samples: [Float] = []
    }
    let state = Mutex(State())
    private let startBarrier: DispatchSemaphore?
    init(startBarrier: DispatchSemaphore? = nil) { self.startBarrier = startBarrier }
    var level: Float { 0 }
    var hasConversionFailure: Bool { state.withLock { $0.failed } }
    func start(deviceUID: String) throws {
        let first = state.withLock { state in
            state.devices.append(deviceUID)
            state.invalid = false
            state.active = true
            let first = state.devices.count == 1
            state.samples = first ? [1, 2] : (state.withholdReplacementPCM ? [] : [3, 4])
            return first
        }
        if first { startBarrier?.wait() }
    }
    func validateInput() throws {
        if state.withLock({ $0.invalid }) { throw CaptureError.inputChanged }
    }
    func snapshot(from offset: Int) -> [Float] { state.withLock { Array($0.samples.dropFirst(offset)) } }
    func requestStop() { }
    func stop() -> [Float] {
        state.withLock { state in
            if state.active { state.stops += 1 }
            state.active = false
            let result = state.samples
            state.samples = []
            return result
        }
    }
}
