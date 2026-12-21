import AppKit
import Foundation
import class SwiftUI.NSHostingView
import XCTest
@testable import ummh

final class SessionLifecycleTests: XCTestCase {
    @MainActor
    func testRecordingPanelOpensAndExpandsOnEachDisplay() async throws {
        guard ProcessInfo.processInfo.environment["UMMH_TEST_RECORDING_DISPLAYS"] == "1" else {
            throw XCTSkip("Set UMMH_TEST_RECORDING_DISPLAYS=1 on a Mac with two extended displays.")
        }
        _ = NSApplication.shared
        let screens = NSScreen.screens
        guard screens.count >= 2 else { throw XCTSkip("Two extended displays are required.") }
        let originalCursor = try XCTUnwrap(CGEvent(source: nil)).location
        let rig = Rig()
        rig.settings.showLiveText = true
        let panel = RecordingPanel(controller: rig.controller)
        defer {
            panel.orderOut(nil)
            CGWarpMouseCursorPosition(originalCursor)
        }

        let hostingView = try XCTUnwrap(panel.contentView as? NSHostingView<RecordingView>)
        XCTAssertTrue(hostingView.sizingOptions.isEmpty)

        func moveCursor(to screen: NSScreen) async throws {
            let displayNumber = try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            let bounds = CGDisplayBounds(displayNumber.uint32Value)
            XCTAssertEqual(CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY)), .success)
            await eventually { screen.frame.contains(NSEvent.mouseLocation) }
        }

        for (index, screen) in screens.enumerated() {
            try await moveCursor(to: screen)
            await rig.recording()
            panel.refresh(rig.controller)
            XCTAssertTrue(panel.isVisible, screen.localizedName)
            XCTAssertEqual(panel.screen?.frame, screen.frame)
            XCTAssertEqual(panel.frame.size, NSSize(width: 124, height: 44))

            try await moveCursor(to: screens[(index + 1) % screens.count])
            await rig.preview()
            await eventually { !rig.controller.partialText.isEmpty }
            panel.refresh(rig.controller)
            hostingView.layoutSubtreeIfNeeded()
            await Task.yield()
            XCTAssertTrue(panel.isVisible, screen.localizedName)
            XCTAssertEqual(panel.screen?.frame, screen.frame)
            XCTAssertEqual(panel.frame.size, NSSize(width: 360, height: 105))
            XCTAssertEqual(hostingView.bounds.size, panel.frame.size)

            await rig.cancel()
            panel.refresh(rig.controller)
            XCTAssertFalse(panel.isVisible)
        }
    }

    @MainActor
    func testPreparationIsSingleFlightAndModelFailuresCanRetry() async {
        let rig = Rig()
        let preparation = Suspension<Void>()
        rig.speech.preparation = preparation
        rig.controller.prepare()
        rig.controller.prepare(download: true)
        rig.controller.press()
        await eventually { preparation.waiting }
        XCTAssertEqual(rig.speech.downloads, [false])
        XCTAssertEqual(rig.audio.starts, 0)
        preparation.fail(TestFailure.expected)
        await eventually { rig.controller.phase == .modelFailed }
        XCTAssertFalse(rig.controller.showsSessionError)
        rig.speech.preparation = nil
        await rig.ready()
        rig.controller.prepare()
        XCTAssertEqual(rig.speech.downloads, [false, false])
    }

    @MainActor
    func testMissingModelAllowsExplicitDownload() async {
        let rig = Rig()
        rig.speech.prepareError = SpeechError.missingModel
        rig.controller.prepare()
        await eventually { rig.controller.phase == .needsModel }
        rig.speech.prepareError = nil
        rig.controller.prepare(download: true)
        await eventually { rig.controller.phase == .ready }
        XCTAssertEqual(rig.speech.downloads, [false, true])
    }

    @MainActor
    func testModelSwitchPreparesSelectedModelAndLeavesMissingWeightsForExplicitDownload() async {
        let rig = Rig()
        await rig.ready()
        rig.speech.prepareError = SpeechError.missingModel
        rig.controller.selectModel(.gigaAM)
        rig.controller.press()
        await eventually { rig.controller.phase == .needsModel }
        XCTAssertEqual(rig.speech.preparedModels, [.parakeet, .gigaAM])
        XCTAssertEqual(rig.speech.downloads, [false, false])
        XCTAssertEqual(rig.audio.starts, 0)
        rig.speech.prepareError = nil
        rig.controller.prepare(download: true)
        await eventually { rig.controller.phase == .ready }
        XCTAssertEqual(rig.speech.preparedModels.last, .gigaAM)
        XCTAssertEqual(rig.speech.downloads.last, true)
    }

    @MainActor
    func testHintsStayPerRecordingAndGigaAMFinalizesWithoutPreviews() async {
        var hintRequests: [pid_t?] = []
        let rig = Rig(readHints: { pid in hintRequests.append(pid); return ["pull request"] })
        rig.settings.decoderHints = true
        await rig.recording()
        XCTAssertEqual(rig.speech.hints, [["pull request"]])
        rig.controller.selectModel(.gigaAM)
        XCTAssertEqual(rig.settings.model, .parakeet)
        await rig.cancel()
        rig.settings.decoderHints = false
        await rig.recording()
        XCTAssertEqual(rig.speech.hints.last, [])
        await rig.cancel()
        rig.settings.decoderHints = true
        rig.controller.selectModel(.gigaAM)
        await eventually { rig.controller.phase == .ready }
        await rig.recording()
        XCTAssertEqual(hintRequests, [100])
        XCTAssertEqual(rig.speech.hints.last, [])
        await rig.preview()
        await eventually { rig.audio.validationModes.contains(true) }
        XCTAssertTrue(rig.speech.previewOffsets.isEmpty)
        rig.controller.release()
        await eventually { rig.controller.phase == .copied }
        XCTAssertEqual(rig.speech.finalSamples, rig.audio.samples)
        XCTAssertEqual(rig.delivery.copies, ["final text"])
    }

    @MainActor
    func testRecordingStreamsWithHiddenLiveTextAndDeliversExactlyOnce() async {
        let rig = Rig()
        rig.settings.language = "auto"
        rig.settings.microphoneUID = "test-device"
        await rig.recording()
        XCTAssertTrue(rig.sleepPrevention.active)
        XCTAssertFalse(rig.settings.showLiveText)
        XCTAssertEqual(rig.speech.languages, ["auto"])
        XCTAssertEqual(rig.audio.devices, ["test-device"])
        XCTAssertEqual(rig.sound.starts, 1)
        await rig.preview()
        await eventually { rig.controller.partialText == "partial" }
        rig.controller.release()
        rig.controller.release()
        XCTAssertFalse(rig.sleepPrevention.active)
        await eventually { rig.controller.phase == .copied }
        XCTAssertEqual(rig.delivery.copies, ["final text"])
        XCTAssertEqual(rig.speech.finishes, 1)
        XCTAssertEqual(rig.speech.finalSamples, rig.audio.samples)
        XCTAssertEqual(rig.speech.batchOnly, [false])
        XCTAssertEqual(rig.audio.stops, 1)
        XCTAssertEqual(rig.sound.finishes, 1)
        XCTAssertEqual(rig.controller.partialText, "")
        await eventually { rig.clock.contains(.milliseconds(700)) }
        rig.clock.advance(.milliseconds(700))
        await eventually { rig.controller.phase == .ready }
    }

    @MainActor
    func testPreviewsReceiveOnlyNewPCMAndReleaseKeepsCompleteRecording() async {
        let rig = Rig()
        await rig.recording()
        await rig.preview()
        await eventually { rig.speech.previewSamples.count == 1 }
        rig.audio.samples += [0.3, 0.4]
        await rig.preview()
        await eventually { rig.speech.previewSamples.count == 2 }
        XCTAssertEqual(rig.speech.previewOffsets, [0, 3])
        XCTAssertEqual(rig.speech.previewSamples[1], [0.3, 0.4])
        rig.controller.release()
        await eventually { rig.controller.phase == .copied }
        XCTAssertEqual(rig.speech.finalSamples, [0.1, -0.1, 0.2, 0.3, 0.4])
        rig.clock.advance(.milliseconds(700))
    }

    @MainActor
    func testCancellationDuringBeginBlocksRestartAndNeverStartsMicrophone() async {
        let rig = Rig()
        await rig.ready()
        let begin = Suspension<Void>()
        rig.speech.beginning = begin
        rig.controller.press()
        await eventually { begin.waiting }
        rig.controller.cancel()
        rig.controller.press()
        XCTAssertEqual(rig.controller.phase, .cancelling)
        XCTAssertEqual(rig.speech.languages.count, 1)
        begin.resume(())
        await eventually { rig.controller.phase == .ready }
        XCTAssertEqual(rig.audio.starts, 0)
        XCTAssertTrue(rig.delivery.copies.isEmpty)
        XCTAssertEqual(rig.sound.starts, 0)
        XCTAssertEqual(rig.sleepPrevention.starts, 0)
    }

    @MainActor
    func testReleaseDuringMicrophoneStartupCancelsWithoutStartCue() async {
        let rig = Rig()
        await rig.ready()
        let startup = Suspension<Void>()
        rig.audio.startup = startup
        rig.controller.press()
        await eventually { startup.waiting }
        XCTAssertTrue(rig.sleepPrevention.active)
        rig.controller.release()
        XCTAssertFalse(rig.sleepPrevention.active)
        XCTAssertFalse(rig.audio.active)
        XCTAssertEqual(rig.controller.phase, .cancelling)
        startup.resume(())
        await eventually { rig.controller.phase == .ready }
        XCTAssertEqual(rig.sound.starts, 0)
        XCTAssertEqual(rig.audio.stops, 1)
        XCTAssertTrue(rig.delivery.copies.isEmpty)
    }

    @MainActor
    func testCancellationDrainsUncooperativePreviewBeforeNextSession() async {
        let rig = Rig()
        let preview = Suspension<String?>()
        rig.speech.previewing = preview
        await rig.recording()
        await rig.preview()
        await eventually { preview.waiting }
        rig.controller.cancel()
        rig.controller.cancel()
        XCTAssertFalse(rig.sleepPrevention.active)
        rig.controller.press()
        XCTAssertEqual(rig.controller.phase, .cancelling)
        XCTAssertFalse(rig.audio.active)
        XCTAssertEqual(rig.sound.finishes, 1)
        XCTAssertEqual(rig.audio.starts, 1)
        preview.resume("must not appear")
        await eventually { rig.controller.phase == .ready }
        XCTAssertEqual(rig.controller.partialText, "")
        XCTAssertEqual(rig.speech.finishes, 0)
        XCTAssertTrue(rig.delivery.copies.isEmpty)
        rig.speech.previewing = nil
        await rig.recording()
        XCTAssertEqual(rig.audio.starts, 2)
        await rig.cancel()
    }

    @MainActor
    func testReleaseDrainsPreviewBeforeFinalRecognition() async {
        let rig = Rig()
        let preview = Suspension<String?>()
        rig.speech.previewing = preview
        await rig.recording()
        await rig.preview()
        await eventually { preview.waiting }
        rig.controller.release()
        XCTAssertEqual(rig.controller.phase, .finishing)
        XCTAssertFalse(rig.audio.active)
        XCTAssertEqual(rig.speech.finishes, 0)
        preview.resume("partial")
        await eventually { rig.controller.phase == .copied }
        XCTAssertFalse(rig.speech.overlapped)
        XCTAssertEqual(rig.speech.previewCancellations, [false], "Release must preserve incremental decoder state")
        XCTAssertEqual(rig.delivery.copies.count, 1)
        rig.clock.advance(.milliseconds(700))
    }

    @MainActor
    func testCancelDuringFinalRecognitionSuppressesLateResultAndAllowsRetry() async {
        let rig = Rig()
        let final = Suspension<String>()
        rig.speech.finishing = final
        await rig.recording()
        rig.controller.release()
        await eventually { final.waiting }
        rig.controller.cancel()
        rig.controller.press()
        XCTAssertEqual(rig.controller.phase, .cancelling)
        final.resume("cancelled result")
        await eventually { rig.controller.phase == .ready }
        XCTAssertTrue(rig.delivery.copies.isEmpty)
        rig.speech.finishing = nil
        await rig.recording()
        rig.controller.release()
        await eventually { rig.controller.phase == .copied }
        XCTAssertEqual(rig.delivery.copies, ["final text"])
        XCTAssertFalse(rig.speech.overlapped)
        rig.clock.advance(.milliseconds(700))
    }

    @MainActor
    func testEmptyFinalDoesNotTouchClipboard() async {
        let rig = Rig()
        rig.speech.text = "  \n "
        await rig.recording()
        rig.controller.release()
        await eventually { rig.controller.phase == .ready }
        XCTAssertEqual(rig.controller.message, "No speech detected")
        XCTAssertTrue(rig.delivery.copies.isEmpty)
        XCTAssertEqual(rig.sound.finishes, 1)
    }

    @MainActor
    func testCaptureFailureIsSessionErrorAndRetryDoesNotReloadModel() async {
        let rig = Rig()
        rig.audio.startError = TestFailure.expected
        await rig.ready()
        rig.controller.press()
        await eventually { rig.controller.phase == .failed }
        XCTAssertTrue(rig.controller.showsSessionError)
        XCTAssertFalse(rig.sleepPrevention.active)
        rig.controller.prepare()
        XCTAssertEqual(rig.speech.downloads, [false])
        rig.audio.startError = nil
        await rig.recording()
        XCTAssertFalse(rig.controller.showsSessionError)
        await rig.cancel()
    }

    @MainActor
    func testPreviewFailureStopsCaptureAndReleasesSessionWaiter() async {
        let rig = Rig()
        rig.speech.previewError = TestFailure.expected
        await rig.recording()
        await rig.preview()
        await eventually { rig.controller.phase == .failed }
        XCTAssertFalse(rig.audio.active)
        XCTAssertFalse(rig.sleepPrevention.active)
        XCTAssertEqual(rig.sound.finishes, 1)
        XCTAssertTrue(rig.delivery.copies.isEmpty)
        rig.speech.previewError = nil
        await rig.recording()
        await rig.cancel()
    }

    @MainActor
    func testConversionFailureOnReleaseDrainsPreviewWithoutFinalDelivery() async {
        let rig = Rig()
        let preview = Suspension<String?>()
        rig.speech.previewing = preview
        await rig.recording()
        await rig.preview()
        await eventually { preview.waiting }
        rig.audio.hasConversionFailure = true
        rig.controller.release()
        rig.controller.press()
        XCTAssertEqual(rig.controller.phase, .finishing)
        XCTAssertEqual(rig.audio.starts, 1)
        preview.resume("obsolete")
        await eventually { rig.controller.phase == .failed }
        XCTAssertEqual(rig.speech.finishes, 0)
        XCTAssertTrue(rig.delivery.copies.isEmpty)
        await eventually { rig.clock.contains(.seconds(4)) }
        rig.clock.advance(.seconds(4))
        await eventually { !rig.controller.showsSessionError }
    }

    @MainActor
    func testNewRecordingInvalidatesOldPasteAndOldCleanupCannotStopNewMicrophone() async {
        let rig = Rig(autoPaste: true)
        let paste = Suspension<Void>()
        rig.delivery.pasting = paste
        await rig.recording()
        rig.controller.release()
        await eventually { paste.waiting }
        XCTAssertEqual(rig.controller.phase, .copied)
        await rig.recording()
        paste.resume(())
        await eventually { rig.delivery.attempts == 1 }
        XCTAssertEqual(rig.delivery.posts, 0)
        XCTAssertTrue(rig.audio.active)
        XCTAssertTrue(rig.sleepPrevention.active)
        XCTAssertEqual(rig.controller.phase, .recording)
        XCTAssertEqual(rig.sound.starts, 2)
        XCTAssertEqual(rig.sound.finishes, 1)
        await rig.cancel()
        XCTAssertEqual(rig.sound.finishes, 2)
    }

    @MainActor
    func testClipboardChangedWhilePasteWaitsPreventsPosting() async {
        let rig = Rig(autoPaste: true)
        let paste = Suspension<Void>()
        rig.delivery.pasting = paste
        await rig.recording()
        rig.controller.release()
        await eventually { paste.waiting }
        rig.delivery.clipboard = "new user copy"
        rig.delivery.version += 1
        paste.resume(())
        await eventually { rig.delivery.attempts == 1 }
        XCTAssertEqual(rig.delivery.posts, 0)
        XCTAssertEqual(rig.delivery.clipboard, "new user copy")
        XCTAssertTrue(rig.controller.message.contains("paste manually"))
        rig.clock.advance(.milliseconds(700))
    }

    @MainActor
    func testEscapeDuringPendingPasteCancelsDeliveryAndAllowsAnotherRecording() async {
        let rig = Rig(autoPaste: true)
        let paste = Suspension<Void>()
        rig.delivery.pasting = paste
        await rig.recording()
        rig.controller.release()
        await eventually { paste.waiting }
        rig.controller.cancel()
        XCTAssertEqual(rig.controller.phase, .cancelling)
        paste.resume(())
        await eventually { rig.controller.phase == .ready }
        XCTAssertEqual(rig.delivery.posts, 0)
        XCTAssertEqual(rig.delivery.clipboard, "final text")
        await rig.recording()
        await rig.cancel()
    }

    @MainActor
    func testCancelledRecognitionFailureDoesNotBecomeSessionError() async {
        let rig = Rig()
        let final = Suspension<String>()
        rig.speech.finishing = final
        await rig.recording()
        rig.controller.release()
        await eventually { final.waiting }
        rig.controller.cancel()
        final.fail(TestFailure.expected)
        await eventually { rig.controller.phase == .ready }
        XCTAssertFalse(rig.controller.showsSessionError)
        XCTAssertTrue(rig.delivery.copies.isEmpty)
    }

    @MainActor
    func testClipboardFailureDoesNotOfferModelRetryOrAttemptPaste() async {
        let rig = Rig(autoPaste: true)
        rig.delivery.copyError = DeliveryError.clipboardUnavailable
        await rig.recording()
        rig.controller.release()
        await eventually { rig.controller.phase == .failed }
        XCTAssertTrue(rig.controller.message.contains("clipboard"))
        XCTAssertEqual(rig.delivery.attempts, 0)
        XCTAssertEqual(rig.sound.finishes, 1)
        rig.controller.prepare()
        XCTAssertEqual(rig.speech.downloads, [false])
        await eventually { rig.clock.contains(.seconds(4)) }
        rig.clock.advance(.seconds(4))
        await eventually { !rig.controller.showsSessionError }
    }

    @MainActor
    func testSuccessfulAutomaticPasteUsesCommittedClipboardVersion() async {
        let rig = Rig(autoPaste: true)
        await rig.recording()
        rig.controller.release()
        await eventually { rig.delivery.posts == 1 }
        XCTAssertEqual(rig.delivery.copies, ["final text"])
        XCTAssertTrue(rig.controller.message.contains("paste shortcut sent"))
        rig.clock.advance(.milliseconds(700))
        await eventually { rig.controller.phase == .ready }
    }

    @MainActor
    func testVerifiedPasteReportsInsertionAndPassesFinalTextToDelivery() async {
        let rig = Rig(autoPaste: true)
        rig.delivery.result = .confirmed
        await rig.recording()
        rig.controller.release()
        await eventually { rig.delivery.posts == 1 }
        XCTAssertEqual(rig.delivery.pastedTexts, ["final text"])
        XCTAssertEqual(rig.controller.message, "Copied · inserted")
        rig.clock.advance(.milliseconds(700))
        await eventually { rig.controller.phase == .ready }
    }

    @MainActor
    func testDefinitePasteFailureKeepsCopiedTextWithoutRetrying() async {
        let rig = Rig(autoPaste: true)
        rig.delivery.result = .manual
        await rig.recording()
        rig.controller.release()
        await eventually { rig.delivery.posts == 1 }
        XCTAssertEqual(rig.delivery.clipboard, "final text")
        XCTAssertTrue(rig.controller.message.contains("paste manually"))
        XCTAssertEqual(rig.delivery.attempts, 1)
        rig.clock.advance(.milliseconds(700))
        await eventually { rig.controller.phase == .ready }
    }

    @MainActor
    func testUsableInputCheckDoesNotCancelRecording() async {
        let rig = Rig()
        await rig.recording()
        await rig.preview()
        await eventually { rig.controller.partialText == "partial" }
        XCTAssertEqual(rig.controller.phase, .recording)
        XCTAssertTrue(rig.audio.active)
        XCTAssertTrue(rig.sleepPrevention.active)
        rig.controller.release()
        await eventually { rig.controller.phase == .copied }
        XCTAssertEqual(rig.delivery.copies, ["final text"])
        rig.clock.advance(.milliseconds(700))
    }

    @MainActor
    func testConfigurationFailureDuringStartupCancelsAndReleasesSleepAssertion() async {
        let rig = Rig()
        let startup = Suspension<Void>()
        rig.audio.startup = startup
        rig.audio.configurationError = CaptureError.lidClosed
        await rig.ready()
        rig.controller.press()
        await eventually { startup.waiting }
        startup.resume(())
        await eventually { rig.controller.phase == .failed }
        XCTAssertFalse(rig.audio.active)
        XCTAssertFalse(rig.sleepPrevention.active)
        XCTAssertEqual(rig.controller.message, CaptureError.lidClosed.errorDescription)
        XCTAssertTrue(rig.delivery.copies.isEmpty)
        XCTAssertEqual(rig.sound.starts, 0)
    }

    @MainActor
    func testInputLossCancelsAndPreservesReason() async {
        let rig = Rig()
        await rig.recording()
        rig.audio.configurationError = CaptureError.inputChanged
        await rig.preview()
        await eventually { rig.controller.phase == .ready }
        XCTAssertTrue(rig.controller.message.contains("microphone disconnected or changed"))
        XCTAssertFalse(rig.audio.active)
        XCTAssertFalse(rig.sleepPrevention.active)
        XCTAssertTrue(rig.delivery.copies.isEmpty)
        XCTAssertEqual(rig.sound.finishes, 1)
    }

    @MainActor
    func testInputLostJustBeforeReleaseCannotDeliverBufferedAudio() async {
        let rig = Rig()
        await rig.recording()
        rig.audio.configurationError = CaptureError.inputChanged
        rig.controller.release()
        await eventually { rig.controller.phase == .ready }
        XCTAssertFalse(rig.audio.active)
        XCTAssertFalse(rig.sleepPrevention.active)
        XCTAssertTrue(rig.delivery.copies.isEmpty)
        XCTAssertEqual(rig.speech.finishes, 0)
    }
}

