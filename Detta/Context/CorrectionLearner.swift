import AppKit
import ApplicationServices
import Foundation

/// Learns spellings from what the user fixes by hand.
///
/// After text is inserted the field is read again, and the two versions are diffed word by
/// word. A word swapped for a near miss of itself is speech recognition having mangled a name,
/// so the spelling the user typed is added to the vocabulary, and the swap itself is kept as
/// a replacement (`Replacements`), applied to the letter from the next dictation on. A word
/// swapped for something unrelated is the user changing their mind, and is ignored.
///
/// One fix is enough. It used to take two identical ones, as a guard against a typo in the
/// correction itself, and to the person doing the correcting that read as "I fixed it and it
/// is still wrong". A typo that gets learned is undone the way it was made: change the word
/// back, and the replacement is dropped.
///
/// Every pass publishes a `Report`, because a silent learner cannot be told apart from a
/// broken one.
enum CorrectionLearner {
    private static let enabledKey = "learnFromCorrections"

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// The fallback read, for a field nobody ever presses Return in: a mail body, a note, a
    /// code editor. In a chat the Return snapshot has usually already won by now.
    private static let settleDelay: TimeInterval = 20

    /// Budgets for the two reads. The deferred one can afford the normal walk; the one on the
    /// Return keystroke is blocking the user's keypress and has to stay invisible.
    private static let deferredTimeout: Float = 0.2
    private static let deferredBudget: TimeInterval = 0.4

    /// How long after Return to look again. Long enough for the app to have processed the
    /// keystroke and emptied its composer, short enough that the confirmation still reads as
    /// belonging to what just happened.
    private static let commitSettle: TimeInterval = 0.5
    private static let commitTimeout: Float = 0.05
    private static let commitBudget: TimeInterval = 0.06

    /// The diff is O(n*m). This used to be 300, a sentence or two, and a message dictated in
    /// several pieces is longer than that: past the limit the diff returned nothing at all.
    /// 1,500 words on each side is a couple of million cells, a few milliseconds.
    static let maxTokens = 1_500

    /// Only the first 700 characters of the vocabulary reach Whisper, so a longer list is
    /// mostly decorative. This is generous enough to keep the hand-written entries too.
    private static let maxTerms = 200

    // MARK: - Reporting

    struct Outcome: Identifiable, Sendable {
        let id = UUID()
        var heard: String
        var corrected: String
        /// "learned", or the reason it was not.
        var verdict: String
        var learned: Bool
    }

    struct Report: Sendable {
        var at: Date
        var inserted: String
        var observed: String?
        /// Which read produced `observed`, in words, for the Activity tab.
        var trigger: String
        var outcomes: [Outcome]
        var learned: [String]
        /// What learning those words changed, so that it can be taken back.
        var changes: [Change] = []
    }

    /// One lesson, as the things it wrote: enough to unwrite them.
    struct Change: Sendable, Equatable {
        /// The word shown to the user as learned.
        var word: String
        /// The term it added to the vocabulary, if it added one.
        var addedTerm: String?
        /// The replacement it made, and what was under that key before, if anything.
        var pairKey: String?
        var previousPair: String?
        /// The fix it remembered as seen once, waiting for a second.
        var pendingFix: String?
    }

    /// Takes lessons back: the terms out of the vocabulary, the replacements out or back to
    /// what they were, the half-made ones forgotten.
    ///
    /// A look at the field can catch an edit half done and learn it: "soluzione. attuale." on
    /// its way to something else was read as "soluzioneattuale" and filed as a term. The tick
    /// that announces a lesson is therefore also the place to refuse it.
    @MainActor
    static func undo(_ changes: [Change]) {
        guard !changes.isEmpty else { return }
        var pairs = Replacements.pairs
        var terms = Vocabulary.terms
        var pending = UserDefaults.standard.stringArray(forKey: pendingFixesKey) ?? []
        for change in changes {
            if let term = change.addedTerm { terms.removeAll { $0 == term } }
            if let key = change.pairKey, pairs[key] == change.word {
                pairs[key] = change.previousPair
            }
            if let fix = change.pendingFix { pending.removeAll { $0 == fix } }
        }
        Replacements.pairs = pairs
        Vocabulary.terms = terms
        UserDefaults.standard.set(pending, forKey: pendingFixesKey)
    }

