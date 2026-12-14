import CryptoKit
import FluidAudio
import Foundation
import TranscribeCpp

struct GigaAM {
    static let fileName = "gigaam-multilingual-v2-e2e-rnnt-Q4_K_M.gguf"
    private static let byteCount = 465_101_952
    private static let sha256 = "787de12c943d14c947376447260da75272e92a1ff3eb981203b3985fb82379b6"
    private static let source = URL(string: "https://huggingface.co/handy-computer/gigaam-multilingual-v2-e2e-rnnt-gguf/resolve/900498822f139362454a97a487a9e9778ca57b01/\(fileName)")!
    static var modelURL: URL {
        URL.applicationSupportDirectory.appending(path: "ummh/Models").appending(path: fileName)
    }

    private let model: Model

    static func prepare(download: Bool) async throws -> Self {
        let url = modelURL
        let files = FileManager.default
        if !files.fileExists(atPath: url.path) || (try? isValid(url)) != true {
            guard download else {
                if files.fileExists(atPath: url.path) { throw AssetError.invalid }
                throw SpeechError.missingModel
            }
            let (temporary, response) = try await URLSession.shared.download(from: source)
            guard (response as? HTTPURLResponse)?.statusCode == 200, try isValid(temporary) else {
                throw AssetError.invalid
            }
            try Task.checkCancellation()
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if files.fileExists(atPath: url.path) {
                _ = try files.replaceItemAt(url, withItemAt: temporary)
            } else {
                try files.moveItem(at: temporary, to: url)
            }
        }
        try Task.checkCancellation()
        return try Self(model: Model(path: url.path))
    }

    private static func isValid(_ url: URL) throws -> Bool {
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == byteCount else { return false }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try file.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == sha256
    }

    func transcribe(_ audio: [Float], language: String) async throws -> String {
        let session = try model.session()
        let options = RunOptions(itn: .off, language: language == "auto" ? nil : language)
        var parts: [String] = []
        for range in Self.ranges(in: audio) {
            try Task.checkCancellation()
            let result = try await session.run(Array(audio[range]), options: options)
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { parts.append(text) }
        }
        return parts.joined(separator: " ")
    }

    // Restart the decoder near pauses for long dictation. The tested GGUF dropped
    // whole spoken spans when one decoder consumed a growing multi-minute input.
    static func ranges(in audio: [Float]) -> [Range<Int>] {
        let maximum = 25 * 16_000
        let search = 3 * 16_000
        let halfBand = 800
        var parts: [Range<Int>] = []
        var start = 0
        while start < audio.count {
            let maximumEnd = min(start + maximum, audio.count)
            var end = maximumEnd
            if end < audio.count {
                var lowest = Float.infinity
                for candidate in stride(from: end - search, through: min(end, audio.count - 16_000), by: halfBand) {
                    let energy = audio[(candidate - halfBand)..<(candidate + halfBand)].reduce(Float.zero) { $0 + $1 * $1 }
                    if energy <= lowest {
                        lowest = energy
                        end = candidate
                    }
                }
            }
            parts.append(start..<end)
            start = end
        }
        return parts
    }

    private enum AssetError: LocalizedError {
        case invalid
        var errorDescription: String? { "The GigaAM model file is incomplete or damaged. Download it again." }
    }
}
