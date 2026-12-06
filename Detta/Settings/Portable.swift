import Foundation

/// What makes this Detta its owner's, in one small file, for taking it to another Mac.
///
/// The app is the same for everyone. What was added by using it is little: the names it was
/// taught, the fixes it learned from corrections, which key dictates, a few preferences. That
/// is what goes in the file. What stays behind is everything that is about this Mac or was
/// agreed for this Mac only: what was said and the recordings of it, whether recordings are
/// kept at all, which microphone, where a window was, and anything that is a secret.
///
/// An allowlist, not "everything except". The preferences hold things nobody decided to
/// carry, and a list of exceptions is only right until the next one is added.
///
/// Pure, so `make check` runs it: what goes in, what is refused, how two sets are merged.
enum Portable {
    static let format = 1
    static let fileName = "Verba settings.json"

    /// The preferences that travel.
    static let settings: Set<String> = [
        "holdKey", "transcriptionLanguage", "endWithFullStop", "showWordsWhileSpeaking",
        "learnFromCorrections", "pendingFixes",
        "floatingControl", "controlShowsAtRest", "controlPosition", "controlShowsGuides", "controlMagnetsEverywhere",
        "soundEnabled", "startSound", "stopSound", "learnedSound", "soundVolume", "edgeGlow",
        "accentColour", "edgeLightWarmth", "edgeLightStrength", "edgeLightSize", "edgeLightGrain", "edgeLightLiveliness", "edgeLightFadeIn",
        "edgeLightNoiseGate",
    ]

    /// Named, although the list above already leaves them out, so that a check can say so in
    /// words: these never go in the file. Keeping recordings was agreed for one Mac; the
    /// engine and the rewrite go with accounts, which do not travel; the rest is this Mac's.
    static let neverCarried: Set<String> = [
        "keepAudio", "keepRecordingsOnThisMac", "transcriptionEngine", "rewriteWithoutRule",
        "inputDeviceUID", "deliveryBlindSpots", "deliveryProvenPlaces", "agentCursor",
    ]

    /// The file's contents.
    static func pack(vocabulary: [String], fixes: [String: String], rules: Any?,
                     preferences: [String: Any], build: String, at date: Date) -> [String: Any] {
        var kept: [String: Any] = [:]
        for (key, value) in preferences where settings.contains(key) && JSONSerialization.isValidJSONObject([value]) {
            kept[key] = value
        }
        var pack: [String: Any] = [
            "detta": format,
            "madeAt": ISO8601DateFormatter().string(from: date),
            "build": build,
            "vocabulary": vocabulary,
            "fixes": fixes,
            "settings": kept,
        ]
        if let rules, JSONSerialization.isValidJSONObject(rules) { pack["rules"] = rules }
        return pack
    }

    static func data(_ pack: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: pack, options: [.prettyPrinted, .sortedKeys])
    }

    enum Failure: LocalizedError, Equatable {
        case notAFile
        case newer(Int)

        var errorDescription: String? {
            switch self {
            case .notAFile: return "This is not a file exported from Verba."
            case .newer(let format): return "This file was made by a newer Verba (format \(format)). Update Verba on this Mac first."
            }
        }
    }

    /// What a file holds, with anything that should not be in it taken out again: a file is
    /// only text, and may have been edited, or made by a version with a longer list.
    struct Contents {
        var vocabulary: [String]
        var fixes: [String: String]
        var settings: [String: Any]
        var rules: Any?
    }

    static func read(_ data: Data) throws -> Contents {
        guard let pack = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let format = pack["detta"] as? Int else { throw Failure.notAFile }
        guard format <= Self.format else { throw Failure.newer(format) }
        let stored = pack["settings"] as? [String: Any] ?? [:]
        return Contents(
            vocabulary: pack["vocabulary"] as? [String] ?? [],
            fixes: pack["fixes"] as? [String: String] ?? [:],
            settings: stored.filter { settings.contains($0.key) },
            rules: pack["rules"])
    }

    /// The names on this Mac with the incoming ones added. A name both have keeps the
    /// incoming spelling: the file is "my Detta as it is now", brought here on purpose.
    /// Nothing this Mac learned by itself is dropped, so importing twice, or importing after
    /// this Mac has learned things of its own, loses nothing.
    static func merged(vocabulary local: [String], with incoming: [String]) -> [String] {
        func key(_ term: String) -> String { term.lowercased().trimmingCharacters(in: .whitespaces) }
        let arriving = Dictionary(incoming.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        var result: [String] = []
        for term in local where !key(term).isEmpty && seen.insert(key(term)).inserted {
            result.append(arriving[key(term)] ?? term)
        }
        for term in incoming where !key(term).isEmpty && seen.insert(key(term)).inserted {
            result.append(term)
        }
        return result
    }

    /// The fixes on this Mac with the incoming ones added. Where both have a fix for the same
    /// heard word and disagree, the incoming one wins, for the same reason as above.
    static func merged(fixes local: [String: String], with incoming: [String: String]) -> [String: String] {
        local.merging(incoming) { _, arriving in arriving }
    }

    /// What an import adds, for telling the user what came in.
    static func news(vocabulary local: [String], fixes localFixes: [String: String], from contents: Contents) -> (words: Int, fixes: Int) {
        let words = merged(vocabulary: local, with: contents.vocabulary).count - merged(vocabulary: local, with: []).count
        let fixes = contents.fixes.filter { localFixes[$0.key] != $0.value }.count
        return (words, fixes)
    }

    /// The settings to write, with the fixes waiting for a second confirmation joined rather
    /// than replaced: those are learning in progress, on both Macs.
    static func merged(settings local: [String: Any], with incoming: [String: Any]) -> [String: Any] {
        var result = incoming
        if let arriving = incoming["pendingFixes"] as? [String] {
            let here = local["pendingFixes"] as? [String] ?? []
            result["pendingFixes"] = here + arriving.filter { !here.contains($0) }
        }
        return result
    }
}
