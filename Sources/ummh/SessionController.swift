import Combine
import Foundation
import os

@MainActor
final class SessionController: ObservableObject {
    private let logger = Logger(subsystem: "xyz.karzaev.ummh", category: "session")
    let settings: Settings
    let capture: any AudioCapturing
    private let speech: any SpeechRecognizing
    private let delivery: any TranscriptDelivering
    private let sound: any RecordingFeedback
    private let sleepPrevention: any RecordingSleepPreventing
    private let sleep: @MainActor (Duration) async throws -> Void
    private let readHints: @MainActor (pid_t?) async -> [String]
    @Published private(set) var phase: SessionPhase = .loading {
        didSet { logger.notice("State: \(String(describing: self.phase), privacy: .public)") }
    }
    @Published private(set) var partialText = ""
    @Published private(set) var message = "Preparing speech model…"
    @Published private(set) var showsSessionError = false
    @Published var shortcutAvailable = false
    private var readyModel: SpeechModel?
    var canSelectModel: Bool { operation == nil && !phase.busy }
    private var operation: Task<Void, Never>?
    private var releaseSignal: AsyncThrowingStream<Void, Error>.Continuation?
    private var previewDelay: Task<Void, Error>?
    private var sessionID = 0
    private var soundActive = false
    private var cancellationMessage: String?

    convenience init(settings: Settings) {
        self.init(settings: settings, capture: AudioCapture(), speech: SpeechEngine(),
                  delivery: SystemTranscriptDelivery(), sound: SoundFeedback(), sleepPrevention: ScreenSleepPreventer(),
                  readHints: DecoderHints.capture)
    }

    init(settings: Settings, capture: any AudioCapturing, speech: any SpeechRecognizing,
         delivery: any TranscriptDelivering, sound: any RecordingFeedback, sleepPrevention: any RecordingSleepPreventing,
         sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         readHints: @escaping @MainActor (pid_t?) async -> [String] = { _ in [] }) {
        self.settings = settings
        self.capture = capture
        self.speech = speech
        self.delivery = delivery
        self.sound = sound
        self.sleepPrevention = sleepPrevention
        self.sleep = sleep
        self.readHints = readHints
    }

    func selectModel(_ model: SpeechModel) {
        guard canSelectModel, settings.model != model else { return }
        settings.model = model
        prepare()
    }

    func prepare(download: Bool = false) {
        let model = settings.model
        guard operation == nil, readyModel != model else { return }
        readyModel = nil
        message = download ? "Downloading \(model.title)…" : "Loading \(model.title)…"
        phase = .loading
        operation = Task {
            defer { operation = nil }
            do {
                try await speech.prepare(model: model, download: download)
                readyModel = model
                message = "Ready to dictate"
                phase = .ready
            } catch SpeechError.missingModel {
                message = "Download \(model.title) to enable dictation."
                phase = .needsModel
            } catch {
                message = "Could not prepare the speech model. \(error.localizedDescription)"
                phase = .modelFailed
            }
        }
    }

    func press() {
        guard let model = readyModel, model == settings.model,
              phase == .ready || phase == .copied || phase == .failed else { return }
        operation?.cancel()
        sessionID += 1
        let id = sessionID
        let language = settings.language
        let microphone = settings.microphoneUID
        let autoPaste = settings.autoPaste
        let target = delivery.targetPID()
        let useHints = model == .parakeet && settings.decoderHints
        cancellationMessage = nil
        showsSessionError = false
        partialText = ""
        message = "Starting microphone…"
        phase = .starting
        operation = Task {
            await runSession(id, model: model, language: language, microphone: microphone,
                             autoPaste: autoPaste, target: target, useHints: useHints)
        }
    }

    func release() {
        if phase == .starting { cancel(); return }
        guard phase == .recording else { return }
        message = "Finishing transcription…"
        phase = .finishing
        capture.requestStop()
        sleepPrevention.stop()
        previewDelay?.cancel()
        releaseSignal?.yield(())
        releaseSignal?.finish()
    }

    func cancel(reason: String? = nil) {
        guard phase.busy || (phase == .copied && operation != nil), phase != .cancelling else { return }
        cancellationMessage = reason
        message = reason ?? "Cancelling…"
        phase = .cancelling
        partialText = ""
        capture.requestStop()
        sleepPrevention.stop()
        finishSound()
        operation?.cancel()
        previewDelay?.cancel()
        releaseSignal?.finish()
        releaseSignal = nil
    }