private enum TestFailure: Error { case expected }

// These gates deliberately ignore cancellation, like an already-running CoreML call.
@MainActor
private final class Suspension<Value> {
    private var continuation: CheckedContinuation<Value, Error>?
    var waiting: Bool { continuation != nil }
    func wait() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func resume(_ value: Value) { let saved = continuation; continuation = nil; saved?.resume(returning: value) }
    func fail(_ error: Error) { let saved = continuation; continuation = nil; saved?.resume(throwing: error) }
}

@MainActor
private final class TestClock {
    private var pending: [UUID: (Duration, CheckedContinuation<Void, Error>)] = [:]
    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { pending[id] = (duration, continuation) }
            }
        } onCancel: {
            Task { @MainActor in self.pending.removeValue(forKey: id)?.1.resume(throwing: CancellationError()) }
        }
    }
    func contains(_ duration: Duration) -> Bool { pending.values.contains { $0.0 == duration } }
    func advance(_ duration: Duration) {
        for (id, entry) in pending where entry.0 == duration {
            pending.removeValue(forKey: id)?.1.resume()
        }
    }
}

@MainActor
private final class FakeAudio: AudioCapturing {
    var level: Float = 0
    var hasConversionFailure = false
    var active = false
    var starts = 0
    var stops = 0
    var devices: [String] = []
    var samples: [Float] = [0.1, -0.1, 0.2]
    var startup: Suspension<Void>?
    var startError: Error?
    var configurationError: Error?
    var validationModes: [Bool] = []
    func validateInput(recover: Bool) async throws {
        validationModes.append(recover)
        if let configurationError { throw configurationError }
    }
    func start(deviceUID: String) throws {
        if let startError { throw startError }
        starts += 1
        devices.append(deviceUID)
        active = true
    }
    func waitUntilCapturing() async throws {
        if let startup { try await startup.wait() }
        if let configurationError { throw configurationError }
    }
    func snapshot(from offset: Int) -> [Float] { Array(samples.dropFirst(offset)) }
    func requestStop() { if active { stops += 1; active = false } }
    @discardableResult func stop() -> [Float] {
        if active { stops += 1; active = false }
        return samples
    }
}

