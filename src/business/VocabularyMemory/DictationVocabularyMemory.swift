import Foundation

public struct DictationVocabularyEdit: Encodable, Sendable {
    public let inserted: String
    public let edited: String
    public let insertedAt: Date?
    public let editedAt: Date?

    private enum CodingKeys: String, CodingKey { case inserted, edited }

    public init(inserted: String, edited: String, insertedAt: Date? = nil, editedAt: Date? = nil) {
        self.inserted = inserted
        self.edited = edited
        self.insertedAt = insertedAt
        self.editedAt = editedAt
    }

    var canAnalyze: Bool {
        inserted != edited && Self.hasText(inserted) && Self.hasText(edited)
    }

    private static func hasText(_ value: String) -> Bool {
        value.utf8.count <= 4_096 && value.contains { !$0.isWhitespace }
    }
}

public struct DictationVocabularyCandidate: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case term
        case properNoun = "proper_noun"
    }

    public let heard: String
    public let preferred: String
    /// Legacy entries have no classification.
    public let kind: Kind?

    public init(heard: String, preferred: String, kind: Kind? = nil) {
        self.heard = heard
        self.preferred = preferred
        self.kind = kind
    }

    fileprivate func matchesTerms(_ other: Self) -> Bool {
        heard == other.heard && preferred == other.preferred
    }
}

public struct DictationVocabularyEntry: Codable, Sendable {
    public let candidate: DictationVocabularyCandidate
    public let occurrences: [DictationVocabularyOccurrence]
    public let firstLearnedAt: Date
    public let lastLearnedAt: Date
    public var count: Int { occurrences.count }
}

public struct DictationVocabularyOccurrence: Codable, Equatable, Sendable {
    public struct Context: Codable, Equatable, Sendable {
        public let inserted: String
        public let edited: String
    }

    public let insertedAt: Date
    public let editedAt: Date
    /// Older occurrences include timestamps alone.
    public let context: Context?
}

