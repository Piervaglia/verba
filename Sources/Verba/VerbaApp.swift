import AVFoundation
import AppKit
import Combine
import SwiftUI

@main
enum VerbaApp {
    @MainActor private static var delegate: AppDelegate?

    @MainActor
    static func main() {
        // `Verba --snapshot <pane> <file.png> [--dark] [--height N]` draws one settings pane
        // to a picture and quits, without a menu bar item, a key tap or a microphone. It is
        // how a change to these screens gets looked at before it is installed.
        if let flag = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > flag + 2 {
            Snapshot.run(Array(CommandLine.arguments[(flag + 1)...]))
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--glow-demo") {
            let seconds = CommandLine.arguments.indices.contains(flag + 1) ? Double(CommandLine.arguments[flag + 1]) ?? 4 : 4
            EdgeGlow.demo(seconds: seconds)
            return
        }
        // `Verba --snapshot-ui <dir>` draws the round menu (four places, light and dark), the
        // recall hook and the menu bar icon to PNGs in <dir>, for looking at them unseen.
        if let flag = CommandLine.arguments.firstIndex(of: "--snapshot-ui"), CommandLine.arguments.count > flag + 1 {
            Snapshot.ui(into: CommandLine.arguments[flag + 1])
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--snapshot-onboarding"), CommandLine.arguments.count > flag + 1 {
            Snapshot.onboarding(into: CommandLine.arguments[flag + 1])
            return
        }
        // `Detta --transcribe <file.wav> <language> [word,word,…]`: this Mac's transcription of
        // a recording, without and with those words to listen for.
        if let flag = CommandLine.arguments.firstIndex(of: "--transcribe"), CommandLine.arguments.count > flag + 2 {
            let args = Array(CommandLine.arguments[(flag + 1)...])
            let words = args.count > 2 ? args[2].split(separator: ",").map(String.init) : []
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await Snapshot.transcribe(path: args[0], language: args[1], words: words)
                done.signal()
            }
            while done.wait(timeout: .now()) == .timedOut { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
            return
        }
        if CommandLine.arguments.contains("--list-menu") {
            Snapshot.listMenu()
            return
        }
        // `Detta --export <file>` and `Detta --import <file>`: the buttons in Settings ›
        // General › Another Mac, without the window, for making and checking the file.
        if let flag = CommandLine.arguments.firstIndex(of: "--export"), CommandLine.arguments.count > flag + 1 {
            let written = (try? PortableActions.export()?.write(to: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))) != nil
            print(written ? "exported" : "could not export")
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--import"), CommandLine.arguments.count > flag + 1 {
            do {
                print(try PortableActions.importFile(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))))
            } catch {
                print("not imported: \(error.localizedDescription)")
            }
            return
        }
        let delegate = AppDelegate()
        VerbaApp.delegate = delegate // NSApplication only holds the delegate weakly
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

