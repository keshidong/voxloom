import Foundation
import SpeechFoundation

enum VocabularyTermEvidence {
    static func isPlausibleCorrection(_ candidate: DictationVocabularyCandidate) -> Bool {
        let heard = candidate.heard
        let preferred = candidate.preferred
        guard heard != preferred, isTerm(heard), isTerm(preferred) else { return false }
        if let before = mandarin(heard), let after = mandarin(preferred), before.count == after.count {
            let changed = zip(before, after).filter { original, correction in original.character != correction.character }
            let unrelated = changed.filter { original, correction in
                correction.syllable.difference(from: original.syllable).count > 2
            }.count
            if candidate.kind == .properNoun, unrelated == 1, before.count > changed.count { return true }
            return unrelated < changed.count && unrelated <= 1
        }
        if let before = latinSpelling(heard), let after = latinSpelling(preferred) {
            // A loose spelling check keeps plausible phonetic spellings and casing changes.
            return after.difference(from: before).count * 5 <= (before.count + after.count) * 4
        }
        return true
    }

    private static func isTerm(_ value: String) -> Bool {
        guard value.utf8.count <= 96, value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.contains(where: \.isNewline), value.contains(where: \.isLetter) else { return false }
        guard let first = value.first, first.isASCII, first.isNumber else { return true }
        // Keep names like 3D while skipping quantities with separating spaces or Han units.
        return value.drop(while: \.isNumber).first.map { $0.isASCII && $0.isLetter } == true
    }

    private static func mandarin(_ text: String) -> [(character: Character, syllable: Substring)]? {
        guard text.range(of: #"^\p{Han}+$"#, options: .regularExpression) != nil,
              let pinyin = CorrectionPrompt.pronunciation(of: text) else { return nil }
        let syllables = pinyin.folding(options: .diacriticInsensitive, locale: nil).split(whereSeparator: \.isWhitespace)
        guard syllables.count == text.count else { return nil }
        return Array(zip(text, syllables))
    }

    private static func latinSpelling(_ text: String) -> String? {
        guard text.allSatisfy(\.isASCII) else { return nil }
        return text.lowercased().filter(\.isLetter)
    }
}
