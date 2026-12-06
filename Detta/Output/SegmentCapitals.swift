import Foundation

/// The capitals Apple's analyzer puts where the speaker only paused.
///
/// It cuts a long dictation into pieces at the pauses and starts every piece with a capital,
/// sentence or not. A pause to think in the middle of a sentence came out as "nel senso che
/// Un'altra cosa" and "un pallino Magari centrale": the run log of 2026-11-18 shows those two
/// words as the first of a piece, with no full stop before them.
///
/// So where a piece follows one that did not end a sentence, its first word loses the capital,
/// unless it is a name. Telling a name from a word is the caller's business (the system's own
/// name recogniser in the app, a plain set in the self-check): "Marco" after a pause stays
/// Marco.
///
/// What this cannot undo is a full stop the analyzer added at the pause itself ("il testo sia.
/// Strano"): that reads as a sentence ending, and only the speaker knows it was not one.
enum SegmentCapitals {
    /// The pieces put back together, exactly as the analyzer spaced them.
    ///
    /// `isCommonWord` is asked about a capitalised first word and given the text it sits in.
    static func joining(_ pieces: [String], isCommonWord: (_ word: String, _ sentence: String) -> Bool) -> String {
        var text = ""
        for piece in pieces {
            guard let before = text.last(where: { !$0.isWhitespace }) else {
                text += piece
                continue
            }
            let lead = String(piece.prefix(while: \.isWhitespace))
            let rest = piece.dropFirst(lead.count)
            let word = String(rest.prefix(while: { !$0.isWhitespace }))
            let letters = word.filter(\.isLetter)

            let endsSentence = ".?!…:".contains(before)
            // One capital, at the front: not KaSa, not API. And not the English "I", the one
            // single letter that is always written big; "E", "O" and "A" open a piece as often
            // as any word, and are just conjunctions and prepositions that paused.
            let isPlainCapital = letters.first?.isUppercase == true && letters != "I"
                && !letters.dropFirst().contains(where: \.isUppercase)
            guard !endsSentence, isPlainCapital, isCommonWord(word, text + piece) else {
                text += piece
                continue
            }
            text += lead + word.prefix(1).lowercased() + word.dropFirst() + rest.dropFirst(word.count)
        }
        return text
    }
}
