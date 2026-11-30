import XCTest
@testable import FluidAudio

final class BufferedRecognitionTests: XCTestCase {
    func testWindowGeometryChangesInvalidateCachedInference() async {
        let cache = AsrWindowCache()
        let original = AsrWindowCache.Key(start: 0, end: 239360, context: 0, emitAfter: nil)
        await cache.store([(token: 1, timestamp: 0, confidence: 1, duration: 1)], for: original)
        let same = await cache.value(for: original)
        XCTAssertEqual(same?.first?.token, 1)
        for changed in [AsrWindowCache.Key(start: 1280, end: 239360, context: 0, emitAfter: nil),
                        AsrWindowCache.Key(start: 0, end: 238080, context: 0, emitAfter: nil),
                        AsrWindowCache.Key(start: 0, end: 239360, context: 1280, emitAfter: nil),
                        AsrWindowCache.Key(start: 0, end: 239360, context: 0, emitAfter: 1)] {
            let value = await cache.value(for: changed)
            XCTAssertNil(value)
        }
        await cache.retain([])
        let count = await cache.count
        XCTAssertEqual(count, 0)
    }

    func testInvalidAudioOffsetCannotAdvanceSessionOrContaminateNextRecording() async throws {
        let manager = AsrManager(config: .default)
        let first = BufferedAsrSession(manager: manager)
        do { try await first.append([], startingAt: 1); XCTFail("Expected out-of-order audio rejection") }
        catch { }
        try await first.append([], startingAt: 0)
        do { _ = try await first.preview(); XCTFail("Expected short audio rejection") }
        catch ASRError.invalidAudioData { }
        try await first.append([], startingAt: 0)
        let second = BufferedAsrSession(manager: manager)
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
            let session = BufferedAsrSession(manager: manager)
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
