import ApplicationServices
import Foundation
import RxSwift
@testable import SpeechInput
import Testing
@testable import VoxloomDesktop

@MainActor struct VocabularyEditSamplingTests {
    @Test func distinguishesMissingTargetFromUnreadableTextBeforePasting() {
        let setup = Setup()
        let sampler = setup.sampler
        sampler.didInsert("测试内容", baseline: sampler.beforeInsertion(nil))
        #expect(setup.learning.activities.first?.event == .discarded(.insertionFieldUnavailable))

        let readFailure: () -> VocabularyFieldAccess.Read = { .failure(.init(detail: "AXValue：不支持")) }
        let unreadable = VocabularyFieldAccess(isFrontmost: { true }, snapshot: readFailure, snapshotAfterSwitch: readFailure)
        sampler.didInsert("测试内容", baseline: sampler.beforeInsertion(unreadable))
        #expect(setup.learning.activities.first?.event == .discarded(.insertionTextUnreadable))
    }

    @Test func readableFieldWithoutAReportedCaretCanStillQueueACorrection() {
        let setup = Setup()
        setup.reportsCaret = false
        setup.sampler.didInsert("音频负荷用了六秒。", baseline: setup.sampler.beforeInsertion(setup.access))
        setup.text = "已有文字。音频负荷用了六秒。"
        setup.advance(milliseconds: 100)
        #expect(setup.learning.activities.first?.event == .waitingForEdit)

        setup.text = "已有文字。音频复核用了六秒。"
        setup.sampler.keyboardActivity(isReturn: false)
        setup.advance(milliseconds: 1_600)
        #expect(setup.learning.status.queued == 1)
        #if DEBUG
        #expect(setup.learning.activities.first?.comparison?.edited == "音频复核用了六秒。")
        #endif
    }

    @Test func anEarlyCorrectionReachesTheExtractorAfterTheQuietPeriod() async {
        let setup = Setup()
        let inserted = "请带回青菊。"
        let edited = "请带回青橘"
        let word = DictationVocabularyCandidate(heard: "青菊", preferred: "青橘")
        setup.learning.configure(enabled: true, extract: { sample in
            #expect(sample.inserted == inserted)
            #expect(sample.edited == edited)
            return [word]
        })
        setup.sampler.didInsert(inserted, baseline: setup.sampler.beforeInsertion(setup.access))
        setup.text += edited
        setup.advance(milliseconds: 60)
        setup.advance(milliseconds: 1_490)
        #expect(setup.learning.status.queued == 0)

        setup.advance(milliseconds: 20)
        await setup.learning.waitForCurrentAnalysis()
        #expect(setup.learning.entries.map(\.candidate) == [word])
        #expect(setup.learning.activities.first?.trigger == .keyboardIdle)
    }

    @Test(arguments: [false, true])
    func aShortCorrectionCanBeIsolatedWhenTheEditorExposesSurroundingText(usesTextRange: Bool) throws {
        let setup = Setup()
        let tree = TextInputFocusFixture()
        let editor = tree.element(role: kAXTextAreaRole)
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: editor)
        let prefix = "已有前文。"
        let suffix = "已有后文。"
        let surrounding = String(repeating: "前", count: 11_449)
        let inserted = "音频负荷用了六秒。"
        let corrected = "音频复核用了六秒。"

        func setEditorText(_ text: String) {
            setup.text = text
            let value = usesTextRange ? surrounding + text : text
            tree.set(kAXValueAttribute, on: editor, to: value as CFString)
            if usesTextRange {
                tree.set(kAXNumberOfCharactersAttribute, on: editor, to: NSNumber(value: text.utf16.count))
            }
        }
        var input = tree.input
        input.readTextRange = { range, element in
            guard element == editor, let bounds = Range(range, in: setup.text) else {
                return .init(status: .illegalArgument, value: nil)
            }
            return .init(status: .success, value: String(setup.text[bounds]) as CFString)
        }

        setEditorText(prefix + suffix)
        let field = try #require(input.learningField(in: tree.app, isFrontmost: { true }))
        let before = setup.sampler.beforeInsertion(field)
        setEditorText(prefix + inserted + suffix)
        setup.sampler.didInsert(inserted, baseline: before)
        setup.advance(milliseconds: 100)
        #expect(setup.learning.activities.first?.event == .waitingForEdit)

