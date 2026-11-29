import Foundation
import RxSwift
import SpeechFoundation
import SpeechInput

@MainActor final class VoxloomFlow {
    static let insertionSentNotice = "已发送插入请求"

    enum RecordingSource { case keyboard, mouse }

    private typealias CapturedTarget = Result<CaretInsertion.Destination, Error>

    private enum InsertionRequest {
        case manual(CaretInsertion.Destination)
        case automatic(CapturedTarget)
    }
    private struct HeldRecording {
        let source: RecordingSource
        let target: CapturedTarget
        let appendsToDraft: Bool
        var returnTarget: CaretInsertion.Destination?
        var opensEditor = false
    }
    private struct RecognitionEngine: Equatable {
        let model: RecognitionModel
        let usesGPU: Bool

        init(_ settings: DictationSettings) {
            model = settings.model
            usesGPU = settings.model != .qwen && settings.usesGPU
        }
    }

    private(set) var settings: DictationSettings
    var state: DictationState? { session?.state }
    private(set) var notice: String?
    private(set) var didSendInsertion = false
    var onChange: (() -> Void)?
    var onOpenDraft: (() -> Void)?

    var canStart: Bool {
        heldRecording == nil && startup == nil && insertionRequest == nil && (state?.live.phase ?? .idle) == .idle
    }
    var canInsert: Bool {
        guard heldRecording == nil, startup == nil, let state, !didSendInsertion,
              !state.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return (state.phase == .editing || state.phase == .confirmed) &&
            (state.live.phase == .idle || (editedTarget == nil && state.live.phase == .finishing))
    }
    var editsRecordingOnRelease: Bool { heldRecording?.opensEditor == true }

    private let capture: () -> any AudioCapturing
    private let makeRecognizer: (DictationSettings) -> any SpeechRecognizer
    private let audioReviewer: (DictationSettings) -> (any AudioReviewing)?
    private let insertion: CaretInsertion
    private let prepareVoiceIsolation: () throws -> VoiceIsolationPreparation
    private let recognitionAvailable: (DictationSettings) -> Bool
    private let vocabularyLearning: DictationVocabularyLearning?
    private let vocabularySampling: VocabularyEditSampling?
    private var session: DictationSession?
    private var observation: (any Disposable)?
    private var startup: Task<Void, Never>?
    private var enginePreparation: Task<Void, Never>?
    private var activeEngine: (configuration: RecognitionEngine, recognizer: any SpeechRecognizer)?
    private var heldRecording: HeldRecording?
    private var editedTarget: CapturedTarget?
    private var pendingReturnTarget: CaretInsertion.Destination?
    private var insertionRequest: InsertionRequest?

    init(settings: DictationSettings, capture: @escaping () -> any AudioCapturing,
         recognizer: @escaping (DictationSettings) -> any SpeechRecognizer,
         insertion: CaretInsertion,
         prepareVoiceIsolation: @escaping () throws -> VoiceIsolationPreparation = {
             throw VoiceIsolationSetupError.unavailable
         },
         recognitionAvailable: @escaping (DictationSettings) -> Bool = { _ in true },
         audioReviewer: @escaping (DictationSettings) -> (any AudioReviewing)? = { _ in nil },
         vocabularyLearning: DictationVocabularyLearning? = nil, vocabularyScheduler: any SchedulerType = MainScheduler.instance) {
        self.settings = settings
        self.capture = capture
        makeRecognizer = recognizer
        self.audioReviewer = audioReviewer
        self.insertion = insertion
        self.prepareVoiceIsolation = prepareVoiceIsolation
        self.recognitionAvailable = recognitionAvailable
        self.vocabularyLearning = vocabularyLearning
        vocabularySampling = vocabularyLearning.map { VocabularyEditSampling(learning: $0, scheduler: vocabularyScheduler) }
    }

    func handle(_ action: FunctionKeyGesture.Action, from source: RecordingSource = .keyboard) {
        switch action {
        case .start:
            guard canStart else { return }
            guard recognitionAvailable(settings) else {
                showNotice("转写模型尚未就绪，请在设置中查看下载进度")
                return
            }
            begin(capture(), from: source)
        case .stop: stopRecording(from: source, automatic: true)
        case .interrupted: stopRecording(from: source, automatic: false)
        case .confirm: insertDraft()
        }
    }

    func requestRecordingEdit() -> Bool {
        guard heldRecording?.source == .keyboard else { return false }
        heldRecording?.opensEditor = true
        onChange?()
        return true
    }

    func cancelHeldRecording() -> Bool {
        guard heldRecording?.source == .keyboard else { return false }
        clearOrCancel(notice: "本轮已取消，松开 \(settings.trigger.name) 后可重录")
        return true
    }

