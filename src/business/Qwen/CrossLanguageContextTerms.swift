import Foundation
import SpeechFoundation

/// Matches English spellings against a coarse reading of a Mandarin draft.
/// The result is evidence for audio review, so the spelling and original draft are both retained.
enum CrossLanguageContextTerms {
    private struct SoundShape {
        var consonants = ""
        var vowels = [""]

        init(_ reading: String) {
            for character in reading {
                if isVowel(character) {
                    vowels[vowels.count - 1].append(character)
                } else {
                    consonants.append(character)
                    vowels.append("")
                }
            }
        }

        func matches(_ mandarin: SoundShape) -> Bool {
            zip(vowels, mandarin.vowels).allSatisfy { english, heard in
                if english.isEmpty { return heard.isEmpty || heard == "i" || heard == "u" || heard == "e" }
                return !heard.isEmpty && vowelGroup(english) == vowelGroup(heard)
            }
        }
    }

    private struct Term {
        let text: String
        let sound: SoundShape
    }

    private static let hanRuns = try! NSRegularExpression(pattern: #"\p{Han}+"#)
    private static let commonWords: Set<String> = [
        "and", "are", "but", "can", "for", "from", "have", "into", "its", "not", "our", "out",
        "than", "that", "the", "them", "then", "this", "use", "was", "were", "what", "will", "with", "you", "your",
    ]
    private static let englishDigraphs: [(String, String)] = [
        ("tch", "C"), ("ch", "C"), ("sh", "s"), ("ph", "f"), ("th", "t"), ("ck", "k"), ("ng", "n"),
    ]
    private static let mandarinDigraphs: [(String, String)] = [("zh", "C"), ("ch", "C"), ("sh", "s")]
    // Approximate Mandarin syllables for individually spoken English letter names A through Z.
    private static let letterNames = [
        "ei", "bi", "xi", "di", "yi", "aifu", "ji", "eichi", "ai", "jei", "kei", "aier", "aima", "en",
        "ou", "pi", "qiu", "ar", "aisi", "ti", "you", "wei", "dabuliu", "aikesi", "wai", "zei",
    ]

    static func candidates(in draft: String, context: String) -> [Range<String.Index>: [String]] {
        var wordsByConsonants: [String: [Term]] = [:]
        var initialismsByReading: [String: [String]] = [:]
        var seen: Set<String> = []
        for token in context.split(whereSeparator: \.isWhitespace).suffix(300).reversed() {
            let word = token.trimmingCharacters(in: .punctuationCharacters)
            guard (2...24).contains(word.utf8.count), word.allSatisfy({ $0.isASCII && $0.isLetter }) else { continue }
            let initialism = word.utf8.count <= 4 && word.utf8.allSatisfy { (65...90).contains($0) }
            let folded = word.lowercased()
            guard (initialism || !commonWords.contains(folded)), seen.insert(folded).inserted else { continue }
            if initialism {
                let reading = word.utf8.map { letterNames[Int($0) - 65] }.joined()
                initialismsByReading[reading, default: []].append(word)
            }
            guard word.utf8.count >= 3 else { continue }
            let sound = englishShape(word)
            if sound.consonants.count >= 2, sound.vowels.contains(where: { !$0.isEmpty }) {
                wordsByConsonants[sound.consonants, default: []].append(Term(text: word, sound: sound))
            }
        }
        guard !wordsByConsonants.isEmpty || !initialismsByReading.isEmpty else { return [:] }

        var result: [Range<String.Index>: [String]] = [:]
        for match in hanRuns.matches(in: draft, range: NSRange(draft.startIndex..., in: draft)) {
            guard let range = Range(match.range, in: draft),
                  let pinyin = CorrectionPrompt.pronunciation(of: String(draft[range])) else { continue }
            let syllables = pinyin.folding(options: .diacriticInsensitive, locale: nil).split(whereSeparator: \.isWhitespace)
            let boundaries = Array(draft[range].indices) + [range.upperBound]
            guard syllables.count + 1 == boundaries.count else { continue }
            let readings = syllables.map(mandarinReading)
            for start in syllables.indices {
                var joinedPinyin = ""
                var reading = ""
                for end in start..<min(start + 6, syllables.count) {
                    joinedPinyin += syllables[end]
                    reading += readings[end]
                    guard end > start else { continue }
                    let sound = SoundShape(reading)
                    let spelledOut = initialismsByReading[joinedPinyin] ?? []
                    let similar = wordsByConsonants[sound.consonants, default: []].lazy
                        .filter { $0.sound.matches(sound) }.prefix(3).map(\.text)
                    let matches = spelledOut + similar.filter { !spelledOut.contains($0) }
                    if !matches.isEmpty { result[boundaries[start]..<boundaries[end + 1]] = Array(matches.prefix(3)) }
                }
            }
        }
        return result
    }

    private static func englishShape(_ word: String) -> SoundShape {
        let characters = Array(word.lowercased())
        var reading = ""
        var index = 0
        let vowels = characters.filter(isVowel).count
        while index < characters.count {
            let character = characters[index]
            if let pair = englishDigraphs.first(where: { characters[index...].starts(with: $0.0) }) {
                reading += pair.1
                index += pair.0.count
                continue
            }
            let previous = index > 0 ? characters[index - 1] : nil
            let following = index + 1 < characters.count ? characters[index + 1] : nil
            let silentE = character == "e" && following == nil && vowels > 1 && previous.map { !isVowel($0) } == true
            if !silentE, character != previous || isVowel(character) {
                switch character {
                case "c": reading.append(following.map { "eiy".contains($0) } == true ? "s" : "k")
                case "x": reading += "ks"
                default: reading.append(consonantGroup(character))
                }
            }
            index += 1
        }
        return SoundShape(reading)
    }

    private static func mandarinReading(_ syllable: Substring) -> String {
        if let pair = mandarinDigraphs.first(where: { syllable.hasPrefix($0.0) }) {
            return pair.1 + syllable.dropFirst(pair.0.count).replacingOccurrences(of: "ng", with: "n")
        }
        guard let first = syllable.first else { return "" }
        let onset: Character = first == "x" || first == "c" || first == "z" ? "s" : consonantGroup(first)
        return String(onset) + syllable.dropFirst().replacingOccurrences(of: "ng", with: "n")
    }

    private static func consonantGroup(_ character: Character) -> Character {
        switch character {
        case "b": "p"
        case "d": "t"
        case "g", "j", "q": "k"
        case "v": "f"
        default: character
        }
    }

    private static func isVowel(_ character: Character) -> Bool { "aeiou".contains(character) }

    private static func vowelGroup(_ vowel: String) -> Character? {
        switch vowel.first {
        case "e", "i": "i"
        case "o", "u": "u"
        default: vowel.first
        }
    }
}
