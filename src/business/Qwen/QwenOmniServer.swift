import Foundation
import SpeechFoundation

/// Owns one local review process and releases it after idle dictation.
public actor QwenOmniServer {
    @usableFromInline static let defaultIdleTimeout: Duration = .seconds(30)

    struct Model: Equatable, Sendable {
        let weights: URL
        let projector: URL
        let useGPU: Bool
    }

    private struct Running {
        let model: Model
        let directory: URL
        let process: Process
        let lifetime: FileHandle
        var socket: String { directory.appending(path: "review.sock").path }
    }

    private let executable: URL
    private let idleTimeout: Duration
    private let sleepUntilIdle: @Sendable (Duration) async throws -> Void
    private var running: Running?
    private var preparation: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var unloading: Task<Void, Never>?
    private var busy = false
    private var activeRecordings: Set<UUID> = []
    private var background: (id: UUID, task: Task<Data, any Error>)?

    public init(executable: URL, idleTimeout: Duration = QwenOmniServer.defaultIdleTimeout) {
        self.init(executable: executable, idleTimeout: idleTimeout, sleepUntilIdle: { try await Task.sleep(for: $0) })
    }

    init(executable: URL, idleTimeout: Duration = QwenOmniServer.defaultIdleTimeout,
         sleepUntilIdle: @escaping @Sendable (Duration) async throws -> Void) {
        self.executable = executable
        self.idleTimeout = idleTimeout
        self.sleepUntilIdle = sleepUntilIdle
    }

    deinit {
        preparation?.cancel()
        idle?.cancel()
        background?.task.cancel()
        try? running?.lifetime.close()
    }

    func prepare(_ request: Data, model: Model) async {
        await stopBackground()
        guard !Task.isCancelled, !busy, preparation == nil else { return }
        let task = Task { [weak self] in
            _ = try? await self?.exchange(request, model: model, timeout: .seconds(15))
        }
        preparation = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        preparation = nil
    }

    func respond(to request: Data, model: Model, timeout: Duration) async throws -> Data {
        await stopBackground()
        await preparation?.value
        return try await exchange(request, model: model, timeout: timeout)
    }

    func respondWhenIdle(to request: Data, model: Model, timeout: Duration) async throws -> Data {
        try Task.checkCancellation()
        guard activeRecordings.isEmpty, preparation == nil, background == nil, !busy else { throw CorrectionError.busy }
        let id = UUID()
        let task = Task(priority: .background) {
            try await exchange(request, model: model, timeout: timeout)
        }
        background = (id, task)
        defer { if background?.id == id { background = nil } }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func setRecordingActive(_ active: Bool, sessionID: UUID) async {
        if active {
            activeRecordings.insert(sessionID)
            cancelIdleRelease()
            await stopBackground()
        } else if activeRecordings.remove(sessionID) != nil {
            scheduleIdleRelease()
        }
    }

    public func shutdown() async {
        await stopBackground()
        cancelIdleRelease()
        preparation?.cancel()
        await preparation?.value
        cancelIdleRelease()
        await unload()
    }

    private func stopBackground() async {
        guard let background else { return }
        background.task.cancel()
        _ = await background.task.result
        if self.background?.id == background.id { self.background = nil }
    }

    private func exchange(_ request: Data, model: Model, timeout: Duration) async throws -> Data {
        try Task.checkCancellation()
        guard !busy else { throw CorrectionError.busy }
        busy = true
        cancelIdleRelease()
        defer {
            busy = false
            scheduleIdleRelease()
        }
        do {
            let server = try await readyServer(for: model)
            return try await send(request, to: server, timeout: timeout)
        } catch {
            await unload()
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private func readyServer(for model: Model) async throws -> Running {
        if let running, running.model == model, running.process.isRunning { return running }
        await unload()
        let server = try launch(model)
        running = server
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while server.process.isRunning, ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: server.socket),
               try await curl(server, path: "/health", timeout: .seconds(1)) == 0 {
                return server
            }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw server.process.isRunning ? CorrectionError.timedOut : CorrectionError.engineUnavailable
    }

    private func launch(_ model: Model) throws -> Running {
        let files = FileManager.default
        guard files.isExecutableFile(atPath: executable.path) else { throw CorrectionError.engineUnavailable }
        // The path must fit Darwin's short sockaddr_un, even with a long user temp path.
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appending(path: "voxloom-omni-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let socket = directory.appending(path: "review.sock").path
        var arguments = [executable.path, "--model", model.weights.path, "--mmproj", model.projector.path,
                         "--host", socket, "--ctx-size", "16384", "--parallel", "1", "--threads", "4",
                         "--gpu-layers", model.useGPU ? "99" : "0", "--jinja", "--no-warmup",
                         "--no-webui", "--no-slots", "--cache-ram", "0", "--log-disable",
                         "--sleep-idle-seconds", "35"]
        if model.useGPU {
            arguments += ["--flash-attn", "on", "--cache-type-k", "q8_0", "--cache-type-v", "q8_0"]
        } else {
            arguments.append("--no-mmproj-offload")
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.supervise, "voxloom-omni"] + arguments
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            try? files.removeItem(at: directory)
            throw CorrectionError.engineUnavailable
        }
        try? pipe.fileHandleForReading.close()
        return Running(model: model, directory: directory, process: process, lifetime: pipe.fileHandleForWriting)
    }

    private func send(_ data: Data, to server: Running, timeout: Duration) async throws -> Data {
        let directory = server.directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let input = directory.appending(path: "request.json")
        let output = directory.appending(path: "response.json")
        try data.write(to: input)
        try Data().write(to: output)
        let status = try await curl(server, path: "/v1/chat/completions", timeout: timeout,
                                    input: input, output: output)
        guard status == 0 else { throw CorrectionError.engineFailed(status) }
        let handle = try FileHandle(forReadingFrom: output)
        defer { try? handle.close() }
        let response = try handle.read(upToCount: 65_537) ?? Data()
        guard response.count <= 65_536 else { throw CorrectionError.invalidResult }
        return response
    }

    private func curl(_ server: Running, path: String, timeout: Duration,
                      input: URL? = nil, output: URL? = nil) async throws -> Int32 {
        var arguments = ["-qfsS", "--noproxy", "*", "--unix-socket", server.socket,
                         "--max-filesize", "65536", "http://localhost" + path]
        if let input { arguments += ["-H", "Content-Type: application/json", "--data-binary", "@" + input.path] }
        return try await DeadlineCommandRunner(base: SystemCommandRunner(output: output), timeout: timeout)
            .run(executable: URL(fileURLWithPath: "/usr/bin/curl"), arguments: arguments)
    }

    private func cancelIdleRelease() {
        idle?.cancel()
        idle = nil
    }

    private func scheduleIdleRelease() {
        guard running != nil, !busy, activeRecordings.isEmpty else { return }
        cancelIdleRelease()
        let timeout = idleTimeout
        let sleep = sleepUntilIdle
        idle = Task { [weak self] in
            do { try await sleep(timeout) } catch { return }
            await self?.releaseIfIdle()
        }
    }

    private func releaseIfIdle() async {
        guard !Task.isCancelled, !busy, activeRecordings.isEmpty else { return }
        idle = nil
        await unload()
    }

    private func unload() async {
        if let unloading {
            await unloading.value
            return
        }
        guard let server = running else { return }
        running = nil
        let task = Task {
            try? server.lifetime.close()
            // Closing the pipe tells the supervisor to terminate and reap llama-server.
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while server.process.isRunning, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(40))
            }
            if server.process.isRunning { server.process.terminate() }
            try? FileManager.default.removeItem(at: server.directory)
        }
        unloading = task
        await task.value
        unloading = nil
    }

    // The parent owns the only writer. If the app exits, EOF stops its server.
    private static let supervise = """
    "$@" </dev/null &
    child=$!
    exec 3<&0
    (
      IFS= read -r ignored <&3 || true
      kill "$child" 2>/dev/null || true
    ) &
    watcher=$!
    trap 'kill "$child" 2>/dev/null || true' HUP INT TERM
    wait "$child" 2>/dev/null
    kill "$watcher" 2>/dev/null || true
    wait "$watcher" 2>/dev/null
    """
}
