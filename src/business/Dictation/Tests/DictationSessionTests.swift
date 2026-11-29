import Foundation
import RxSwift
import SpeechFoundation
import Testing
@testable import SpeechInput

@MainActor struct DictationSessionTests {
    enum RecordingEnd: CaseIterable { case release, cancel, shutdown }

    @Test(arguments: RecordingEnd.allCases)
    func releasesAudioReviewActivityWhenRecordingEndsWithoutSpeech(end: RecordingEnd) async throws {
        let capture = DraftCapture()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let reviewer = DraftAudioReviewer(gate: gate.stream)
        let session = DictationSession(live: LiveSpeechSession(capture: capture), audioReviewer: reviewer)
        session.start(recognizer: DraftRecognizer())
        try await waitUntil { capture.sink != nil }

        switch end {
        case .release:
            session.stop()
            try await waitUntil { session.state.live.phase == .idle }
        case .cancel:
            session.cancel()
            try await waitUntil { session.state.live.phase == .idle }
        case .shutdown:
            break
        }

        await session.shutdown()
        #expect(await reviewer.recordingActivity == [true, false])
        #expect(await reviewer.requests.isEmpty)
    }

    @Test func cancellingAudioReviewKeepsTheASRDraftAndIgnoresTheResult() async throws {
        let capture = DraftCapture()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let requests = AsyncStream<AudioReviewRequest>.makeStream()
        let deadline = Task {
            try await SuspendingClock().sleep(for: .seconds(3))
            requests.continuation.finish()
        }
        defer {
            deadline.cancel()
            requests.continuation.finish()
        }
        let reviewer = DraftAudioReviewer(gate: gate.stream, started: requests.continuation)
        let session = DictationSession(live: LiveSpeechSession(capture: capture), audioReviewer: reviewer)
        session.start(recognizer: DraftRecognizer())
        try await waitUntil { capture.sink != nil }
        capture.sink?([1000, -1000])
        try await waitUntil { session.state.live.samples.count == 2 }
        session.stopForAutomaticInsertion()
        try await waitUntil { session.state.correction == .working }
        var started = requests.stream.makeAsyncIterator()
        let request = await started.next()
        try #require(request?.transcript == "去公园。")

        session.cancelAutomaticInsertion()
        gate.continuation.finish()
        #expect(!session.state.isReadyForAutomaticInsertion)
        #expect(session.state.correction == .idle)
        session.confirm()
        await session.shutdown()
        #expect(session.state.confirmedText == "去公园。")
    }

    @Test func automaticInsertionWaitsForOmniToReviewTheMicrophoneTail() async throws {
        let capture = DraftCapture()
        capture.releaseTailDelay = .milliseconds(150)
        let clock = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        let gate = AsyncStream<Void>.makeStream()
        gate.continuation.finish()
        let reviewer = DraftAudioReviewer(gate: gate.stream)
        let live = LiveSpeechSession(capture: capture, scheduler: clock)
        let session = DictationSession(live: live, audioReviewer: reviewer)
        session.start(recognizer: DraftRecognizer())
        try await waitUntil { capture.sink != nil }
        let first: [Int16] = [1000, -1000]
        let last: [Int16] = [2000, -2000]
        capture.sink?(first)
        try await waitUntil { session.state.live.samples == first }

        session.stopForAutomaticInsertion()
        capture.sink?(last)
        try await waitUntil { session.state.live.samples == first + last }
        #expect(!session.state.isReadyForAutomaticInsertion)
        #expect(await reviewer.requests.isEmpty)

        clock.advanceTo(clock.clock.addingTimeInterval(0.15))
        try await waitUntil { session.state.isReadyForAutomaticInsertion }
        #expect(await reviewer.requests.map { $0.audio.samples } == [first + last])
        #expect(session.state.text == "去公园！")
        await session.shutdown()
    }

