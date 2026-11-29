import Foundation
import SpeechInput
import Testing

struct DictationInsertedTextTrackingTests {
    @Test(arguments: [false, true])
    func recoversAnAnchoredInsertionThatWasEditedBeforeTheFirstReadback(reportsWrongCaret: Bool) throws {
        let field = UUID()
        let prefix = "既有前文。"
        let suffix = "既有后文。"
        let inserted = "请带回青菊。"
        let edited = "请带回青橘"
        let before = DictationInputSnapshot(field: field, text: prefix + suffix,
            selection: NSRange(location: reportsWrongCaret ? 0 : prefix.utf16.count, length: 0))
        let after = DictationInputSnapshot(field: field, text: prefix + edited + suffix)

        let tracking = try #require(DictationInsertedTextTracking(inserted: inserted, before: before, after: after))
        #expect(tracking.pendingEdit?.inserted == inserted)
        #expect(tracking.pendingEdit?.edited == edited)
    }

    @Test(arguments: ["完全改写了另一件事。", "请带回青菊！"])
    func doesNotRecoverARewriteOrFormattingOnlyChange(edited: String) {
        let field = UUID()
        let before = DictationInputSnapshot(field: field, text: "既有前文。")
        let after = DictationInputSnapshot(field: field, text: before.text + edited)

        #expect(DictationInsertedTextTracking(inserted: "请带回青菊。", before: before, after: after) == nil)
    }

    @Test func aSimilarSentenceDoesNotResolveAnAmbiguousInsertion() {
        let field = UUID()
        let before = DictationInputSnapshot(field: field, text: "请")
        let after = DictationInputSnapshot(field: field, text: "请带回青橘请")

        #expect(DictationInsertedTextTracking(inserted: "请带回青菊。", before: before, after: after) == nil)
    }

    @Test func keepsAWholeSelectionEditWithSeveralLocalCorrections() throws {
        let field = UUID()
        let inserted = "请核对青菊的记录，再将表格拿到楠站。"
        let edited = "请核对青橘的记录，再将表格拿到南站。"
        let before = DictationInputSnapshot(field: field, text: "")
        let after = DictationInputSnapshot(field: field, text: inserted,
            selection: NSRange(location: 0, length: inserted.utf16.count))
        var tracking = try #require(DictationInsertedTextTracking(inserted: inserted, before: before, after: after))

        tracking.observe(.init(field: field, text: edited))
        #expect(tracking.pendingEdit?.inserted == inserted)
        #expect(tracking.pendingEdit?.edited == edited)
    }

    @Test func usesTheOnlyVerifiedPasteLocationWhenTheFieldDoesNotExposeACaret() throws {
        let field = UUID()
        let before = DictationInputSnapshot(field: field, text: "前文。后文。")
        let after = DictationInputSnapshot(field: field, text: "前文。音频负荷用了六秒。后文。")
        var tracker = try #require(DictationInsertedTextTracking(inserted: "音频负荷用了六秒。", before: before, after: after))
        tracker.observe(.init(field: field, text: "前文。音频复核用了六秒。后文。"))

        #expect(tracker.pendingSample?.inserted == "音频负荷用了六秒。")
        #expect(tracker.pendingSample?.edited == "音频复核用了六秒。")
    }

    @Test func aPostPasteCaretDisambiguatesIdenticalTextAndASelectedReplacement() {
        let field = UUID()
        let repeatedBefore = DictationInputSnapshot(field: field, text: "甲甲")
        let repeatedAfter = DictationInputSnapshot(field: field, text: "甲甲甲")
        #expect(DictationInsertedTextTracking(inserted: "甲", before: repeatedBefore, after: repeatedAfter) == nil)
        let caretAfter = DictationInputSnapshot(field: field, text: repeatedAfter.text, selection: NSRange(location: 2, length: 0))
        #expect(DictationInsertedTextTracking(inserted: "甲", before: repeatedBefore, after: caretAfter) != nil)

        let before = DictationInputSnapshot(field: field, text: "🙂旧词。")
        let after = DictationInputSnapshot(field: field, text: "🙂新词汇。", selection: NSRange(location: 5, length: 0))
        #expect(DictationInsertedTextTracking(inserted: "新词汇", before: before, after: after) != nil)
    }

