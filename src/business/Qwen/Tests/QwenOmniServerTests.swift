import Foundation
import SpeechFoundation
import Testing
@testable import SpeechInput

@Suite(.timeLimit(.minutes(1))) struct QwenOmniServerTests {
    @Test func backgroundReviewYieldsToRecordingAndReusesTheIdleServer() async throws {
        try await withServer { server, model in
            let warm = try await request(server, model: model)
            let id = UUID()
            await server.setRecordingActive(true, sessionID: id)
            await #expect(throws: CorrectionError.busy) {
                try await server.respondWhenIdle(to: Data("{}".utf8), model: model, timeout: .seconds(5))
            }

            await server.setRecordingActive(false, sessionID: id)
            let data = try await server.respondWhenIdle(to: Data("{}".utf8), model: model, timeout: .seconds(5))
            #expect(try JSONDecoder().decode(Reply.self, from: data).pid == warm.pid)
        }
    }

    @Test func theOwnedProcessUsesVoxloomsIdlePolicy() async throws {
        try await withServer { server, model in
            let reply = try await request(server, model: model)
            #expect(reply.sleepIdleSeconds == 35)
        }
    }

    @Test func aCompletedRequestStartsAnIdleInterval() async throws {
        let clock = IdleClock()
        try await withServer(sleepUntilIdle: clock.sleep) { server, model in
            _ = try await request(server, model: model)
            var intervals = clock.intervals.makeAsyncIterator()
            let wait = try #require(await intervals.next())
            #expect(wait.duration == .seconds(30))
        }
    }

    @Test func aNewRecordingCancelsTheOldIdleIntervalAndReusesTheProcess() async throws {
        let clock = IdleClock()
        try await withServer(sleepUntilIdle: clock.sleep) { server, model in
            let original = try await request(server, model: model)
            var intervals = clock.intervals.makeAsyncIterator()
            let pending = try #require(await intervals.next())
            let reviewer = QwenOmniAudioReviewer(configuration: .init(
                executable: URL(fileURLWithPath: "/usr/bin/false"), model: model.weights, projector: model.projector),
                server: server)
            let sessionID = UUID()

            await reviewer.setRecordingActive(true, sessionID: sessionID)
            pending.deadline.finish()
            var outcome = pending.outcome.makeAsyncIterator()
            try #require(await outcome.next() == true)
            #expect(try await request(server, model: model).pid == original.pid)

            await reviewer.setRecordingActive(false, sessionID: sessionID)
            let restarted = try #require(await intervals.next())
            #expect(restarted.duration == .seconds(30))
            restarted.deadline.finish()
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while FileManager.default.fileExists(atPath: original.socket) {
                try #require(ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(try await request(server, model: model).pid != original.pid)
        }
    }

    private struct Reply: Decodable {
        let pid: Int32
        let socket: String
        let sleepIdleSeconds: Int
    }

    private func request(_ server: QwenOmniServer, model: QwenOmniServer.Model) async throws -> Reply {
        let response = try await server.respond(to: Data("{}".utf8), model: model, timeout: .seconds(5))
        return try JSONDecoder().decode(Reply.self, from: response)
    }

    private func withServer(
        sleepUntilIdle: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        _ test: (QwenOmniServer, QwenOmniServer.Model) async throws -> Void
    ) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let executable = folder.appending(path: "engine")
        try Self.fixture.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let model = QwenOmniServer.Model(weights: folder.appending(path: "model.gguf"),
                                       projector: folder.appending(path: "audio.gguf"), useGPU: true)
        let server = QwenOmniServer(executable: executable, sleepUntilIdle: sleepUntilIdle)
        do {
            try await test(server, model)
        } catch {
            await server.shutdown()
            throw error
        }
        await server.shutdown()
    }

    private static let fixture = #"""
        #!/usr/bin/ruby
        require 'socket'
        require 'json'
        address = ARGV.fetch(ARGV.index('--host') + 1)
        socket = UNIXServer.new(address)
        idle = ARGV.include?('--sleep-idle-seconds') ? ARGV.fetch(ARGV.index('--sleep-idle-seconds') + 1).to_i : -1
        body = JSON.generate(pid: Process.pid, socket: address, sleepIdleSeconds: idle)
        loop do
          peer = socket.accept
          headers = []
          while (line = peer.gets) && line != "\r\n"
            headers << line
          end
          length = headers.find { |line| line.downcase.start_with?('content-length:') }
          peer.read(length.split(':', 2).last.to_i) if length
          peer.write("HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
          peer.close
        end
        """#
}

private struct IdleClock: Sendable {
    struct Wait: Sendable {
        let duration: Duration
        let deadline: AsyncStream<Void>.Continuation
        let outcome: AsyncStream<Bool>
    }

    let intervals: AsyncStream<Wait>
    private let scheduled: AsyncStream<Wait>.Continuation

    init() {
        (intervals, scheduled) = AsyncStream.makeStream()
    }

    func sleep(_ duration: Duration) async throws {
        let (untilDeadline, deadline) = AsyncStream<Void>.makeStream()
        let (outcome, completed) = AsyncStream<Bool>.makeStream()
        scheduled.yield(Wait(duration: duration, deadline: deadline, outcome: outcome))
        for await _ in untilDeadline {}
        completed.yield(Task.isCancelled)
        completed.finish()
        try Task.checkCancellation()
    }
}