    @Test(arguments: [nil, .timedOut, .invalidResult] as [CorrectionError?])
    func finalAudioReviewUsesPreparedAudioAndKeepsKeyboardEdits(failure: CorrectionError?) async throws {
        let capture = DraftCapture()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let reviewer = DraftAudioReviewer(gate: gate.stream, failure: failure)
        let app = DictationApplication(name: "Terminal", bundleIdentifier: "com.apple.Terminal")
        let prepared = try AudioClip(samples: [2500, -2500])
        let live = LiveSpeechSession(capture: capture, prepareFinalAudio: { _ in prepared })
        let session = DictationSession(live: live, audioReviewer: reviewer, application: app)
        session.start(recognizer: DraftRecognizer(), options: .init(context: "公园"))
        try await waitUntil { capture.sink != nil }
        capture.sink?([1000, -1000])
        try await waitUntil { session.state.live.samples.count == 2 }
        session.stopForAutomaticInsertion()
        try await waitUntil { session.state.correction == .working }
        #expect(session.state.text == "去公园。")
        #expect(!session.state.isReadyForAutomaticInsertion)
        session.edit("请去公园。", basedOn: "去公园。")
        gate.continuation.finish()

        try await waitUntil { session.state.isReadyForAutomaticInsertion }
        #expect(await reviewer.requests == [.init(audio: prepared, transcript: "去公园。", vocabulary: "公园", application: app)])
        #expect(session.state.text == (failure == nil ? "请去公园！" : "请去公园。"))
        if failure == .timedOut {
            #expect(session.state.correction == .failed("Omni 音频复核超时，已保留初稿"))
        }
        if failure == .invalidResult {
            #expect(session.state.correction == .failed("Omni 返回的复核结果无效，已保留初稿"))
        }
        await session.shutdown()
    }

    @Test func releasingAfterAClickWithoutSpeechLeavesNothingToInsert() async throws {
        let capture = DraftCapture()
        let session = DictationSession(live: LiveSpeechSession(capture: capture),
            recognitionPromptByteLimit: 192)
        let recognizer = QwenASRRecognizer(configuration: .init(executable: URL(fileURLWithPath: "/missing"),
                                                                model: URL(fileURLWithPath: "/missing-model")))
        session.start(recognizer: recognizer, options: .init(context: "ASR"))
        try await waitUntil { capture.sink != nil }
        var samples = Array(repeating: Int16(7), count: AudioClip.sampleRate / 2)
        for index in 6960..<7040 { samples[index] = index.isMultiple(of: 2) ? 12_000 : -12_000 }
        capture.sink?(samples)
        try await waitUntil { session.state.live.samples.count == samples.count }
        #expect(session.state.live.hasVoice)
        session.stopForAutomaticInsertion()
        try await waitUntil { session.state.isReadyForAutomaticInsertion }
        session.confirm()
        #expect(session.state.text.isEmpty)
        #expect(session.state.confirmedText == nil)
        #expect(session.state.live.error == nil)
        await session.shutdown()
    }

    @Test func keyboardEditsScheduleCorrectionAndTheNextJobUsesTheLiveRebasedDraft() async throws {
        let clock = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        let finish = AsyncStream<Void>.makeStream()
        defer { finish.continuation.finish() }
        let corrector = CollaborativeCorrector(finish: finish.stream)
        let session = DictationSession(live: LiveSpeechSession(capture: DraftCapture()), correctionScheduler: clock)
        session.setCorrector(corrector, vocabulary: "地名")
        session.edit("甲公圆。", basedOn: "")
        clock.advanceTo(clock.clock.addingTimeInterval(0.79))
        #expect(session.state.correction == .idle)
        clock.advanceTo(clock.clock.addingTimeInterval(0.02))
        try await waitUntil { session.state.correction == .working }

        session.edit("甲公圆。甲公圆。", basedOn: session.state.text, replacedRange: NSRange(location: 0, length: 0))
        finish.continuation.finish()
        try await waitUntil { session.state.text == "甲公圆。甲公园。" }
        clock.advanceTo(clock.clock.addingTimeInterval(0.81))
        try await waitUntil {
            if case .candidate(let candidate) = session.state.correction { return candidate.original == "甲公圆。甲公园。" }
            return false
        }
        #expect(await corrector.requests == ["甲公圆。", "甲公圆。甲公园。"])
        await session.shutdown()
    }

