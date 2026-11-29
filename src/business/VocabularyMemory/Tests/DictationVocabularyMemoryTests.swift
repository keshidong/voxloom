import Foundation
import SpeechInput
import Testing

struct DictationVocabularyMemoryTests {
    @Test func learnedWordIsAvailableForLaterRecognitionAndAfterRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "words.json")
        let edit = DictationVocabularyEdit(inserted: "请做一次音频负荷，再整理结果。", edited: "请做一次音频复核，再整理结果。")
        let pair = DictationVocabularyCandidate(heard: "负荷", preferred: "复核")
        let memory = DictationVocabularyMemory(file: file)

        #expect(try await memory.learn(from: edit, using: { _ in [pair] }) == [pair])

        let reopened = DictationVocabularyMemory(file: file)
        #expect(try await reopened.recognitionContext(manual: "Voxloom", byteLimit: 24) == "Voxloom\n复核")
        let saved = try await reopened.recentEntries()
        #expect(saved.first?.occurrences.first?.context?.inserted == edit.inserted)
    }

    @Test func learnsTheWholeNameWhenRemovingTrailingPunctuationInTheSameEdit() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let candidate = DictationVocabularyCandidate(heard: "陈以琳", preferred: "程宜霖")
        let edit = DictationVocabularyEdit(inserted: "陈以琳。", edited: "程宜霖")

        #expect(try await memory.learn(from: edit, using: { _ in [candidate] }) == [candidate])
    }

    @Test func remembersTheCompleteProperNounWhenOneSyllableIsMisheard() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let proposal = try JSONDecoder().decode(DictationVocabularyCandidate.self, from:
            Data(#"{"heard":"顾左澜","preferred":"顾转澜","kind":"proper_noun"}"#.utf8))
        let edit = DictationVocabularyEdit(inserted: "请让顾左澜核对字幕。", edited: "请让顾转澜核对字幕。")
        let memory = DictationVocabularyMemory(file: file)

        #expect(try await memory.learn(from: edit, using: { _ in [proposal] }) == [proposal])
        let reopened = DictationVocabularyMemory(file: file)
        #expect(try await reopened.recognitionContext(manual: "", byteLimit: 32) == "顾转澜")
        #expect(try await reopened.recentEntries().first?.candidate.kind == .properNoun)
    }

    @Test func stillRejectsDistantTermsAndUnrelatedNames() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let before = "请让顾左澜核对字幕。"
        let local = DictationVocabularyEdit(inserted: before, edited: "请让顾转澜核对字幕。")
        let rewritten = DictationVocabularyEdit(inserted: before, edited: "策划组的顾转澜确认预算。")
        let changedPerson = DictationVocabularyEdit(inserted: before, edited: "请让梁新澜核对字幕。")
        let name = DictationVocabularyCandidate(heard: "顾左澜", preferred: "顾转澜", kind: .properNoun)

        #expect(try await memory.learn(from: local) { _ in
            [.init(heard: name.heard, preferred: name.preferred, kind: .term)]
        }.isEmpty)
        #expect(try await memory.learn(from: rewritten, using: { _ in [name] }).isEmpty)
        #expect(try await memory.learn(from: changedPerson) { _ in
            [.init(heard: name.heard, preferred: "梁新澜", kind: .properNoun)]
        }.isEmpty)
        #expect(try await memory.recentEntries().isEmpty)
    }

    @Test func classifyingAnExistingPairKeepsItsOccurrences() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let old = DictationVocabularyCandidate(heard: "陈以琳", preferred: "程宜霖")
        let classified = DictationVocabularyCandidate(heard: old.heard, preferred: old.preferred, kind: .properNoun)
        let edit = DictationVocabularyEdit(inserted: "请陈以琳回复。", edited: "请程宜霖回复。")
        try await DictationVocabularyMemory(file: file).learn(from: edit, using: { _ in [old] })

        let reopened = DictationVocabularyMemory(file: file)
        #expect(try await reopened.learn(from: edit, using: { _ in [old, classified] }) == [classified])
        try await reopened.learn(from: edit, using: { _ in [old] })
        let entries = try await reopened.recentEntries()
        #expect(entries.map(\.candidate) == [classified])
        #expect(entries.first?.count == 3)
    }

    @Test func rejectsModelTermsOutsideTheActualEdit() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let edit = DictationVocabularyEdit(inserted: "再核对负荷和复核的记录，结束后打包。", edited: "再核对负荷和复核的记录，结束后发布。")

        let learned = try await memory.learn(from: edit) { _ in [
            .init(heard: "负荷", preferred: "复核"),
            .init(heard: "打包", preferred: "上线"),
        ] }

        #expect(learned.isEmpty)
        #expect(try await memory.recognitionContext(manual: "", byteLimit: 32).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func rejectsTermsThatComeFromDifferentEditLocations() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let edit = DictationVocabularyEdit(inserted: "先看负荷，然后再看旧日志。", edited: "先看效率，然后再看复核。")

        let learned = try await memory.learn(from: edit) { _ in [.init(heard: "负荷", preferred: "复核")] }

        #expect(learned.isEmpty)
    }

    @Test func rejectsCoincidentalNearSoundsInAnUnrelatedRewrite() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let examples: [(String, String, DictationVocabularyCandidate)] = [
            ("值班员记录服务器负荷曲线。", "剪辑师准备复核视频字幕。", .init(heard: "负荷", preferred: "复核")),
            ("请帮我统计机器负荷，最后把数据发群里。", "请帮我准备合同复核，下午跟客户开会。", .init(heard: "负荷", preferred: "复核")),
            ("Engine X powers the prototype aircraft.", "Configure Nginx as a reverse proxy.", .init(heard: "Engine X", preferred: "Nginx")),
        ]
        for (before, after, proposal) in examples {
            let edit = DictationVocabularyEdit(inserted: before, edited: after)
            #expect(try await memory.learn(from: edit, using: { _ in [proposal] }).isEmpty, "\(before) → \(after)")
        }
        #expect(try await memory.recentEntries().isEmpty)
    }

    @Test func learnsALocalCorrectionEvenWithUnrelatedEditsElsewhere() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let edit = DictationVocabularyEdit(inserted: "先整理字幕工作。音频负荷需要六秒。然后把日志发群里。",
                                           edited: "新计划加一轮审核。音频复核需要六秒。确认后就剪片。")
        let proposal = DictationVocabularyCandidate(heard: "负荷", preferred: "复核")

        #expect(try await memory.learn(from: edit, using: { _ in [proposal] }) == [proposal])
    }

    @Test func skipsChangedNumbersAndClearlyUnrelatedMandarinSounds() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let edit = DictationVocabularyEdit(inserted: "请把方案发给研发组，端口设为 8080。",
                                           edited: "请把方案发给设计组，端口设为 9090。")

        let learned = try await memory.learn(from: edit) { _ in [
            .init(heard: "研发组", preferred: "设计组"),
            .init(heard: "8080", preferred: "9090"),
        ] }

        #expect(learned.isEmpty)
    }

    @Test func skipsOrdinaryRewritesAndUnitFormattingEvenWhenTheModelProposesThem() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let examples: [(String, String, String, String)] = [
            ("This configuration runs quickly.", "This setup is highly efficient.", "configuration", "setup"),
            ("这个处理很快。", "这个处理效率很高。", "很快", "很高"),
            ("复核用了六秒钟。", "复核用了 6 秒。", "六秒钟", "6 秒"),
        ]
        for (before, after, heard, preferred) in examples {
            let edit = DictationVocabularyEdit(inserted: before, edited: after)
            let learned = try await memory.learn(from: edit) { _ in [.init(heard: heard, preferred: preferred)] }
            #expect(learned.isEmpty)
        }
    }

    @Test func prioritizesRepeatedTermsWithoutDisplacingManualHints() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let edit = DictationVocabularyEdit(inserted: "先验正，再负荷。", edited: "先验证，再复核。")
        let validation = DictationVocabularyCandidate(heard: "验正", preferred: "验证")
        let review = DictationVocabularyCandidate(heard: "负荷", preferred: "复核")
        try await memory.learn(from: edit) { _ in [validation, validation, review] }
        try await memory.learn(from: edit) { _ in [validation] }

        #expect(try await memory.recognitionContext(manual: "Git", byteLimit: 10) == "Git\n验证")
        #expect(try await memory.recognitionContext(manual: "验证", byteLimit: 13) == "验证\n复核")
        #expect(try await memory.recognitionContext(manual: "语音", byteLimit: 5) == "语")
        #expect(try await memory.recognitionContext(manual: "Core Audio，验证", byteLimit: 26) == "Core Audio, 验证, 复核")
        #expect(try await memory.recognitionContext(manual: "飞书文档, Core Audio", byteLimit: 16) == "飞书文档")
    }

    @Test func retainsInsertionTimeAndListsRecentlyLearnedTermsFirst() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let firstDate = Date(timeIntervalSince1970: 100)
        let secondDate = Date(timeIntervalSince1970: 200)
        let thirdDate = Date(timeIntervalSince1970: 300)
        let review = DictationVocabularyCandidate(heard: "负荷", preferred: "复核")
        let validation = DictationVocabularyCandidate(heard: "验正", preferred: "验证")
        let edit = DictationVocabularyEdit(inserted: "请负荷后验正。", edited: "请复核后验证。")

        try await DictationVocabularyMemory(file: file, now: { firstDate }).learn(from: edit) { _ in [review] }
        try await DictationVocabularyMemory(file: file, now: { secondDate }).learn(from: edit) { _ in [validation] }
        let memory = DictationVocabularyMemory(file: file, now: { thirdDate })
        try await memory.learn(from: edit) { _ in [review] }

        let entries = try await memory.recentEntries()
        #expect(entries.map(\.candidate) == [review, validation])
        let updated = try #require(entries.first)
        #expect(updated.firstLearnedAt == firstDate)
        #expect(updated.lastLearnedAt == thirdDate)
        #expect(updated.count == 2)
        #expect(updated.occurrences.map(\.editedAt) == [firstDate, thirdDate])
    }

    @Test func savesBothTextVersionsAndEventTimesForLaterReview() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)
        let insertion = Date(timeIntervalSince1970: 100)
        let correction = Date(timeIntervalSince1970: 110)
        let edit = DictationVocabularyEdit(inserted: "先做音频负荷，再交接。", edited: "先做音频复核，再交接。",
                                           insertedAt: insertion, editedAt: correction)
        let sent = try JSONEncoder().encode(edit)
        let fields = try #require(JSONSerialization.jsonObject(with: sent) as? [String: String])
        #expect(fields == ["inserted": edit.inserted, "edited": edit.edited])
        try await memory.learn(from: edit) { _ in [.init(heard: "负荷", preferred: "复核")] }

        let entries = try await memory.recentEntries()
        let occurrence = try #require(entries.first?.occurrences.first)
        #expect(occurrence.insertedAt == insertion)
        #expect(occurrence.editedAt == correction)

        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        let savedRows = try #require(saved as? [[String: Any]])
        let savedOccurrences = try #require(savedRows.first?["occurrences"] as? [[String: Any]])
        let context = savedOccurrences.first?["context"] as? [String: String]
        #expect(context == ["inserted": edit.inserted, "edited": edit.edited])
    }

    @Test func opensAnOlderVocabularyWithoutInventingContext() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let older = """
            [{"candidate":{"heard":"负荷","preferred":"复核"},
              "occurrences":[{"insertedAt":100,"editedAt":110}],
              "firstLearnedAt":110,"lastLearnedAt":110}]
            """
        try Data(older.utf8).write(to: file)
        let memory = DictationVocabularyMemory(file: file)

        let entries = try await memory.recentEntries()
        #expect(entries.first?.count == 1)
        #expect(entries.first?.occurrences.first?.context == nil)
        #expect(try await memory.recognitionContext(manual: "", byteLimit: 512) == "复核")
    }
}
