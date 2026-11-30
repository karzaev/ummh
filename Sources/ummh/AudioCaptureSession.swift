import Foundation

protocol CaptureHardware: AnyObject, Sendable {
    var level: Float { get }
    var hasConversionFailure: Bool { get }
    func start(deviceUID: String) throws
    func validateInput() throws
    func snapshot(from offset: Int) -> [Float]
    func requestStop()
    func stop() -> [Float]
}

// FluidVoice-style attempt isolation and serialized retirement around the existing AUHAL input.
@MainActor
final class AudioCapture {
    private let input: any CaptureHardware
    private let hardware = AudioHardwareQueue(queue: DispatchQueue(label: "xyz.karzaev.ummh.hardware", qos: .userInitiated))
    private let sleep: @Sendable (Duration) async throws -> Void
    private var generation = 0
    private var active = false
    private var selectedUID = ""
    private var remainingAttempts = 0
    private var recoveries = 0
    private var prefix: [Float] = []
    private var failed = false
    private var recovery: Task<Void, Error>?
    private var stopping: Task<[Float], Never>?

    init(input: any CaptureHardware = AUHALCapture(),
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.input = input
        self.sleep = sleep
    }
    var level: Float { input.level }
    var hasConversionFailure: Bool { failed || input.hasConversionFailure }
    func snapshot(from offset: Int) -> [Float] {
        if offset < prefix.count { return Array(prefix.dropFirst(max(0, offset))) + input.snapshot(from: 0) }
        return input.snapshot(from: offset - prefix.count)
    }
    func start(deviceUID: String) async throws {
        guard !active, stopping == nil else { throw CaptureError.unavailable }
        generation += 1
        active = true
        selectedUID = deviceUID
        remainingAttempts = 2
        recoveries = 0
        prefix = []
        failed = false
        try await startAttempt(generation)
    }
    private func requireCurrent(_ token: Int) throws {
        try Task.checkCancellation()
        guard active, token == generation else { throw CancellationError() }
    }
    private func startAttempt(_ token: Int) async throws {
        while remainingAttempts > 0 {
            try requireCurrent(token)
            remainingAttempts -= 1
            do {
                let uid = selectedUID
                let input = self.input
                try await hardware.run(recover: { _ = input.stop(); return !input.hasConversionFailure }) {
                    try input.start(deviceUID: uid)
                }
                try requireCurrent(token)
                return
            } catch {
                try requireCurrent(token)
                guard remainingAttempts > 0 else { throw error }
                prefix += try await retireInput()
                try await sleep(.milliseconds(100))
            }
        }
        throw CaptureError.unavailable
    }
    func waitUntilCapturing() async throws {
        let token = generation
        do { try await waitForPCM(token) }
        catch {
            try requireCurrent(token)
            guard remainingAttempts > 0 else { throw error }
            prefix += try await retireInput()
            try await startAttempt(token)
            try await waitForPCM(token)
        }
    }
    private func waitForPCM(_ token: Int) async throws {
        for _ in 0..<100 {
            try requireCurrent(token)
            let input = self.input
            try await hardware.run(timeout: 2, recover: { _ = input.stop(); return !input.hasConversionFailure }) {
                try input.validateInput()
            }
            try requireCurrent(token)
            if input.hasConversionFailure { throw CaptureError.conversion }
            if !input.snapshot(from: 0).isEmpty { return }
            try await sleep(.milliseconds(20))
        }
        throw CaptureError.unavailable
    }
    func validateInput(recover: Bool) async throws {
        if let recovery { try await recovery.value; return }
        let input = self.input
        do {
            try await hardware.run(timeout: 2, recover: { _ = input.stop(); return !input.hasConversionFailure }) {
                try input.validateInput()
            }
        } catch {
            guard recover, active, recoveries < 1, !hasConversionFailure else { throw error }
            if let recovery { try await recovery.value; return }
            recoveries += 1
            let token = generation
            let task = Task {
                self.prefix += try await self.retireInput()
                try self.requireCurrent(token)
                self.remainingAttempts = 2
                try await self.startAttempt(token)
                try await self.waitUntilCapturing()
            }
            recovery = task
            defer { recovery = nil }
            try await task.value
        }
    }
    func requestStop() {
        active = false
        generation += 1
        input.requestStop()
        recovery?.cancel()
    }
    private func retireInput() async throws -> [Float] {
        let input = self.input
        return try await hardware.run(cancellable: false, timeout: 2,
                                      recover: { _ = input.stop(); return !input.hasConversionFailure }) {
            input.stop()
        }
    }
    @discardableResult
    func stop() async -> [Float] {
        if let stopping { return await stopping.value }
        requestStop()
        let recovery = self.recovery
        let task = Task { () -> [Float] in
            _ = await recovery?.result
            guard await hardware.waitUntilAvailable(timeout: 2) else { failed = true; return prefix }
            do { prefix += try await retireInput() }
            catch { failed = true }
            return prefix
        }
        stopping = task
        let result = await task.value
        stopping = nil
        return result
    }
}