    @Test(arguments: [false, true])
    func automaticInsertionWaitsForFinalCorrectionWithABoundedDeadline(timesOut: Bool) async throws {
        let scheduler = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        let capture = DraftCapture()
        let finish = AsyncStream<Void>.makeStream()
        defer { finish.continuation.finish() }
        let live = LiveSpeechSession(capture: capture, scheduler: scheduler)
        let session = DictationSession(live: live, correctionScheduler: scheduler)
        session.setCorrector(DelayedCorrection(finish: finish.stream), vocabulary: "")
        session.start(recognizer: DraftRecognizer())
        try await waitUntil { capture.sink != nil }
        capture.sink?([1000, -1000])
        try await waitUntil { session.state.live.samples.count == 2 }
        session.stopForAutomaticInsertion()
        try await waitUntil { session.state.live.phase == .idle }
        #expect(session.state.text == "去公园。")
        #expect(!session.state.isReadyForAutomaticInsertion)
        if timesOut {
            scheduler.advanceTo(scheduler.clock.addingTimeInterval(2.9))
            #expect(!session.state.isReadyForAutomaticInsertion)
            scheduler.advanceTo(scheduler.clock.addingTimeInterval(0.2))
            #expect(session.state.isReadyForAutomaticInsertion)
            #expect(session.state.text == "去公园。")
        } else {
            finish.continuation.finish()
        }
        try await waitUntil { session.state.isReadyForAutomaticInsertion }
        #expect(session.state.text == (timesOut ? "去公园。" : "去公园！"))
        await session.shutdown()
    }

    @Test func theASRByteLimitPreservesCompleteManualTermsAndCorrectionKeepsTheFullVocabulary() async throws {
        let capture = DraftCapture()
        let session = DictationSession(live: LiveSpeechSession(capture: capture), recognitionPromptByteLimit: 12)
        let recognizer = ContextRecordingRecognizer()
        let corrector = DraftCorrector()
        let vocabulary = "Core Audio 后续术语"
        session.setCorrector(corrector, vocabulary: vocabulary)
        session.start(recognizer: recognizer, options: .init(context: vocabulary))
        try await waitUntil { capture.sink != nil }
        capture.sink?([1000, -1000])
        try await waitUntil { session.state.live.samples.count == 2 }
        session.stopForAutomaticInsertion()
        try await waitUntil { session.state.isReadyForAutomaticInsertion }

        #expect(await recognizer.options.first?.context == "Core Audio")
        #expect(await corrector.requests == [.init(text: "去公园。", vocabulary: vocabulary)])
        await session.shutdown()
    }

    @Test func commaSeparatedVocabularyKeepsCompletePhrasesForRecognitionAndCorrection() async throws {
        let capture = DraftCapture()
        let recognizer = ContextRecordingRecognizer()
        let corrector = DraftCorrector()
        let session = DictationSession(live: LiveSpeechSession(capture: capture), recognitionPromptByteLimit: 24)
        session.setCorrector(corrector, vocabulary: "")
        session.start(recognizer: recognizer, options: .init(context: " Core Audio ， 飞书文档, Voice Input 、 "))
        try await waitUntil { capture.sink != nil }
        capture.sink?([1000, -1000])
        try await waitUntil { session.state.live.samples.count == 2 }
        session.stopForAutomaticInsertion()
        try await waitUntil { session.state.isReadyForAutomaticInsertion }

        #expect(await recognizer.options.first?.context == "Core Audio, 飞书文档")
        #expect(await corrector.requests == [.init(text: "去公园。", vocabulary: "Core Audio, 飞书文档, Voice Input")])
        await session.shutdown()
    }

