import ApplicationServices
import AppKit
import Testing
@testable import SpeechInput
@testable import VoxloomDesktop

@MainActor struct VocabularyDataWindowTests {
    @Test(.timeLimit(.minutes(1))) func showsBothVersionsOfEachSavedCorrection() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let earlier = DictationVocabularyEdit(inserted: "音频负荷之后交接。", edited: "音频复核之后交接。",
                                              editedAt: Date(timeIntervalSince1970: 100))
        let latest = DictationVocabularyEdit(inserted: "明早先做音频负荷。", edited: "明早先做音频复核。",
                                             editedAt: Date(timeIntervalSince1970: 200))
        for edit in [earlier, latest] {
            try await memory.learn(from: edit) { _ in [.init(heard: "负荷", preferred: "复核")] }
        }
        var history: NSWindowController?
        let words = VocabularyDataWindow(page: .vocabulary) { history = $0 }
        let window = try #require(words.window)
        let content = try #require(window.contentView)
        let button = try #require(content.subviews.compactMap { $0 as? NSButton }.first { $0.title == "查看记录…" })
        let tables = content.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }
        let table = try #require(tables.first)
        let learning = DictationVocabularyLearning(memory: DictationVocabularyMemory(file: file))
        let (updates, loaded) = AsyncStream<Void>.makeStream()
        learning.onChange = { loaded.yield() }
        var changes = updates.makeAsyncIterator()
        _ = await changes.next()
        words.render(learning)
        #expect(!button.isEnabled)

        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        #expect(button.isEnabled)
        button.performClick(nil)
        #expect(history?.window?.title == "「复核」的学习记录")
        let historyContent = try #require(history?.window?.contentView)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(historyContent)
        let pickers = views.compactMap { $0 as? NSPopUpButton }
        let picker = try #require(pickers.first)
        let texts = views.compactMap { $0 as? NSTextView }
        #expect(picker.numberOfItems == 2)
        #expect(Set(texts.map(\.string)) == [latest.inserted, latest.edited])

        picker.selectItem(at: 1)
        _ = picker.sendAction(picker.action, to: picker.target)
        #expect(Set(texts.map(\.string)) == [earlier.inserted, earlier.edited])
    }

    @Test(.timeLimit(.minutes(1))) func deletingASelectedWordRemovesItsAliasesFromNextASRContext() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        for (heard, preferred) in [("负荷", "复核"), ("付核", "复核"), ("验正", "验证")] {
            let edit = DictationVocabularyEdit(inserted: "请\(heard)文本。", edited: "请\(preferred)文本。")
            try await memory.learn(from: edit) { _ in [.init(heard: heard, preferred: preferred)] }
        }
        let words = VocabularyDataWindow(page: .vocabulary)
        let content = try #require(words.window?.contentView)
        let button = try #require(content.subviews.compactMap { $0 as? NSButton }.first { $0.title == "删除所选词" })
        let tables = content.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }
        let table = try #require(tables.first)
        let learning = DictationVocabularyLearning(memory: memory)
        defer { learning.onChange = nil }
        learning.configure(enabled: true, extract: nil)
        let (updates, changed) = AsyncStream<Void>.makeStream()
        learning.onChange = {
            words.render(learning)
            changed.yield()
        }
        var changes = updates.makeAsyncIterator()
        _ = await changes.next()

        #expect(words.rows.count == 3)
        #expect(!button.isEnabled)
        let selected = try #require(words.rows.firstIndex { $0[0] == "负荷" })
        table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
        #expect(button.isEnabled)
        button.performClick(nil)
        _ = await changes.next()

        #expect(words.rows.count == 1)
        #expect(words.rows.first?[1] == "验证")
        #expect(!button.isEnabled)
        #expect(learning.recognitionContext(manual: "Voxloom", byteLimit: 512) == "Voxloom\n验证")
        #expect(learning.recognitionContext(manual: "复核", byteLimit: 512) == "复核\n验证")
        let reopened = DictationVocabularyMemory(file: file)
        #expect(try await reopened.recentEntries().map(\.candidate.preferred) == ["验证"])
    }

    #if DEBUG
    @Test func aReadbackFailureShowsWhichAccessibilityAttributesFailed() {
        _ = NSApplication.shared
        let tree = TextInputFocusFixture()
        let editor = tree.element(role: kAXTextAreaRole)
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: editor)
        tree.set(kAXValueAttribute, on: editor, to: NSNumber(value: 1))
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        let learning = DictationVocabularyLearning(memory: DictationVocabularyMemory(file: file))
        learning.configure(enabled: true, extract: nil)
        let sampler = VocabularyEditSampling(learning: learning)
        let baseline = sampler.beforeInsertion(tree.input.learningField(in: tree.app, isFrontmost: { true }))
        sampler.didInsert("音频负荷。", baseline: baseline)

        let activity = VocabularyDataWindow(page: .activity)
        activity.render(learning)
        #expect(activity.rows.first?.last == "跳过 · 粘贴前无法读取目标文本")
        #expect(activity.displayedComparison?.before.contains("AXValue：类型不符") == true)
        #expect(activity.displayedComparison?.before.contains("AXNumberOfCharacters：不支持") == true)
        #expect(activity.displayedComparison?.before.contains("音频负荷") == false)
    }
    #endif

    @Test func settingsEnableLearningAndBothViewsShowItsResults() async throws {
        _ = NSApplication.shared
        let settings = SettingsWindow(settings: .init(), supportsOmni: true)
        var selected: DictationSettings?
        settings.onChange = { selected = $0 }
        #expect(settings.automaticVocabulary.state == .off)
        settings.automaticVocabulary.performClick(nil)
        let chosen = try #require(selected)
        #expect(chosen.learnsVocabulary)
        #expect(chosen.omniDownloadGroup == DictationCorrectionModel.omni.downloadGroup)

        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let learning = DictationVocabularyLearning(memory: DictationVocabularyMemory(file: file))
        learning.configure(enabled: true, extract: { _ in [.init(heard: "负荷", preferred: "复核")] })
        let edit = DictationVocabularyEdit(inserted: "音频负荷用了六秒。", edited: "音频复核用了六秒。")
        learning.record(.sampled, source: .draft, trigger: .draftInsertion, comparison: edit)
        learning.enqueue(edit, source: .draft, trigger: .draftInsertion)
        await learning.waitForCurrentAnalysis()

        let words = VocabularyDataWindow(page: .vocabulary)
        let activity = VocabularyDataWindow(page: .activity)
        words.render(learning)
        activity.render(learning)

        #expect(words.rows.count == 1)
        #expect(words.rows.first?.prefix(3).elementsEqual(["负荷", "复核", "1"]) == true)
        #expect(activity.rows.contains { $0.last == "已读取编辑快照" })
        #expect(activity.rows.contains { $0.last == "已记下 1 个词对" })
        #expect(activity.rows.first?.contains("确认插入") == true)
        #if DEBUG
        #expect(activity.displayedComparison?.before == edit.inserted)
        #expect(activity.displayedComparison?.after == edit.edited)
        #endif

        learning.record(.discarded(.emptyField), source: .targetField, trigger: .returnKey)
        let skipped = VocabularyDataWindow(page: .activity)
        skipped.render(learning)
        #expect(skipped.rows.first?.contains("Enter") == true)
        #expect(skipped.rows.first?.last == "跳过 · 输入框已清空")
        #expect(skipped.displayedComparison?.before == "此事件没有可比较的前文。")
    }
}
