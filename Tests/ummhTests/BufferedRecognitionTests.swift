import XCTest
@testable import FluidAudio
@testable import ummh

final class BufferedRecognitionTests: XCTestCase {
    func testWindowGeometryChangesInvalidateCachedInference() async {
        let cache = BatchWindowReuseCache(maximumEntries: 1)
        let model = NSObject()
        func key(start: Int = 0, samples: [Float] = [1, 2], context: Int = 0, emitAfter: Int? = nil) -> BatchWindowReuseCache.Key {
            .init(model: ObjectIdentifier(model), samples: samples, contextSamples: context, chunkStart: start,
                  isLastChunk: false, flushPendingTokens: nil, maxModelSamples: 240_000, language: nil,
                  emitTokensAfterFrame: emitAfter, initialTimeIndex: nil)
        }
        let window = BatchWindowReuseCache.Value(tokens: [1], timestamps: [0], confidences: [1], durations: [1])
        let original = key()
        await cache.store(window, for: original)
        let same = await cache.value(for: original)
        XCTAssertEqual(same?.tokens, [1])
        for changed in [key(start: 1_280), key(samples: [2, 1]), key(context: 1_280), key(emitAfter: 1)] {
            let value = await cache.value(for: changed)
            XCTAssertNil(value)
        }
        await cache.store(window, for: key(start: 1_280))
        let retired = await cache.value(for: original)
        XCTAssertNil(retired)
    }

    func testInvalidAudioOffsetCannotAdvanceSessionOrContaminateNextRecording() async throws {
        let manager = AsrManager(config: .default)
        let first = BufferedParakeet(manager: manager)
        do { try await first.append([], startingAt: 1); XCTFail("Expected out-of-order audio rejection") }
        catch { }
        try await first.append([], startingAt: 0)
        do { _ = try await first.preview(); XCTFail("Expected short audio rejection") }
        catch ASRError.invalidAudioData { }
        try await first.append([], startingAt: 0)
        let second = BufferedParakeet(manager: manager)
        let a = await first.acceptedSampleCount
        let b = await second.acceptedSampleCount
        XCTAssertEqual(a, 0)
        XCTAssertEqual(b, 0)
        let windows = await second.cachedWindowCount
        XCTAssertEqual(windows, 0)
    }
}

extension BufferedRecognitionTests {
    // Opt-in real-model integration check. Audio, transcripts and timing logs stay outside Git.
    func testBufferedMatchesCurrentBatchDecoderOnLocalRecordings() async throws {
        guard let directory = ProcessInfo.processInfo.environment["UMMH_ASR_FIXTURES"] else {
            throw XCTSkip("Set UMMH_ASR_FIXTURES to a local Float32 fixture directory")
        }
        ModelHub.offlineMode = true
        defer { ModelHub.offlineMode = false }
        let models = try await AsrModels.load(from: AsrModels.defaultCacheDirectory(for: .v3),
                                             version: .v3, encoderPrecision: .int8)
        let manager = AsrManager(config: .default, models: models)
        for name in ["long-60", "long-180", "long-600"] {
            let data = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(name + ".f32"))
            XCTAssertEqual(data.count % 4, 0)
            let audio = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            let session = BufferedParakeet(manager: manager)
            let started = Date()
            var accepted = 0
            for end in stride(from: 16_000, through: audio.count, by: 16_000) {
                try await session.append(Array(audio[accepted..<end]), startingAt: accepted)
                _ = try await session.preview()
                accepted = end
            }
            let previewSeconds = Date().timeIntervalSince(started)
            try await session.append(Array(audio.dropFirst(accepted)), startingAt: accepted)
            let stopped = Date()
            let result = try await session.finish()
            let finishSeconds = Date().timeIntervalSince(stopped)
            let windows = await session.cachedWindowCount
            XCTAssertGreaterThan(windows, 0)
            var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            let reference = try await manager.transcribe(audio, decoderState: &state)
            // Avoid printing fixture transcripts if this optional check fails.
            XCTAssertTrue(result.text == reference.text, "Cached and full decoder outputs differ")
            print("Buffered ASR: audioSeconds=\(Double(audio.count)/16000) previewsSeconds=\(previewSeconds) finalSeconds=\(finishSeconds) windows=\(windows) parity=\(result.text == reference.text)")
            do { try await session.append([], startingAt: audio.count); XCTFail("Finished sessions must reject audio") }
            catch { }
        }
    }
}
