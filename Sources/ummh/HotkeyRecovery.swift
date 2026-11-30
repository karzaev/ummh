import Foundation

// Bounded event-tap recreation follows FluidVoice e40db323; see NOTICE.md.
@MainActor
final class HotkeyRecovery {
    private let permitted: () -> Bool
    private let enable: () -> Bool
    private let recreate: () -> Bool
    private let availability: (Bool) -> Void
    private let sleep: (Duration) async throws -> Void
    private var task: Task<Void, Never>?
    private var generation = 0

    init(permitted: @escaping () -> Bool, enable: @escaping () -> Bool,
         recreate: @escaping () -> Bool, availability: @escaping (Bool) -> Void,
         sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.permitted = permitted
        self.enable = enable
        self.recreate = recreate
        self.availability = availability
        self.sleep = sleep
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
    }

    func recover() {
        cancel()
        guard permitted() else { availability(false); return }
        if enable() { availability(true); return }
        availability(false)
        let id = generation
        task = Task { [weak self] in
            guard let self else { return }
            defer { if generation == id { task = nil } }
            for delay in [100, 300, 900] {
                do { try await sleep(.milliseconds(delay)) } catch { return }
                guard !Task.isCancelled, generation == id, permitted() else { return }
                if recreate() { availability(true); return }
            }
        }
    }
}
