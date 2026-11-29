import Foundation

public struct DictationInputSnapshot: Sendable {
    /// A transient identity for one editable control, including its window or tab.
    public let field: UUID
    public let text: String
    /// The accessibility selection measured in UTF-16.
    public let selection: NSRange?
    public let observedAt: Date

    public init(field: UUID, text: String, selection: NSRange? = nil, observedAt: Date = .now) {
        self.field = field
        self.text = text
        self.selection = selection
        self.observedAt = observedAt
    }

    fileprivate var characterSelection: Range<Int>? {
        guard let selection, let range = Range(selection, in: text) else { return nil }
        return text.distance(from: text.startIndex, to: range.lowerBound)..<text.distance(from: text.startIndex, to: range.upperBound)
    }
}

/// Tracks a confirmed pasted region during a short observation window owned by the caller.
/// Supply committed text snapshots from the same editable control.
public struct DictationInsertedTextTracking: Sendable {
    private let inserted: String
    private let insertedAt: Date
    private var editedAt: Date
    private var latest: DictationInputSnapshot?
    private var region: Range<Int>

    public init?(inserted: String, before: DictationInputSnapshot, after: DictationInputSnapshot) {
        guard !inserted.isEmpty, before.field == after.field, before.text != after.text,
              let region = Self.confirmedRegion(of: inserted, before: before, after: after)
                ?? Self.recoveredRegion(of: inserted, before: before, after: after)
        else { return nil }
        self.inserted = inserted
        insertedAt = after.observedAt
        editedAt = after.observedAt
        latest = after
        self.region = region
    }

    private static func confirmedRegion(of inserted: String, before: DictationInputSnapshot,
                                        after: DictationInputSnapshot) -> Range<Int>? {
        let original = Array(before.text)
        let revised = Array(after.text)
        let pasted = Array(inserted)
        let omitted = original.count + pasted.count - revised.count
        guard (0...original.count).contains(omitted) else { return nil }

        func verify(at start: Int) -> Range<Int>? {
            guard (0...(original.count - omitted)).contains(start) else { return nil }
            let range = start..<(start + pasted.count)
            guard original[..<start].elementsEqual(revised[..<start]), revised[range].elementsEqual(pasted),
                  original[(start + omitted)...].elementsEqual(revised[range.upperBound...]) else { return nil }
            return range
        }

        if before.selection != nil {
            guard let selection = before.characterSelection, selection.count == omitted else { return nil }
            return verify(at: selection.lowerBound)
        }
        if let caret = after.characterSelection, caret.isEmpty, let range = verify(at: caret.lowerBound - pasted.count) {
            return range
        }

        // With no usable caret, require a single exact insertion that leaves the old text intact.
        guard omitted == 0 else { return nil }
        let sharedPrefix = zip(original, revised).prefix { $0 == $1 }.count
        let sharedSuffix = zip(original.reversed(), revised.reversed()).prefix { $0 == $1 }.count
        let firstPossibleStart = original.count - sharedSuffix
        guard firstPossibleStart <= sharedPrefix else { return nil }
        let firstIndex = after.text.index(after.text.startIndex, offsetBy: firstPossibleStart)
        let finalIndex = after.text.index(after.text.startIndex, offsetBy: sharedPrefix + pasted.count)
        guard let match = after.text.range(of: inserted, options: .literal, range: firstIndex..<finalIndex) else { return nil }
        let nextIndex = after.text.index(after: match.lowerBound)
        guard after.text.range(of: inserted, options: .literal, range: nextIndex..<finalIndex) == nil else { return nil }
        return verify(at: after.text.distance(from: after.text.startIndex, to: match.lowerBound))
    }

    private static func recoveredRegion(of inserted: String, before: DictationInputSnapshot,
                                        after: DictationInputSnapshot) -> Range<Int>? {
        let old = Array(before.text)
        let new = Array(after.text)
        let sharedPrefix = zip(old, new).prefix { $0 == $1 }.count
        let sharedSuffix = zip(old.reversed(), new.reversed()).prefix { $0 == $1 }.count

        func verify(replacing selection: Range<Int>) -> Range<Int>? {
            let suffixLength = old.count - selection.upperBound
            let end = new.count - suffixLength
            guard selection.lowerBound <= sharedPrefix, suffixLength <= sharedSuffix,
                  selection.lowerBound < end else { return nil }
            let region = selection.lowerBound..<end
            let observed = String(new[region])
            guard observed == inserted || SentenceSimilarity.isLocalCorrection(from: inserted, to: observed) else { return nil }
            return region
        }

        if let selection = before.characterSelection, let region = verify(replacing: selection) { return region }
        // With no usable insertion point, the unchanged old text must determine both edges.
        let start = old.count - sharedSuffix
        guard before.selection?.length ?? 0 == 0, start == sharedPrefix else { return nil }
        return verify(replacing: start..<start)
    }

    public var isTracking: Bool { latest != nil }