public actor DictationVocabularyMemory {
    public typealias Extract = @Sendable (DictationVocabularyEdit) async throws -> [DictationVocabularyCandidate]

    struct Snapshot: Sendable {
        let entries: [DictationVocabularyEntry]
        let revision: Int
    }

    private let file: URL
    private let now: @Sendable () -> Date
    private var revision = 0
    private var removedThrough: [String: ContinuousClock.Instant] = [:]

    public init(file: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.file = file
        self.now = now
    }

    public func recentEntries() throws -> [DictationVocabularyEntry] {
        try load().sorted { $0.lastLearnedAt > $1.lastLearnedAt }
    }

    func snapshot() throws -> Snapshot {
        .init(entries: try recentEntries(), revision: revision)
    }

    func removePreferredTerm(_ preferred: String) throws -> Snapshot {
        let entries = try recentEntries()
        let key = preferred.lowercased()
        let remaining = entries.filter { $0.candidate.preferred.lowercased() != key }
        if remaining.count != entries.count {
            try save(remaining)
            removedThrough[key] = .now
        }
        return .init(entries: remaining, revision: revision)
    }

    /// The caller invokes this after the edit is stable and local inference is idle.
    @discardableResult
    public func learn(from edit: DictationVocabularyEdit, using extract: Extract) async throws -> [DictationVocabularyCandidate] {
        try await learn(from: edit, submittedAt: .now, using: extract)
    }

    func learn(from edit: DictationVocabularyEdit, submittedAt: ContinuousClock.Instant,
               using extract: Extract) async throws -> [DictationVocabularyCandidate] {
        try Task.checkCancellation()
        guard edit.canAnalyze else { return [] }
        let changes = EditChanges(edit)
        guard changes.hasReplacement else { return [] }
        let proposed = try await extract(edit)
        try Task.checkCancellation()
        var candidates: [DictationVocabularyCandidate] = []
        for candidate in proposed {
            if let removed = removedThrough[candidate.preferred.lowercased()], submittedAt <= removed { continue }
            guard VocabularyTermEvidence.isPlausibleCorrection(candidate), changes.includes(candidate, in: edit) else { continue }
            if let index = candidates.firstIndex(where: { $0.matchesTerms(candidate) }) {
                if candidate.kind == .properNoun { candidates[index] = candidate }
            } else {
                candidates.append(candidate)
            }
        }
        guard !candidates.isEmpty else { return [] }

        var entries = try load()
        let learnedAt = edit.editedAt ?? now()
        let occurrence = DictationVocabularyOccurrence(insertedAt: edit.insertedAt ?? learnedAt, editedAt: learnedAt,
            context: .init(inserted: edit.inserted, edited: edit.edited))
        for candidate in candidates {
            if let index = entries.firstIndex(where: { $0.candidate.matchesTerms(candidate) }) {
                let old = entries[index]
                let classified = old.candidate.kind == .properNoun || candidate.kind == nil ? old.candidate : candidate
                entries[index] = .init(candidate: classified, occurrences: old.occurrences + [occurrence],
                                       firstLearnedAt: min(old.firstLearnedAt, learnedAt), lastLearnedAt: max(old.lastLearnedAt, learnedAt))
            } else {
                entries.append(.init(candidate: candidate, occurrences: [occurrence], firstLearnedAt: learnedAt, lastLearnedAt: learnedAt))
            }
        }
        entries.sort {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.lastLearnedAt != $1.lastLearnedAt { return $0.lastLearnedAt > $1.lastLearnedAt }
            if $0.candidate.preferred != $1.candidate.preferred { return $0.candidate.preferred < $1.candidate.preferred }
            return $0.candidate.heard < $1.candidate.heard
        }
        try Task.checkCancellation()
        try save(entries)
        return candidates
    }

    public func recognitionContext(manual: String, byteLimit: Int) throws -> String {
        let learned = Self.rankedTerms(from: try load())
        return Self.recognitionContext(manual: manual, rankedTerms: learned, byteLimit: byteLimit)
    }

    nonisolated static func rankedTerms(from entries: [DictationVocabularyEntry]) -> [String] {
        entries.sorted(by: preferredOrder).map(\.candidate.preferred)
    }

    nonisolated static func recognitionContext(manual: String, rankedTerms: [String], byteLimit: Int) -> String {
        guard byteLimit > 0 else { return "" }
        if let hints = DictationVocabularyList(manual) {
            return hints.formatted(byteLimit: byteLimit, appending: rankedTerms)
        }
        var result = ""
        var availableBytes = byteLimit
        for character in manual {
            let bytes = character.utf8.count
            guard bytes <= availableBytes else { return result }
            result.append(character)
            availableBytes -= bytes
        }
        var included = Set(manual.split { $0.isWhitespace || ",，、;；".contains($0) }.map { $0.lowercased() })
        for term in rankedTerms {
            let bytes = term.utf8.count + (result.isEmpty ? 0 : 1)
            guard bytes <= availableBytes, included.insert(term.lowercased()).inserted else { continue }
            if !result.isEmpty { result.append("\n") }
            result.append(term)
            availableBytes -= bytes
        }
        return result
    }

    private nonisolated static func preferredOrder(_ left: DictationVocabularyEntry, _ right: DictationVocabularyEntry) -> Bool {
        if left.count != right.count { return left.count > right.count }
        if left.lastLearnedAt != right.lastLearnedAt { return left.lastLearnedAt > right.lastLearnedAt }
        return left.candidate.preferred < right.candidate.preferred
    }

    private func load() throws -> [DictationVocabularyEntry] {
        do {
            return try JSONDecoder().decode([DictationVocabularyEntry].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    private func save(_ entries: [DictationVocabularyEntry]) throws {
        let files = FileManager.default
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(entries).write(to: file, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        revision += 1
    }
}

struct EditChanges {
    private struct Replacement {
        let before: Range<Int>
        let after: Range<Int>

        func isCovered(by heard: Range<Int>, and preferred: Range<Int>) -> Bool {
            heard.lowerBound <= before.lowerBound && before.upperBound <= heard.upperBound
                && preferred.lowerBound <= after.lowerBound && after.upperBound <= preferred.upperBound
        }
    }

    private let replacements: [Replacement]

    var hasReplacement: Bool { !replacements.isEmpty }

    init(_ edit: DictationVocabularyEdit) {
        let original = Array(edit.inserted)
        let revised = Array(edit.edited)
        var removed = IndexSet()
        var inserted = IndexSet()
        for change in revised.difference(from: original) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }

        var replacements: [Replacement] = []
        let beforeCount = original.count
        let afterCount = revised.count
        var before = 0
        var after = 0
        while before < beforeCount || after < afterCount {
            let beforeStart = before
            let afterStart = after
            while removed.contains(before) { before += 1 }
            while inserted.contains(after) { after += 1 }
            if before > beforeStart, after > afterStart {
                let source = Self.trimmedReplacement(beforeStart..<before, in: original)
                let target = Self.trimmedReplacement(afterStart..<after, in: revised)
                if !source.isEmpty, !target.isEmpty { replacements.append(Replacement(before: source, after: target)) }
            }
            guard before < beforeCount, after < afterCount else { break }
            // Both offsets now point to the next unchanged character in the alignment.
            before += 1
            after += 1
        }
        self.replacements = replacements
    }

    private static func trimmedReplacement(_ range: Range<Int>, in text: [Character]) -> Range<Int> {
        var start = range.lowerBound
        var end = range.upperBound
        while start < end, text[start].isWhitespace || text[start].isPunctuation { start += 1 }
        while end > start, text[end - 1].isWhitespace || text[end - 1].isPunctuation { end -= 1 }
        return start..<end
    }

    func includes(_ candidate: DictationVocabularyCandidate, in edit: DictationVocabularyEdit) -> Bool {
        let before = Self.occurrences(of: candidate.heard, in: edit.inserted)
        let after = Self.occurrences(of: candidate.preferred, in: edit.edited)
        let original = Array(edit.inserted)
        let edited = Array(edit.edited)
        return before.contains { heard in
            after.contains { preferred in
                Self.hasContext(around: heard, in: original, and: preferred, in: edited)
                    && replacements.contains { $0.isCovered(by: heard, and: preferred) }
            }
        }
    }

    private static func hasContext(around heard: Range<Int>, in original: [Character],
                                   and preferred: Range<Int>, in edited: [Character]) -> Bool {
        let originalPrefix = original[..<heard.lowerBound]
        let originalSuffix = original[heard.upperBound...]
        let editedPrefix = edited[..<preferred.lowerBound]
        let editedSuffix = edited[preferred.upperBound...]
        let before = zip(originalPrefix.reversed(), editedPrefix.reversed()).prefix { $0 == $1 }
        let after = zip(originalSuffix, editedSuffix).prefix { $0 == $1 }
        if before.contains(where: { isContent($0.0) }) || after.contains(where: { isContent($0.0) }) {
            return true
        }
        // A selected word can be dictated and corrected on its own.
        return [originalPrefix, originalSuffix, editedPrefix, editedSuffix].allSatisfy { !$0.contains(where: isContent) }
    }

    private static func isContent(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    private static func occurrences(of term: String, in text: String) -> [Range<Int>] {
        var matches: [Range<Int>] = []
        var start = text.startIndex
        while let occurrence = text.range(of: term, options: .literal, range: start..<text.endIndex) {
            if isCompleteWord(at: occurrence, in: text) {
                let lower = text.distance(from: text.startIndex, to: occurrence.lowerBound)
                let upper = text.distance(from: text.startIndex, to: occurrence.upperBound)
                matches.append(lower..<upper)
            }
            start = occurrence.upperBound
        }
        return matches
    }

    private static func isCompleteWord(at range: Range<String.Index>, in text: String) -> Bool {
        let first = text[range.lowerBound]
        let last = text[text.index(before: range.upperBound)]
        if isLatinWordCharacter(first), range.lowerBound > text.startIndex,
           isLatinWordCharacter(text[text.index(before: range.lowerBound)]) { return false }
        if isLatinWordCharacter(last), range.upperBound < text.endIndex,
           isLatinWordCharacter(text[range.upperBound]) { return false }
        return true
    }

    private static func isLatinWordCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "_")
    }
}