    @Test func releasingFnLetsTheInFlightEditFinishBeforeTakingTheLatestSnapshot() async throws {
        let clock = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        let capture = DraftCapture()
        let finish = AsyncStream<Void>.makeStream()
        defer { finish.continuation.finish() }
        let corrector = CollaborativeCorrector(finish: finish.stream, firstResult: "去公园！")
        let live = LiveSpeechSession(capture: capture, scheduler: clock)
        let session = DictationSession(live: live, correctionScheduler: clock)
        session.setCorrector(corrector, vocabulary: "")
        session.start(recognizer: DraftRecognizer())
        try await waitUntil { capture.sink != nil }

        capture.sink?(Array(repeating: 1000, count: 16_000))
        try await waitUntil { session.state.live.samples.count == 16_000 }
        clock.advanceTo(clock.clock.addingTimeInterval(0.5))
        try await waitUntil { session.state.text == "去公园。" }
        clock.advanceTo(clock.clock.addingTimeInterval(0.81))
        try await waitUntil { session.state.correction == .working }
        try await corrector.waitForFirstRequest()

        capture.sink?([1000])
        try await waitUntil { session.state.live.samples.count == 16_001 }
        session.stopForAutomaticInsertion()
        try await waitUntil { session.state.live.phase == .idle }
        finish.continuation.finish()
        try await waitUntil { session.state.isReadyForAutomaticInsertion }
        #expect(session.state.text == "去公园！顺便买书。")
        #expect(await corrector.requests == ["去公园。", "去公园！顺便买书。"])
        await session.shutdown()
    }

    @Test func continuedRecordingShowsThePreviousDraftAndCorrectsOnlyNewSpeech() async throws {
        let scheduler = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        let capture = DraftCapture()
        let live = LiveSpeechSession(capture: capture, scheduler: scheduler)
        let session = DictationSession(live: live, existingText: "这段已经改好。", correctionScheduler: scheduler)
        #expect(session.state.text == "这段已经改好。")
        let corrector = DraftCorrector()
        session.setCorrector(corrector, vocabulary: "公园")
        session.start(recognizer: DraftRecognizer())
        try await waitUntil { capture.sink != nil }
        #expect(session.state.text == "这段已经改好。")
        capture.sink?([1000, -1000])
        try await waitUntil { session.state.live.samples.count == 2 }
        session.stop()
        try await waitUntil { session.state.live.phase == .idle }
        #expect(session.state.text == "这段已经改好。\n去公园。")
        scheduler.advanceTo(scheduler.clock.addingTimeInterval(0.81))
        try await waitUntil {
            if case .candidate = session.state.correction { return true }
            return false
        }
        #expect(await corrector.requests.map(\.text) == ["去公园。"])
        #expect(session.state.text == "这段已经改好。\n去公园。")
        await session.shutdown()
    }

    @Test func confirmationKeepsManualEditsAndFinalSpeechWithoutStartingCorrection() async throws {
        let scheduler = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        let capture = DraftCapture()
        let live = LiveSpeechSession(capture: capture, scheduler: scheduler)
        let session = DictationSession(live: live, correctionScheduler: scheduler)
        let corrector = DraftCorrector()
        session.setCorrector(corrector, vocabulary: "Qwen")
        session.start(recognizer: DraftRecognizer())
        try await waitUntil { capture.sink != nil }
        capture.sink?(Array(repeating: 1000, count: 16_000))
        try await waitUntil { session.state.live.samples.count == 16_000 }
        scheduler.advanceTo(scheduler.clock.addingTimeInterval(0.5))
        try await waitUntil { session.state.text == "去公园。" }
        session.edit("去书店。", basedOn: session.state.text)
        capture.sink?([1000])
        try await waitUntil { session.state.live.samples.count == 16_001 }
        session.confirm()
        try await waitUntil { session.state.live.phase == .idle }
        #expect(session.state.confirmedText == "去书店。顺便买书。")
        scheduler.advanceTo(scheduler.clock.addingTimeInterval(6))
        session.confirm()
        session.edit("另一段", basedOn: session.state.text)
        #expect(session.state.confirmedText == "去书店。顺便买书。")
        await session.shutdown()
        #expect(await corrector.requests.isEmpty)
    }

