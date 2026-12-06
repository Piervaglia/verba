import AppKit
import NaturalLanguage

/// Whether a capitalised word is an ordinary word rather than a name, for `SegmentCapitals`.
///
/// Three things have to agree before a capital is taken off: the system's name recogniser
/// does not call it a person, a place or an organisation; the dictionary knows it in lower
/// case; and it is not one of the user's own terms. Any doubt and the capital stays, because
/// a name written small is a worse mistake than a word written big.
enum CommonWord {
    @MainActor
    static func isCommon(_ word: String, in sentence: String, language: String, known: [String]) -> Bool {
        let bare = word.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard !bare.isEmpty, let range = sentence.range(of: word, options: .backwards) else { return false }
        guard !known.contains(where: { $0.caseInsensitiveCompare(bare) == .orderedSame }) else { return false }

        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = sentence
        if !language.isEmpty {
            tagger.setLanguage(NLLanguage(rawValue: language), range: sentence.startIndex..<sentence.endIndex)
        }
        let tag = tagger.tag(at: range.lowerBound, unit: .word, scheme: .nameType).0
        guard tag == nil || tag == .otherWord else { return false }

        // Looked up in parts, on the apostrophe: "Un'altra" is two words to the dictionary, and
        // stripped to its letters it was "unaltra", which is none. A part of one or two letters
        // ("un", "l", "e") is an article or a conjunction, and the checker is unreliable on those.
        let parts = bare.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        return !parts.isEmpty && parts.allSatisfy { $0.count < 3 || CorrectionLearner.isDictionaryWord($0) }
    }
}