    /// Read after the edit has settled so a temporary replacement or undo can finish first.
    public var pendingEdit: DictationVocabularyEdit? {
        guard let edit = pendingSample, EditChanges(edit).hasReplacement else { return nil }
        return edit
    }

    /// Captures the tracked region without performing the Myers diff on the input thread.
    public var pendingSample: DictationVocabularyEdit? {
        guard let comparison, comparison.canAnalyze else { return nil }
        return comparison
    }

    public var comparison: DictationVocabularyEdit? {
        guard let latest else { return nil }
        let edited = String(latest.text.dropFirst(region.lowerBound).prefix(region.count))
        return DictationVocabularyEdit(inserted: inserted, edited: edited, insertedAt: insertedAt, editedAt: editedAt)
    }

    public mutating func observe(_ snapshot: DictationInputSnapshot) {
        guard let previous = latest else { return }
        latest = nil
        guard snapshot.field == previous.field, !snapshot.text.isEmpty else { return }
        if snapshot.text != previous.text {
            guard let change = TextChange(from: previous, to: snapshot) else { return }
            if change.previous.upperBound <= region.lowerBound {
                region = (region.lowerBound + change.delta)..<(region.upperBound + change.delta)
            } else if change.previous.lowerBound < region.upperBound {
                guard change.previous.lowerBound >= region.lowerBound, change.previous.upperBound <= region.upperBound else { return }
                let replacement = region.lowerBound..<(region.upperBound + change.delta)
                guard !replacement.isEmpty else { return }
                if change.previous == region {
                    let revised = String(snapshot.text.dropFirst(replacement.lowerBound).prefix(replacement.count))
                    guard revised == inserted || Self.plausibleWholeTermCorrection(before: inserted, after: revised)
                        || SentenceSimilarity.isLocalCorrection(from: inserted, to: revised) else { return }
                }
                region = replacement
                editedAt = snapshot.observedAt
            }
        }
        latest = snapshot
    }

    private static func plausibleWholeTermCorrection(before: String, after: String) -> Bool {
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let heard = before.trimmingCharacters(in: edges)
        let preferred = after.trimmingCharacters(in: edges)
        guard (2...4).contains(heard.count), preferred.count == heard.count,
              heard.range(of: #"^\p{Han}+$"#, options: .regularExpression) != nil,
              preferred.range(of: #"^\p{Han}+$"#, options: .regularExpression) != nil else { return false }
        // This only permits sampling. The extractor still has to identify a proper noun for storage.
        return VocabularyTermEvidence.isPlausibleCorrection(.init(heard: heard, preferred: preferred, kind: .properNoun))
    }
}

private enum SentenceSimilarity {
    static func isLocalCorrection(from original: String, to edited: String) -> Bool {
        guard DictationVocabularyEdit(inserted: original, edited: edited).canAnalyze else { return false }
        let before = original.filter { $0.isLetter || $0.isNumber }
        let after = edited.filter { $0.isLetter || $0.isNumber }
        guard before != after, min(before.count, after.count) >= 4 else { return false }
        let limit = min(8, max(before.count, after.count) / 4)
        return withinEditLimit(Array(before), Array(after), limit: limit)
    }

    // Restrict Levenshtein to the diagonals that could still meet the limit.
    private static func withinEditLimit(_ before: [Character], _ after: [Character], limit: Int) -> Bool {
        guard abs(before.count - after.count) <= limit else { return false }
        let overflow = limit + 1
        var previous = Array(repeating: overflow, count: after.count + 1)
        var current = previous
        for column in 0...min(after.count, limit) { previous[column] = column }
        for (index, character) in before.enumerated() {
            let row = index + 1
            let first = max(1, row - limit)
            let last = min(after.count, row + limit)
            current[first - 1] = first == 1 ? row : overflow
            if last < after.count { current[last + 1] = overflow }
            for column in first...last {
                let replacement = previous[column - 1] + (character == after[column - 1] ? 0 : 1)
                current[column] = min(previous[column] + 1, current[column - 1] + 1, replacement)
            }
            swap(&previous, &current)
        }
        return previous[after.count] <= limit
    }
}

private struct TextChange {
    let previous: Range<Int>
    let delta: Int

    init?(from old: DictationInputSnapshot, to new: DictationInputSnapshot) {
        let before = Array(old.text)
        let after = Array(new.text)
        delta = after.count - before.count
        let sharedPrefix = zip(before, after).prefix { $0 == $1 }.count
        let sharedSuffix = zip(before.reversed(), after.reversed()).prefix { $0 == $1 }.count
        if let selection = old.characterSelection, selection.count + delta >= 0,
           selection.lowerBound <= sharedPrefix, before.count - selection.upperBound <= sharedSuffix {
            previous = selection
            return
        }
        // Overlapping anchors mean equally valid positions, for example typing a second copy of a repeated word.
        guard sharedPrefix + sharedSuffix <= min(before.count, after.count) else { return nil }
        previous = sharedPrefix..<(before.count - sharedSuffix)
    }
}
