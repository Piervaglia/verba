import Foundation

/// Where the editable configuration lives.
///
/// One place rather than a path built in each file: the folder moved once when the app was
/// renamed, and two copies of that string would have drifted apart the first time.
enum AppSupport {
    static let directory: URL = {
        let manager = FileManager.default
        let base = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Named after the app, so a second build under another name (a clean copy to try the
        // first launch, say) keeps its own vocabulary and log instead of reading this one's.
        let name = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Verba"
        let current = base.appendingPathComponent(name, isDirectory: true)
        let previous = base.appendingPathComponent("Pindrop", isDirectory: true)

        // Verba was called Detta until November 2026. Its words, fixes, history and log are
        // copied over once, and the old folder stays where it was as a backup. Only the app
        // named exactly Verba does this: a test copy under another name starts empty.
        let detta = base.appendingPathComponent("Detta", isDirectory: true)
        if name == "Verba", !manager.fileExists(atPath: current.path), manager.fileExists(atPath: detta.path) {
            try? manager.copyItem(at: detta, to: current)
        }

        // Carry the rules and the vocabulary across the rename instead of silently starting
        // from the defaults in a new folder.
        if !manager.fileExists(atPath: current.path), manager.fileExists(atPath: previous.path) {
            try? manager.moveItem(at: previous, to: current)
        }
        try? manager.createDirectory(at: current, withIntermediateDirectories: true)
        return current
    }()

    static func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
}
