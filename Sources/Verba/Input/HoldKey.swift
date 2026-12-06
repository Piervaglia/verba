import CoreGraphics
import Foundation

/// Dictating with one key: a modifier held on its own, with no Space to go with it.
///
/// Beside the ⌃Space chords, never instead of them: those stay exactly as they were, and are
/// the way back if a single key turns out to get in the way of something.
///
/// Everything in this file is pure, the choice of key, what an event means to it and the
/// state machine that follows a hold, so `make check` can run all of it. The event tap that
/// feeds it cannot be tested without Accessibility and a person at the keyboard.
enum HoldKey: String, CaseIterable, Identifiable {
    case off, control, fn, rightOption, rightCommand

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Off, ⌃Space only"
        case .control: return "Hold ⌃ Control"
        case .fn: return "Hold fn (🌐)"
        case .rightOption: return "Hold right ⌥ Option"
        case .rightCommand: return "Hold right ⌘ Command"
        }
    }

    /// Whether a click with the key held is a shortcut of its own (⌃click is a right click,
    /// ⌥click and ⌘click mean things too), so a click early in a hold throws the start away.
    /// fn with a click means nothing on a Mac: there a click is only someone putting the cursor
    /// where the words should go, often a moment after starting to speak, and it must never
    /// cost the recording. Before 23/11 it did, within the first second (18 times in two days).
    var clickMakesShortcut: Bool { self != .fn }

    /// For the shortcut list, next to the chords.
    var glyph: String? {
        switch self {
        case .off: return nil
        case .control: return "hold ⌃"
        case .fn: return "hold fn"
        case .rightOption: return "hold right ⌥"
        case .rightCommand: return "hold right ⌘"
        }
    }

    /// Virtual key codes, from HIToolbox's Events.h: kVK_Control 0x3B and kVK_RightControl 0x3E,
    /// kVK_Function 0x3F, kVK_RightOption 0x3D, kVK_RightCommand 0x36.
    var keyCodes: Set<CGKeyCode> {
        switch self {
        case .off: return []
        case .control: return [0x3B, 0x3E]
        case .fn: return [0x3F]
        case .rightOption: return [0x3D]
        case .rightCommand: return [0x36]
        }
    }

    var flag: CGEventFlags {
        switch self {
        case .off: return []
        case .control: return .maskControl
        case .fn: return .maskSecondaryFn
        case .rightOption: return .maskAlternate
        case .rightCommand: return .maskCommand
        }
    }

    /// The modifier that locks a recording on when it is tapped while the key is held, so a
    /// long dictation does not need a finger kept down. Control next to fn, where the two sit
    /// side by side; Shift with every other key, as in the ⌃Space chords.
    var lockFlag: CGEventFlags {
        switch self {
        case .off: return []
        case .fn: return .maskControl
        case .control, .rightOption, .rightCommand: return .maskShift
        }
    }

    /// kVK_Control 0x3B and kVK_RightControl 0x3E, or kVK_Shift 0x38 and kVK_RightShift 0x3C.
    var lockKeyCodes: Set<CGKeyCode> {
        switch self {
        case .off: return []
        case .fn: return [0x3B, 0x3E]
        case .control, .rightOption, .rightCommand: return [0x38, 0x3C]
        }
    }

    /// For the shortcut list.
    var lockGlyph: String? {
        switch self {
        case .off: return nil
        case .fn: return "while holding fn, tap ⌃"
        case .control: return "while holding ⌃, tap ⇧"
        case .rightOption: return "while holding ⌥, tap ⇧"
        case .rightCommand: return "while holding ⌘, tap ⇧"
        }
    }

    /// The modifiers that make a chord. Caps Lock is left out: it is a state, not a key held.
    static let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]

    static let escape: CGKeyCode = 0x35

    /// What an event means to the hold, or nil when it means nothing to it (a key coming up).
    func input(type: CGEventType, keyCode: CGKeyCode, flags: CGEventFlags) -> ModifierHold.Input? {
        guard self != .off else { return nil }
        switch type {
        case .flagsChanged:
            guard keyCodes.contains(keyCode) else {
                // The lock: its modifier going down while the key is held and nothing else is.
                let isLock = lockKeyCodes.contains(keyCode) && flags.contains(lockFlag) && flags.contains(flag)
                    && flags.intersection(Self.modifiers).subtracting([flag, lockFlag]).isEmpty
                return isLock ? .lock : .other
            }
            guard flags.contains(flag) else { return .up }
            // Down while another modifier is already held is the start of a chord (⇧⌃…).
            return flags.intersection(Self.modifiers).subtracting(flag).isEmpty ? .down : .other
        case .keyDown:
            return keyCode == Self.escape ? .cancel : .other
        default:
            return nil
        }
    }

    // MARK: - Preference

    private static let defaultsKey = "holdKey"

    /// Read on every key event, so it is kept in memory rather than asked of UserDefaults.
    private static var stored = HoldKey(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .fn

    /// fn by default: bottom left on every Mac keyboard, easy to find without looking. The
    /// catch is that macOS has its own use for 🌐, and other dictation apps take fn too: the
    /// welcome says how to quiet the first, and Control is one tap away for the second.
    static var current: HoldKey {
        get { stored }
        set {
            stored = newValue
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }
}

/// One hold of the key, from down to up.
///
/// The hard part is telling a hold from a shortcut, because the key is a modifier and is also
/// pressed for ⌃C, ⌃click and the rest. Two things decide it. Recording only starts once the
/// key has been down on its own for `delay`, which a typed shortcut never is. And for
/// `shortcutWindow` after that, another key still means it was a slow shortcut, and what was
/// recorded is thrown away. Past that window it is plainly a dictation, and a key brushed by
/// accident must not cost a minute of speech: the key goes to the app and recording carries on.
///
/// No clock and no timer in here. The caller says what time it is and runs the delay.
struct ModifierHold {
    enum Input: Equatable {
        /// The key went down with no other modifier held.
        case down
        case up
        /// Any other key or modifier, or a mouse button.
        case other
        /// Escape: throws the recording away whenever it is pressed.
        case cancel
        /// The lock modifier, tapped while the key is held: keep recording with no key down.
        case lock
        /// The delay started by `.arm` with this number ran out.
        case elapsed(Int)
    }

    enum Output: Equatable {
        case none
        /// Start the delay, and hand the number back in `.elapsed` when it runs out.
        case arm(Int)
        case begin
        /// Start recording already locked on: the lock was tapped before recording had begun.
        case beginLatched
        /// The recording under way is now locked on.
        case latch
        case end
        /// Recording had started and is thrown away, this many seconds in.
        case discard(after: TimeInterval)
    }

    /// `latched` is recording with no key held. `unlatching` is the key pressed again while
    /// latched, waiting to see whether it comes up on its own, which ends the run, is joined
    /// by the lock modifier, which ends it too, or by any other key, which makes it an fn
    /// shortcut and changes nothing.
    enum State: Equatable { case idle, armed, recording, latched, unlatching }

    static let delay: TimeInterval = 0.15
    static let shortcutWindow: TimeInterval = 1.0

    private(set) var state: State = .idle
    /// Numbers the delays, so one left over from an earlier press cannot start this one.
    private var generation = 0
    private var beganAt: TimeInterval = 0

    mutating func handle(_ input: Input, at time: TimeInterval) -> Output {
        switch (state, input) {
        case (.idle, .down), (.armed, .down):
            // From `armed` this is a second press whose key-up was never seen. Starting over
            // makes the delay already running a stale one.
            generation += 1
            state = .armed
            return .arm(generation)

        case (.recording, .down):
            // The key-up was lost (the tap was switched off for a moment) and the run is still
            // going. This press ends it when it comes up, instead of leaving it stuck.
            return .none

        case (.armed, .elapsed(let number)) where number == generation:
            state = .recording
            beganAt = time
            return .begin

        case (.armed, .lock):
            // Locked before the delay ran out: there is no doubt left about what is meant.
            generation += 1
            state = .latched
            beganAt = time
            return .beginLatched

        case (.recording, .lock):
            state = .latched
            return .latch

        case (.latched, .down):
            state = .unlatching
            return .none

        case (.unlatching, .up):
            state = .idle
            return .end

        case (.unlatching, .lock), (.latched, .lock):
            // The same two keys that locked it on unlock it. This is the ending that does not
            // need the key tapped on its own, which macOS takes for its own 🌐 shortcut and
            // answers by opening the emoji panel over the field the words are meant for.
            state = .idle
            return .end

        case (.unlatching, .other):
            state = .latched
            return .none

        case (.latched, .cancel), (.unlatching, .cancel):
            state = .idle
            return .discard(after: time - beganAt)

        case (.latched, _), (.unlatching, _):
            // The key coming up, other keys, a stale delay: locked on means none of them end it.
            return .none

        case (.armed, .up), (.armed, .other), (.armed, .cancel):
            // A tap, or a shortcut. Nothing was recorded, so there is nothing to undo.
            state = .idle
            return .none

        case (.recording, .up):
            state = .idle
            return .end

        case (.recording, .other):
            guard time - beganAt <= Self.shortcutWindow else { return .none }
            state = .idle
            return .discard(after: time - beganAt)

        case (.recording, .cancel):
            state = .idle
            return .discard(after: time - beganAt)

        default:
            return .none
        }
    }

    /// Back to idle without a word, for when a ⌃Space run takes over: the key is part of that
    /// chord now. Any delay still running is made stale.
    mutating func reset() {
        generation += 1
        state = .idle
    }
}
