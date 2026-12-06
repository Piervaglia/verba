import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Global dictation shortcuts, on a session event tap so the keystroke is swallowed instead
/// of typing a space into whatever has focus.
///
/// Two ways in, because holding a key through a long dictation is its own kind of work:
/// Control+Space is push to talk, Control+Shift+Space latches on and off. Adding Option to
/// either one switches the utterance from dictation to an instruction (Scribe); adding Command
/// instead drops the rewrite and types the words as spoken; adding both hands the words to the
/// LifeOS agent, which acts on the Mac and types nothing.
///
/// ponytail: the chord is a constant, not a preference. macOS ships "Select the previous
/// input source" on the same chord; if it wins, either turn it off in System Settings ›
/// Keyboard › Shortcuts › Input Sources, or change `keyCode` here.
final class PushToTalk {
    /// What the held utterance is for.
    enum Mode {
        /// Transcribe, then rewrite for the app being typed into.
        case dictate
        /// Transcribe and insert, nothing else. One round trip fewer, and the fastest path
        /// there is.
        case raw
        /// The words are an instruction; what gets typed is the answer to it.
        case command
        /// The words are a task for the Mac ("put on Coldplay"): `life agente` carries it out
        /// and nothing is typed.
        case agent
    }

    static let keyCode: CGKeyCode = 49 // space

    static let cancelKeyCode: CGKeyCode = 53 // escape

    /// Return and the keypad's Enter: in a chat this is the moment the composer still holds
    /// the finished sentence and is about to be emptied.
    static let commitKeyCodes: Set<CGKeyCode> = [36, 76]

    /// Latched mode: the same chord plus Shift. Press to start, press again to stop. The flag
    /// says which of the two started the run, so the badge can show the lock.
    var onPress: (Mode, _ latched: Bool) -> Void = { _, _ in }
    var onRelease: () -> Void = {}
    var onCancel: () -> Void = {}
    var onCommit: () -> Void = {}
    /// A one-key recording was locked on: no key is held any more.
    var onLatch: () -> Void = {}
    /// A one-key hold whose recording was thrown away, and how far in, for the run log: it
    /// is the only way to tell from real use whether the delay before recording is too short.
    var onHoldDiscarded: (TimeInterval, String) -> Void = { _, _ in }
    /// macOS switched the tap off because the main thread kept it waiting. Worth a line in the
    /// run log: whatever was pressed meanwhile never arrived.
    var onTapDisabled: () -> Void = {}
    /// A key or a click of the user's own went through to the app. Called inside the tap on
    /// every keystroke, so whatever is put here has to cost nothing.
    var onUserInput: (_ isReturn: Bool, _ isKey: Bool) -> Void = { _, _ in }

    /// What ended the last one-key run, for the run log: "tap" when the key coming up was
    /// seen, "lock chord" when a locked run was ended with the two keys that locked it,
    /// "watchdog" when the key-up was missed and the keyboard had to be asked. Nil for a run
    /// started with a ⌃Space chord.
    private(set) var lastHoldEnd: String?
    /// Whether the system's own idea of the modifiers can be trusted for this key. Checked at
    /// the start of every run, when the key is known to be down: if the system says it is up
    /// even then, it does not report this key, and the watchdog would end every dictation a
    /// quarter of a second in.
    private var watchdogSees = false

    /// One-key dictation, see `HoldKey`. It rides along on the same tap, and on a passive
    /// monitor for the mouse, and never changes what happens to an event.
    private var hold = ModifierHold()
    /// The key going down to end a locked run was kept from the apps, so its coming up is too.
    private var swallowedKeyDown = false
    private var mouseMonitor: Any?
    private var holdWatch: Timer?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isHeld = false
    /// True while the latched mode is running, so a key release does not end the utterance.
    private var isLatched = false
    /// When the latch chord went down, while it is still down. Holding it past
    /// `holdToTalk` means the user meant push to talk, so the release ends the run.
    private var latchPressedAt: CGEventTimestamp?
    private static let holdToTalk: CGEventTimestamp = 400_000_000 // ns

    var isTrusted: Bool { AXIsProcessTrusted() }
    /// Trust is not the whole story: the tap can still fail to be created.
    var isRunning: Bool { tap != nil }

