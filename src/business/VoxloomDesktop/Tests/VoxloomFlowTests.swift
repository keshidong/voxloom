import Foundation
import SpeechFoundation
import SpeechInput
import Testing
@testable import VoxloomDesktop

@MainActor struct VoxloomFlowTests {
    @Test func aLaterDictationUsesTheCachedLearnedTermWithManualHints() async throws {
        let capture = FlowCapture()
        let recognizer = ContextSinkRecognizer()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let learning = DictationVocabularyLearning(memory: DictationVocabularyMemory(file: file))
        learning.configure(enabled: true, extract: { _ in [.init(heard: "负荷", preferred: "复核")] })
        learning.enqueue(.init(inserted: "音频负荷用了六秒。", edited: "音频复核用了六秒。"), source: .draft)
        try await reaches { learning.entries.count == 1 }
        var settings = DictationSettings()
        settings.learnsVocabulary = true
        settings.vocabulary = "Voxloom"
        let flow = VoxloomFlow(settings: settings, capture: { capture }, recognizer: { _ in recognizer },
            insertion: .init(foregroundTarget: { 101 }, canPost: { false }, paste: { _, _ in false }), vocabularyLearning: learning)

        try await recordShortClip(in: flow, capture: capture)
        #expect(await recognizer.contexts.first == "Voxloom 复核")
        await flow.shutdown()
    }

    @Test(arguments: [true, false])
    func omniUsesTheOriginalTargetAppWhenFocusChangesDuringRecording(canIdentifyField: Bool) async throws {
        let capture = FlowCapture()
        let reviewer = FlowAudioReviewer()
        let app = DictationApplication(name: "Terminal", bundleIdentifier: "com.apple.Terminal")
        var settings = DictationSettings()
        settings.correctionModel = .omni
        var foreground: pid_t = 101
        var lookups: [pid_t] = []
        var textLookups: [pid_t] = []
        var pasted: [String] = []
        let flow = VoxloomFlow(settings: settings, capture: { capture }, recognizer: { _ in FlowRecognizer() },
            insertion: .init(foregroundTarget: { foreground }, canPost: { true },
                paste: { text, _ in pasted.append(text); return true }, captureFocus: { _ in canIdentifyField ? { true } : nil },
                applicationInfo: { lookups.append($0); return $0 == 101 ? app : nil },
                readApplicationContext: { textLookups.append($0); return "滚动更新在今晚" }),
            audioReviewer: { _ in reviewer })
        flow.handle(.start)
        try await reaches { capture.receive != nil }
        capture.receive?([3000, -3000])
        try await reaches { flow.state?.live.samples.count == 2 }
        try await reaches { textLookups == [101] }
        try await reaches { await reviewer.preparedContexts == ["滚动更新在今晚"] }
        foreground = 202
        flow.handle(.stop)
        try await reaches { flow.canStart && flow.state?.text == "已复核的草稿" }

        #expect(lookups == [101])
        #expect(await reviewer.applications == [app])
        #expect(textLookups == [101])
        #expect(await reviewer.contexts == ["滚动更新在今晚"])
        #expect(pasted.isEmpty)
        #expect(flow.state?.text == "已复核的草稿")
        #expect(flow.notice == (canIdentifyField ? InsertionError.targetChanged : .noFocusedInput).localizedDescription)
        await flow.shutdown()
    }

    @Test func dictationWithCorrectionOffSkipsReviewAndWindowContext() async throws {
        let capture = FlowCapture()
        let flow = VoxloomFlow(settings: .init(), capture: { capture }, recognizer: { _ in FlowRecognizer() },
            insertion: .init(foregroundTarget: { 101 }, canPost: { false }, paste: { _, _ in false },
                applicationInfo: { _ in Issue.record("Correction is off"); return nil },
                readApplicationContext: { _ in Issue.record("Correction is off"); return "" }),
            audioReviewer: { _ in
                Issue.record("Correction is off")
                return FlowAudioReviewer()
            })

        try await recordShortClip(in: flow, capture: capture)
        #expect(flow.state?.text == "语音草稿")
        await flow.shutdown()
    }