    @MainActor static var onReport: ((Report) -> Void)?

    // MARK: - Watching

    /// AXUIElement is a CF type and safe to call from any thread, but it is not Sendable.
    private struct ElementBox: @unchecked Sendable {
        let element: AXUIElement
    }

    /// One field being dictated into, from the first dictation until it is sent or left.
    ///
    /// This used to be one dictation: the watch closed the moment the next one landed, or
    /// twenty seconds after the last. A message dictated in six pieces, then reread and fixed,
    /// taught nothing except from its final piece. Everything dictated into the field is kept
    /// together now, and the field is looked at again each time it settles, when Return is
    /// pressed, and one last time when the session closes.
    private struct Session {
        let box: ElementBox
        let pid: pid_t
        /// Every dictation that went into this field, oldest first.
        var inserted: [String]
        /// What the field held the last time Return was pressed. In a chat this is the only
        /// copy that survives, because sending empties the composer.
        var committed: String?
        var lastDictation = Date()
        /// Swaps already judged, so looking at the same field again does not report them twice.
        var judged: Set<String> = []
    }

    @MainActor private static var session: Session?
    @MainActor private static var timer: Task<Void, Never>?

    /// A field left alone this long is finished with: one last look, and the session closes.
    private static let sessionLimit: TimeInterval = 600
    /// Between looks at a field that is still open, after the first one.
    private static let recheckDelay: TimeInterval = 45

    @MainActor
    static func watch(inserted: String) {
        guard isEnabled, inserted.count >= 4, let focused = focusedElement(),
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }

