import AppKit
import CoreGraphics

/// What macOS itself does with the fn key, which it calls 🌐.
///
/// A tap of fn on its own is a system shortcut: by default it opens the emoji panel. Holding
/// fn to dictate never trips it, the hold is too long to be a tap. Ending a locked run does,
/// because that is exactly a tap of fn on its own, and the panel then sits over the field
/// with the keyboard in its hands just as the text is pasted.
enum GlobeKey {
    /// "Press 🌐 key to" in System Settings › Keyboard, as macOS stores it. Community lore,
    /// not documented by Apple: 0 change input source, 1 emoji and symbols, 2 dictation,
    /// 3 do nothing. Absent on this Mac while the panel was opening, so absent is not "nothing".
    static var usage: Int? {
        CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int
    }

    /// Whether a lone tap of fn makes macOS do something of its own.
    static var actsOnTap: Bool { usage != 3 }

    /// The one fix that is certain is the user's to make: set it to "Do Nothing".
    static func openKeyboardSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// The emoji and symbols panel, when it is on screen.
///
/// Known by the process that draws it, which macOS starts when the panel opens. Seen through
/// the window list, which gives owners and sizes without any permission and without reading
/// what is in a window.
enum EmojiPanel {
    private static let bundleID = "com.apple.CharacterPaletteIM"

    static var isUp: Bool {
        let owners = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
        guard !owners.isEmpty else { return false }
        return windowsOnScreen.contains { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, owners.contains(pid) else { return false }
            let bounds = window[kCGWindowBounds as String] as? [String: CGFloat]
            // Its helpers keep one-point windows around; the panel itself is a few hundred across.
            return (bounds?["Width"] ?? 0) > 60 && (bounds?["Height"] ?? 0) > 60
        }
    }

    /// Who has windows on screen, by name: for the run log after a locked run, so that if the
    /// panel turns out to belong to another process, the log says which.
    static var ownersOnScreen: [String] {
        Array(Set(windowsOnScreen.compactMap { $0[kCGWindowOwnerName as String] as? String })).sorted()
    }

    private static var windowsOnScreen: [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    /// Escape, which is how the panel is closed by hand. Marked as Detta's own, so the key tap
    /// does not take it for the user cancelling a recording.
    static func close() {
        let escape: CGKeyCode = 53
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: escape, keyDown: down) else { continue }
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: TextInserter.syntheticMark)
            event.post(tap: .cghidEventTap)
            usleep(8_000)
        }
    }

    /// Gets the panel out of the way before a paste. True when the way is clear: it was not
    /// up, or it closed. `was` says what became of it, for the run log.
    ///
    /// Only a panel that came up while the dictation was being spoken. One that was already
    /// open when it began is the user's own, the big Character Viewer left open in a corner,
    /// and sending Escape at it after every dictation would close it on them each time.
    @MainActor
    static func clear(wasUpAtStart: Bool) async -> (clear: Bool, was: String?) {
        guard !wasUpAtStart else { return (true, isUp ? "the user's own" : nil) }
        guard isUp else { return (true, nil) }
        close()
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(40))
            if !isUp {
                // The keyboard goes back to the field a moment after the panel has gone.
                try? await Task.sleep(for: .milliseconds(80))
                return (true, "closed")
            }
        }
        return (false, "stayed")
    }
}
