import Foundation

/// Corrections the user has taught outright: what was heard, and what it should have been.
///
/// The vocabulary alone cannot do this. Its correction pass never touches an ordinary word,
/// which is what keeps "dimmi" from turning into a name, and some names are heard as exactly
/// that: KaSa comes out as "casa", a perfectly good Italian word. Once the user has fixed
/// "casa" to "KaSa" by hand, that is no longer a guess about spelling, it is an instruction,
/// and it is applied to the letter from then on.
///
/// Only name-shaped corrections get in here (the learner decides), never one ordinary word for
/// another: "cloud" fixed to "claude" once must not rewrite every cloud that follows. And a
/// pair is undone the same way it was made, by changing the word back.
enum Replacements {
    static let fileURL = AppSupport.file("replacements.json")

    /// What was heard, lowercased and without punctuation, to what it becomes.
    static var pairs: [String: String] {
        get { (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: fileURL))) ?? [:] }
        set {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(newValue).write(to: fileURL, options: .atomic)
        }
    }

    /// The form a heard word is filed and looked up under.
    static func key(_ heard: String) -> String {
        heard.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map { $0.trimmingCharacters(in: CharacterSet.alphanumerics.inverted) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Applies every pair to `text`, whole words only, whatever their case, keeping the
    /// punctuation around them. The longest heard form wins where two overlap.
    static func applying(_ pairs: [String: String], to text: String) -> String {
        guard !pairs.isEmpty else { return text }
        let widest = pairs.keys.map { $0.split(separator: " ").count }.max() ?? 1
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)

        let isEdge: (Character) -> Bool = { !($0.isLetter || $0.isNumber) }
        var index = 0
        while index < words.count {
            for width in stride(from: min(widest, words.count - index), through: 1, by: -1) {
                let slice = words[index..<(index + width)]
                guard !slice.contains(where: \.isEmpty) else { continue }
                let window = slice.joined(separator: " ")
                let lead = String(window.prefix(while: isEdge))
                let rest = window.dropFirst(lead.count)
                let trail = String(String(rest.reversed().prefix(while: isEdge)).reversed())
                let core = String(rest.dropLast(trail.count))
                guard let corrected = pairs[key(core)], corrected != core else { continue }
                words.replaceSubrange(index..<(index + width), with: [lead + corrected + trail])
                break
            }
            index += 1
        }
        return words.joined(separator: " ")
    }
}