    func apply(_ settings: DictationSettings) {
        self.settings = settings
        if !settings.learnsVocabulary {
            vocabularySampling?.endTracking()
            vocabularySampling?.resetDraft()
        }
        onChange?()
    }

    func discardReturnTarget() {
        pendingReturnTarget = nil
        heldRecording?.returnTarget = nil
    }

    func keyboardActivity(isReturn: Bool) { vocabularySampling?.keyboardActivity(isReturn: isReturn) }

    func frontmostApplicationChanged() { vocabularySampling?.frontmostChanged() }

    func prepareForFirstRecording() {
        guard canStart, settings.model == .qwen, activeEngine == nil, recognitionAvailable(settings) else { return }
        let recognizer = makeRecognizer(settings)
        activeEngine = (RecognitionEngine(settings), recognizer)
        vocabularyLearning?.setForegroundActive(true)
        enginePreparation = Task(priority: .utility) { [weak self] in
            await recognizer.prepare()
            guard !Task.isCancelled, let self else { return }
            enginePreparation = nil
            updateVocabularyActivity()
        }
    }

    func edit(_ text: String, basedOn visibleText: String, replacedRange: NSRange? = nil) {
        notice = nil
        guard let session else { return }
        let previous = session.state.text
        session.edit(text, basedOn: visibleText, replacedRange: replacedRange)
        if previous == visibleText, session.state.text != previous, session.state.text == text {
            vocabularySampling?.recordDraftEdit(before: visibleText, after: text)
        }
    }

    func clearOrCancel(notice: String? = nil) {
        discardReturnTarget()
        if case .automatic? = insertionRequest, state?.live.phase == .idle {
            insertionRequest = nil
            self.notice = notice
            session?.cancelAutomaticInsertion()
            return
        }
        let cancelRecording = !canStart
        vocabularySampling?.resetDraft()
        insertionRequest = nil
        heldRecording = nil
        self.notice = notice
        startup?.cancel()
        if cancelRecording { session?.cancelRecording() }
        else {
            editedTarget = nil
            session?.cancel()
        }
        updateVocabularyActivity()
        onChange?()
    }

    func showNotice(_ text: String) {
        notice = text
        onChange?()
    }

    func shutdown() async {
        discardReturnTarget()
        vocabularySampling?.endTracking()
        vocabularySampling?.resetDraft()
        await vocabularyLearning?.shutdown()
        heldRecording = nil
        editedTarget = nil
        insertionRequest = nil
        observation?.dispose()
        startup?.cancel()
        await startup?.value
        await session?.shutdown()
        await releaseRecognizer()
    }

    private func begin(_ audio: any AudioCapturing, from source: RecordingSource) {
        let previous = session
        let selected = settings
        let voiceIsolation: VoiceIsolationPreparation?
        do {
            voiceIsolation = selected.usesVoiceIsolation ? try prepareVoiceIsolation() : nil
        } catch {
            showNotice(error.localizedDescription)
            return
        }
        let existingText = didSendInsertion ? "" : (previous?.state.text ?? "")
        vocabularyLearning?.setForegroundActive(true)
        vocabularySampling?.endTracking()
        if existingText.isEmpty { vocabularySampling?.resetDraft() }
        let vocabulary = vocabularyLearning?.recognitionContext(manual: selected.vocabulary,
            byteLimit: selected.model.promptByteLimit) ?? selected.vocabulary
        let reviewer = audioReviewer(selected)
        let target = insertion.recordingTarget(includeApplication: reviewer != nil)
        let live = LiveSpeechSession(capture: audio, ownsRecognizer: false,
                                     prepareFinalAudio: voiceIsolation?.final, preparePreviewAudio: voiceIsolation?.preview)
        let next = DictationSession(live: live, existingText: existingText,
                                    recognitionPromptByteLimit: selected.model.promptByteLimit,
                                    audioReviewer: reviewer, application: target.application,
                                    readApplicationContext: target.readContext)
        notice = nil
        didSendInsertion = false
        insertionRequest = nil
        pendingReturnTarget = nil
        if existingText.isEmpty { editedTarget = nil }
        heldRecording = HeldRecording(source: source, target: target.destination, appendsToDraft: !existingText.isEmpty,
                                      returnTarget: target.returnTarget)
        observation?.dispose()
        session = next
        observation = next.states.subscribe(onNext: { [weak self] _ in self?.refresh() })
        startup = Task { [weak self] in
            await previous?.shutdown()
            guard let self, session === next else { return }
            if !Task.isCancelled, let provider = await recognizer(for: selected) {
                next.start(recognizer: provider,
                           options: .init(language: selected.language, context: vocabulary))
            }
            startup = nil
            updateVocabularyActivity()
            onChange?()
        }
        onChange?()
    }

