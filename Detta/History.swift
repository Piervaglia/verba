import Foundation

/// Everything dictated lately, so that nothing said is ever only in one place.
///
/// A dictation can go wrong after the speaking is done: no field had the keyboard, a panel
/// took the paste, the speech model was not loaded yet, Escape was hit two minutes in. In each
/// case the words or at least the recording still exist, and this is where they can be had
/// again: copied if there is text, transcribed again if there is only audio.
///
/// A view over the run log, not a second store. Every dictation is already a line there, with
/// its text and the name of its recording; what is added are a few short lines that say what
/// became of one afterwards (it did not arrive, it was transcribed again, it was copied).
/// That also means the history reaches back to before this existed.
enum History {
    struct Entry: Identifiable, Equatable {
        enum State: Equatable {
            /// Went into a field, as far as anyone could tell.
            case inserted
            /// Transcribed, and then did not arrive. Why, in plain words.
            case missed(String)
            /// Recorded, and no text came of it. Why, in plain words.
            case untranscribed(String)
            /// Thrown away with Escape while it was being spoken.
            case cancelled
            /// Detta quit in the middle of it.
            case interrupted
        }

        /// The time stamp of the run, as written in the log. Two runs cannot share a second.
        var id: String
        var at: Date?
        var text: String?
        /// The recording's file name in the archive, when there is one.
        var audio: String?
        var seconds: Double
        var app: String
        var state: State
        /// Where it was dictated, for `DeliveryBlindSpots`.
        var place: String?
        /// The chip for it was closed, or its text taken: it no longer asks for attention.
        var isSettled = false

        /// True for the ones that went wrong, whatever was done about them since.
        var wentWrong: Bool { state != .inserted }

        /// Still asking to be dealt with: it went wrong by itself, there is something to be
        /// had from it, and nobody has taken it or sent it away. A recording thrown away with
        /// Escape is not one of these. That was a decision, and marking it in yellow would
        /// be second-guessing it; it is listed, quietly, in case the decision was a slip.
        var needsAttention: Bool {
            guard !isSettled, text != nil || audio != nil else { return false }
            switch state {
            case .missed, .untranscribed, .interrupted: return true
            case .inserted, .cancelled: return false
            }
        }
    }

    /// The share of a recording that has to have a voice in it for it to count as something
    /// said. See `WAV.voicedShare`: speech on this Mac measured 0.23 and up, an empty room 0.
    static let voicedEnough = 0.15

    // MARK: - Saying it in a line

    /// The start of a text, cut at a word, for a line too short to hold it.
    static func snippet(_ text: String, upTo limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > limit else { return flat }
        var head = flat.prefix(limit)
        // Back to the last whole word, unless the cut already fell between two.
        if flat[head.endIndex] != " ", let space = head.lastIndex(of: " ") { head = head[..<space] }
        // The comma a clause ended on goes; the apostrophe of "un po'" is part of the word.
        return head.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.-–—")) + "…"
    }

    /// How long a recording is, the way it is said: "44 s", "1 min 5 s".
    static func length(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return whole < 60 ? "\(whole) s" : "\(whole / 60) min \(whole % 60) s"
    }

    // MARK: - Reading the log