    @Test func cancellingTheContinuationRestoresTheEarlierDraftAndIgnoresLateSpeech() async throws {
        let scheduler = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        let capture = DraftCapture()
        let finish = AsyncStream<Void>.makeStream()
        defer { finish.continuation.finish() }
        let session = DictationSession(live: LiveSpeechSession(capture: capture, scheduler: scheduler),
                                       existingText: "已有草稿。")
        session.start(recognizer: LateDraftRecognizer(finish: finish.stream))
        try await waitUntil { capture.sink != nil }
        capture.sink?(Array(repeating: 1000, count: 16_000))
        try await waitUntil { session.state.live.samples.count == 16_000 }
        scheduler.advanceTo(scheduler.clock.addingTimeInterval(0.5))
        try await waitUntil { session.state.text == "已有草稿。\n本轮预览。" }
        capture.sink?([1000])
        try await waitUntil { session.state.live.samples.count == 16_001 }
        session.stop()
        try await waitUntil { session.state.live.phase == .finishing }

        session.cancelRecording()
        #expect(session.state.text == "已有草稿。")
        finish.continuation.finish()
        try await waitUntil { session.state.live.phase == .idle }
        session.confirm()
        #expect(session.state.confirmedText == "已有草稿。")
        await session.shutdown()
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }
}

@MainActor private final class DraftCapture: AudioCapturing {
    var sink: (@Sendable ([Int16]) -> Void)?
    var releaseTailDelay: DispatchTimeInterval?
    func requestAccess() async throws {}
    func start(samples: @escaping @Sendable ([Int16]) -> Void, ended: @escaping @Sendable (String?) -> Void) throws {
        sink = samples
    }
    func stop() { sink = nil }
}

private struct DraftRecognizer: SpeechRecognizer {
    func transcribe(_ audio: AudioClip, options: RecognitionOptions) async throws -> Transcript {
        .init(text: audio.samples.count > 16_000 ? "去公园。顺便买书。" : "去公园。")
    }
}

private actor ContextRecordingRecognizer: SpeechRecognizer {
    var options: [RecognitionOptions] = []

    func transcribe(_ audio: AudioClip, options: RecognitionOptions) async throws -> Transcript {
        self.options.append(options)
        return .init(text: "去公园。")
    }
}

private struct LateDraftRecognizer: SpeechRecognizer {
    let finish: AsyncStream<Void>

    func transcribe(_ audio: AudioClip, options: RecognitionOptions) async throws -> Transcript {
        if audio.samples.count <= 16_000 { return .init(text: "本轮预览。") }
        for await _ in finish { break }
        return .init(text: "迟到的结果。")
    }
}

private actor DraftCorrector: TextCorrecting {
    var requests: [CorrectionRequest] = []
    func correct(_ request: CorrectionRequest) async throws -> CorrectionCandidate {
        requests.append(request)
        return .init(text: request.text, original: request.text)
    }
}

private actor CollaborativeCorrector: TextCorrecting {
    let finish: AsyncStream<Void>
    let firstResult: String
    var requests: [String] = []

    init(finish: AsyncStream<Void>, firstResult: String = "甲公园。") {
        self.finish = finish
        self.firstResult = firstResult
    }

    func waitForFirstRequest() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while requests.isEmpty {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }

    func correct(_ request: CorrectionRequest) async throws -> CorrectionCandidate {
        requests.append(request.text)
        if requests.count == 1 {
            for await _ in finish { break }
            return .init(text: firstResult, original: request.text)
        }
        return .init(text: request.text, original: request.text)
    }
}

private struct DelayedCorrection: TextCorrecting {
    let finish: AsyncStream<Void>

    func correct(_ request: CorrectionRequest) async throws -> CorrectionCandidate {
        for await _ in finish { break }
        return .init(text: "去公园！", original: request.text)
    }
}

private actor DraftAudioReviewer: AudioReviewing {
    let gate: AsyncStream<Void>
    let failure: CorrectionError?
    let started: AsyncStream<AudioReviewRequest>.Continuation?
    var requests: [AudioReviewRequest] = []
    var recordingActivity: [Bool] = []

    init(gate: AsyncStream<Void>, failure: CorrectionError? = nil, started: AsyncStream<AudioReviewRequest>.Continuation? = nil) {
        self.gate = gate
        self.failure = failure
        self.started = started
    }

    func setRecordingActive(_ active: Bool, sessionID: UUID) {
        recordingActivity.append(active)
    }

    func review(_ request: AudioReviewRequest) async throws -> String {
        requests.append(request)
        started?.yield(request)
        for await _ in gate { break }
        if let failure { throw failure }
        return "去公园！"
    }
}
