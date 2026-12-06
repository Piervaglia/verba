import Foundation

/// The space between one dictation and the next.
///
/// The transcriber hands back a sentence with nothing in front of it, and inserting that as it
/// is at the end of the previous one gives "migliore.E poi": every dictation after the first ran
/// into the one before. This decides whether a space goes in front.
///
/// Pure, so `make check` covers it. Reading the caret is `TextInserter`'s job.
enum Spacing {
    /// What sits just before the caret, as far as the app will say.
    enum Caret: Equatable, CustomStringConvertible {
        case after(Character)
        case startOfField
        /// The app does not expose its caret, which is common in web-based apps.
        case unknown

        var description: String {
            switch self {
            case .after(let character):
                return character.isWhitespace ? "after whitespace" : "after text"
            case .startOfField: return "start of field"
            case .unknown: return "unknown"
            }
        }
    }

    /// Never preceded by a space: they close what came before.
    private static let closers: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "»", "”", "’", "…", "%"]
    /// Never followed by one: they open what comes next.
    private static let openers: Set<Character> = ["(", "[", "{", "«", "“", "‘", "/", "@", "#"]

    /// What to put in front of `text` so it does not run into what is already there.
    ///
    /// `continuing` is what Detta itself inserted last, when nothing has been typed or clicked
    /// since: then the caret is still at the end of it, whatever the app reports. It decides
    /// when the app reports nothing, and also when it reports the start of the field, because
    /// a field Detta has just written into cannot be empty, and some apps answer zero for a
    /// caret they do not track.
    ///
    /// `afterReturn` is the user having just pressed Return, with nothing typed since: the
    /// caret is at the start of a line whatever the app says. Web-based editors do not count
    /// the line break as a character, so they report the last letter of the line above, and
    /// the first dictation of every new line came out with a space in front.
    static func prefix(for text: String, caret: Caret, continuing last: String?, afterReturn: Bool = false) -> String {
        guard !afterReturn else { return "" }
        guard let first = text.first, !first.isWhitespace, !closers.contains(first) else { return "" }

        let previous: Character?
        switch caret {
        case .after(let character): previous = character
        case .startOfField, .unknown: previous = last?.last
        }
        guard let previous, !previous.isWhitespace, !openers.contains(previous) else { return "" }
        return " "
    }
}
