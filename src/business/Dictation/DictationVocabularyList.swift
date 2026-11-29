import Foundation

/// Preserves phrases when the user explicitly separates vocabulary entries with punctuation.
struct DictationVocabularyList {
    private static let separators = ",，、;；"
    private let terms: [String]

    init?(_ text: String) {
        guard text.contains(where: { Self.separators.contains($0) }) else { return nil }
        terms = text.replacingOccurrences(of: "\0", with: "")
            .split { Self.separators.contains($0) || $0.isNewline }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    func formatted(byteLimit: Int = .max, appending learnedTerms: [String] = []) -> String {
        let separator = ", "
        var result = ""
        var remaining = byteLimit
        var included: Set<String> = []

        func append(_ term: String) -> Bool {
            let key = term.lowercased()
            guard !included.contains(key) else { return true }
            let size = term.utf8.count + (result.isEmpty ? 0 : separator.utf8.count)
            guard size <= remaining else { return false }
            if !result.isEmpty { result.append(separator) }
            result.append(term)
            included.insert(key)
            remaining -= size
            return true
        }

        for term in terms {
            guard append(term) else { return result }
        }
        for term in learnedTerms { _ = append(term) }
        return result
    }
}
