#if DEBUG
import Foundation
import RxSwift
import SpeechInput
import Testing
@testable import VoxloomDesktop

@MainActor struct InputReadbackMonitorTests {
    @Test func keyboardAndAccessibilityChangesShareOneSecondOfQuietTime() throws {
        let setup = Setup()
        setup.monitor.start()
        setup.advance(by: 500)
        setup.monitor.inputChanged()
        setup.advance(by: 500)
        let notify = try #require(setup.notify[101])
        notify()
        setup.advance(by: 999)
        #expect(setup.reads.isEmpty)

        setup.advance(by: 1)
        #expect(setup.reads == [101])
        #expect(setup.displayedText == "读回测试🙂")
    }

    @Test func switchingAppsAndStoppingDiscardPendingReadsAndOldSubscriptions() throws {
        let setup = Setup()
        setup.monitor.start()
        let oldNotification = try #require(setup.notify[101])
        setup.advance(by: 500)
        setup.target = 202
        setup.monitor.frontmostChanged()
        #expect(setup.notify[101] == nil)
        setup.advance(by: 500)
        oldNotification()
        #expect(setup.reads.isEmpty)
        setup.advance(by: 500)
        #expect(setup.reads == [202])

        setup.monitor.inputChanged()
        setup.monitor.stop()
        #expect(setup.notify.isEmpty)
        setup.advance(by: 1_000)
        #expect(setup.reads == [202])
    }

    @Test func movingToTheInspectorCancelsTheExternalReadUntilAnInputAppReturns() {
        let setup = Setup()
        setup.monitor.start()
        setup.advance(by: 500)
        setup.target = nil
        setup.monitor.frontmostChanged()
        setup.advance(by: 1_500)
        #expect(setup.reads.isEmpty)
        #expect(setup.notify.isEmpty)

        setup.target = 101
        setup.monitor.frontmostChanged()
        setup.advance(by: 1_000)
        #expect(setup.reads == [101])
    }
}

@MainActor private final class Setup {
    let clock = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
    var target: pid_t? = 101
    var reads: [pid_t] = []
    var notify: [pid_t: () -> Void] = [:]
    var displayedText: String?
    lazy var monitor = InputReadbackMonitor(scheduler: clock, foregroundTarget: { [unowned self] in target },
        observe: { [unowned self] pid, changed in
            notify[pid] = changed
            return { [weak self] in self?.notify[pid] = nil }
        }, read: { [unowned self] pid in
            reads.append(pid)
            return .success(.init(field: UUID(), text: "读回测试🙂"))
        })

    init() {
        monitor.onUpdate = { [weak self] update in
            if case .read(_, .success(let snapshot)) = update { self?.displayedText = snapshot.text }
        }
    }

    func advance(by milliseconds: Int) {
        clock.advanceTo(clock.now.addingTimeInterval(Double(milliseconds) / 1_000))
    }
}
#endif
