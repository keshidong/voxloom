import Foundation
@testable import SpeechInput
import Testing

@MainActor struct DictationVocabularyLearningTests {
    @Test func foregroundDictationDefersAnalysisAndLaterUsesTheLearnedTerm() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let model = LearningModelProbe()
        let word = DictationVocabularyCandidate(heard: "负荷", preferred: "复核")
        let learning = DictationVocabularyLearning(memory: DictationVocabularyMemory(file: file))
        learning.configure(enabled: true, extract: { await model.extract($0, result: [word]) })
        learning.setForegroundActive(true)
        learning.enqueue(.init(inserted: "音频负荷用了六秒。", edited: "音频复核用了六秒。"), source: .targetField)

        #expect(learning.status.queued == 1)
        #expect(learning.status.phase == .paused)
        #expect(learning.recognitionContext(manual: "Voxloom", byteLimit: 32) == "Voxloom")
        #expect(await model.calls == 0)

        learning.setForegroundActive(false)
        await learning.waitForCurrentAnalysis()

        #expect(await model.calls == 1)
        #expect(learning.status.queued == 0)
        #expect(learning.entries.map(\.candidate) == [word])
        #expect(learning.recognitionContext(manual: "Voxloom", byteLimit: 32) == "Voxloom\n复核")
    }

    @Test func newRecordingPreemptsModelWorkAndRetriesTheSameSampleOnce() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let (began, beganContinuation) = AsyncStream<Void>.makeStream()
        let (blocker, _) = AsyncStream<Void>.makeStream()
        let model = LearningModelProbe()
        let result = [DictationVocabularyCandidate(heard: "负荷", preferred: "复核")]
        let learning = DictationVocabularyLearning(memory: DictationVocabularyMemory(file: file))
        learning.configure(enabled: true, extract: { edit in
            let words = await model.extract(edit, result: result)
            if await model.calls == 1 {
                beganContinuation.yield()
                for await _ in blocker {}
                try Task.checkCancellation()
            }
            return words
        })
        learning.enqueue(.init(inserted: "音频负荷用了六秒。", edited: "音频复核用了六秒。"), source: .draft)
        var started = began.makeAsyncIterator()
        _ = await started.next()

        learning.setForegroundActive(true)
        await learning.waitForCurrentAnalysis()
        #expect(learning.entries.isEmpty)
        #expect(learning.status.queued == 1)
        #expect(learning.activities.contains { $0.event == .paused })

        learning.setForegroundActive(false)
        await learning.waitForCurrentAnalysis()
        #expect(await model.calls == 2)
        #expect(learning.entries.first?.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func removingATermDropsItsOldCandidatesButAllowsNewCorrections() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let review = DictationVocabularyCandidate(heard: "负荷", preferred: "复核")
        let validation = DictationVocabularyCandidate(heard: "验正", preferred: "验证")
        let edit = DictationVocabularyEdit(inserted: "请负荷后验正。", edited: "请复核后验证。")
        try await memory.learn(from: edit) { _ in [review] }

        let (started, notifyStarted) = AsyncStream<Void>.makeStream()
        let (blocked, unblock) = AsyncStream<Void>.makeStream()
        let model = LearningModelProbe()
        let learning = DictationVocabularyLearning(memory: memory)
        learning.configure(enabled: true, extract: { edit in
            let proposed = await model.extract(edit, result: [review, validation])
            if await model.calls == 1 {
                notifyStarted.yield()
                for await _ in blocked {}
            }
            return proposed
        })
        learning.enqueue(edit, source: .targetField)
        learning.enqueue(edit, source: .targetField)
        var start = started.makeAsyncIterator()
        _ = await start.next()

        try await learning.removeLearnedTerm(review.preferred)
        unblock.finish()
        await learning.waitForCurrentAnalysis()
        await learning.waitForCurrentAnalysis()
        #expect(learning.entries.map(\.candidate) == [validation])
        #expect(learning.entries.first?.count == 2)

        learning.enqueue(edit, source: .targetField)
        await learning.waitForCurrentAnalysis()
        let counts = Dictionary(uniqueKeysWithValues: learning.entries.map { ($0.candidate.preferred, $0.count) })
        #expect(counts == [review.preferred: 1, validation.preferred: 3])
    }
}

private actor LearningModelProbe {
    private(set) var calls = 0

    func extract(_ edit: DictationVocabularyEdit, result: [DictationVocabularyCandidate]) -> [DictationVocabularyCandidate] {
        calls += 1
        return result
    }
}
