import Foundation
import SpeechFoundation

@MainActor public final class DictationVocabularyLearning {
    public enum Source: Equatable { case draft, targetField }
    public enum Phase: Equatable { case disabled, idle, paused, waitingForModel, analyzing }
    public enum Trigger: Equatable { case draftInsertion, keyboardIdle, returnKey, appSwitch }
    public enum SkipReason: Equatable {
        case insertionFieldUnavailable, insertionTextUnreadable, pasteUnconfirmed, fieldUnreadable, fieldChanged, replacedRegion,
             unchangedRegion, emptyField, unsupportedEdit, expired, queueFull
    }
    public enum Event: Equatable {
        case waitingForEdit, sampled, discarded(SkipReason), queued, paused, analyzing, learned(Int), noTerms, failed(String)
    }

    public struct Activity {
        public let id = UUID()
        public let timestamp: Date
        public let source: Source
        public let trigger: Trigger?
        public let event: Event
        #if DEBUG
        public let comparison: DictationVocabularyEdit?
        public let diagnostic: String?
        #endif
    }
    public struct Status: Equatable {
        public let phase: Phase
        public let queued: Int
    }

    private struct Job {
        let id = UUID()
        let submittedAt = ContinuousClock.now
        let edit: DictationVocabularyEdit
        let source: Source
        let trigger: Trigger?
    }

    private let memory: DictationVocabularyMemory
    private var extract: DictationVocabularyMemory.Extract?
    private var queue: [Job] = []
    private var analysis: Task<Void, Never>?
    private var initialRead: Task<Void, Never>?
    private var foreground = false
    private var waitingForEngine = false
    private var rankedTerms: [String] = []
    private var entriesRevision = 0

    public private(set) var enabled = false
    public private(set) var entries: [DictationVocabularyEntry] = [] {
        didSet { rankedTerms = DictationVocabularyMemory.rankedTerms(from: entries) }
    }
    public private(set) var activities: [Activity] = []
    public var onChange: (() -> Void)?

    public var status: Status {
        let phase: Phase
        if !enabled { phase = .disabled }
        else if foreground { phase = .paused }
        else if analysis != nil { phase = .analyzing }
        else if !queue.isEmpty && (extract == nil || waitingForEngine) { phase = .waitingForModel }
        else { phase = .idle }
        return Status(phase: phase, queued: queue.count)
    }

    public init(memory: DictationVocabularyMemory) {
        self.memory = memory
        initialRead = Task(priority: .utility) { [weak self] in
            guard let snapshot = try? await memory.snapshot(), !Task.isCancelled else { return }
            self?.apply(snapshot)
            self?.onChange?()
        }
    }

    public func configure(enabled: Bool, extract: DictationVocabularyMemory.Extract?) {
        self.enabled = enabled
        self.extract = extract
        waitingForEngine = false
        if !enabled {
            queue.removeAll()
            analysis?.cancel()
        }
        startNext()
        onChange?()
    }

    public func setForegroundActive(_ active: Bool) {
        guard foreground != active else { return }
        foreground = active
        waitingForEngine = false
        if active {
            analysis?.cancel()
            if let job = queue.first { record(.paused, job: job) }
        } else {
            startNext()
        }
        onChange?()
    }

    public func enqueue(_ edit: DictationVocabularyEdit, source: Source, trigger: Trigger? = nil) {
        guard enabled, edit.canAnalyze else { return }
        if queue.count >= 32 {
            record(.discarded(.queueFull), source: source, trigger: trigger)
            return
        }
        let job = Job(edit: edit, source: source, trigger: trigger)
        queue.append(job)
        waitingForEngine = false
        record(.queued, job: job)
        startNext()
    }

    public func record(_ event: Event, source: Source, trigger: Trigger? = nil,
                       comparison: DictationVocabularyEdit? = nil, diagnostic: String? = nil) {
        guard enabled else { return }
        #if DEBUG
        activities.insert(.init(timestamp: Date(), source: source, trigger: trigger, event: event,
                                comparison: comparison, diagnostic: diagnostic), at: 0)
        #else
        activities.insert(.init(timestamp: Date(), source: source, trigger: trigger, event: event), at: 0)
        #endif
        if activities.count > 40 { activities.removeLast() }
        onChange?()
    }

    private func record(_ event: Event, job: Job) {
        record(event, source: job.source, trigger: job.trigger, comparison: job.edit)
    }

    public func recognitionContext(manual: String, byteLimit: Int) -> String {
        guard enabled else { return manual }
        return DictationVocabularyMemory.recognitionContext(manual: manual, rankedTerms: rankedTerms, byteLimit: byteLimit)
    }

    /// Removes every learned spelling for the term and ignores it in already submitted jobs.
    /// A new correction can teach the term again.
    public func removeLearnedTerm(_ preferred: String) async throws {
        let snapshot = try await memory.removePreferredTerm(preferred)
        apply(snapshot)
        onChange?()
    }

    private func apply(_ snapshot: DictationVocabularyMemory.Snapshot) {
        guard snapshot.revision >= entriesRevision else { return }
        entriesRevision = snapshot.revision
        entries = snapshot.entries
    }

    public func shutdown() async {
        configure(enabled: false, extract: nil)
        initialRead?.cancel()
        await analysis?.value
    }

    func waitForCurrentAnalysis() async { await analysis?.value }

    private func startNext() {
        guard enabled, !foreground, !waitingForEngine, analysis == nil,
              let job = queue.first, let extract else { return }
        analysis = Task(priority: .background) { [weak self, memory] in
            var consumed = false
            defer {
                if let self {
                    if consumed, queue.first?.id == job.id { queue.removeFirst() }
                    analysis = nil
                    startNext()
                    onChange?()
                }
            }
            do {
                let learned = try await memory.learn(from: job.edit, submittedAt: job.submittedAt, using: extract)
                consumed = true
                if !learned.isEmpty {
                    let snapshot = try await memory.snapshot()
                    self?.initialRead?.cancel()
                    self?.apply(snapshot)
                }
                self?.record(learned.isEmpty ? .noTerms : .learned(learned.count), job: job)
            } catch is CancellationError {
                if !Task.isCancelled { self?.waitingForEngine = true }
            } catch CorrectionError.busy {
                self?.waitingForEngine = true
            } catch {
                consumed = true
                let reason = (error as? CorrectionError)?.localizedDescription ?? "模型结果或本地词库无法读取"
                self?.record(.failed(reason), job: job)
            }
        }
        record(.analyzing, job: job)
    }
}
