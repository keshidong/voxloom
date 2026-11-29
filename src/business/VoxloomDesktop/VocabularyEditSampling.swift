import Foundation
import RxSwift
import SpeechInput

@MainActor struct VocabularyFieldAccess {
    struct ReadFailure: Error {
        let detail: String
    }

    typealias Read = Result<DictationInputSnapshot, ReadFailure>

    let isFrontmost: () -> Bool
    let snapshot: () -> Read
    let snapshotAfterSwitch: () -> Read
}

@MainActor final class VocabularyEditSampling {
    enum InsertionBaseline {
        case ready(field: VocabularyFieldAccess, snapshot: DictationInputSnapshot)
        case unavailable(DictationVocabularyLearning.SkipReason, diagnostic: String? = nil)
    }

    private let learning: DictationVocabularyLearning
    private let scheduler: any SchedulerType
    private let pasteCheck = SerialDisposable()
    private let quietCheck = SerialDisposable()
    private let expiry = SerialDisposable()
    private var field: VocabularyFieldAccess?
    private var tracker: DictationInsertedTextTracking?
    private var draft: DictationVocabularyEdit?

    init(learning: DictationVocabularyLearning, scheduler: any SchedulerType = MainScheduler.instance) {
        self.learning = learning
        self.scheduler = scheduler
    }

    func beforeInsertion(_ access: @autoclosure () -> VocabularyFieldAccess?) -> InsertionBaseline? {
        endTracking()
        guard learning.enabled else { return nil }
        guard let field = access() else { return .unavailable(.insertionFieldUnavailable) }
        switch field.snapshot() {
        case .success(let snapshot): return .ready(field: field, snapshot: snapshot)
        case .failure(let failure): return .unavailable(.insertionTextUnreadable, diagnostic: failure.detail)
        }
    }

    func didInsert(_ text: String, baseline: InsertionBaseline?) {
        defer { draft = nil }
        guard learning.enabled else { return }
        if let draft, draft.edited == text {
            let edit = DictationVocabularyEdit(inserted: draft.inserted, edited: draft.edited,
                                               insertedAt: Date(), editedAt: draft.editedAt)
            learning.record(.sampled, source: .draft, trigger: .draftInsertion, comparison: edit)
            learning.enqueue(edit, source: .draft, trigger: .draftInsertion)
        }
        switch baseline {
        case .ready(let field, let snapshot):
            self.field = field
            confirmInsertion(text, field: field, before: snapshot, attempts: 10)
        case .unavailable(let reason, let diagnostic): discard(reason, diagnostic: diagnostic)
        case nil: break
        }
    }

    func recordDraftEdit(before: String, after: String) {
        guard learning.enabled, before != after else { return }
        let now = Date()
        if let draft, draft.edited == before {
            self.draft = .init(inserted: draft.inserted, edited: after, editedAt: now)
        } else {
            draft = .init(inserted: before, edited: after, editedAt: now)
        }
    }

    func resetDraft() { draft = nil }

    func keyboardActivity(isReturn: Bool) {
        guard learning.enabled, tracker != nil else { return }
        guard field?.isFrontmost() == true else { frontmostChanged(); return }
        let trigger: DictationVocabularyLearning.Trigger = isReturn ? .returnKey : .keyboardIdle
        schedule(quietCheck, after: isReturn ? .milliseconds(0) : .milliseconds(1_500)) { $0.sample(trigger: trigger) }
    }

    func frontmostChanged() {
        guard field?.isFrontmost() == false else { return }
        guard learning.enabled else { endTracking(); return }
        guard tracker != nil else { discard(.fieldChanged, trigger: .appSwitch); return }
        sample(trigger: .appSwitch)
    }

    func endTracking() {
        tracker = nil
        field = nil
        for timer in [pasteCheck, quietCheck, expiry] { timer.disposable = Disposables.create() }
    }

    private func confirmInsertion(_ text: String, field: VocabularyFieldAccess, before: DictationInputSnapshot, attempts: Int) {
        schedule(pasteCheck, after: .milliseconds(60)) { owner in
            guard owner.learning.enabled else { owner.endTracking(); return }
            guard field.isFrontmost() else { owner.discard(.fieldChanged); return }
            let after = field.snapshot()
            if case .success(let snapshot) = after,
               let tracker = DictationInsertedTextTracking(inserted: text, before: before, after: snapshot) {
                owner.tracker = tracker
                owner.learning.record(.waitingForEdit, source: .targetField)
                owner.schedule(owner.expiry, after: .seconds(30)) { $0.discard(.expired) }
                if tracker.pendingSample != nil { owner.keyboardActivity(isReturn: false) }
            } else if attempts > 1 {
                owner.confirmInsertion(text, field: field, before: before, attempts: attempts - 1)
            } else {
                switch after {
                case .success: owner.discard(.pasteUnconfirmed)
                case .failure(let failure): owner.discard(.fieldUnreadable, diagnostic: failure.detail)
                }
            }
        }
    }

    private func sample(trigger scheduledTrigger: DictationVocabularyLearning.Trigger) {
        guard let field else { discard(.fieldUnreadable, trigger: scheduledTrigger); return }
        var trigger = field.isFrontmost() ? scheduledTrigger : .appSwitch
        var read = trigger == .appSwitch ? field.snapshotAfterSwitch() : field.snapshot()
        if case .failure = read, trigger != .appSwitch, !field.isFrontmost() {
            trigger = .appSwitch
            read = field.snapshotAfterSwitch()
        }
        let snapshot: DictationInputSnapshot
        switch read {
        case .success(let current): snapshot = current
        case .failure(let failure):
            discard(.fieldUnreadable, trigger: trigger, diagnostic: failure.detail)
            return
        }
        guard !snapshot.text.isEmpty else { discard(.emptyField, trigger: trigger); return }
        tracker?.observe(snapshot)
        guard tracker?.isTracking == true else {
            discard(.replacedRegion, trigger: trigger)
            return
        }
        if let edit = tracker?.pendingSample {
            learning.record(.sampled, source: .targetField, trigger: trigger, comparison: edit)
            learning.enqueue(edit, source: .targetField, trigger: trigger)
            endTracking()
            return
        }
        if let comparison = tracker?.comparison {
            let reason: DictationVocabularyLearning.SkipReason = comparison.inserted == comparison.edited
                ? .unchangedRegion : .unsupportedEdit
            learning.record(.discarded(reason), source: .targetField, trigger: trigger,
                            comparison: reason == .unchangedRegion ? comparison : nil)
        }
        if trigger == .appSwitch { endTracking() }
    }

    private func discard(_ reason: DictationVocabularyLearning.SkipReason,
                         trigger: DictationVocabularyLearning.Trigger? = nil, diagnostic: String? = nil) {
        learning.record(.discarded(reason), source: .targetField, trigger: trigger, diagnostic: diagnostic)
        endTracking()
    }

    private func schedule(_ timer: SerialDisposable, after due: RxTimeInterval,
                          action: @escaping (VocabularyEditSampling) -> Void) {
        timer.disposable = scheduler.scheduleRelative((), dueTime: due) { [weak self] _ in
            if let self { action(self) }
            return Disposables.create()
        }
    }
}
