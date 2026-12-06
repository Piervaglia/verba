import Foundation

/// Names, product names and jargon Whisper keeps getting wrong. The terms are fed to the
/// transcription as an initial prompt (which biases the decoder) and repeated to the style
/// pass so the spelling survives the rewrite.
enum Vocabulary {
    /// Whisper caps its initial prompt at 224 tokens; past that the API silently truncates,
    /// so keep the list short and let the oldest terms fall off rather than send garbage.
    static let maxPromptCharacters = 700

    static var terms: [String] {
        get {
            (try? JSONDecoder().decode([String].self, from: Data(contentsOf: fileURL))) ?? []
        }
        set {
            let cleaned = newValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            try? encoder.encode(cleaned).write(to: fileURL, options: .atomic)
        }
    }

    /// Comma-separated, truncated on a term boundary. Nil when there is nothing to say.
    static var promptHint: String? {
        var joined = ""
        for term in terms {
            let candidate = joined.isEmpty ? term : joined + ", " + term
            if candidate.count > maxPromptCharacters { break }
            joined = candidate
        }
        return joined.isEmpty ? nil : joined
    }

    static let fileURL = AppSupport.file("vocabulary.json")

    /// What the on-device recogniser is told to listen for: the list, then every spelling a
    /// learned fix writes, each once. Apple caps nothing documented, but a hundred is already
    /// far past the names anyone dictates in a week, and a longer list only dilutes it.
    static func listenFor(terms: [String], fixes: [String: String]) -> [String] {
        var seen = Set<String>()
        var words: [String] = []
        // A fix that writes an ordinary lowercase word ("for your", "delightful") is a typo
        // put right, not a name to listen for: telling the recogniser to expect it only
        // dilutes the list. Names start with a capital or carry a digit.
        let names = fixes.values.filter { $0.first?.isUppercase == true || $0.contains(where: \.isNumber) }
        for word in terms + names.sorted() {
            let clean = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean.lowercased()).inserted else { continue }
            words.append(clean)
            if words.count == 100 { break }
        }
        return words
    }

    /// Off with `defaults write <bundle id> appleListensForWords -bool false`, to compare.
    static var appleListensForWords: Bool {
        UserDefaults.standard.object(forKey: "appleListensForWords") as? Bool ?? true
    }

    // MARK: - Matching

    /// Letters and digits only, lowercased. Comparing this way is what lets "Owl Stack" and
    /// "OwlStack" be seen as the same name split in two, which is how speech recognition
    /// usually fails a product name nobody has told it about.
    static func despace(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// How far apart two spellings are, in single-character edits. Levenshtein, two rows.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let left = Array(a), right = Array(b)
        guard !left.isEmpty else { return right.count }
        guard !right.isEmpty else { return left.count }

        var previous = Array(0...right.count)
        var current = [Int](repeating: 0, count: right.count + 1)
        for i in 1...left.count {
            current[0] = i
            for j in 1...right.count {
                let substitution = previous[j - 1] + (left[i - 1] == right[j - 1] ? 0 : 1)
                current[j] = min(previous[j] + 1, current[j - 1] + 1, substitution)
            }
            swap(&previous, &current)
        }
        return previous[right.count]
    }

    /// How far apart two spellings are, when they are close enough to be the same name, and
    /// nil when they are not.
    static func nearMissDistance(_ a: String, _ b: String) -> Int? {
        let left = despace(a), right = despace(b)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        let distance = editDistance(left, right)
        return distance <= max(2, min(left.count, right.count) / 2) ? distance : nil
    }

    /// Rewrites every near miss of a known term to the term's own spelling.
    ///
    /// Used on the on-screen text before it is handed to the model as a spelling authority.
    /// Dictating repeatedly into one document fills it with the app's own earlier mistakes, and
    /// the model then treats those as correct. Measured against the live API: with "Allstack"
    /// sitting in the document the model refused to write "OwlStack" however the instruction was
    /// worded, and with the document cleaned first it got it right every time. A wrong
    /// replacement here costs nothing, because this text is only ever a hint: it is never shown
    /// to the user and never inserted anywhere.
    static func applying(_ terms: [String], to text: String) -> String {
        guard !terms.isEmpty else { return text }
        let targets = terms.map { (term: $0, width: $0.split(separator: " ").count) }
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)

        /// The closest term to the words starting here, if any is close enough.
        func match(at index: Int) -> (term: String, width: Int, distance: Int)? {
            var best: (term: String, width: Int, distance: Int)?
            for target in targets {
                // A term can arrive split into more words than it has, or joined into fewer, so
                // look one word either side of its own length and no further. Casting a wider
                // net made a two-word window swallow the innocent word next to the name.
                for width in max(1, target.width - 1)...(target.width + 1) where index + width <= words.count {
                    let window = words[index..<(index + width)].joined(separator: " ")
                    guard let distance = nearMissDistance(window, target.term) else { continue }
                    let better = best.map { distance < $0.distance || (distance == $0.distance && width < $0.width) }
                    if better ?? true { best = (target.term, width, distance) }
                }
            }
            return best
        }

        var index = 0
        while index < words.count {
            guard let best = match(at: index) else {
                index += 1
                continue
            }
            // A window that starts one word later and fits better means this word is not part
            // of the name, it is the word in front of it. Without this, "di Zild Srls" matched
            // as a whole and the "di" disappeared.
            if let next = match(at: index + 1), next.distance < best.distance {
                index += 1
                continue
            }
            if words[index..<(index + best.width)].joined(separator: " ") == best.term {
                index += best.width // already spelled right, step over it
            } else {
                words.replaceSubrange(index..<(index + best.width), with: [best.term])
                index += 1
            }
        }
        return words.joined(separator: " ")
    }

    // MARK: - Correcting what is inserted

    /// How far a mangled name may be from the term it is put back to. Tighter than the near
    /// miss above, and capped: two edits in six letters, never more than three.
    ///
    /// None at all for a short term. One letter off a four-letter name is another name: with
    /// "KaSa" on the list, "Kata" and "Kana" were both one edit away. A short term is restored
    /// from its own letters only (case, spacing), and a mishearing of it that is a different
    /// word is what `Replacements` is for.
    static func correctionLimit(_ a: String, _ b: String) -> Int {
        let shorter = min(a.count, b.count)
        return shorter < 6 ? 0 : min(3, shorter * 2 / 5)
    }

    /// Puts a known term back where the transcriber mangled it, in text about to be inserted.
    ///
    /// `applying` above is free to be wrong, because its output is only ever a hint to the
    /// model. This writes into the user's document, so it acts in two cases only, the ones
    /// where being wrong is unlikely:
    ///
    /// - the same letters once spacing and case are set aside, spread over several words or
    ///   in a word that is not a word: "data for SEO" is DataForSEO, "posthog" is PostHog. A
    ///   long name split in two may also be one letter off: "Doc Ploy" is Dokploy;
    /// - a near miss in which at least one word is not a word at all in the languages spoken:
    ///   "Clavio" is Klaviyo, "Superbase" is Supabase.
    ///
    /// An ordinary word on its own is never touched. That is exactly how vocabulary boosting
    /// failed on Parakeet, where "dimmi" became "Timmy" and "ora" became "OTA": both are words.
    /// It also means a term that is an ordinary word too ("Notion", "Detta") is left with the
    /// capital the transcriber gave it, which only the rewrite can judge from context.
    ///
    /// This is what makes the vocabulary do something with a transcriber that takes no
    /// vocabulary. Measured on this Mac: Apple's analyzer returns the same text with and
    /// without a list of terms, wherever the list is handed to it.
    ///
    /// `isOrdinaryWord` is asked about one word at a time, as written and lowercased; it is
    /// the spell checker in the app and a plain set in the self-check.
    static func correcting(_ text: String, with terms: [String], isOrdinaryWord: (String) -> Bool) -> String {
        guard !terms.isEmpty else { return text }
        let targets = terms.map { (term: $0, width: $0.split(separator: " ").count, bare: despace($0)) }
            .filter { !$0.bare.isEmpty }
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)

        /// The punctuation hanging off either end of a run of words, and what is between.
        func split(_ window: String) -> (lead: String, core: String, trail: String) {
            let isEdge: (Character) -> Bool = { !($0.isLetter || $0.isNumber) }
            let lead = String(window.prefix(while: isEdge))
            let rest = window.dropFirst(lead.count)
            let trail = String(String(rest.reversed().prefix(while: isEdge)).reversed())
            return (lead, String(rest.dropLast(trail.count)), trail)
        }

        /// Asked both as written and in lower case. As written is what protects other
        /// people's names: the dictionary knows "Raphaela" and "Raphaelle" with their capital,
        /// and without this they were one or two letters from a learned "Raphael" and were
        /// rewritten into it.
        func hasStrangeWord(_ core: String) -> Bool {
            core.split(separator: " ").contains { piece in
                let word = String(piece.filter(\.isLetter))
                return word.count >= 3 && !isOrdinaryWord(word) && !isOrdinaryWord(word.lowercased())
            }
        }

        struct Match { var term: String; var width: Int; var distance: Int; var isExact: Bool }

        func match(at index: Int) -> Match? {
            var best: Match?
            for target in targets {
                // One word either side of the term's own length for a near miss, as above. Wider
                // only for the very same letters: "data for SEO" is three words for a one-word
                // name, and identical letters cannot swallow an innocent neighbour.
                for width in max(1, target.width - 1)...(target.width + 3) where index + width <= words.count {
                    let slice = words[index..<(index + width)]
                    guard !slice.contains(where: \.isEmpty) else { continue }
                    let core = split(slice.joined(separator: " ")).core
                    let bare = despace(core)
                    guard !bare.isEmpty else { continue }
                    if core == target.term { return Match(term: target.term, width: width, distance: 0, isExact: true) }

                    let distance = editDistance(bare, target.bare)
                    guard distance <= correctionLimit(bare, target.bare) else { continue }
                    guard distance == 0 || width <= target.width + 1 else { continue }
                    // Same letters over several words is the name split up, and so is one
                    // letter off when the name is long enough for that not to be chance ("Doc
                    // Ploy"). Anything else has to contain something that is not a word.
                    let isSplit = width > target.width
                    guard (distance == 0 && width > 1)
                        || (distance <= 1 && isSplit && target.bare.count >= 6)
                        || hasStrangeWord(core) else { continue }
                    let better = best.map { distance < $0.distance || (distance == $0.distance && width < $0.width) }
                    if better ?? true { best = Match(term: target.term, width: width, distance: distance, isExact: false) }
                }
            }
            return best
        }

        var index = 0
        while index < words.count {
            guard let best = match(at: index) else {
                index += 1
                continue
            }
            if best.isExact {
                index += best.width
                continue
            }
            // A window one word later that fits better means this word is the one in front of
            // the name, not part of it.
            if let next = match(at: index + 1), next.isExact || next.distance < best.distance {
                index += 1
                continue
            }
            let parts = split(words[index..<(index + best.width)].joined(separator: " "))
            words.replaceSubrange(index..<(index + best.width), with: [parts.lead + best.term + parts.trail])
            index += 1
        }
        return words.joined(separator: " ")
    }
}