        if var current = session, CFEqual(current.box.element, focused) {
            current.inserted.append(inserted)
            // A field dictated into all afternoon drops its oldest pieces, not its newest.
            while current.inserted.count > 1,
                  current.inserted.reduce(0, { $0 + tokenize($1).count }) > maxTokens {
                current.inserted.removeFirst()
            }
            current.lastDictation = Date()
            current.committed = nil
            session = current
        } else {
            // Another field. Close the old session on what its field holds now.
            if let previous = session {
                timer?.cancel()
                look(at: text(of: previous.box.element, timeout: commitTimeout, budget: commitBudget),
                     closing: true, settled: true)
            }
            session = Session(box: ElementBox(element: focused), pid: pid, inserted: [inserted])
        }
        timer?.cancel()
        timer = schedule(after: settleDelay, afterReturn: false)
    }

    /// A dictation is starting: look at the field now.
    ///
    /// Whatever was fixed by hand since the last dictation is then learned while this one is
    /// being spoken, and applied to it. Without this the fix was only seen at the next Return
    /// or twenty seconds on, and the very next dictation repeated the mistake just corrected,
    /// with nothing to say the correction had been noticed at all.
    @MainActor
    static func lookBeforeDictating() {
        guard isEnabled, session != nil else { return }
        timer?.cancel()
        timer = schedule(after: 0, afterReturn: false, settled: true)
    }

    @MainActor private static var typingGeneration = 0
    /// How long the keyboard has to be quiet before a correction is taken as finished.
    private static let typingPause: TimeInterval = 1.5

    /// A key was typed. When the typing stops, look at the field.
    ///
    /// This is what puts the confirmation right after the correction, where it belongs. The
    /// other looks are tied to things the user may not do for a while, pressing Return or
    /// dictating again, so a fix was acknowledged long after it was made, by which time it
    /// read as an answer to something else.
    ///
    /// Called from the key tap on every keystroke, so it does nothing but count and set a
    /// timer; the question of which app is in front is asked once, when the timer fires.
    @MainActor
    static func userTyped() {
        guard session != nil, isEnabled else { return }
        typingGeneration += 1
        let generation = typingGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + typingPause) {
            MainActor.assumeIsolated {
                guard generation == typingGeneration, let current = session,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid else { return }
                timer?.cancel()
                // Not settled: a pause is not proof the word is finished.
                timer = schedule(after: 0, afterReturn: false, settled: false)
            }
        }
    }

    /// The deferred look.
    ///
    /// `afterReturn` is what tells a Return that sent the message from a Return that added a
    /// line: only the first one leaves the field empty, and only then is the snapshot taken on
    /// the keystroke the copy to judge. Otherwise the session stays open and the field is
    /// looked at again later, because closing after every Return would freeze the judgement
    /// on a half-written mail and lose whatever was corrected afterwards.
    ///
    /// `settled` says the user has stopped editing: they pressed Return, or started speaking
    /// again. A look on the timer cannot know that, and may catch a word half typed.
    @MainActor
    private static func schedule(after delay: TimeInterval, afterReturn: Bool, settled: Bool = false) -> Task<Void, Never>? {
        guard let box = session?.box else { return nil }
        let inserted = session?.inserted.joined(separator: " ") ?? ""
        return Task.detached(priority: delay == 0 ? .userInitiated : .background) {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            let live = text(of: box.element, timeout: deferredTimeout, budget: deferredBudget)
            // The diff is done here, off the main thread, where the key tap lives: with a
            // look after every pause in the typing it runs far more often than it used to.
            let found = live.map { located(from: tokenize(inserted), to: tokenize($0)) }
            await MainActor.run {
                guard !Task.isCancelled, let current = session, CFEqual(current.box.element, box.element) else { return }
                let sent = afterReturn && live == nil
                let expired = Date().timeIntervalSince(current.lastDictation) > sessionLimit
                // Only good for the text it was computed from.
                let isCurrent = !sent && current.inserted.joined(separator: " ") == inserted
                look(at: sent ? nil : live, closing: sent || expired, settled: settled || afterReturn,
                     found: isCurrent ? found : nil)
                if session != nil { timer = schedule(after: recheckDelay, afterReturn: false) }
            }
        }
    }

    /// Called from the event tap the instant Return goes down, before the app sees it.
    ///
    /// This only takes a copy. Judging it here would mean running the spell checker inside a
    /// keystroke, and the whole point of this path is that the user never feels it.
    @MainActor
    static func commit() {
        // A session now outlives a single dictation by minutes, and this runs on every Return
        // anywhere. One in another app is not about this field, and must not pay for a read.
        guard var current = session,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid else { return }
        // Return outranks a pause in the typing. A look still waiting on the last key typed
        // would fire inside the half second this one waits, replace it, and take an emptied
        // field for an unreadable one instead of a message sent.
        typingGeneration += 1
        // The snapshot is best effort. It fails in apps whose field cannot be read inside the
        // keystroke budget, and bailing out here used to cancel the short follow-up read too,
        // so those apps silently kept the long wait and looked broken.
        if let now = text(of: current.box.element, timeout: commitTimeout, budget: commitBudget) {
            current.committed = now
            session = current
        }

        // Return usually means the sentence is finished, so do not wait out the full settle
        // delay: a confirmation that lands 20 seconds later reads as nothing having happened.
        // The short read that follows is what decides whether this Return really ended it.
        timer?.cancel()
        timer = schedule(after: commitSettle, afterReturn: true)
    }

    /// Compares what was dictated into the field with what it holds now, learns from the
    /// swaps, and reports the ones not reported before.
    ///
    /// Prefers what is on screen and falls back to the Return snapshot. The order matters both
    /// ways. In a chat the field is empty by now, so the snapshot is all there is. In a mail
    /// body, where Return is a newline rather than a send, the live text is the finished
    /// version and the snapshot was the half-typed one.
    @MainActor
    private static func look(at live: String?, closing: Bool, settled: Bool, found: [Located]? = nil) {
        guard var current = session else { return }
        if closing {
            session = nil
            timer = nil
        }

        let observed = live ?? current.committed
        let trigger: String
        if live != nil {
            trigger = "read back from the field"
        } else if current.committed != nil {
            trigger = "captured when you pressed Return"
        } else {
            trigger = "the field could not be read"
        }

        let inserted = current.inserted.joined(separator: " ")
        var report = Report(
            at: Date(), inserted: inserted, observed: observed,
            trigger: trigger, outcomes: [], learned: []
        )
        if let observed, observed != inserted {
            let fresh = judgeAll(inserted: inserted, current: observed, settled: settled,
                                 found: observed == live ? found : nil)
                .filter { outcome in
                    // A word caught half typed is not a verdict on it: left unjudged, so the
                    // finished word is looked at again when the field has settled.
                    guard outcome.verdict != halfTyped else { return false }
                    return current.judged.insert("\(outcome.heard)→\(outcome.corrected)").inserted
                }
            let lesson = learn(fresh)
            report.outcomes = lesson.outcomes
            report.changes = lesson.changes
            report.learned = report.outcomes.filter(\.learned).map(\.corrected)
        }
        if !closing { session = current }

        // A look that found nothing new says nothing, or the one before it would be wiped from
        // the menu every forty-five seconds. A field that could never be read is worth saying.
        guard !report.outcomes.isEmpty || (closing && observed == nil) else { return }
        onReport?(report)
    }

    // MARK: - Judging

    enum Verdict {
        case learn
        case reject(String)
    }

    private static let halfTyped = "a word cut off mid-typing"

    @MainActor
    static func judgeAll(inserted: String, current: String, settled: Bool = false, found: [Located]? = nil) -> [Outcome] {
        let starts = sentenceStarts(in: current)
        return (found ?? located(from: tokenize(inserted), to: tokenize(current))).map { found in
            let pair = found.replacement
            // The word put back the way it was heard: the replacement that changed it was
            // wrong, or wrong here. Dropped on the spot, so a learned typo costs one edit.
            let back = Replacements.key(pair.new)
            if Replacements.pairs[back] == normalize(pair.old) {
                var pairs = Replacements.pairs
                pairs.removeValue(forKey: back)
                Replacements.pairs = pairs
                return Outcome(heard: pair.old, corrected: normalize(pair.new),
                               verdict: "unlearned, left as heard from now on", learned: false)
            }
            switch judge(pair.old, pair.new, midSentence: !starts.contains(found.index), settled: settled) {
            case .learn:
                return Outcome(heard: pair.old, corrected: normalize(pair.new), verdict: "learned", learned: true)
            case .reject(let why):
                return Outcome(heard: pair.old, corrected: normalize(pair.new), verdict: why, learned: false)
            }
        }
    }

    /// Is this swap a mangled name being put right, or the user changing their mind?
    ///
    /// Two tests. The swap has to be a near miss once spacing is ignored, which is what rules
    /// out a rewrite. Then it has to look like a term rather than an ordinary word.
    ///
    /// That second test used to be "the system spell checker does not know it", and that was
    /// wrong: the checker calls "OwlStack" a perfectly good word, because it reads the camel
    /// case as two words it knows. The one case this feature exists for was being thrown away
    /// by the filter meant to protect it. The shape of the word, and whether the recogniser
    /// split it in two, say far more than the dictionary does.
    ///
    /// `midSentence` is the corrected word not opening a sentence or a line, where a capital
    /// means a name and nothing else. `settled` is the user having finished editing.
    @MainActor
    static func judge(_ heard: String, _ corrected: String, midSentence: Bool = false, settled: Bool = false) -> Verdict {
        let old = normalize(heard)
        let new = normalize(corrected)

        guard new.count >= 4 else { return .reject("too short to be worth teaching") }
        guard new.count <= 60 else { return .reject("too long to be a term") }
        guard new.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" || $0 == " " }) else {
            return .reject("not a word")
        }
        // Case-sensitive: fixing "silver lake" to "Silver Lake" is a correction worth
        // learning, because teaching the capitalisation is most of what a brand name needs.
        guard !old.isEmpty, old != new else { return .reject("nothing changed") }

        let a = despace(old)
        let b = despace(new)
        let distance = editDistance(a, b)
        let tolerance = max(2, min(a.count, b.count) / 2)
        guard distance <= tolerance else {
            return .reject("too different to be the same word (\(distance) edits, \(tolerance) allowed)")
        }

        // A word read while it was still being typed ("chiud" on the way to "chiudi") is not
        // a correction, it is half of one.
        let oldWords = words(old).map { $0.lowercased() }
        let newWords = words(new).map { $0.lowercased() }
        // Only while the user may still be typing. Once they have pressed Return or started
        // speaking again the word is whole, and a name that happens to be the start of the one
        // heard is a real correction: "Danielle" fixed to "Daniel" was thrown out by this test.
        if !settled, newWords.count == oldWords.count,
           zip(oldWords, newWords).contains(where: { $0 != $1 && ($0.hasPrefix($1) || $1.hasPrefix($0)) }) {
            return .reject(halfTyped)
        }

        // Two ordinary words with the full stop and the space between them taken out are an
        // edit on its way somewhere, caught by a look in the pause: "soluzione. attuale." was
        // read as "soluzioneattuale" and learned as a term. Joining words into a name still
        // counts, and the capitals say so: "Owl Stack" into "OwlStack".
        if a == b, isAllDictionaryWords(old), !new.contains(where: \.isUppercase) {
            return .reject("only the spacing changed, most likely mid-edit")
        }

        // Either what was typed is a name, or what was heard is not a word at all. The second
        // was missing: "Antropic" fixed to "Anthropic" was thrown out as "an ordinary word",
        // because the dictionary knows "anthropic" and the capital alone did not count. But
        // nobody rewords a non-word, they repair it, whatever it is repaired to.
        // Or one capitalised word for another in the middle of a sentence, which is a name
        // put right even when the dictionary knows both: "Danielle" and "Daniel" are each a word
        // to it. At the start of a sentence a capital proves nothing, so it does not count.
        //
        // And only when one is the beginning of the other, which is how a short name is
        // misheard: Daniel as Danielle, Dan as Dana. Two names merely a letter or two apart are
        // as likely two people, and "Marco" changed to "Marta" must not turn every Marco into
        // a Marta from then on.
        let isNameForName = midSentence && old.first?.isUppercase == true && new.first?.isUppercase == true
            && (a.hasPrefix(b) || b.hasPrefix(a))
        guard looksLikeATerm(new) || !isAllDictionaryWords(old) || isNameForName else {
            return .reject("an ordinary word, so a change of wording")
        }
        return .learn
    }

    /// A name, a product or jargon rather than a plain word.
    ///
    /// An inner capital gives away a product name (OwlStack, PostHog), a leading capital a
    /// person or a place, and being unknown to the dictionary marks jargon (kubectl, Dokploy).
    /// Any one of them is enough: the near-miss test above has already thrown out the words
    /// that have nothing to do with each other.
    ///
    /// Every word has to qualify, and a capital only counts on a word the dictionary does not
    /// know in lower case. The looser test (any one word, any capital) learned "OK facciamolo",
    /// "io Forse" and "su un" from capitals at the start of a sentence and from words split in
    /// two, and the style pass then forced them onto speech: "fai ota" came out "fai OK
    /// facciamolo". A multi-word term whose words are all capitalised ("Zild Srls", "Fitbit
    /// Air") still passes.
    @MainActor
    static func looksLikeATerm(_ text: String) -> Bool {
        let parts = words(text)
        guard !parts.isEmpty else { return false }
        let allCapitalised = parts.count > 1 && parts.allSatisfy { $0.first?.isUppercase == true }
        return parts.allSatisfy { word in
            if word.dropFirst().contains(where: \.isUppercase) { return true }
            if word.count >= 3, !isDictionaryWord(word.lowercased()) { return true }
            return allCapitalised && parts.contains { isTermWord($0) }
        }
    }

    /// One word that would pass on its own: an inner capital or unknown to the dictionary.
    @MainActor
    private static func isTermWord(_ word: String) -> Bool {
        word.dropFirst().contains(where: \.isUppercase)
            || (word.count >= 3 && !isDictionaryWord(word.lowercased()))
    }

    /// Every word of it is one the dictionary knows. Words of one or two letters count as
    /// known: the checker is unreliable on them, and no name is that short.
    @MainActor
    static func isAllDictionaryWords(_ text: String) -> Bool {
        words(text).allSatisfy { word in
            let letters = word.lowercased().filter(\.isLetter)
            return letters.count < 3 || isDictionaryWord(letters)
        }
    }

    /// Known in Italian or in English, the two languages this is dictated in.
    @MainActor
    static func isDictionaryWord(_ word: String) -> Bool {
        ["it", "en"].contains { language in
            NSSpellChecker.shared.checkSpelling(
                of: word, startingAt: 0, language: language, wrap: false,
                inSpellDocumentWithTag: 0, wordCount: nil
            ).location == NSNotFound
        }
    }

    // MARK: - Storing

    /// Files what the outcomes teach: the spelling in the vocabulary, and the swap among the
    /// replacements, so that the next dictation comes out right without waiting for a second
    /// identical fix.
    @MainActor
    private static func learn(_ outcomes: [Outcome]) -> (outcomes: [Outcome], changes: [Change]) {
        guard outcomes.contains(where: \.learned) else { return (outcomes, []) }
        var pairs = Replacements.pairs
        var terms = Vocabulary.terms
        let before = (pairs, terms)
        var changes: [Change] = []

        let judged = outcomes.map { outcome -> Outcome in
            guard outcome.learned else { return outcome }
            let key = Replacements.key(outcome.heard)
            let isKnown = terms.contains { $0.lowercased() == outcome.corrected.lowercased() }
            // Into the vocabulary only when it is a name. A non-word repaired to a plain word
            // ("funil" to "funnel") is a replacement and nothing more: the vocabulary is a
            // list of the user's own terms, not of words the transcriber once fumbled.
            let isName = looksLikeATerm(outcome.corrected) || outcome.corrected.first?.isUppercase == true
            let addsTerm = isName && !isKnown
            var addsPair = false
            // The replacement is waiting for the same fix a second time.
            var isWaiting = false
            if !key.isEmpty, pairs[key] != outcome.corrected {
                switch replacementTeaching(heard: outcome.heard, corrected: outcome.corrected,
                                           isOrdinaryWord: { isDictionaryWord($0) }) {
                case .now: addsPair = true
                case .onRepeat:
                    addsPair = confirmedOnRepeat("\(key)→\(outcome.corrected)")
                    isWaiting = !addsPair
                    if isWaiting {
                        changes.append(Change(word: outcome.corrected, pendingFix: "\(key)→\(outcome.corrected)"))
                    }
                case .never: break
                }
            }
            guard addsTerm || addsPair else {
                // Passed every test but teaches nothing new, and reporting it as a lesson
                // would make the Activity tab claim work it did not do.
                var seen = outcome
                seen.verdict = isWaiting ? Self.waiting : "already learned"
                seen.learned = false
                return seen
            }
            var outcome = outcome
            // The name is in, the replacement is not yet: "learned" alone would promise that
            // the word comes out right next time, and it will not until it is fixed once more.
            if isWaiting { outcome.verdict = "name learned; \(Self.waiting)" }
            // A look after a pause in the typing can catch a word half written and learn it.
            // When the same heard word then turns out to be something longer that begins the
            // same way, the earlier lesson was that half word: take it back out.
            if addsPair, let earlier = pairs[key], earlier != outcome.corrected,
               outcome.corrected.lowercased().hasPrefix(earlier.lowercased()) {
                terms.removeAll { $0 == earlier }
            }
            changes.append(Change(word: outcome.corrected, addedTerm: addsTerm ? outcome.corrected : nil,
                                  pairKey: addsPair ? key : nil, previousPair: addsPair ? pairs[key] : nil))
            if addsPair { pairs[key] = outcome.corrected }
            // Newest first: `Vocabulary.promptHint` fills its budget from the top and drops
            // the tail, so a term appended to a long list would never reach Whisper.
            if addsTerm { terms.insert(outcome.corrected, at: 0) }
            return outcome
        }
        if pairs != before.0 { Replacements.pairs = pairs }
        if terms != before.1 { Vocabulary.terms = Array(terms.prefix(maxTerms)) }
        return (judged, changes)
    }

    /// When a correction also becomes a replacement, on top of going into the vocabulary.
    enum Teaching: Equatable { case now, onRepeat, never }

    /// A replacement rewrites every later occurrence of what was heard, so how soon one is
    /// made depends on what it could break.
    ///
    /// - What was heard is not a word: at once. Nothing is lost by replacing it.
    /// - It is a word or a name, and what was typed sounds the same ("casa" and "KaSa",
    ///   "Rafael" and "Raphael"): at once. The two cannot be told apart by ear, so the
    ///   transcriber will keep choosing the wrong one, and the user has said which they mean.
    /// - It is a word or a name, and what was typed is a different-sounding name ("Marco" to
    ///   "Marta", "Danielle" to "Daniel"): on the second identical fix. Once may be this sentence
    ///   being about someone else; twice is the transcriber's habit.
    /// - One ordinary word for another in lower case ("cloud" to "claude"): never.
    ///
    /// `isOrdinaryWord` is asked about each heard word as written and in lower case, so a name
    /// the dictionary only knows with its capital counts as known.
    static func replacementTeaching(heard: String, corrected: String, isOrdinaryWord: (String) -> Bool) -> Teaching {
        let words = normalize(heard).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return .never }
        let isKnown = words.allSatisfy { isOrdinaryWord($0) || isOrdinaryWord($0.lowercased()) }
        guard isKnown else { return .now }
        guard corrected.contains(where: \.isUppercase) else { return .never }
        return soundKey(heard) == soundKey(corrected) ? .now : .onRepeat
    }

    /// Roughly how a spelling sounds, for telling a respelling from another word: letters
    /// only, with the usual ways of writing one sound folded together (ph and f, c, k and q,
    /// y and i, a silent h, doubled letters). Crude on purpose: it only ever has to say that
    /// two spellings are the same sound, and when in doubt it says they are not.
    static func soundKey(_ text: String) -> String {
        var key = ""
        let folded = text.lowercased().filter(\.isLetter)
            .replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "ck", with: "k")
        for character in folded {
            let sound: Character
            switch character {
            case "c", "q": sound = "k"
            case "y", "j": sound = "i"
            case "h": continue
            default: sound = character
            }
            if key.last != sound { key.append(sound) }
        }
        return key
    }

    private static let waiting = "replaced automatically after one more identical fix"
    private static let pendingFixesKey = "pendingFixes"

    /// True the second time the same fix is seen; the first time it is only remembered.
    static func confirmedOnRepeat(_ fix: String, defaults: UserDefaults = .standard) -> Bool {
        var pending = defaults.stringArray(forKey: pendingFixesKey) ?? []
        if let index = pending.firstIndex(of: fix) {
            pending.remove(at: index)
            defaults.set(pending, forKey: pendingFixesKey)
            return true
        }
        pending.insert(fix, at: 0)
        // ponytail: capped list, oldest dropped; a fix made once months ago starts over.
        defaults.set(Array(pending.prefix(maxTerms)), forKey: pendingFixesKey)
        return false
    }

    // MARK: - Word diff

    struct Replacement: Equatable {
        var old: String
        var new: String
    }

    static func tokenize(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    static func words(_ text: String) -> [String] {
        text.split(separator: " ").map(String.init)
    }

    /// Trims the punctuation off each word and collapses the spacing.
    static func normalize(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace })
            .map { $0.trimmingCharacters(in: CharacterSet.alphanumerics.inverted) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func despace(_ text: String) -> String { Vocabulary.despace(text) }

    static func editDistance(_ a: String, _ b: String) -> Int { Vocabulary.editDistance(a, b) }

    /// The runs of words that differ between the two versions, in order.
    ///
    /// A longest-common-subsequence alignment, then each stretch where words were removed and
    /// others put in their place. Short runs only: anything longer is a rewritten sentence
    /// rather than a corrected name, and guessing at it would poison the vocabulary.
    static func replacements(from old: [String], to new: [String]) -> [Replacement] {
        located(from: old, to: new).map(\.replacement)
    }

    /// A replacement and where its new words begin among the words of the corrected text.
    struct Located: Equatable {
        var replacement: Replacement
        var index: Int
    }

    /// Which words of `text` open a sentence or a line, by their position among its words.
    static func sentenceStarts(in text: String) -> Set<Int> {
        var starts: Set<Int> = []
        var index = 0
        for line in text.split(whereSeparator: \.isNewline) {
            var opens = true
            for word in line.split(whereSeparator: { $0.isWhitespace }) {
                if opens { starts.insert(index) }
                let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’»)]"))
                opens = bare.last.map { ".?!…:".contains($0) } ?? false
                index += 1
            }
        }
        return starts
    }

    static func located(from old: [String], to new: [String]) -> [Located] {
        guard !old.isEmpty, !new.isEmpty, old.count <= maxTokens, new.count <= maxTokens else { return [] }

        var lengths = [[Int]](repeating: [Int](repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                lengths[i][j] = old[i] == new[j]
                    ? lengths[i + 1][j + 1] + 1
                    : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }

        var result: [Located] = []
        var i = 0, j = 0
        // Both loops run until *both* sides are exhausted, not until either is. Stopping at
        // the shorter one dropped any correction on the last word of the sentence, which is
        // where a mangled name lands about as often as anywhere else.
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, old[i] == new[j] {
                i += 1
                j += 1
                continue
            }
            var removed: [String] = []
            var added: [String] = []
            let begins = j
            while i < old.count || j < new.count {
                if i < old.count, j < new.count, old[i] == new[j] { break }
                if j >= new.count || (i < old.count && lengths[i + 1][j] >= lengths[i][j + 1]) {
                    removed.append(old[i])
                    i += 1
                } else {
                    added.append(new[j])
                    j += 1
                }
            }
            if !removed.isEmpty, !added.isEmpty, removed.count + added.count <= 4 {
                result.append(Located(
                    replacement: Replacement(old: removed.joined(separator: " "), new: added.joined(separator: " ")),
                    index: begins
                ))
            }
        }
        return result
    }

    // MARK: - Accessibility

    private static func focusedElement() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, FocusContext.Capture.messagingTimeout)

        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return (focused as! AXUIElement)
    }

    /// The field's own value, or the text of its descendants when it has none. A
    /// contenteditable composer, which is where most of these corrections happen, only has
    /// the second.
    private static func text(of element: AXUIElement, timeout: Float, budget: TimeInterval) -> String? {
        AXUIElementSetMessagingTimeout(element, timeout)

        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
           let string = value as? String, !string.isEmpty {
            return string
        }
        // Before the subtree walk, because this asks the element itself while the walk has to
        // guess from its descendants.
        if let exact = rangeText(of: element) { return exact }
        return FocusContext.collectText(from: element, budget: budget)
    }

    /// For a web page pretending to be a text field.
    ///
    /// A `contenteditable` in Chromium arrives as a group or a combo box whose `kAXValue` is the
    /// empty string, which is what WhatsApp Web, Slack and most chat apps in a browser are made
    /// of. Asking the element for characters 0..<n is scoped to that element. The text-marker
    /// API is not, and was measured handing back 2762 characters of the whole page for a single
    /// search box, so it is no use here.
    private static func rangeText(of element: AXUIElement) -> String? {
        var count: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXNumberOfCharacters" as CFString, &count) == .success,
              let length = count as? Int, length > 0, length <= maxCharacters
        else { return nil }

        var range = CFRange(location: 0, length: length)
        guard let wrapped = AXValueCreate(.cfRange, &range) else { return nil }

        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXStringForRangeParameterizedAttribute as CFString, wrapped, &value
        ) == .success, let text = value as? String else { return nil }

        // Object-replacement characters stand in for inline images and emoji, and would count as
        // differences against the text that was inserted.
        let cleaned = text.replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// A field longer than this is a document, not a dictated sentence to compare against.
    private static let maxCharacters = 4000
}
