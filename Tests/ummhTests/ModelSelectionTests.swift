import XCTest
@testable import ummh

final class ModelSelectionTests: XCTestCase {
    @MainActor
    func testDefaultsKeepParakeetAndHintsOptIn() {
        let name = "ummh-model-selection-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("unknown-model", forKey: "speechModel")
        let settings = Settings(defaults: defaults)
        XCTAssertEqual(settings.model, .parakeet)
        XCTAssertFalse(settings.decoderHints)
        settings.model = .gigaAM
        settings.decoderHints = true
        XCTAssertEqual(Settings(defaults: defaults).model, .gigaAM)
        XCTAssertTrue(Settings(defaults: defaults).decoderHints)
    }

    func testVisibleContextFindsMixedLanguageTechnicalTermsAndDeduplicates() {
        let terms = DecoderHints.terms(in: "Про `pull request` и VoiceInk, обсуждение.\nVoiceInk · GitHub\nThis ordinary prose should not become a list of hints.")
        XCTAssertTrue(terms.contains("pull request"))
        XCTAssertTrue(terms.contains("GitHub"))
        XCTAssertEqual(terms.filter { $0 == "VoiceInk" }.count, 1)
        XCTAssertFalse(terms.contains("ordinary prose"))
        XCTAssertTrue(DecoderHints.terms(in: "Только русский текст").isEmpty)
    }

    func testGigaAMRangesCoverAllAudioAcrossQuietBoundaries() {
        var audio = [Float](repeating: 1, count: 25 * 16_000 + 1)
        audio.replaceSubrange(23 * 16_000..<(23 * 16_000 + 1_600), with: repeatElement(Float.zero, count: 1_600))
        let ranges = GigaAM.ranges(in: audio)
        XCTAssertEqual(ranges, [0..<(23 * 16_000 + 800), (23 * 16_000 + 800)..<audio.count])
        XCTAssertEqual(GigaAM.ranges(in: []), [])
        XCTAssertEqual(GigaAM.ranges(in: [1, 2]), [0..<2])
    }
}