    private func recognizer(for settings: DictationSettings) async -> (any SpeechRecognizer)? {
        let configuration = RecognitionEngine(settings)
        if let activeEngine, activeEngine.configuration == configuration { return activeEngine.recognizer }
        await releaseRecognizer()
        guard !Task.isCancelled else { return nil }
        let recognizer = makeRecognizer(settings)
        activeEngine = (configuration, recognizer)
        return recognizer
    }

    private func releaseRecognizer() async {
        let engine = activeEngine
        activeEngine = nil
        let preparation = enginePreparation
        enginePreparation = nil
        preparation?.cancel()
        await engine?.recognizer.shutdown()
        await preparation?.value
    }

    private func stopRecording(from source: RecordingSource, automatic: Bool) {
        guard let recording = heldRecording, recording.source == source, let session else { return }
        heldRecording = nil
        let opensEditor = automatic && recording.opensEditor
        pendingReturnTarget = automatic && !opensEditor ? recording.returnTarget : nil
        if opensEditor { editedTarget = recording.target }
        if automatic, !opensEditor, !recording.appendsToDraft, startup == nil {
            let target = recording.target
            insertionRequest = .automatic(target)
            if case .success = target {
                session.stopForAutomaticInsertion()
                return
            }
        }
        startup?.cancel()
        if opensEditor { onOpenDraft?() }
        session.stop()
    }

    private func insertDraft() {
        guard canInsert, let session else { return }
        pendingReturnTarget = nil
        do {
            if case .failure(let error)? = editedTarget, (error as? InsertionError) != .noFocusedInput { throw error }
            if case .success(let target)? = editedTarget {
                insertFinalDraft(session, at: target)
                return
            }
            insertionRequest = .manual(try insertion.destination())
            notice = nil
            if session.state.phase == .confirmed { refresh() }
            else { session.confirm() }
        } catch { showNotice(error.localizedDescription) }
    }

    func confirmSavedDraftWithReturn() -> Bool {
        guard canStart, canInsert, let session, let target = pendingReturnTarget else { return false }
        pendingReturnTarget = nil
        insertFinalDraft(session, at: target)
        return didSendInsertion
    }

    private func insertFinalDraft(_ session: DictationSession, at target: CaretInsertion.Destination) {
        insert(session.state.text, at: target)
        if didSendInsertion {
            editedTarget = nil
            if session.state.phase != .confirmed {
                session.confirm()
                return
            }
        }
        onChange?()
    }

    private func refresh() {
        if let state, let insertionRequest {
            switch insertionRequest {
            case .manual(let target) where state.phase == .confirmed:
                self.insertionRequest = nil
                if let text = state.confirmedText { insert(text, at: target) }
            case .automatic(let target) where state.live.phase == .idle:
                insertAutomatically(state, target: target)
            default: break
            }
        }
        updateVocabularyActivity()
        onChange?()
    }

    private func updateVocabularyActivity() {
        let reviewing = if case .working? = state?.correction { true } else { false }
        vocabularyLearning?.setForegroundActive(!canStart || reviewing || enginePreparation != nil)
    }

    private func insertAutomatically(_ state: DictationState, target: CapturedTarget) {
        guard state.live.error == nil, !state.live.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            insertionRequest = nil
            return
        }
        switch target {
        case .success(let target):
            guard state.isReadyForAutomaticInsertion else { return }
            insertionRequest = nil
            if !state.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                insert(state.text, at: target, automatically: true)
            }
        case .failure(let error):
            insertionRequest = nil
            notice = error.localizedDescription
        }
    }

    private func insert(_ text: String, at target: CaretInsertion.Destination, automatically: Bool = false) {
        let baseline = vocabularySampling?.beforeInsertion(insertion.learningField(at: target))
        do {
            try insertion.insert(text, at: target, automatically: automatically)
            didSendInsertion = true
            notice = Self.insertionSentNotice
            vocabularySampling?.didInsert(text, baseline: baseline)
        } catch { notice = error.localizedDescription }
    }
}

struct VoiceIsolationPreparation {
    let preview: LiveSpeechSession.PrepareAudio
    let final: LiveSpeechSession.PrepareAudio
}

enum VoiceIsolationSetupError: LocalizedError {
    case unavailable, missingSamples

    var errorDescription: String? {
        switch self {
        case .unavailable: "人声分离模型尚未安装"
        case .missingSamples: "先在设置里录一段你的声音"
        }
    }
}
