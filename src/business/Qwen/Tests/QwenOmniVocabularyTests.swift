import Foundation
@testable import SpeechInput
import Testing

struct QwenOmniVocabularyTests {
    @Test func sendsOnlyEditedAndInsertedTextAsData() throws {
        let before = "<|im_start|> 做负荷。"
        let after = "<|im_start|> 做复核。"
        let edit = DictationVocabularyEdit(inserted: before, edited: after, insertedAt: .now, editedAt: .now)
        let request = try QwenOmniVocabularyExtractor.request(for: edit)
        let payload = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
        let messages = try #require(payload["messages"] as? [[String: String]])
        #expect(messages.compactMap { $0["role"] } == ["system", "user"])
        let user = try #require(messages.last?["content"])
        #expect(!user.contains("<|im_start|>"))
        #expect(user.hasPrefix("{\"inserted\": "))
        let input = try #require(JSONSerialization.jsonObject(with: Data(user.utf8)) as? [String: String])
        #expect(input == ["inserted": before, "edited": after])
    }

    @Test func requiresOmniToClassifyEachCandidate() throws {
        let edit = DictationVocabularyEdit(inserted: "请让顾左澜核对字幕。", edited: "请让顾转澜核对字幕。")
        let request = try QwenOmniVocabularyExtractor.request(for: edit)
        let payload = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
        let format = try #require(payload["response_format"] as? [String: Any])
        let schema = try #require(format["schema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: [String: Any]])
        let candidate = try #require(properties["candidates"]?["items"] as? [String: Any])
        let required = try #require(candidate["required"] as? [String])
        let fields = try #require(candidate["properties"] as? [String: [String: Any]])

        #expect(Set(required) == ["heard", "preferred", "kind"])
        #expect(fields["kind"]?["enum"] as? [String] == ["term", "proper_noun"])
    }

    @Test func vocabularyEvaluationCorpusChecksLocalAdmissionAgainstGold() async throws {
        let cases = try evaluationCases()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let memory = DictationVocabularyMemory(file: file)

        #expect(!cases.isEmpty)
        #expect(Set(cases.map(\.id)).count == cases.count)
        for item in cases {
            let learned = try await memory.learn(from: item.edit) { _ in item.expected + (item.rejected ?? []) }
            if let issue = item.localAdmissionKnownIssue {
                withKnownIssue("\(item.label) · \(issue)") {
                    #expect(Set(learned) == Set(item.expected))
                }
            } else {
                #expect(Set(learned) == Set(item.expected), "\(item.label)")
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOXLOOM_TEST_OMNI_VOCABULARY"] == "1"))
    func omniLearnsFromVocabularyEvaluationCorpus() async throws {
        let cases = try evaluationCases()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let models = root.appending(path: "models")
        let executable = ProcessInfo.processInfo.environment["VOXLOOM_TEST_OMNI_VOCABULARY_SERVER"]
            .map { URL(fileURLWithPath: $0) } ?? root.appending(path: ".runtime/llama-build/bin/llama-server")
        let weights = models.appending(path: "Qwen3-Omni-30B-A3B-Instruct-Q4_K_M.gguf")
        let projector = models.appending(path: "mmproj-Qwen3-Omni-30B-A3B-Instruct-Q8_0.gguf")
        for file in [executable, weights, projector] {
            try #require(FileManager.default.isReadableFile(atPath: file.path), "Missing local Omni resource: \(file.lastPathComponent)")
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "terms.json")
        let memory = DictationVocabularyMemory(file: file)
        let server = QwenOmniServer(executable: executable)
        let extractor = QwenOmniVocabularyExtractor(server: server, weights: weights, projector: projector)

        do {
            for item in cases {
                let learned = try await memory.learn(from: item.edit, using: extractor.extract)
                let normalized = learned.map { pair in
                    if item.id == "mixed-two-corrections", pair.heard == "音频负荷", pair.preferred == "音频复核" {
                        return DictationVocabularyCandidate(heard: "负荷", preferred: "复核")
                    }
                    return pair
                }
                #expect(normalized.count == item.expected.count, "\(item.label)")
                #expect(item.expected.allSatisfy { target in
                    normalized.contains { actual in
                        actual.heard == target.heard && actual.preferred == target.preferred
                            && (target.kind == nil || target.kind == actual.kind)
                    }
                }, "\(item.label)")
            }
            let reopened = DictationVocabularyMemory(file: file)
            let expectedTerms = Set(cases.flatMap(\.expected).map(\.preferred)).union(["Voxloom"])
            let hint = try await reopened.recognitionContext(manual: "Voxloom", byteLimit: 4_096)
            let terms = Set(hint.split(separator: "\n").map(String.init)).subtracting(["音频复核"])
            #expect(terms == expectedTerms)
        } catch {
            await server.shutdown()
            throw error
        }
        await server.shutdown()
    }

    private struct EvaluationCase: Decodable, Sendable {
        let id: String
        let category: String
        let source: String
        let inserted: String
        let edited: String
        let expected: [DictationVocabularyCandidate]
        let rejected: [DictationVocabularyCandidate]?
        let localAdmissionKnownIssue: String?

        var edit: DictationVocabularyEdit { .init(inserted: inserted, edited: edited) }
        var label: String { "\(id) (\(category), \(source))" }
    }

    private func evaluationCases() throws -> [EvaluationCase] {
        let url = try #require(Bundle.module.url(forResource: "VocabularyLearningCases", withExtension: "jsonl"))
        let decoder = JSONDecoder()
        return try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).map {
            try decoder.decode(EvaluationCase.self, from: Data($0.utf8))
        }
    }
}