/// AppKit owns the shell: a status item and one settings window. SwiftUI's `MenuBarExtra`
/// and `Settings` scenes gave no way to tell a missing status item from a silent no-op, and
/// this app has no other windows to justify the scene lifecycle.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let dictation = DictationController.shared
    private var statusItem: NSStatusItem?
    private var settings: SettingsWindowController?
    private var indicator: RecordingIndicator?
    private var control: FloatingControl?
    private var glow: EdgeGlow?
    private var onboarding: OnboardingWindowController?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // An .accessory app never shows a menu bar, but NSApplication still dispatches key
        // equivalents through NSApp.mainMenu. Without this there is no Edit menu, and no ⌘V
        // in any text field of the settings window.
        NSApp.mainMenu = Self.makeMainMenu()

        // A first launch walks through the permissions one page at a time, each explained
        // before macOS asks; everyone else gets the old behaviour.
        let firstLaunch = Onboarding.isNeeded
        if !firstLaunch {
            // Ask now rather than at the first recording: until something requests it, the app
            // does not even appear in System Settings › Privacy & Security › Microphone.
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = StatusGlyph.image(.rest)
        statusItem = item
        rebuildMenu()

        dictation.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in self?.apply(phase) }
            .store(in: &cancellables)

        dictation.$styleFailure
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rebuildMenu() }
            .store(in: &cancellables)

        dictation.$lastLearning
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rebuildMenu() }
            .store(in: &cancellables)

        // The ball put away or brought back: the status menu offers the way back only then,
        // and the icon counts the wait down.
        NotificationCenter.default.publisher(for: FloatingControl.changed)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
                self?.refreshAway()
            }
            .store(in: &cancellables)

        // Menu icons: on macOS 27 the ball's menu came up without them although every item
        // has one (`Detta --list-menu`). Asking for them explicitly; if they still do not show,
        // the cause is elsewhere.
        UserDefaults.standard.register(defaults: ["NSMenuEnableActionImages": true])

        indicator = RecordingIndicator(dictation: dictation)
        // The floating control shows dictation; the old capsule above keeps only the agent.
        if FloatingControl.isEnabled { control = FloatingControl(dictation: dictation) }
        glow = EdgeGlow(dictation: dictation)
        // A copy installed from the website checks there for updates; one built here never does.
        Updater.shared.start()
        NotificationCenter.default.publisher(for: Updater.changed)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rebuildMenu() }
            .store(in: &cancellables)

        dictation.asksForAccessAtLaunch = !firstLaunch
        dictation.startListeningForHotkey()
        if firstLaunch {
            showOnboarding()
            return
        }

        // While a permission or a key is still missing the app can do nothing, and a single
        // menu bar glyph is easy to miss. Once it can dictate it starts quietly.
        // Straight to the pane that can fix it: the permissions are in General, the keys an
        // engine may be missing in Advanced. Otherwise the window opens on History.
        if dictation.needsSetup {
            let hasPermissions = dictation.isHotkeyActive && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            showSettings(pane: hasPermissions ? .ai : .general)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        dictation.stopListeningForHotkey()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings(nil)
        return true
    }


    // MARK: - Main menu

    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Verba", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        return main
    }

    // MARK: - Status item

    private func apply(_ phase: DictationController.Phase) {
        awayTimer?.invalidate()
        awayTimer = nil
        glyphTimer?.invalidate()
        glyphTimer = nil
        switch phase {
        case .failed:
            statusItem?.button?.image = NSImage(systemSymbolName: phase.symbolName,
                                                accessibilityDescription: phase.accessibilityLabel)
            statusItem?.button?.image?.isTemplate = true
        case .idle:
            refreshAway()
        case .recording, .thinking:
            // Moves with the voice, about fifteen times a second and only while it has
            // something to show. The menu is not rebuilt for this, only the picture.
            let timer = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.drawGlyph() }
            }
            RunLoop.main.add(timer, forMode: .common)
            glyphTimer = timer
            drawGlyph()
        }
        rebuildMenu()
    }

    private var glyphTimer: Timer?
    private var awayTimer: Timer?

    /// While the ball is away and nothing is being dictated, the icon shows the time left as
    /// a ring running down; the menu says it in words.
    private func refreshAway() {
        awayTimer?.invalidate()
        awayTimer = nil
        guard dictation.phase == .idle else { return }
        guard FloatingControl.isHidden else {
            statusItem?.button?.image = StatusGlyph.image(.rest)
            return
        }
        statusItem?.button?.image = StatusGlyph.image(.away(fraction: FloatingControl.hiddenFraction))
        guard FloatingControl.hiddenFraction != nil else { return }
        // Twenty frames a second: the ring runs down smoothly instead of ticking.
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dictation.phase == .idle, FloatingControl.isHidden else { return }
                self.statusItem?.button?.image = StatusGlyph.image(.away(fraction: FloatingControl.hiddenFraction))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        awayTimer = timer
    }

    private func drawGlyph() {
        let time = ProcessInfo.processInfo.systemUptime
        switch dictation.phase {
        case .recording: statusItem?.button?.image = StatusGlyph.image(.listening(level: dictation.level, time: time))
        case .thinking: statusItem?.button?.image = StatusGlyph.image(.thinking(time: time))
        default: break
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        // Idle has no title: the shortcuts are in Settings, and a line of them on every open
        // was the widest thing in the menu.
        if let title = dictation.phase.menuTitle { menu.addItem(disabled(title)) }

        if case .failed(let message) = dictation.phase {
            menu.addItem(disabled(message))
            if !dictation.isHotkeyActive {
                menu.addItem(action("Open Accessibility Settings…", #selector(openAccessibilitySettings)))
            }
            menu.addItem(action("Dismiss", #selector(dismissError)))
        }

        if let failure = dictation.styleFailure {
            menu.addItem(.separator())
            menu.addItem(disabled("Style pass failing"))
            menu.addItem(disabled(failure))
        }

        addLearning(to: menu)

        menu.addItem(.separator())
        // The way back for a ball put away "until I bring it back", or before its time is up.
        if FloatingControl.isHidden {
            let left = FloatingControl.hiddenUntil.map { $0.timeIntervalSinceNow } ?? 0
            let when = FloatingControl.hiddenFraction == nil ? "" : left >= 90 ? " (back in \(Int((left / 60).rounded())) min)" : " (back in \(Int(left.rounded())) s)"
            menu.addItem(action("Show the Ball Again" + when, #selector(showBallAgain)))
        }
        if dictation.lastInsertion != nil {
            menu.addItem(action("Copy Last Result", #selector(copyLastResult)))
        }
        if let status = Updater.shared.status {
            menu.addItem(disabled(status))
        } else if let release = Updater.shared.available {
            menu.addItem(action("Update to \(release.version)…", #selector(installUpdate)))
        }
        menu.addItem(action("Settings…", #selector(showSettings(_:)), key: ","))
        menu.addItem(action("Welcome Guide…", #selector(showOnboarding)))
        menu.addItem(.separator())
        menu.addItem(action("Quit Verba", #selector(quit), key: "q"))

        while menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
        statusItem?.menu = menu
    }

    /// The badge that announces a learned word lasts three and a half seconds and only shows
    /// up when nothing is being dictated, so it is easy to miss and impossible to go back to.
    /// This is the copy that stays put, and it says why nothing was learned as well as what
    /// was, because "it did not work" and "it read the field and decided no" look identical
    /// from outside.
    private func addLearning(to menu: NSMenu) {
        guard let learning = dictation.lastLearning else { return }
        menu.addItem(.separator())

        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        menu.addItem(disabled("Last correction, \(clock.string(from: learning.at))"))

        if !learning.learned.isEmpty {
            menu.addItem(disabled("Learned: \(learning.learned.joined(separator: ", "))"))
            return
        }
        if learning.outcomes.isEmpty {
            // No pair came out of the diff at all, so name the read: it is the usual culprit.
            menu.addItem(disabled("Nothing learned, \(learning.trigger)"))
            return
        }
        for outcome in learning.outcomes.prefix(3) {
            menu.addItem(disabled("\(outcome.heard) → \(outcome.corrected): \(outcome.verdict)"))
        }
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }

    // MARK: - Actions

    /// Called back from the menu bar, the ball flies out of the icon it was called from.
    @objc private func showBallAgain() {
        var from: CGPoint?
        if let button = statusItem?.button, let window = button.window {
            let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
            from = CGPoint(x: frame.midX, y: frame.midY)
        }
        FloatingControl.showAgain(from: from, by: "status menu")
    }

    @objc func showSettings(_ sender: Any?) {
        if settings == nil { settings = SettingsWindowController(dictation: dictation) }
        NSApp.activate(ignoringOtherApps: true)
        settings?.showWindow(nil)
    }

    /// Settings, opened on one pane.
    func showSettings(pane: SettingsPane) {
        showSettings(nil)
        settings?.open(pane)
    }

    @objc private func installUpdate() { Updater.shared.install() }

    @objc func showOnboarding() {
        // A fresh guide each time it is opened: a closed one has stopped watching the
        // permissions, and should start again from its first page anyway.
        if onboarding?.window?.isVisible != true {
            onboarding = OnboardingWindowController(
                dictation: dictation,
                openSettings: { [weak self] pane in self?.showSettings(pane: pane) },
                onFinish: { [weak self] in self?.dictation.clearError() })
        }
        onboarding?.present()
    }

    @objc private func openAccessibilitySettings() {
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        NSWorkspace.shared.open(URL(string: pane)!)
    }

    @objc private func dismissError() { dictation.clearError() }

    @objc private func copyLastResult() {
        guard let last = dictation.lastInsertion else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(last, forType: .string)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

extension DictationController.Phase {
    var symbolName: String {
        switch self {
        case .idle: return "mic"
        case .recording: return "mic.fill"
        case .thinking: return "waveform"
        case .failed: return "exclamationmark.triangle"
        }
    }

    var menuTitle: String? {
        switch self {
        case .idle: return nil
        case .recording: return "Listening…"
        case .thinking: return "Transcribing…"
        case .failed: return "Dictation failed"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .idle: return "Verba, ready"
        case .recording: return "Verba, listening"
        case .thinking: return "Verba, transcribing"
        case .failed: return "Verba, error"
        }
    }
}