@MainActor
private final class FakeSpeech: SpeechRecognizing {
    var downloads: [Bool] = []
    var languages: [String] = []
    var finishes = 0
    var finalSamples: [Float] = []
    var batchOnly: [Bool] = []
    var text = " final text \n"
    var prepareError: Error?
    var previewError: Error?
    var preparation: Suspension<Void>?
    var beginning: Suspension<Void>?
    var previewing: Suspension<String?>?
    var finishing: Suspension<String>?
    private var inFlight = false
    var overlapped = false
    var previewCancellations: [Bool] = []
    var previewOffsets: [Int] = []
    var previewSamples: [[Float]] = []
    var preparedModels: [SpeechModel] = []
    var hints: [[String]] = []
    func prepare(model: SpeechModel, download: Bool) async throws {
        preparedModels.append(model)
        downloads.append(download)
        if let prepareError { throw prepareError }
        if let preparation { try await preparation.wait() }
    }
    func begin(language: String, hints: [String]) async throws {
        self.hints.append(hints)
        overlapped = overlapped || inFlight
        languages.append(language)
        if let beginning { try await beginning.wait() }
    }
    func preview(_ samples: [Float], startingAt offset: Int) async throws -> String? {
        previewOffsets.append(offset)
        previewSamples.append(samples)
        overlapped = overlapped || inFlight
        inFlight = true
        defer { inFlight = false; previewCancellations.append(Task.isCancelled) }
        if let previewError { throw previewError }
        if let previewing { return try await previewing.wait() }
        return "partial"
    }
    func finish(_ samples: [Float], batchOnly: Bool) async throws -> String {
        overlapped = overlapped || inFlight
        inFlight = true
        defer { inFlight = false }
        finishes += 1
        finalSamples = samples
        self.batchOnly.append(batchOnly)
        if let finishing { return try await finishing.wait() }
        return text
    }
}

