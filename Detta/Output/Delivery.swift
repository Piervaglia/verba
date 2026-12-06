import Foundation

/// Whether a dictation got to where it was going.
///
/// Pasting is a keystroke sent to whatever has the keyboard, and nothing comes back to say it
/// was taken. A dictation of forty-four seconds was once pasted into the emoji panel macOS had
/// just opened over the field, logged as inserted, and was gone. So the field is looked at
/// before and after, and this says what the two looks add up to.
///
/// Three answers, not two. "Did not land" puts a yellow chip on the control that hands the
/// text back, and a chip after a dictation that did land is worse than no chip at all.
///
/// So "did not land" takes something seen, never something not heard. The first version of
/// this called it a miss when the app in front answered that nothing had the keyboard. The
/// day after, the app dictated into all day (a chat built on a web view) stopped answering
/// that question, said "nothing" eight times running while every paste went in, and the chip
/// came up after each of them. An app's silence about its fields is a fact about the app.
/// What counts is: a field that gave its length before the paste and gives the same one
/// after three looks, or the emoji panel still standing in front of it.
///
/// Pure, so `make check` runs all of it. The looks themselves are in `TextInserter`.
enum Delivery: Equatable {
    case landed
    case unknown
    case missed(Reason)

    enum Reason: String {
        /// No longer given as a verdict, see above. Kept because lines in the run log from
        /// the day it was still carry it, and have to read as something.
        case noField = "no text field was selected"
        /// The field is exactly as it was before the paste.
        case unchanged = "the text did not arrive in the field"
        /// The emoji panel had the keyboard and would not go away.
        case focusTaken = "the emoji panel was in the way"
    }

    /// What the app in front said when asked what has the keyboard.
    enum Focus: Equatable {
        case element(role: String?)
        /// It answered, and the answer was nothing. Which may be true, or may be a web view
        /// that has its accessibility switched off: there is no telling the two apart.
        case none
        /// It did not answer in time, or cannot be asked.
        case unanswered
    }

    /// As written in the run log, and read back from it by the history.
    var stored: String {
        switch self {
        case .landed: return "landed"
        case .unknown: return "unknown"
        case .missed(let reason): return "missed: \(reason.rawValue)"
        }
    }

    init?(stored: String) {
        switch stored {
        case "landed": self = .landed
        case "unknown": self = .unknown
        default:
            guard stored.hasPrefix("missed: "), let reason = Reason(rawValue: String(stored.dropFirst(8))) else { return nil }
            self = .missed(reason)
        }
    }

    /// Whether a verdict read back from the log is one to believe. Not the ones given on an
    /// app's say-so that nothing had the keyboard.
    var isEvidence: Bool { self != .missed(.noField) }

    /// Roles that take no text whatever is pasted at them.
    static let rolesWithoutText: Set<String> = [
        "AXButton", "AXImage", "AXMenuBar", "AXMenuBarItem", "AXMenu", "AXMenuItem", "AXToolbar",
        "AXTabGroup", "AXCheckBox", "AXRadioButton", "AXSlider", "AXPopUpButton", "AXDisclosureTriangle",
    ]

    /// What the focus alone suggests, for the run log and nothing else. It has never been
    /// seen to be right in real use, and has been seen to be wrong, so it raises no chip; it
    /// is written down so that the day it could be trusted, there is a record to check it on.
    static func hunch(focus: Focus, caretKnown: Bool) -> String? {
        switch focus {
        case .none: return "nothing had the keyboard"
        case .element(let role?) where !caretKnown && rolesWithoutText.contains(role): return "\(role) takes no text"
        default: return nil
        }
    }

    /// - viaAccessibility: the text was written through Accessibility and read back, which is
    ///   its own proof.
    /// - before, after: the field just before the paste and a moment after it.
    /// - returnPressed: Return went down in between. In a chat that sends the message and
    ///   empties the field, which then looks exactly like a paste that never arrived.
    /// - panelStayed: the emoji panel was up and could not be closed, so nothing was pasted.
    static func judge(viaAccessibility: Bool, before: FieldProbe?, after: FieldProbe?,
                      returnPressed: Bool, panelStayed: Bool) -> Delivery {
        if panelStayed { return .missed(.focusTaken) }
        if viaAccessibility { return .landed }
        guard let changed = FieldProbe.changed(from: before, to: after) else { return .unknown }
        if changed { return .landed }
        return returnPressed ? .unknown : .missed(.unchanged)
    }

    /// Whether the verdict can still change on a later look. Only a field that has not
    /// changed yet can: some apps take a paste a few hundred milliseconds late.
    var isWorthASecondLook: Bool { self == .missed(.unchanged) }
}

/// What a field says about its own contents, cheaply: how long they are, and what they are
/// when it will say. Taken before a paste and again after it.
struct FieldProbe: Equatable {
    var characters: Int?
    var value: String?

    /// Whether the field changed between two looks, or nil when the two cannot be compared.
    ///
    /// The count is asked first. A `contenteditable` in Chromium, which is what most chat
    /// composers are, reports an empty value whatever it holds, and comparing two empty
    /// strings would call every paste into one a failure.
    static func changed(from before: FieldProbe?, to after: FieldProbe?) -> Bool? {
        guard let before, let after else { return nil }
        let values: Bool? = {
            guard let old = before.value, let new = after.value, !(old.isEmpty && new.isEmpty) else { return nil }
            return old != new
        }()
        if let old = before.characters, let new = after.characters {
            // The same length can still be other text: a selection replaced by as many letters.
            return old != new || values == true
        }
        return values
    }
}

/// Places where "did not land" turned out to be a false alarm.
///
/// Some editors take their keys through a hidden field that is emptied after every one, and
/// so never change as far as Accessibility can tell. There the chip would come up after each
/// dictation, be closed each time, and teach the user to ignore it everywhere. Three chips
/// closed without the text being taken, in the same place, and that place is no longer judged.
///
/// Whatever shows the chip was right, or the place readable, starts the count again and lifts
/// the silence: the text taken from the chip, or a paste seen to change the field there.
/// Nothing makes a place trusted for good. The same app answered at eight and had gone quiet
/// by nine; whether a field can be read is a fact about the moment, not about the app.
enum DeliveryBlindSpots {
    private static let key = "deliveryBlindSpots"
    static let limit = 3

    /// The app, and the site when it is a browser: one editor in one tab must not silence the
    /// whole browser.
    static func place(bundleID: String?, url: String?) -> String {
        let host = url.flatMap { URLComponents(string: $0)?.host } ?? ""
        return host.isEmpty ? (bundleID ?? "unknown") : "\(bundleID ?? "unknown")|\(host)"
    }

    static func isBlind(_ place: String, defaults: UserDefaults = .standard) -> Bool {
        (counts(defaults)[place] ?? 0) >= limit
    }

    /// The chip was closed there without the text being taken.
    static func dismissed(at place: String, defaults: UserDefaults = .standard) {
        var all = counts(defaults)
        all[place, default: 0] += 1
        defaults.set(all, forKey: key)
    }

    /// The text was taken from the chip there, or a paste was seen to land there.
    static func recovered(at place: String, defaults: UserDefaults = .standard) {
        var all = counts(defaults)
        guard all.removeValue(forKey: place) != nil else { return }
        defaults.set(all, forKey: key)
    }

    private static func counts(_ defaults: UserDefaults) -> [String: Int] {
        defaults.dictionary(forKey: key) as? [String: Int] ?? [:]
    }
}
