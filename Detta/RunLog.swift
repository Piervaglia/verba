import Foundation

/// One JSON line per dictation, kept on disk so a misheard run can be looked at after the
/// fact. The Activity tab holds only the last one, and the bad run is rarely the last.
///
/// Holds what was said, so it stays in Application Support and never leaves the Mac.
enum RunLog {
    static let url = AppSupport.file("runs.jsonl")
    /// ponytail: halves the file past this size instead of rotating; enough for a few
    /// thousand runs.
    private static let limit = 1_000_000
    private static let queue = DispatchQueue(label: "detta.runlog", qos: .utility)

    static func append(_ entry: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        queue.async {
            var line = data
            line.append(0x0A)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            } else {
                try? line.write(to: url)
            }
            trim()
        }
    }

    /// One swap the learner looked at, and what it made of it.
    struct Correction: Identifiable {
        let id = UUID()
        var at: Date?
        var heard: String
        var corrected: String
        var verdict: String
    }

    /// The latest corrections, newest first, for the Vocabulary pane: what was changed by hand,
    /// and whether it was learned or why not. Read from the log rather than kept in memory, so
    /// it survives a relaunch and shows what happened while the window was closed.
    static func recentCorrections(limit: Int = 25) -> [Correction] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let formatter = ISO8601DateFormatter()
        var found: [Correction] = []
        // Words taken back, met on the way down from the newest line. Each one cancels the
        // latest lesson of that word below it, and only that one: learning it again later is
        // a new lesson.
        var takenBack: [String] = []
        for line in text.split(separator: "\n").reversed() where line.contains("\"event\":\"correction") {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if entry["event"] as? String == "correction undone" {
                takenBack += entry["words"] as? [String] ?? []
                continue
            }
            guard entry["event"] as? String == "correction", let pairs = entry["pairs"] as? [[String]] else { continue }
            let at = (entry["at"] as? String).flatMap(formatter.date(from:))
            for pair in pairs where pair.count == 3 {
                var verdict = pair[2]
                if verdict.contains("learned"), !verdict.hasPrefix("already"), !verdict.hasPrefix("un"),
                   let index = takenBack.firstIndex(of: pair[1]) {
                    takenBack.remove(at: index)
                    verdict = "taken back"
                }
                found.append(Correction(at: at, heard: pair[0], corrected: pair[1], verdict: verdict))
                if found.count == limit { return found }
            }
        }
        return found
    }

    private static func trim() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
              size > limit, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n")
        try? (lines.suffix(lines.count / 2).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

/// A copy of each recording, kept on this Mac and nowhere else.
///
/// Two reasons to keep one. With `keepAudio` on, every dictation is kept, so another
/// transcriber can be measured on real speech and a run that came out wrong can be transcribed
/// again from the history. With it off, only a recording that produced no text is kept, for
/// the week in which someone might still want it back: a dictation lost with nothing to show
/// for it is worse than a file in a folder. Audio is more personal than the text, so it never
/// leaves this folder and is capped.
enum AudioArchive {
    static let folder = AppSupport.file("audio")
    /// Was 300. At 32 KB a second that is roughly 30 MB per hundred ten-second dictations, so
    /// a thousand stays under a few hundred MB, and it is what a comparison of engines or a
    /// study of one voice's intonation needs to draw on.
    private static let keep = 1_000
    /// How long a rescued recording stays when nothing else is being kept.
    private static let rescueDays = 7.0

    static var keepsEverything: Bool { UserDefaults.standard.bool(forKey: "keepAudio") }

    /// The file name logged next to the run, or nil when archiving is off.
    static func save(_ wav: Data, at date: Date) -> String? {
        keepsEverything ? rescue(wav, at: date) : nil
    }

    /// Kept whatever the setting says: for a recording that would otherwise be lost. Safe to
    /// call for one already saved, which is simply written again under the same name.
    @discardableResult
    static func rescue(_ wav: Data, at date: Date) -> String {
        let name = ISO8601DateFormatter().string(from: date).replacingOccurrences(of: ":", with: "-") + ".wav"
        DispatchQueue.global(qos: .utility).async {
            let manager = FileManager.default
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try? wav.write(to: folder.appendingPathComponent(name))
            // ISO names sort by time, so the oldest are first.
            let files = ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".wav") }.sorted()
            for old in files.dropLast(keep) { try? manager.removeItem(at: folder.appendingPathComponent(old)) }
        }
        return name
    }

    static func url(for name: String) -> URL { folder.appendingPathComponent(name) }

    static func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(for: name).path) }

    /// At launch, when not everything is kept: the rescued recordings that have had their week.
    static func prune() {
        guard !keepsEverything else { return }
        DispatchQueue.global(qos: .utility).async {
            let manager = FileManager.default
            let cutoff = Date().addingTimeInterval(-rescueDays * 86_400)
            for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".wav") {
                let file = folder.appendingPathComponent(name)
                let made = (try? manager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
                if let made, made < cutoff { try? manager.removeItem(at: file) }
            }
        }
    }
}
