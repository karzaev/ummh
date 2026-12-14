// Short-utterance VAD flow adapted from VoiceInk 1b04d42c.
// Completed-window reuse uses FluidAudio’s recording-scoped BatchWindowReuseContext.
// GPL-3.0; provenance and original files are listed in NOTICE.md.
import FluidAudio
import Foundation
import os

enum SpeechError: LocalizedError {
    case missingModel, notReady, busy
    var errorDescription: String? {
        switch self {
        case .missingModel: return "Download the selected model to prepare dictation."
        case .notReady: return "The speech model is not ready."
        case .busy: return "The speech engine is still finishing the previous operation."
        }
    }
}

actor SpeechEngine {
    private let logger = Logger(subsystem: "xyz.karzaev.ummh", category: "model")
    private var manager: AsrManager?
    private var gigaAM: GigaAM?
    private var model: SpeechModel?
    private var gigaLanguage = "auto"
    private var vad: VadManager?
    private var language: Language? = .russian
    private var decoderLayers = 2
    private var buffered: BufferedParakeet?
    private var acceptedSamples = 0
    private var replayFallback = false
    private var inFlight = false
    private let minimumSamples = ASRConstants.minimumRequiredSamples(forSampleRate: 16_000)

    static var modelExists: Bool {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3)
    }

    func prepare(model requested: SpeechModel = .parakeet, download: Bool) async throws {
        guard !inFlight else { throw SpeechError.busy }
        inFlight = true
        defer { inFlight = false }
        guard model != requested else { return }
        model = nil
        buffered = nil
        manager = nil
        gigaAM = nil
        if requested == .gigaAM {
            gigaAM = try await GigaAM.prepare(download: download)
            if vad == nil { vad = try await VadManager(config: VadConfig(defaultThreshold: 0.7)) }
            model = requested
            return
        }
        var directory = AsrModels.defaultCacheDirectory(for: .v3)
        if !Self.modelExists {
            guard download else { throw SpeechError.missingModel }
            directory = try await AsrModels.download(version: .v3, encoderPrecision: .int8)
        }
        logger.notice("Loading Parakeet models")
        let models: AsrModels
        do {
            // Use the default encoder from the validated cache. The hub loader
            // also compiles every optional encoder function before returning.
            models = try AsrModels.loadLocal(from: directory, version: .v3, encoderPrecision: .int8)
        } catch {
            guard download else { throw error }
            try Task.checkCancellation()
            models = try await AsrModels.load(from: directory, version: .v3, encoderPrecision: .int8)
        }
        logger.notice("Parakeet models loaded")
        let loaded = AsrManager(config: .default, models: models)
        // Load VAD before exposing readiness, never in the first microphone callback.
        if vad == nil { vad = try await VadManager(config: VadConfig(defaultThreshold: 0.7)) }
        logger.notice("VAD loaded")
        decoderLayers = await loaded.decoderLayerCount
        manager = loaded
        model = requested
        logger.notice("Speech engine ready")
    }

    func begin(language code: String, hints: [String] = []) async throws {
        guard model != nil else { throw SpeechError.notReady }
        guard !inFlight else { throw SpeechError.busy }
        inFlight = true
        defer { inFlight = false }
        if let manager {
            language = code == "auto" ? nil : Language(rawValue: code)
            await manager.setCustomVocabulary(hints.map { CustomVocabularyTerm(text: $0) })
            buffered = BufferedParakeet(manager: manager, language: language)
        } else {
            gigaLanguage = ["ru", "en"].contains(code) ? code : "auto"
        }
        acceptedSamples = 0
        replayFallback = false
    }

    func preview(_ samples: [Float], startingAt offset: Int) async throws -> String? {
        if model == .gigaAM { return nil }
        guard manager != nil else { throw SpeechError.notReady }
        guard !inFlight else { throw SpeechError.busy }
        guard offset == acceptedSamples else { throw SpeechError.notReady }
        inFlight = true
        defer { inFlight = false }
        acceptedSamples += samples.count
        guard !replayFallback, let buffered else { return nil }
        do {
            try await buffered.append(samples, startingAt: offset)
            guard acceptedSamples >= minimumSamples else { return nil }
            return try await buffered.preview().text
        } catch {
            try Task.checkCancellation()
            // A failed cache is terminal. Preserve capture for one clean final batch pass.
            replayFallback = true
            self.buffered = nil
            return nil
        }
    }

    func finish(_ samples: [Float], batchOnly: Bool = false) async throws -> String {
        guard let vad, model != nil else { throw SpeechError.notReady }
        guard !inFlight else { throw SpeechError.busy }
        inFlight = true
        defer { inFlight = false; buffered = nil }
        try Task.checkCancellation()
        guard samples.count >= acceptedSamples else { throw SpeechError.notReady }
        if let gigaAM {
            guard samples.count >= minimumSamples, !(try await vad.segmentSpeech(samples)).isEmpty else { return "" }
            return try await gigaAM.transcribe(samples, language: gigaLanguage)
        }
        guard let manager else { throw SpeechError.notReady }
        // Preserve the short-utterance VAD pass. Long sessions keep the current
        // SDK's adaptive chunking, language filter, token merge and seam repair.
        if !batchOnly, !replayFallback, samples.count > 240_000, let buffered {
            do {
                try await buffered.append(Array(samples.dropFirst(acceptedSamples)), startingAt: acceptedSamples)
                return try await buffered.finish().text.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch { try Task.checkCancellation() }
        }
        let segments = try await vad.segmentSpeech(samples)
        var speech: [Float] = []
        for segment in segments {
            try Task.checkCancellation()
            let start = max(0, min(segment.startSample(sampleRate: 16_000), samples.count))
            let end = max(start, min(segment.endSample(sampleRate: 16_000), samples.count))
            speech.append(contentsOf: samples[start..<end])
        }
        guard !speech.isEmpty else { return "" }
        if speech.count < minimumSamples { speech += [Float](repeating: 0, count: minimumSamples - speech.count) }
        speech += [Float](repeating: 0, count: 16_000)
        var state = TdtDecoderState.make(decoderLayers: decoderLayers)
        let result = try await manager.transcribe(speech, decoderState: &state, language: language)
        try Task.checkCancellation()
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}


// Retain the checked delta-PCM boundary around the upstream batch-window cache.
actor BufferedParakeet {
    private let manager: AsrManager
    private let language: Language?
    private let cache = BatchWindowReuseContext()
    private var audio: [Float] = []
    private var lastResult: ASRResult?
    private var busy = false
    private var closed = false

    init(manager: AsrManager, language: Language? = nil) {
        self.manager = manager
        self.language = language
    }

    var acceptedSampleCount: Int { audio.count }
    var cachedWindowCount: Int { get async { await cache.statistics().entries } }

    func append(_ samples: [Float], startingAt offset: Int) throws {
        guard !busy, !closed, offset == audio.count else { throw SpeechError.notReady }
        guard !samples.isEmpty else { return }
        audio.append(contentsOf: samples)
        lastResult = nil
    }

    func preview() async throws -> ASRResult {
        guard !busy, !closed else { throw SpeechError.busy }
        guard audio.count >= ASRConstants.minimumRequiredSamples(forSampleRate: 16_000) else {
            throw ASRError.invalidAudioData
        }
        if let lastResult { return lastResult }
        busy = true
        defer { busy = false }
        do {
            var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            let result = try await manager.transcribe(audio, decoderState: &state, language: language, reuse: cache)
            try Task.checkCancellation()
            lastResult = result
            return result
        } catch {
            closed = true
            throw error
        }
    }

    func finish() async throws -> ASRResult {
        let result = try await preview()
        closed = true
        return result
    }
}