    /// Asks for Accessibility once; macOS shows the prompt only when it is not yet granted.
    @discardableResult
    func requestTrust() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Returns false when Accessibility is missing, which is the only realistic failure.
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }

        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { proxy, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let listener = Unmanaged<PushToTalk>.fromOpaque(refcon).takeUnretainedValue()
                return listener.handle(proxy: proxy, type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.tap = tap
        self.runLoopSource = source

        // A click while the key is held makes it ⌃click, not dictation. Watched passively
        // rather than through the tap: this way it cannot hold up a single click anywhere.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            if HoldKey.current.clickMakesShortcut { self?.feedHold(.other, from: "mouse") }
            self?.onUserInput(false, false)
        }
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        holdWatch?.invalidate()
        holdWatch = nil
        hold.reset()
        swallowedKeyDown = false
        tap = nil
        runLoopSource = nil
        isHeld = false
        isLatched = false
        latchPressedAt = nil
    }

    /// Runs the hold's state machine and carries out what it asks for. Main thread only: the
    /// tap, the mouse monitor and the delay all arrive there.
    private func feedHold(_ input: ModifierHold.Input, from source: String = "tap") {
        switch hold.handle(input, at: ProcessInfo.processInfo.systemUptime) {
        case .none:
            break
        case .arm(let number):
            DispatchQueue.main.asyncAfter(deadline: .now() + ModifierHold.delay) { [weak self] in
                self?.feedHold(.elapsed(number))
            }
        case .begin:
            // Dictation only. The other modes are chords and stay on ⌃Space.
            DispatchQueue.main.async { self.onPress(.dictate, false) }
            watchHold()
        case .beginLatched:
            DispatchQueue.main.async { self.onPress(.dictate, true) }
        case .latch:
            // The watchdog stands down by itself: it only runs while a key is being held.
            DispatchQueue.main.async { self.onLatch() }
        case .end:
            lastHoldEnd = watchdogSees ? source : "\(source), watchdog blind to this key"
            DispatchQueue.main.async { self.onRelease() }
        case .discard(let after):
            DispatchQueue.main.async {
                self.onCancel()
                self.onHoldDiscarded(after, input == .cancel ? "escape" : source)
            }
        }
    }

    /// While a hold is recording, asks the keyboard itself whether the key is still down.
    ///
    /// The tap is not a reliable witness of a key coming up. macOS switches a tap off when the
    /// main thread keeps it waiting, and what is pressed or released meanwhile never arrives.
    /// A missed key-up left the microphone open and the badge on "Listening" until the next
    /// press. This closes the run within a quarter of a second, whatever the tap saw.
    private func watchHold() {
        holdWatch?.invalidate()
        holdWatch = nil
        watchdogSees = systemSeesKeyDown
        guard watchdogSees else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self, self.hold.state == .recording else {
                timer.invalidate()
                return
            }
            if !self.systemSeesKeyDown { self.feedHold(.up, from: "watchdog") }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdWatch = timer
    }

    /// The modifier state as the system keeps it, with no event tap in between. Asked both
    /// ways, by flag and by key, because not every key answers to both.
    private var systemSeesKeyDown: Bool {
        let key = HoldKey.current
        guard key != .off else { return false }
        return CGEventSource.flagsState(.combinedSessionState).contains(key.flag)
            || key.keyCodes.contains { CGEventSource.keyState(.combinedSessionState, key: $0) }
    }

    private func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // The system disables a tap that blocks for too long; re-arm instead of dying silently.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if type == .tapDisabledByTimeout { DispatchQueue.main.async { self.onTapDisabled() } }
            return Unmanaged.passUnretained(event)
        }

        // Detta's own ⌘V, on its way to the app. Not the user's, so nothing here reacts to it.
        if event.getIntegerValueField(.eventSourceUserData) == TextInserter.syntheticMark {
            return Unmanaged.passUnretained(event)
        }

        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))

        // A key that reaches the app may have moved the caret. The two this tap swallows, the
        // chord's Space and the Escape that cancels a run, never get there.
        if type == .keyDown, !(code == Self.keyCode && event.flags.contains(.maskControl)),
           !(isHeld && code == Self.cancelKeyCode) {
            onUserInput(Self.commitKeyCodes.contains(code), true)
        }

        // While a ⌃Space run is going the key is part of that chord, so the hold stands down.
        if isHeld || isLatched {
            hold.reset()
        } else if let input = HoldKey.current.input(type: type, keyCode: code, flags: event.flags) {
            let before = hold.state
            feedHold(input, from: input == .lock ? "lock chord" : "tap")
            // The key tapped on its own to end a locked run is kept from everything after
            // this tap: macOS reads a lone tap of fn as its 🌐 shortcut and opens the emoji
            // panel, which then takes the paste. Whether keeping it back here is enough to
            // stop that depends on where macOS watches the key, which is not documented, so
            // it is done as a pair, down and up or neither, and nothing else relies on it.
            if type == .flagsChanged, HoldKey.current.keyCodes.contains(code) {
                if input == .down, before == .latched {
                    swallowedKeyDown = true
                    return nil
                }
                if input == .up, swallowedKeyDown {
                    swallowedKeyDown = false
                    return nil
                }
            }
        }

        let hasControl = event.flags.contains(.maskControl)
        let hasShift = event.flags.contains(.maskShift)
        // A held key auto-repeats its keyDown. For a toggle that meant on, off, on, off, ten
        // times a second, each one starting or stopping the microphone.
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        // Modifiers rather than three separate chords: Option instructs, Command skips the
        // rewrite, Shift latches, and they compose.
        let mode: Mode
        if event.flags.contains(.maskAlternate) && event.flags.contains(.maskCommand) {
            mode = .agent
        } else if event.flags.contains(.maskAlternate) {
            mode = .command
        } else if event.flags.contains(.maskCommand) {
            mode = .raw
        } else {
            mode = .dictate
        }

        // Without LifeOS there is no agent to hand the words to, so its chord is left to
        // whatever else wants it. Only when it would start a run: one already going still has
        // to see its key come up.
        if mode == .agent, !LifeAgent.isInstalled, code == Self.keyCode, !isHeld {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .keyDown where isHeld && code == Self.cancelKeyCode:
            // Escape mid-utterance throws the recording away instead of inserting it.
            isHeld = false
            isLatched = false
            DispatchQueue.main.async { self.onCancel() }
            return nil

        // Must come before the push-to-talk case: the latched chord also carries Control.
        case .keyDown where code == Self.keyCode && hasControl && hasShift:
            guard !isRepeat else { return nil }
            isLatched.toggle()
            isHeld = isLatched
            lastHoldEnd = nil
            let started = isLatched
            latchPressedAt = started ? event.timestamp : nil
            DispatchQueue.main.async { started ? self.onPress(mode, true) : self.onRelease() }
            return nil

        case .keyDown where code == Self.keyCode && hasControl:
            guard !isLatched else { return nil } // already running hands free
            if !isHeld {
                isHeld = true
                lastHoldEnd = nil
                DispatchQueue.main.async { self.onPress(mode, false) }
            }
            return nil // swallow: never type the space

        case .keyUp where code == Self.keyCode:
            let pressedAt = latchPressedAt
            latchPressedAt = nil
            if isLatched {
                // A quick tap latches; a long hold was push to talk with Shift in the way.
                guard let pressedAt, event.timestamp &- pressedAt > Self.holdToTalk else { return nil }
                isLatched = false
                isHeld = false
                DispatchQueue.main.async { self.onRelease() }
                return nil
            }
            if isHeld {
                isHeld = false
                DispatchQueue.main.async { self.onRelease() }
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .keyDown where Self.commitKeyCodes.contains(code):
            // Called synchronously, unlike every other callback here, and that is the point:
            // this runs before the app receives the Return. Dispatching it would read the
            // composer after the app had already cleared it, which is nothing at all.
            onCommit()
            return Unmanaged.passUnretained(event)

        case .flagsChanged where isHeld && !isLatched && !hasControl:
            // Control let go before space: treat it as the end of the utterance.
            isHeld = false
            DispatchQueue.main.async { self.onRelease() }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }
}