private final class FakeSound: RecordingFeedback {
    var starts = 0
    var finishes = 0
    func start() { starts += 1 }
    func finish() { finishes += 1 }
}

@MainActor
private final class FakeSleepPrevention: RecordingSleepPreventing {
    var active = false
    var starts = 0
    func start() { active = true; starts += 1 }
    func stop() { active = false }
}

@MainActor
private final class FakeDelivery: TranscriptDelivering {
    var copies: [String] = []
    var clipboard = "untouched"
    var version = 0
    var posts = 0
    var attempts = 0
    var pasting: Suspension<Void>?
    var copyError: Error?
    var result: AutoPasteResult = .unverified
    var pastedTexts: [String] = []
    func targetPID() -> pid_t? { 100 }
    func copy(_ text: String) throws -> Int {
        if let copyError { throw copyError }
        copies.append(text)
        clipboard = text
        version += 1
        return version
    }
    func paste(_ text: String, to target: pid_t?, clipboardVersion: Int, isCurrent: @MainActor () -> Bool) async -> AutoPasteResult {
        if let pasting { try? await pasting.wait() }
        attempts += 1
        guard isCurrent(), AutoPaste.mayPost(target: target, foreground: 100, ownPID: 200, trusted: true,
                                            clipboardVersion: clipboardVersion, currentClipboardVersion: version) else { return .manual }
        posts += 1
        pastedTexts.append(text)
        return result
    }
}

