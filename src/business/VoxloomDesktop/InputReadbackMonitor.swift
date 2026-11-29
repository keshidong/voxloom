#if DEBUG
import Foundation
import RxSwift
import SpeechInput

@MainActor final class InputReadbackMonitor {
    typealias Read = Result<DictationInputSnapshot, VocabularyFieldAccess.ReadFailure>
    typealias Observe = @MainActor (pid_t, @escaping () -> Void) -> (() -> Void)

    enum Update {
        case waiting(pid_t)
        case read(pid_t, Read)
    }

    private let scheduler: any SchedulerType
    private let foregroundTarget: @MainActor () -> pid_t?
    private let observe: Observe
    private let read: @MainActor (pid_t) -> Read
    private let pending = SerialDisposable()
    private var target: pid_t?
    private var observationID: UUID?
    private var stopObserving: (() -> Void)?
    private(set) var isRunning = false
    var onUpdate: ((Update) -> Void)?

    init(scheduler: any SchedulerType = MainScheduler.instance,
         foregroundTarget: @escaping @MainActor () -> pid_t?,
         observe: @escaping Observe, read: @escaping @MainActor (pid_t) -> Read) {
        self.scheduler = scheduler
        self.foregroundTarget = foregroundTarget
        self.observe = observe
        self.read = read
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        frontmostChanged()
    }

    func stop() {
        isRunning = false
        discardTarget()
    }

    func frontmostChanged() {
        guard isRunning else { return }
        let current = foregroundTarget()
        guard target != current else { return }
        discardTarget()
        guard let current else { return }
        target = current
        let id = UUID()
        observationID = id
        onUpdate?(.waiting(current))
        stopObserving = observe(current) { [weak self] in
            guard let self, observationID == id else { return }
            inputChanged()
        }
        scheduleRead(for: current, observation: id)
    }

    func inputChanged() {
        guard isRunning else { return }
        frontmostChanged()
        guard let target, let observationID else { return }
        scheduleRead(for: target, observation: observationID)
    }

    private func discardTarget() {
        target = nil
        observationID = nil
        pending.disposable = Disposables.create()
        stopObserving?()
        stopObserving = nil
    }

    private func scheduleRead(for pid: pid_t, observation: UUID) {
        pending.disposable = scheduler.scheduleRelative((), dueTime: .seconds(1)) { [weak self] _ in
            guard let self, observationID == observation, foregroundTarget() == pid else {
                return Disposables.create()
            }
            let snapshot = read(pid)
            if foregroundTarget() == pid { onUpdate?(.read(pid, snapshot)) }
            return Disposables.create()
        }
    }
}
#endif
