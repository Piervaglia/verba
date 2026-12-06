import Foundation

/// The full stop at the end of a dictation.
///
/// Apple's analyzer writes one only when it hears the sentence end, which takes a moment of
/// silence after the last word, and a push-to-talk key comes up the instant the last word is
/// out. Six of thirteen real dictations ended with no stop at all, and the next one then began
/// with a capital in the middle of nowhere. `LocalTranscriber` now gives the analyzer the
/// silence it is waiting for; this is the net under it, for when that is still not enough.
///
/// It cannot tell a question from a statement: a question the analyzer left open gets a full
/// stop. Only a rewrite reads the sentence.
enum FullStop {
    private static let key = "endWithFullStop"

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Below this a dictation is a word for a search box or a name for a form, not a sentence.
    static let minimumWords = 4

    /// `text` with a full stop, when it is a sentence that ends on a bare word.
    static func closing(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last, last.isLetter || last.isNumber else { return text }
        guard trimmed.split(whereSeparator: { $0.isWhitespace }).count >= minimumWords else { return text }
        return trimmed + "."
    }
}
