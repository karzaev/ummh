import AppKit
import Combine

struct HoldShortcut: Codable, Equatable {
    var keyCode: UInt16 = 54 // Right Command.
    var modifiers: UInt64 = CGEventFlags.maskCommand.rawValue
    var modifierOnly: Bool = true
    var label: String = "Right Command"

    static let modifierKeys: [UInt16: (name: String, symbol: String)] = [
        54: ("Right Command", "Right ⌘"), 55: ("Left Command", "Left ⌘"),
        56: ("Left Shift", "Left ⇧"), 60: ("Right Shift", "Right ⇧"),
        58: ("Left Option", "Left ⌥"), 61: ("Right Option", "Right ⌥"),
        59: ("Left Control", "Left ⌃"), 62: ("Right Control", "Right ⌃"),
        63: ("Fn", "fn"),
    ]

    var displayLabel: String {
        modifierOnly ? Self.modifierKeys[keyCode]?.symbol ?? label : label
    }

    static let supportedFlags: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn]
    func matches(_ flags: CGEventFlags) -> Bool {
        flags.intersection(Self.supportedFlags).rawValue == modifiers
    }
}

enum SpeechModel: String, CaseIterable {
    case parakeet
    case gigaAM = "gigaam"

    var title: String {
        switch self {
        case .parakeet: return "Parakeet TDT v3"
        case .gigaAM: return "GigaAM Multilingual v2"
        }
    }

    var supportsLiveText: Bool { self == .parakeet }
}

@MainActor
final class Settings: ObservableObject {
    private let defaults: UserDefaults
    @Published var model: SpeechModel { didSet { defaults.set(model.rawValue, forKey: "speechModel") } }
    @Published var decoderHints: Bool { didSet { defaults.set(decoderHints, forKey: "decoderHints") } }
    @Published var showLiveText: Bool { didSet { defaults.set(showLiveText, forKey: "showLiveText") } }
    @Published var language: String { didSet { defaults.set(language, forKey: "language") } }
    @Published var microphoneUID: String { didSet { defaults.set(microphoneUID, forKey: "microphoneUID") } }
    @Published var autoPaste: Bool { didSet { defaults.set(autoPaste, forKey: "autoPaste") } }
    @Published var shortcut: HoldShortcut {
        didSet { defaults.set(try? JSONEncoder().encode(shortcut), forKey: "holdShortcut") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        model = defaults.string(forKey: "speechModel").flatMap(SpeechModel.init(rawValue:)) ?? .parakeet
        decoderHints = defaults.bool(forKey: "decoderHints")
        showLiveText = defaults.bool(forKey: "showLiveText")
        language = defaults.string(forKey: "language") ?? "ru"
        microphoneUID = defaults.string(forKey: "microphoneUID") ?? ""
        autoPaste = defaults.bool(forKey: "autoPaste")
        shortcut = defaults.data(forKey: "holdShortcut").flatMap { try? JSONDecoder().decode(HoldShortcut.self, from: $0) } ?? HoldShortcut()
    }
}

enum SessionPhase: Equatable {
    case loading, needsModel, modelFailed, ready, starting, recording, finishing, cancelling, copied, failed
    var busy: Bool { [.starting, .recording, .finishing, .cancelling].contains(self) }
}