    @Test func consecutiveDictationsReuseTheLoadedEngineAndApplyNewRecognitionOptions() async throws {
        let capture = FlowCapture()
        let recognizer = ResidentFlowRecognizer()
        var posted: [String] = []
        let flow = VoxloomFlow(settings: .init(), capture: { capture }, recognizer: { _ in recognizer },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true },
                paste: { text, _ in posted.append(text); return true }, captureFocus: { _ in { true } }))

        for language in [RecognitionLanguage.chinese, .english] {
            var settings = flow.settings
            settings.language = language
            flow.apply(settings)
            try await recordShortClip(in: flow, capture: capture)
        }

        #expect(posted == ["语音草稿", "English draft"])
        #expect(await recognizer.loads == 1)
        #expect(await recognizer.loaded)
        await flow.shutdown()
        #expect(await !recognizer.loaded)
    }

    @Test func switchingRecognitionModelUsesTheNewEngineOnTheNextRecording() async throws {
        let capture = FlowCapture()
        let normal = ResidentFlowRecognizer()
        let highPrecision = ResidentFlowRecognizer()
        var loadedModels: [RecognitionModel] = []
        let flow = VoxloomFlow(settings: .init(), capture: { capture }, recognizer: { settings in
            loadedModels.append(settings.model)
            return settings.model == .qwen ? normal : highPrecision
        }, insertion: .init(foregroundTarget: { 101 }, canPost: { true },
                            paste: { _, _ in true }, captureFocus: { _ in { true } }))

        try await recordShortClip(in: flow, capture: capture)
        var settings = flow.settings
        settings.model = .qwen8Bit
        flow.apply(settings)
        #expect(await normal.loaded)
        try await recordShortClip(in: flow, capture: capture)

        #expect(loadedModels == [.qwen, .qwen8Bit])
        #expect(await !normal.loaded)
        #expect(await highPrecision.loaded)
        await flow.shutdown()
    }

    @Test func fireRedUsesAutomaticLanguageAndLeavesVocabularyAvailableToOmni() async throws {
        let capture = FlowCapture()
        let recognizer = ContextSinkRecognizer()
        let reviewer = FlowAudioReviewer()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let learning = DictationVocabularyLearning(memory: DictationVocabularyMemory(file: file))
        learning.configure(enabled: true, extract: nil)
        var settings = DictationSettings()
        settings.model = .fireRedAED
        settings.language = .english
        settings.vocabulary = "Core Audio"
        settings.learnsVocabulary = true
        settings.correctionModel = .omni
        let flow = VoxloomFlow(settings: settings, capture: { capture }, recognizer: { _ in recognizer },
            insertion: .init(foregroundTarget: { 101 }, canPost: { false }, paste: { _, _ in false }),
            audioReviewer: { _ in reviewer }, vocabularyLearning: learning)

        try await recordShortClip(in: flow, capture: capture)
        #expect(await recognizer.languages == [.automatic])
        #expect(await recognizer.contexts == [""])
        #expect(await reviewer.vocabularies == ["Core Audio"])
        await flow.shutdown()
    }

    @Test func limitsManualVocabularyForQwenRecognition() async throws {
        let capture = FlowCapture()
        let recognizer = ContextSinkRecognizer()
        var settings = DictationSettings()
        let terms = ["Voxloom"] + (0..<55).map { "词汇编号\($0)" }
        settings.vocabulary = terms.joined(separator: " ")
        let flow = VoxloomFlow(settings: settings, capture: { capture }, recognizer: { _ in recognizer },
            insertion: .init(foregroundTarget: { 101 }, canPost: { false }, paste: { _, _ in false }))

        flow.handle(.start)
        try await reaches { capture.receive != nil }
        capture.receive?([3000, -3000])
        try await reaches { flow.state?.live.samples.count == 2 }
        flow.handle(.stop)
        try await reaches { flow.canStart }

        let prompt = try #require(await recognizer.contexts.first)
        let included = prompt.split(whereSeparator: \.isWhitespace).map(String.init)
        #expect(prompt.utf8.count <= 512)
        #expect(included.first == "Voxloom")
        #expect(included == Array(terms.prefix(included.count)))
        await flow.shutdown()
    }

    enum EndOfRecording: CaseIterable { case release, switchedField, interrupted }

    @Test(arguments: EndOfRecording.allCases)
    func aReleasedRecordingInsertsOnlyAtItsOriginalField(end: EndOfRecording) async throws {
        let capture = FlowCapture()
        var field = 1
        var posted: [String] = []
        let flow = VoxloomFlow(settings: .init(), capture: { capture }, recognizer: { _ in FlowRecognizer() },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true },
            paste: { text, _ in posted.append(text); return true }, captureFocus: { _ in
                let original = field
                return { field == original }
            }))
        flow.handle(.start)
        try await reaches { capture.receive != nil }
        capture.receive?([3000, -3000])
        try await reaches { flow.state?.live.samples.count == 2 }
        #expect(posted.isEmpty)
        if end == .switchedField { field = 2 }
        flow.handle(end == .interrupted ? .interrupted : .stop)
        try await reaches { flow.canStart }

        #expect(flow.state?.text == "语音草稿")
        #expect(posted == (end == .release ? ["语音草稿"] : []))
        #expect(flow.canInsert == (end != .release))
        if end == .switchedField { #expect(flow.notice == InsertionError.targetChanged.localizedDescription) }
        flow.handle(.stop)
        #expect(posted.count == (end == .release ? 1 : 0))
        await flow.shutdown()
    }

    @Test func editShortcutKeepsTheDraftUntilConfirmationAtTheOriginalField() async throws {
        let capture = FlowCapture()
        var field = 1
        var posted: [String] = []
        var opens = 0
        let flow = VoxloomFlow(settings: .init(), capture: { capture }, recognizer: { _ in FlowRecognizer() },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true },
                paste: { text, _ in posted.append(text); return true }, captureFocus: { _ in
                    let original = field
                    return { field == original }
                }))
        flow.onOpenDraft = { opens += 1 }
        #expect(!flow.requestRecordingEdit())
        flow.handle(.start)
        try await reaches { capture.receive != nil }
        #expect(flow.requestRecordingEdit())
        #expect(opens == 0)
        capture.receive?([3000, -3000])
        try await reaches { flow.state?.live.samples.count == 2 }
        flow.handle(.stop)
        try await reaches { flow.canStart }
        #expect(opens == 1)
        #expect(posted.isEmpty)
        #expect(flow.canInsert)
        flow.edit("已改草稿", basedOn: "语音草稿")

        field = 2
        flow.insertDraft()
        #expect(posted.isEmpty)
        #expect(flow.notice == InsertionError.targetChanged.localizedDescription)
        #expect(flow.state?.phase == .editing)
        field = 1
        flow.insertDraft()
        #expect(posted == ["已改草稿"])
        await flow.shutdown()
    }

    @Test func aDraftCanBeInsertedOnExplicitConfirmationWithoutAnAccessibleTextField() async throws {
        let capture = FlowCapture()
        var posted: [String] = []
        let flow = VoxloomFlow(settings: .init(), capture: { capture }, recognizer: { _ in FlowRecognizer() },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true },
                paste: { text, _ in posted.append(text); return true }))
        flow.handle(.start)
        try await reaches { capture.receive != nil }
        try #require(flow.requestRecordingEdit())
        capture.receive?([3000, -3000])
        try await reaches { flow.state?.live.samples.count == 2 }
        flow.handle(.stop)
        try await reaches { flow.canStart }
        #expect(posted.isEmpty)

        flow.insertDraft()
        #expect(posted == ["语音草稿"])
        await flow.shutdown()
    }

    @Test func discardingTheReturnTargetKeepsTheDraftAvailableForTheInsertButton() async throws {
        let capture = FlowCapture()
        var posted: [String] = []
        let flow = VoxloomFlow(settings: .init(), capture: { capture }, recognizer: { _ in FlowRecognizer() },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true }, paste: { text, _ in
                posted.append(text)
                return true
            }, captureWindowFocus: { _ in { true } }))
        try await recordShortClip(in: flow, capture: capture)
        #expect(flow.canInsert)
        #expect(posted.isEmpty)
        flow.discardReturnTarget()

        #expect(!flow.confirmSavedDraftWithReturn())
        #expect(posted.isEmpty)
        #expect(flow.state?.text == "语音草稿")
        flow.insertDraft()
        #expect(posted == ["语音草稿"])
        await flow.shutdown()
    }

    @Test func cancellingAutomaticInsertionWhileCorrectingKeepsTheDraftEditable() async throws {
        let capture = FlowCapture()
        let finish = AsyncStream<Void>.makeStream()
        defer { finish.continuation.finish() }
        var pasted: [String] = []
        var settings = DictationSettings()
        settings.correctionModel = .omni
        let flow = VoxloomFlow(settings: settings, capture: { capture }, recognizer: { _ in FlowRecognizer() },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true },
                paste: { text, _ in pasted.append(text); return true }, captureFocus: { _ in { true } }),
            audioReviewer: { _ in FlowDelayedReviewer(finish: finish.stream) })
        flow.handle(.start)
        try await reaches { capture.receive != nil }
        capture.receive?([3000, -3000])
        try await reaches { flow.state?.live.samples.count == 2 }
        flow.handle(.stop)
        try await reaches { flow.state?.correction == .working && flow.state?.live.phase == .idle }
        #expect(pasted.isEmpty)
        #expect(!flow.canStart)
        flow.clearOrCancel()
        finish.continuation.finish()
        try await reaches { flow.canStart && flow.state?.correction == .idle }
        #expect(pasted.isEmpty)
        #expect(flow.canInsert)
        #expect(flow.state?.text == "语音草稿")
        flow.edit("手动补充", basedOn: "语音草稿")
        #expect(flow.state?.text == "手动补充")
        await flow.shutdown()
    }

    @Test func holdReleaseAndConfirmInsertTheEditedDraft() async throws {
        let fixture = FlowCapture()
        var inserted: [String] = []
        let flow = VoxloomFlow(settings: .init(), capture: { fixture }, recognizer: { _ in FlowRecognizer() },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true },
                paste: { text, _ in inserted.append(text); return true }))
        flow.handle(.start)
        try await reaches { fixture.receive != nil }
        fixture.receive?([3000, -3000])
        try await reaches { flow.state?.live.samples.count == 2 }
        flow.handle(.stop)
        try await reaches { flow.canInsert }
        #expect(fixture.receive == nil)
        #expect(flow.state?.text == "语音草稿")
        flow.edit("已改草稿", basedOn: "语音草稿")
        flow.insertDraft()
        #expect(inserted == ["已改草稿"])
        flow.insertDraft()
        #expect(inserted.count == 1)
        await flow.shutdown()
    }

    @Test func repeatedHoldsAppendUntilTheCombinedDraftIsInserted() async throws {
        let capture = FlowCapture()
        var posted: [String] = []
        let flow = VoxloomFlow(settings: .init(), capture: { capture }, recognizer: { _ in FlowRecognizer() },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true },
                paste: { text, _ in posted.append(text); return true }))

        func recordOneSegment() async throws {
            try #require(flow.canStart)
            flow.handle(.start)
            try await reaches { capture.receive != nil }
            #expect(!flow.canInsert)
            capture.receive?([3000, -3000])
            try await reaches { flow.state?.live.samples.count == 2 }
            flow.handle(.stop)
            try await reaches { flow.state?.live.phase == .idle && flow.canInsert }
        }

        try await recordOneSegment()
        flow.edit("手动编辑的前一段", basedOn: "语音草稿")
        try await recordOneSegment()
        let combined = "手动编辑的前一段\n语音草稿"
        #expect(flow.state?.text == combined)
        #expect(posted.isEmpty)
        flow.handle(.start)
        try await reaches { capture.receive != nil }
        #expect(flow.state?.text == combined)
        flow.clearOrCancel()
        try await reaches { capture.receive == nil && flow.canStart }
        #expect(flow.state?.text == combined)
        flow.insertDraft()
        #expect(posted == [combined])
        try await recordOneSegment()
        #expect(flow.state?.text == "语音草稿")
        await flow.shutdown()
    }

    @Test(arguments: [true, false])
    func cancellingAHoldRestoresThePreviousDraftAndAllowsAnotherRecording(hasDraft: Bool) async throws {
        let capture = FlowCapture()
        var posted: [String] = []
        var opens = 0
        let flow = VoxloomFlow(settings: .init(), capture: { capture }, recognizer: { _ in FlowRecognizer() },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true },
                paste: { text, _ in posted.append(text); return true }, captureFocus: { _ in { true } }))
        flow.onOpenDraft = { opens += 1 }
        if hasDraft {
            flow.handle(.start)
            try await reaches { capture.receive != nil }
            capture.receive?([3000, -3000])
            try await reaches { flow.state?.live.samples.count == 2 }
            flow.handle(.interrupted)
            try await reaches { flow.canStart }
            flow.edit("上一轮草稿", basedOn: "语音草稿")
        }
        let previous = hasDraft ? "上一轮草稿" : ""
        #expect(!flow.cancelHeldRecording())
        flow.handle(.start)
        try await reaches { capture.receive != nil }
        #expect(flow.requestRecordingEdit())
        capture.receive?([3000, -3000])
        try await reaches { flow.state?.live.samples.count == 2 }
        #expect(flow.cancelHeldRecording())
        flow.handle(.stop)
        try await reaches { capture.receive == nil && flow.canStart }
        #expect(flow.state?.text == previous)
        #expect(opens == 0)
        #expect(posted.isEmpty)

        try await recordShortClip(in: flow, capture: capture)
        #expect(flow.state?.text == (hasDraft ? "上一轮草稿\n语音草稿" : "语音草稿"))
        #expect(posted == (hasDraft ? [] : ["语音草稿"]))
        await flow.shutdown()
    }

    private func recordShortClip(in flow: VoxloomFlow, capture: FlowCapture) async throws {
        flow.handle(.start)
        try await reaches { capture.receive != nil }
        capture.receive?([3000, -3000])
        try await reaches { flow.state?.live.samples.count == 2 }
        flow.handle(.stop)
        try await reaches { flow.canStart }
    }

    private func reaches(_ predicate: () async -> Bool) async throws {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(1))
        while !(await predicate()) && clock.now < end { await Task.yield() }
        try #require(await predicate())
    }
}