    @Test func keepsACompleteShortNameCorrectionButRejectsAnUnrelatedReplacement() throws {
        let field = UUID()
        let before = DictationInputSnapshot(field: field, text: "", selection: NSRange(location: 0, length: 0))
        let after = DictationInputSnapshot(field: field, text: "陈以琳。", selection: NSRange(location: 4, length: 0))
        let tracker = try #require(DictationInsertedTextTracking(inserted: after.text, before: before, after: after))

        var nameCorrection = tracker
        nameCorrection.observe(.init(field: field, text: "程宜霖"))
        let edit = try #require(nameCorrection.pendingEdit)
        #expect(edit.inserted == "陈以琳。")
        #expect(edit.edited == "程宜霖")

        var unrelated = tracker
        unrelated.observe(.init(field: field, text: "去开会"))
        #expect(!unrelated.isTracking)
        #expect(unrelated.pendingSample == nil)
    }

    @Test func continuationAndPrefixEditsStayOutsideTheTrackedDictation() throws {
        let field = UUID()
        let before = DictationInputSnapshot(field: field, text: "🙂已有：", selection: NSRange(location: 5, length: 0))
        let inserted = "请做音频负荷。"
        let insertedAt = Date(timeIntervalSince1970: 100)
        let editedAt = Date(timeIntervalSince1970: 110)
        var tracking = try #require(DictationInsertedTextTracking(inserted: inserted, before: before,
            after: .init(field: field, text: "🙂已有：请做音频负荷。", selection: NSRange(location: 12, length: 0), observedAt: insertedAt)))

        tracking.observe(.init(field: field, text: "🙂已有：请做音频负荷。下一步看监控。"))
        #expect(tracking.pendingEdit == nil)

        tracking.observe(.init(field: field, text: "🙂已有前文：请做音频负荷。下一步看监控。"))
        #expect(tracking.pendingEdit == nil)

        tracking.observe(.init(field: field, text: "🙂已有前文：请做音频复核。下一步看监控。", observedAt: editedAt))
        let edit = try #require(tracking.pendingEdit)
        #expect(edit.inserted == inserted)
        #expect(edit.edited == "请做音频复核。")
        #expect(edit.insertedAt == insertedAt)
        #expect(edit.editedAt == editedAt)

        tracking.observe(.init(field: field, text: "🙂已有前文：请做音频负荷。下一步看监控。"))
        #expect(tracking.pendingEdit == nil)
    }

    @Test func offersAnIsolatedNameToOmniWhenTheWholeSelectionIsReplaced() throws {
        let field = UUID()
        let misheard = "顾左澜"
        let corrected = "顾转澜"
        let before = DictationInputSnapshot(field: field, text: "")
        let after = DictationInputSnapshot(field: field, text: misheard, selection: NSRange(location: 0, length: 3))
        var tracking = try #require(DictationInsertedTextTracking(inserted: misheard, before: before, after: after))

        tracking.observe(.init(field: field, text: corrected))
        let edit = try #require(tracking.pendingSample)
        #expect(edit.inserted == misheard)
        #expect(edit.edited == corrected)
    }

    @Test func fieldSwitchAndClearingEndTracking() throws {
        let field = UUID()
        let before = DictationInputSnapshot(field: field, text: "", selection: NSRange(location: 0, length: 0))
        let after = DictationInputSnapshot(field: field, text: "请负荷。")
        let original = try #require(DictationInsertedTextTracking(inserted: after.text, before: before, after: after))
        var switched = original
        switched.observe(.init(field: UUID(), text: "请复核。"))
        switched.observe(.init(field: field, text: "请复核。"))
        #expect(!switched.isTracking)
        #expect(switched.pendingEdit == nil)

        var cleared = original
        cleared.observe(.init(field: field, text: ""))
        cleared.observe(.init(field: field, text: "请复核。"))
        #expect(!cleared.isTracking)
        #expect(cleared.pendingEdit == nil)
    }

    @Test func verifiesSelectedReplacementAndUsesSelectionToResolveRepeatedWords() throws {
        let field = UUID()
        let before = DictationInputSnapshot(field: field, text: "选中文字负荷",
                                            selection: NSRange(location: 0, length: 4))
        let wrongPlace = DictationInputSnapshot(field: field, text: "选中文字负荷负荷")
        #expect(DictationInsertedTextTracking(inserted: "负荷", before: before, after: wrongPlace) == nil)

        let rightPlace = DictationInputSnapshot(field: field, text: "负荷负荷",
                                                selection: NSRange(location: 2, length: 2))
        var tracking = try #require(DictationInsertedTextTracking(inserted: "负荷", before: before, after: rightPlace))
        tracking.observe(.init(field: field, text: "负荷复核"))
        #expect(tracking.pendingEdit == nil)
        #expect(tracking.isTracking)
    }
}
