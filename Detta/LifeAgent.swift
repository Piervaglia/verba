import Foundation

/// The LifeOS agent behind the ⌃⌥⌘Space chord. It is a separate program, `life`, and it only
/// exists on a Mac where LifeOS is installed. Everywhere else the chord, its rows in Settings
/// and its cursor are switched off, instead of leaving a shortcut that records and then fails.
enum LifeAgent {
    static let executable = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/bin/life")

    /// Read once: installing LifeOS is rare enough that relaunching Detta afterwards is fine.
    static let isInstalled = FileManager.default.isExecutableFile(atPath: executable.path)
}