@MainActor final class FlowCapture: AudioCapturing {
    var receive: (@Sendable ([Int16]) -> Void)?
    func requestAccess() async throws {}
    func start(samples: @escaping @Sendable ([Int16]) -> Void, ended: @escaping @Sendable (String?) -> Void) throws {
        receive = samples
    }
    func stop() { receive = nil }
}

private struct FlowRecognizer: SpeechRecognizer {
    func transcribe(_ audio: AudioClip, options: RecognitionOptions) async throws -> Transcript {
        .init(text: "语音草稿")
    }
}

private actor ResidentFlowRecognizer: SpeechRecognizer {
    private(set) var loaded = false
    private(set) var loads = 0

    func transcribe(_ audio: AudioClip, options: RecognitionOptions) async throws -> Transcript {
        if !loaded {
            loaded = true
            loads += 1
        }
        return .init(text: options.language == .english ? "English draft" : "语音草稿")
    }

    func shutdown() async { loaded = false }
}

private actor ContextSinkRecognizer: SpeechRecognizer {
    private(set) var contexts: [String] = []
    private(set) var languages: [RecognitionLanguage] = []

    func transcribe(_ audio: AudioClip, options: RecognitionOptions) async throws -> Transcript {
        contexts.append(options.context)
        languages.append(options.language)
        return .init(text: "语音草稿")
    }
}

private struct FlowDelayedReviewer: AudioReviewing {
    let finish: AsyncStream<Void>

    func review(_ request: AudioReviewRequest) async throws -> String {
        for await _ in finish { break }
        return "校对后的稿件"
    }
}

private actor FlowAudioReviewer: AudioReviewing {
    var applications: [DictationApplication?] = []
    var contexts: [String] = []
    var preparedContexts: [String] = []
    var vocabularies: [String] = []

    func prepare(application: DictationApplication?, context: String) async {
        preparedContexts.append(context)
    }

    func review(_ request: AudioReviewRequest) async throws -> String {
        applications.append(request.application)
        contexts.append(request.applicationContext)
        vocabularies.append(request.vocabulary)
        return "已复核的草稿"
    }
}
