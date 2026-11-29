import CryptoKit
import Foundation
import SpeechFoundation
import SpeechInput

struct ContextRun {
    struct Manifest: Decodable {
        struct Clip: Decodable {
            let id: String
            let audio: String
            let audioSHA256: String
            let group: AccuracyGroup
            let split: String
            let reference: String
            let context: String
        }

        let clips: [Clip]

        func validated() throws -> Self {
            guard !clips.isEmpty, Set(clips.map(\.id)).count == clips.count,
                  clips.allSatisfy({ !$0.context.isEmpty && !$0.audioSHA256.isEmpty &&
                      ASRAccuracy.score(reference: $0.reference, hypothesis: "", group: $0.group).referenceUnits > 0 })
            else { throw EvaluationError.invalidManifest }
            return self
        }
    }

    struct Observation: Encodable {
        let id: String
        let group: AccuracyGroup
        let split: String
        let inputSHA256: String
        let asrScore: AccuracyScore
        let finalScore: AccuracyScore
        let asrSeconds: Double
        let reviewSeconds: Double?
        let audioSeconds: Double
        let empty: Bool
        let failure: String?
    }

    struct Report: Encodable {
        let formatVersion = 1
        let mode: String
        let usesVAD: Bool
        let warmupSeconds: Double
        let observations: [Observation]
    }

    let resources: URL
    let review: Bool

    func evaluate(manifestAt input: URL, output: URL) async throws -> Int {
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: input)).validated()
        let weights = ProcessInfo.processInfo.environment["VOXLOOM_EVAL_MODELS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? resources
        let vadExecutable = resources.appending(path: "vad-speech-segments")
        let usesVAD = FileManager.default.isExecutableFile(atPath: vadExecutable.path)
        let recognizer = QwenASRRecognizer(configuration: .init(
            executable: resources.appending(path: "qwen-asr-runtime/qwen-asr"),
            model: weights.appending(path: "Qwen3-ASR-1.7B-4bit"),
            voiceActivity: usesVAD ? .init(executable: vadExecutable,
                model: weights.appending(path: "ggml-silero-v5.1.2.bin"),
                workerExecutable: resources.appending(path: "voxloom-vad")) : nil
        ))
        let serverExecutable = resources.appending(path: "llama-server")
        let server = review && FileManager.default.isExecutableFile(atPath: serverExecutable.path)
            ? QwenOmniServer(executable: serverExecutable) : nil
        let reviewer = review ? QwenOmniAudioReviewer(configuration: .init(
            executable: resources.appending(path: "llama-mtmd-cli"),
            model: weights.appending(path: "Qwen3-Omni-30B-A3B-Instruct-Q4_K_M.gguf"),
            projector: weights.appending(path: "mmproj-Qwen3-Omni-30B-A3B-Instruct-Q8_0.gguf")
        ), server: server) : nil
        var rows: [Observation] = []
        do {
            let warmupStart = ContinuousClock.now
            let warmupRow = try await observe(manifest.clips[0], recognizer: recognizer, reviewer: reviewer)
            if let failure = warmupRow.failure { throw EvaluationError.contextWarmupFailed(failure) }
            let warmup = elapsedSeconds(since: warmupStart)
            for clip in manifest.clips {
                let row = try await observe(clip, recognizer: recognizer, reviewer: reviewer)
                rows.append(row)
                if let failure = row.failure {
                    FileHandle.standardError.write(Data("Fixture \(clip.id) failed at \(failure)\n".utf8))
                }
                if rows.count.isMultiple(of: 50) || rows.count == manifest.clips.count {
                    print("Context evaluation \(rows.count)/\(manifest.clips.count)")
                }
            }
            try saveReport(Report(mode: review ? "context-review" : "context-asr", usesVAD: usesVAD,
                                  warmupSeconds: warmup, observations: rows), at: output)
        } catch {
            await recognizer.shutdown()
            await server?.shutdown()
            throw error
        }
        await recognizer.shutdown()
        await server?.shutdown()
        return rows.filter { $0.failure != nil }.count
    }

    private func observe(_ clip: Manifest.Clip, recognizer: QwenASRRecognizer,
                         reviewer: QwenOmniAudioReviewer?) async throws -> Observation {
        let audio = try WAVCodec.decode(Data(contentsOf: URL(fileURLWithPath: clip.audio)))
        let start = ContinuousClock.now
        let asr: String
        var failure: String?
        do {
            asr = try await recognizer.transcribe(audio, options: .init()).text
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            asr = ""
            failure = "asr: \(failureName(error))"
        }
        let asrSeconds = elapsedSeconds(since: start)
        let empty = asr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var final = asr
        var reviewSeconds: Double?
        if let reviewer, !empty {
            let context = WindowContextWords.recent(in: clip.context)
            let reviewStart = ContinuousClock.now
            do {
                final = try await reviewer.review(.init(audio: audio, transcript: asr, applicationContext: context))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = "review: \(failureName(error))"
            }
            reviewSeconds = elapsedSeconds(since: reviewStart)
        }
        let identity = [clip.audioSHA256, clip.reference, clip.context].joined(separator: "\u{0}")
        let reference = QwenASRTextFormat.normalized(clip.reference)
        return Observation(id: clip.id, group: clip.group, split: clip.split,
            inputSHA256: SHA256.hash(data: Data(identity.utf8)).description,
            asrScore: ASRAccuracy.score(reference: reference, hypothesis: asr, group: clip.group),
            finalScore: ASRAccuracy.score(reference: reference, hypothesis: QwenASRTextFormat.normalized(final), group: clip.group),
            asrSeconds: asrSeconds, reviewSeconds: reviewSeconds,
            audioSeconds: Double(audio.samples.count) / Double(AudioClip.sampleRate), empty: empty, failure: failure)
    }
}