@MainActor
private final class Rig {
    private let suite = "ummh-lifecycle-\(UUID())"
    private let defaults: UserDefaults
    let settings: Settings
    let audio = FakeAudio()
    let speech = FakeSpeech()
    let delivery = FakeDelivery()
    let sound = FakeSound()
    let sleepPrevention = FakeSleepPrevention()
    let clock = TestClock()
    let controller: SessionController
    init(autoPaste: Bool = false, readHints: @escaping @MainActor (pid_t?) async -> [String] = { _ in [] }) {
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(autoPaste, forKey: "autoPaste")
        settings = Settings(defaults: defaults)
        controller = SessionController(settings: settings, capture: audio, speech: speech,
                                       delivery: delivery, sound: sound, sleepPrevention: sleepPrevention, sleep: clock.sleep,
                                       readHints: readHints)
    }
    deinit { defaults.removePersistentDomain(forName: suite) }
    func ready() async {
        controller.prepare()
        await eventually { self.controller.phase == .ready }
    }
    func recording() async {
        if controller.phase == .loading { await ready() }
        controller.press()
        await eventually { self.controller.phase == .recording }
    }
    func preview() async {
        await eventually { self.clock.contains(.seconds(1)) }
        clock.advance(.seconds(1))
    }
    func cancel() async {
        controller.cancel()
        await eventually { self.controller.phase == .ready }
    }
}

@MainActor
private func eventually(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(1)) }
    XCTAssertTrue(condition(), "Timed out waiting for lifecycle transition", file: file, line: line)
}