        setEditorText(prefix + corrected + suffix)
        setup.sampler.keyboardActivity(isReturn: false)
        setup.advance(milliseconds: 1_600)
        #expect(setup.learning.status.queued == 1)
        #if DEBUG
        let comparison = setup.learning.activities.first?.comparison
        #expect(comparison?.inserted == inserted)
        #expect(comparison?.edited == corrected)
        #endif
    }

    @Test func longReadbackDoesNotConfirmAPasteBasedOnExistingText() throws {
        let setup = Setup()
        let tree = TextInputFocusFixture()
        let editor = tree.element(role: kAXTextAreaRole)
        let inserted = "音频负荷用了六秒。"
        let existing = String(repeating: "前", count: 10_000) + inserted
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: editor)
        tree.set(kAXValueAttribute, on: editor, to: existing as CFString)

        let field = try #require(tree.input.learningField(in: tree.app, isFrontmost: { true }))
        setup.sampler.didInsert(inserted, baseline: setup.sampler.beforeInsertion(field))
        setup.advance(milliseconds: 700)

        #expect(setup.learning.activities.first?.event == .discarded(.pasteUnconfirmed))
        #expect(setup.learning.status.queued == 0)
    }

    @Test func readsTheTargetOnceAfterTheLastKeystroke() {
        let setup = Setup()
        let sampler = setup.sampler
        let baseline = sampler.beforeInsertion(setup.access)
        sampler.didInsert("音频负荷用了六秒。", baseline: baseline)
        setup.text = "已有文字。音频负荷用了六秒。"
        setup.advance(milliseconds: 60)
        #expect(setup.reads == 2)

        setup.text = "已有文字。音频复核用了六秒。"
        sampler.keyboardActivity(isReturn: false)
        setup.advance(milliseconds: 1_000)
        sampler.keyboardActivity(isReturn: false)
        setup.advance(milliseconds: 1_490)
        #expect(setup.reads == 2)
        #expect(setup.learning.status.queued == 0)

        setup.advance(milliseconds: 20)
        #expect(setup.reads == 3)
        #expect(setup.learning.status.queued == 1)
        #expect(setup.learning.activities.contains { $0.event == .sampled && $0.source == .targetField })
        let queued = setup.learning.activities.first { $0.event == .queued }
        #expect(queued?.trigger == .keyboardIdle)
        #if DEBUG
        #expect(queued?.comparison?.inserted == "音频负荷用了六秒。")
        #expect(queued?.comparison?.edited == "音频复核用了六秒。")
        #endif
    }

    @Test(arguments: [false, true])
    func switchingAppsImmediatelySamplesTheOriginalEditor(switchesDuringRead: Bool) throws {
        let setup = Setup()
        let sampler = setup.sampler
        let tree = TextInputFocusFixture()
        let original = tree.element(role: kAXTextAreaRole)
        let other = tree.element(role: kAXTextAreaRole)
        let inserted = "音频负荷用了六秒。"
        let corrected = "音频复核用了六秒。"
        var isFrontmost = true
        var switchOnTextRead = false
        func switchApp() {
            isFrontmost = false
            tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: other)
            tree.set(kAXValueAttribute, on: other, to: "另一个编辑区的文字。" as CFString)
        }
        var input = tree.input
        let readAttribute = input.readAttribute
        input.readAttribute = { name, element in
            if switchOnTextRead, element == original, name == kAXValueAttribute {
                switchOnTextRead = false
                switchApp()
            }
            return readAttribute(name, element)
        }

        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: original)
        tree.set(kAXValueAttribute, on: original, to: "已有文字。" as CFString)
        let field = try #require(input.learningField(in: tree.app, isFrontmost: { isFrontmost }))
        let baseline = sampler.beforeInsertion(field)
        tree.set(kAXValueAttribute, on: original, to: ("已有文字。" + inserted) as CFString)
        sampler.didInsert(inserted, baseline: baseline)
        setup.advance(milliseconds: 60)
        #expect(setup.learning.activities.first?.event == .waitingForEdit)

        tree.set(kAXValueAttribute, on: original, to: ("已有文字。" + corrected) as CFString)
        sampler.keyboardActivity(isReturn: false)
        setup.advance(milliseconds: 200)
        #expect(setup.learning.status.queued == 0)

        if switchesDuringRead {
            switchOnTextRead = true
            setup.advance(milliseconds: 1_301)
        } else {
            switchApp()
            sampler.frontmostChanged()
        }
        #expect(setup.learning.status.queued == 1)
        #expect(setup.learning.activities.first?.trigger == .appSwitch)
        #if DEBUG
        #expect(setup.learning.activities.first?.comparison?.inserted == inserted)
        #expect(setup.learning.activities.first?.comparison?.edited == corrected)
        #endif

        setup.advance(milliseconds: 1_500)
        #expect(setup.learning.activities.filter { $0.event == .sampled }.count == 1)
    }

    @Test func returnSamplesEarlyAndClearingCannotCompareLaterText() {
        let early = Setup()
        early.sampler.didInsert("音频负荷用了六秒。", baseline: early.sampler.beforeInsertion(early.access))
        early.text = "已有文字。音频负荷用了六秒。"
        early.advance(milliseconds: 100)
        early.text = "已有文字。音频复核用了六秒。"
        early.sampler.keyboardActivity(isReturn: true)
        early.advance(milliseconds: 10)
        #expect(early.learning.status.queued == 1)

        let cleared = Setup()
        cleared.sampler.didInsert("音频负荷用了六秒。", baseline: cleared.sampler.beforeInsertion(cleared.access))
        cleared.text = "已有文字。音频负荷用了六秒。"
        cleared.advance(milliseconds: 100)
        cleared.text = ""
        cleared.sampler.keyboardActivity(isReturn: true)
        cleared.advance(milliseconds: 10)
        cleared.text = "音频复核用了六秒。"
        cleared.sampler.keyboardActivity(isReturn: false)
        cleared.advance(milliseconds: 1_600)
        #expect(cleared.learning.status.queued == 0)
        #expect(cleared.learning.activities.first?.event == .discarded(.emptyField))
        #expect(cleared.learning.activities.first?.trigger == .returnKey)
    }

    @Test func confirmsDraftEditsAtInsertionAndDropsAReplacedTargetBlock() {
        let setup = Setup()
        setup.sampler.recordDraftEdit(before: "音频负荷用了六秒。", after: "音频复核用了六秒。")
        #expect(setup.learning.status.queued == 0)

        setup.sampler.didInsert("音频复核用了六秒。", baseline: setup.sampler.beforeInsertion(setup.access))
        setup.text = "已有文字。音频复核用了六秒。"
        setup.advance(milliseconds: 100)
        #expect(setup.learning.status.queued == 1)
        #expect(setup.learning.activities.contains { $0.event == .queued && $0.source == .draft })

        setup.text = "已有文字。明天去爬山吧！"
        setup.sampler.keyboardActivity(isReturn: false)
        setup.advance(milliseconds: 1_600)
        #expect(setup.learning.status.queued == 1)
        #expect(setup.learning.activities.first?.event == .discarded(.replacedRegion))
    }
}

@MainActor private final class Setup {
    let scheduler = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
    let learning: DictationVocabularyLearning
    let sampler: VocabularyEditSampling
    let field = UUID()
    var reads = 0
    var text = "已有文字。"
    var reportsCaret = true

    init() {
        let memory = DictationVocabularyMemory(file: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
        learning = DictationVocabularyLearning(memory: memory)
        learning.configure(enabled: true, extract: nil)
        sampler = VocabularyEditSampling(learning: learning, scheduler: scheduler)
    }

    var access: VocabularyFieldAccess {
        .init(isFrontmost: { true }, snapshot: snapshot, snapshotAfterSwitch: snapshot)
    }

    private func snapshot() -> VocabularyFieldAccess.Read {
        reads += 1
        let selection = reportsCaret ? NSRange(location: text.utf16.count, length: 0) : nil
        return .success(.init(field: field, text: text, selection: selection))
    }

    func advance(milliseconds: Int) { scheduler.advanceTo(scheduler.now.addingTimeInterval(Double(milliseconds) / 1_000)) }
}