    /// The entries in a run log, newest first. Pure: `make check` runs it on made-up lines.
    ///
    /// Read from the newest line down, so the short lines that amend a run are met before
    /// the run they amend.
    static func entries<Lines: Sequence>(in lines: Lines, limit: Int, minimumSeconds: Double = 2) -> [Entry]
    where Lines.Element: StringProtocol {
        let formatter = ISO8601DateFormatter()
        var found: [Entry] = []
        var delivered: [String: String] = [:]
        var transcribed: [String: String] = [:]
        var settled: Set<String> = []

        for line in lines.reversed() {
            guard found.count < limit,
                  let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let event = entry["event"] as? String

            if event == "delivery" || event == "history" {
                guard let id = entry["id"] as? String else { continue }
                // Only the newest word on each run counts: these are met newest first.
                if let verdict = entry["delivered"] as? String, delivered[id] == nil { delivered[id] = verdict }
                if let text = entry["result"] as? String, transcribed[id] == nil { transcribed[id] = text }
                if let what = entry["what"] as? String, what == "copied" || what == "dismissed" { settled.insert(id) }
                continue
            }

            guard let id = entry["at"] as? String else { continue }
            let seconds = entry["audioSeconds"] as? Double ?? 0
            var made: Entry?
            switch event {
            case nil:
                // A dictation. The agent's lines have a result too, and are not text to paste.
                guard let text = entry["result"] as? String, !text.isEmpty,
                      entry["mode"] as? String != "agent" else { continue }
                var state = Entry.State.inserted
                // Only a verdict that was evidence. The day's worth of lines that say "no text
                // field was selected" were pastes that went in: see `Delivery`.
                if let verdict = (delivered[id] ?? entry["delivered"] as? String).flatMap(Delivery.init(stored:)),
                   verdict.isEvidence, case .missed(let reason) = verdict {
                    state = .missed(reason.rawValue)
                }
                made = Entry(id: id, text: text, seconds: seconds, app: "", state: state)
            case "nothing transcribed", "dictation failed":
                // A key let go over nothing leaves one of these too, and is not worth a row.
                // Nor is a recording with no voice in it, however long: there is nothing in
                // it to transcribe. Lines from before the voice was measured are let through.
                guard seconds >= minimumSeconds, (entry["voiced"] as? Double ?? 1) >= voicedEnough else { continue }
                let why = entry["error"] as? String ?? entry["local"] as? String ?? ""
                made = Entry(id: id, seconds: seconds, app: "", state: .untranscribed(why))
            case "recording discarded":
                made = Entry(id: id, seconds: seconds, app: "", state: .cancelled)
            case "recording interrupted":
                made = Entry(id: id, seconds: seconds, app: "", state: .interrupted)
            default:
                continue
            }
            guard var made else { continue }
            made.at = formatter.date(from: id)
            made.audio = entry["audio"] as? String
            made.app = entry["app"] as? String ?? "unknown"
            made.place = entry["place"] as? String
            if made.text == nil { made.text = transcribed[id] }
            made.isSettled = settled.contains(id)
            found.append(made)
        }
        return found
    }

    // MARK: - The entries in memory

    /// Loaded from the log once, then kept up to date by hand: the log is written on a queue
    /// of its own, and a menu opened right after a dictation must already show it.
    @MainActor private static var cache: [Entry]?
    private static let kept = 200

    @MainActor
    static func recent(limit: Int = 60) -> [Entry] {
        Array(loaded().prefix(limit))
    }

    @MainActor
    static func entry(_ id: String) -> Entry? {
        loaded().first { $0.id == id }
    }

    @MainActor
    private static func loaded() -> [Entry] {
        if let cache { return cache }
        let text = (try? String(contentsOf: RunLog.url, encoding: .utf8)) ?? ""
        var entries = Self.entries(in: text.split(separator: "\n"), limit: kept)
        // A recording that has since been pruned from the archive cannot be transcribed again.
        for index in entries.indices {
            if let audio = entries[index].audio, !AudioArchive.has(audio) { entries[index].audio = nil }
        }
        cache = entries
        return entries
    }

    /// A run that already has its own line in the log, or is about to.
    @MainActor
    static func note(_ entry: Entry) {
        var entries = loaded()
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        cache = Array(entries.prefix(kept))
    }

    /// A run that has no line of its own: one is written for it.
    @MainActor
    static func record(_ entry: Entry, event: String, why: String? = nil) {
        note(entry)
        var line: [String: Any] = [
            "event": event, "at": entry.id, "app": entry.app,
            "audio": entry.audio as Any, "audioSeconds": entry.seconds,
        ]
        if let why { line["error"] = why }
        if let place = entry.place { line["place"] = place }
        RunLog.append(line)
    }

    /// Whether a dictation arrived, known a moment after its line was written.
    @MainActor
    static func settle(_ id: String, delivery: Delivery, evidence: [String: Any] = [:]) {
        change(id) { entry in
            if case .missed(let reason) = delivery { entry.state = .missed(reason.rawValue) }
        }
        var line: [String: Any] = ["event": "delivery", "id": id, "at": now(), "delivered": delivery.stored]
        line.merge(evidence) { old, _ in old }
        RunLog.append(line)
    }

    @MainActor
    static func transcribed(_ id: String, text: String) {
        change(id) { $0.text = text }
        RunLog.append(["event": "history", "id": id, "at": now(), "what": "transcribed", "result": text])
    }

    /// Copied, or its chip closed. Either way it has been dealt with.
    @MainActor
    static func settled(_ ids: [String], what: String) {
        for id in ids {
            change(id) { $0.isSettled = true }
            RunLog.append(["event": "history", "id": id, "at": now(), "what": what])
        }
    }

    @MainActor
    private static func change(_ id: String, _ body: (inout Entry) -> Void) {
        var entries = loaded()
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        body(&entries[index])
        cache = entries
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
}