    private func runSession(_ id: Int, model: SpeechModel, language: String, microphone: String,
                            autoPaste: Bool, target: pid_t?, useHints: Bool) async {
        defer {
            if id == sessionID {
                capture.requestStop()
                finishSound()
                releaseSignal?.finish()
                releaseSignal = nil
                operation = nil
            }
        }
        do {
            let hints = useHints ? await readHints(target) : []
            try Task.checkCancellation()
            try await speech.begin(language: language, hints: hints)
            try Task.checkCancellation()
            sleepPrevention.start()
            try await capture.start(deviceUID: microphone)
            try await capture.waitUntilCapturing()
            try Task.checkCancellation()
            let (releases, signal) = AsyncThrowingStream<Void, Error>.makeStream()
            releaseSignal = signal
            sound.start()
            soundActive = true
            message = "Listening · release the shortcut to copy"
            phase = .recording
            let samples = try await record(until: releases, preview: model.supportsLiveText)
            try Task.checkCancellation()
            let text = try await speech.finish(samples, batchOnly: false).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            guard id == sessionID else { return }
            guard !text.isEmpty else {
                message = "No speech detected"
                phase = .ready
                return
            }
            let clipboardVersion = try delivery.copy(text)
            finishSound()
            partialText = ""
            message = "Copied"
            phase = .copied
            if autoPaste {
                let result = await delivery.paste(text, to: target, clipboardVersion: clipboardVersion) {
                    id == self.sessionID && !Task.isCancelled
                }
                try Task.checkCancellation()
                guard id == sessionID else { return }
                switch result {
                case .confirmed: message = "Copied · inserted"
                case .unverified: message = "Copied · paste shortcut sent"
                case .manual: message = "Copied · paste manually (permission, clipboard or focus changed)"
                case .cancelled: return
                }
            }
            try await sleep(.milliseconds(700))
            try Task.checkCancellation()
            guard id == sessionID else { return }
            message = "Ready to dictate"
            phase = .ready
        } catch {
            guard id == sessionID else { return }
            if Task.isCancelled || error is CancellationError {
                _ = await stopCapture()
                message = cancellationMessage ?? "Ready to dictate"
                phase = .ready
                return
            }
            _ = await stopCapture()
            finishSound()
            partialText = ""
            message = String(error.localizedDescription.prefix(200))
            phase = .failed
            showsSessionError = true
            do {
                try await sleep(.seconds(4))
                guard id == sessionID, !Task.isCancelled else { return }
                showsSessionError = false
            } catch { }
        }
    }

    private func record(until releases: AsyncThrowingStream<Void, Error>, preview: Bool) async throws -> [Float] {
        defer { releaseSignal = nil; previewDelay = nil }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                do { try await self.monitorRecording(preview: preview) }
                catch { if !Task.isCancelled { throw error } }
            }
            group.addTask {
                for try await _ in releases { break }
            }
            do { while let _ = try await group.next() { } }
            catch { group.cancelAll(); await MainActor.run { self.previewDelay?.cancel() }; throw error }
        }
        try Task.checkCancellation()
        do { try await capture.validateInput(recover: false) }
        catch { cancel(reason: error.localizedDescription); throw CancellationError() }
        let samples = await stopCapture()
        if capture.hasConversionFailure { throw CaptureError.conversion }
        return samples
    }

    private func monitorRecording(preview: Bool) async throws {
        var offset = 0
        while !Task.isCancelled, phase == .recording {
            let delay = Task { try await self.sleep(.seconds(1)) }
            previewDelay = delay
            do { try await delay.value }
            catch {
                if phase == .finishing, !Task.isCancelled { return }
                throw error
            }
            previewDelay = nil
            try Task.checkCancellation()
            guard phase == .recording else { return }
            do { try await capture.validateInput(recover: true) }
            catch { cancel(reason: error.localizedDescription); throw CancellationError() }
            try Task.checkCancellation()
            guard phase == .recording else { return }
            if capture.hasConversionFailure { throw CaptureError.conversion }
            guard preview else { continue }
            let samples = capture.snapshot(from: offset)
            guard !samples.isEmpty else { continue }
            let text = try await speech.preview(samples, startingAt: offset)
            offset += samples.count
            try Task.checkCancellation()
            if phase == .recording, let text { partialText = text }
        }
    }

    @discardableResult
    private func stopCapture() async -> [Float] {
        capture.requestStop()
        sleepPrevention.stop()
        return await capture.stop()
    }

    private func finishSound() {
        guard soundActive else { return }
        soundActive = false
        sound.finish()
    }
}
