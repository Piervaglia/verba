import Foundation

/// Takes the user's own words from a second, better-informed hearing of the same dictation,
/// and nothing else.
///
/// Apple ships two recognisers. The one Detta transcribes with (`SpeechTranscriber`) is the
/// steadier of the two on ordinary speech, but it takes no hint: told to listen for "Blaze",
/// it still writes "Blazza". The dictation one (`DictationTranscriber`) does take the hint
/// and gets the names right ("Firebase" where the other wrote "fire base"), but on the rest
/// of the sentence it is rougher ("alle 9 × 1 caffè" for "alle nove per un caffè"). Measured
/// on the same recordings, 28/11/2026.
///
/// So both listen, and this keeps the first one's sentence and lifts out of the second only
/// the words that are on the user's list. The two transcripts are lined up word by word; where
/// they disagree, and the second has a listed word, that word replaces what the first heard
/// in the same place. Being wrong here means writing over something the user really said, so
/// every rule leans towards doing nothing:
///
/// - a word the first hearing did not have at all is never added;
/// - an ordinary word is never replaced by a near miss ("mica" stays, even with "Mika" listed);
/// - terms shorter than three letters are left alone ("AI" would eat every "a");
/// - spacing and line breaks of the first hearing are kept exactly.
enum TermRescue {
    /// `base` is the main transcript, `informed` the one heard with the list, `terms` the list
    /// itself. Returns the base with the rescued words in, and which words those were.
    static func merge(base: String, informed: String, terms: [String],
                      isOrdinaryWord: (String) -> Bool)
        -> (text: String, rescued: [String]) {
        let wanted = terms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { Vocabulary.despace($0).count >= 3 }
        guard !wanted.isEmpty, !base.isEmpty, !informed.isEmpty else { return (base, []) }

        let tokens = words(in: base)
        let left = tokens.map(\.text)
        let right = informed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !left.isEmpty, left.count <= CorrectionLearner.maxTokens, right.count <= CorrectionLearner.maxTokens else { return (base, []) }

        let anchors = commonWords(left.map(Vocabulary.despace), right.map(Vocabulary.despace))
        // The stretches between two words both heard alike.
        var gaps: [(left: Range<Int>, right: Range<Int>)] = []
        var previous = (-1, -1)
        for anchor in anchors + [(left.count, right.count)] {
            let l = (previous.0 + 1)..<anchor.0, r = (previous.1 + 1)..<anchor.1
            if !l.isEmpty, !r.isEmpty { gaps.append((l, r)) }
            previous = anchor
        }

        var edits: [(words: Range<Int>, text: String, term: String)] = []
        for gap in gaps {
            let heardHere = right[gap.right]
            let mine = Array(left[gap.left])
            // Already right only if written as the list writes it: "fire base" spells
            // Firebase with its letters but still needs the fix.
            let found = wanted.filter { contains(heardHere, key: Vocabulary.despace($0)) && !spelled($0, in: left[gap.left]) }
            guard let term = found.max(by: { $0.count < $1.count }) else { continue }
            let key = Vocabulary.despace(term)

            var window: Range<Int>?
            var best = Int.max
            for start in mine.indices {
                for width in 1...min(3, mine.count - start) {
                    let piece = mine[start..<(start + width)]
                    let candidate = Vocabulary.despace(piece.joined())
                    guard !candidate.isEmpty else { continue }
                    let distance = Vocabulary.editDistance(candidate, key)
                    let allowed: Bool
                    if distance == 0 {
                        allowed = true // the same letters, only spaced or cased differently
                    } else if width == 1 {
                        // One word near the name: only a long name, and only a word that is
                        // not a real word of its own ("Blazza" yes, "mica" no).
                        allowed = key.count >= 5 && distance <= key.count * 2 / 5
                            && !isOrdinaryWord(plain(piece[piece.startIndex]))
                    } else {
                        // Words that run together into the name, one letter off at most
                        // ("Sky Root" for SkyRoots).
                        allowed = key.count >= 6 && distance <= 1
                    }
                    if allowed, distance < best {
                        best = distance
                        window = start..<(start + width)
                    }
                }
            }
            // The second hearing has only the name where the first has one odd word: "KR"
            // for "KaSa" is too far by its letters, but it stands exactly where the name does.
            if window == nil, mine.count == 1, Vocabulary.despace(heardHere.joined()) == key,
               !isOrdinaryWord(plain(mine[0])) {
                let length = Vocabulary.despace(mine[0]).count
                if length > 0, Double(length) >= Double(key.count) * 0.4, Double(length) <= Double(key.count) * 2.5 {
                    window = 0..<1
                }
            }
            guard let window else { continue }

            // The punctuation around the replaced words stays.
            let first = mine[window.lowerBound], last = mine[window.upperBound - 1]
            let lead = String(first.prefix(while: { !($0.isLetter || $0.isNumber) }))
            let trail = String(last.reversed().prefix(while: { !($0.isLetter || $0.isNumber) }).reversed())
            let start = gap.left.lowerBound + window.lowerBound
            edits.append((start..<(start + window.count), lead + term + trail, term))
        }
        guard !edits.isEmpty else { return (base, []) }

        // Written into the original text, so its spaces and line breaks are untouched.
        var result = ""
        var cursor = base.startIndex
        for edit in edits {
            let from = tokens[edit.words.lowerBound].range.lowerBound
            let to = tokens[edit.words.upperBound - 1].range.upperBound
            result += base[cursor..<from]
            result += edit.text
            cursor = to
        }
        result += base[cursor...]
        return (result, edits.map(\.term))
    }

    /// The words of a text with where each one sits in it.
    private static func words(in text: String) -> [(text: String, range: Range<String.Index>)] {
        var found: [(String, Range<String.Index>)] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else {
                index = text.index(after: index)
                continue
            }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            found.append((String(text[start..<index]), start..<index))
        }
        return found
    }

    private static func plain(_ word: String) -> String {
        word.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    /// Whether the term appears among these words with its own spacing, ignoring case and
    /// punctuation.
    private static func spelled(_ term: String, in words: ArraySlice<String>) -> Bool {
        func flat(_ text: String) -> String {
            text.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined()
                .split(separator: " ").joined(separator: " ")
        }
        return " \(flat(words.joined(separator: " "))) ".contains(" \(flat(term)) ")
    }

    /// Whether some run of these words spells `key`, ignoring case, spaces and punctuation.
    private static func contains(_ words: ArraySlice<String>, key: String) -> Bool {
        let keys = words.map(Vocabulary.despace)
        for start in keys.indices {
            var joined = ""
            for index in start..<keys.endIndex {
                joined += keys[index]
                if joined == key { return true }
                if joined.count >= key.count { break }
            }
        }
        return false
    }

    /// The pairs of positions where both transcripts have the same word, in order: the
    /// longest common subsequence. Words that are only punctuation never anchor anything.
    private static func commonWords(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = !a[i].isEmpty && a[i] == b[j]
                    ? table[i + 1][j + 1] + 1
                    : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if !a[i].isEmpty, a[i] == b[j] {
                pairs.append((i, j))
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return pairs
    }
}
