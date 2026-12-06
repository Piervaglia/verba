import AppKit
import ApplicationServices
import CoreGraphics

/// Puts the finished text where the cursor is.
///
/// Preferred path is Accessibility: setting `kAXSelectedTextAttribute` inserts at the caret
/// (and replaces a selection) without touching the clipboard. `kAXValueAttribute` would work
/// too but replaces the whole field, which loses undo and breaks rich editors, so it is only
/// used for an empty field. Everything else falls back to a clipboard paste with restore.
enum TextInserter {
    enum Method: String {
        case accessibility = "Accessibility (at cursor)"
        case clipboard = "Clipboard paste (fallback)"
        case skipped = "Nothing to insert"
    }

    /// What an insert did, for the run log: which path the text took, what the app said about
    /// its caret, and whether a space went in front. And what is needed to tell afterwards
    /// whether the text arrived: what had the keyboard, and what the field held just before.
    struct Outcome: @unchecked Sendable {
        var method: Method
        var caret: Spacing.Caret = .unknown
        var spaced = false
        var focus: Delivery.Focus = .unanswered
        var before: FieldProbe?
        /// How many times Return had gone down when the text went in. See `returnsPressed`.
        var returnsAtInsert = 0
        fileprivate var element: ElementBox?

        init(method: Method, caret: Spacing.Caret = .unknown, spaced: Bool = false,
             focus: Delivery.Focus = .unanswered, before: FieldProbe? = nil, returnsAtInsert: Int = 0) {
            self.method = method
            self.caret = caret
            self.spaced = spaced
            self.focus = focus
            self.before = before
            self.returnsAtInsert = returnsAtInsert
        }

        /// The field as it is now, for comparing with `before`. Any thread: it asks another
        /// app a question, and must not be asked from the one the key tap lives on.
        func probeNow() -> FieldProbe? {
            element.map { TextInserter.probe($0.element) }
        }
    }

    /// AXUIElement is a CF type and safe to call from any thread, but it is not Sendable.
    fileprivate struct ElementBox: @unchecked Sendable {
        let element: AXUIElement
    }

    @discardableResult
    static func insert(_ text: String) -> Outcome {
        guard !text.isEmpty else { return Outcome(method: .skipped) }

        let app = NSWorkspace.shared.frontmostApplication
        let (focused, focus) = app.map { focusedElement(of: $0) } ?? (nil, .unanswered)
        let caret = focused.map { self.caret(of: $0) } ?? .unknown
        let continuing = last.flatMap { $0.pid == app?.processIdentifier ? $0.text : nil }
        let prefix = Spacing.prefix(for: text, caret: caret, continuing: continuing, afterReturn: afterReturn)
        let whole = prefix + text
        afterReturn = false

        let before = focused.map { probe($0) }
        let method: Method
        if let focused, let before, insertViaAccessibility(whole, into: focused, before: before) {
            method = .accessibility
        } else {
            pasteViaClipboard(whole)
            method = .clipboard
        }
        last = app.map { ($0.processIdentifier, whole) }
        var outcome = Outcome(method: method, caret: caret, spaced: !prefix.isEmpty, focus: focus, before: before,
                              returnsAtInsert: returnsPressed)
        outcome.element = focused.map(ElementBox.init)
        return outcome
    }

    /// Which app has the keyboard, asked of the system and not of the app in front. The two
    /// differ when a panel is up that does not come to the front: Spotlight, a launcher, the
    /// emoji panel. A paste then goes to the panel, and the field in the app in front stays
    /// as it was. Any thread, and never the main one: no timeout is set here, because one set
    /// on the system-wide element is set for every Accessibility call this process makes.
    /// Whoever waits for the answer bounds the wait.
    static func keyboardOwner() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(ref as! AXUIElement, &pid) == .success else { return nil }
        return pid
    }

    // MARK: - Apps that have stopped describing themselves

    private static let wakeLock = NSLock()
    private static var woken: [pid_t: Date] = [:]

    /// Asks an app built on a web view to describe its fields again.
    ///
    /// Electron apps, the chat this is mostly dictated into among them, keep their
    /// accessibility switched off until something asks for it, and answer "nothing has the
    /// keyboard" meanwhile. Detta then has no caret to space the words by, no field to learn
    /// corrections from and no way to tell whether a paste arrived. It had all three for days
    /// and lost them the morning the chat app was relaunched. The attribute is the one
    /// Electron documents for assistive tools; an app that is not Electron refuses it and
    /// nothing changes.
    ///
    /// Only for an app that has just answered "nothing", once per run of that app, and never
    /// on the main thread. Returns what was done, for the run log, or nil when nothing was.
    static func wake(_ app: NSRunningApplication) -> String? {
        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) == .noValue else { return nil }
        let isNew = wakeLock.withLock { () -> Bool in
            guard woken[pid] == nil else { return false }
            woken[pid] = Date()
            return true
        }
        guard isNew else { return nil }
        let result = AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        return result == .success ? "asked" : "refused (\(result.rawValue))"
    }

    /// Whether the app was asked to describe itself during this dictation or just before. Its
    /// tree is then still being built, and what it says about a field's length may be stale:
    /// nothing is to be concluded from it about a paste.
    static func wasJustWoken(_ pid: pid_t?) -> Bool {
        guard let pid else { return false }
        return wakeLock.withLock { woken[pid].map { Date().timeIntervalSince($0) < 20 } ?? false }
    }

    /// Whether any modifier key is physically down, asked of the keyboard itself.
    static var modifiersAreDown: Bool {
        !CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]).isEmpty
    }

    /// Puts text on the clipboard to stay, for the copy button of a dictation that has to be
    /// fetched by hand. Nothing here pastes it or puts the old clipboard back.
    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Where the last insert left the caret

    /// What Detta inserted last and into which app, for as long as nothing has been typed or
    /// clicked since. While this stands the caret is still at the end of that text, which is
    /// how two dictations in a row get their space in an app that will not report its caret.
    /// Main thread only.
    private static var last: (pid: pid_t, text: String)?

    /// The last thing the user did was press Return: the caret is at the start of a line.
    private static var afterReturn = false

    /// A key or a click that was not Detta's own: the caret may be anywhere now.
    static func userDidInput(isReturn: Bool = false) {
        last = nil
        afterReturn = isReturn
        if isReturn { returnsPressed += 1 }
    }

    /// Counts the Returns the user has pressed. A field emptied by sending a message looks,
    /// to the check that follows a paste, exactly like a paste that never arrived; a Return
    /// in between is what tells the two apart.
    private(set) static var returnsPressed = 0

    /// Marks the ⌘V that `pasteViaClipboard` posts. The paste goes through the same event tap
    /// that listens for the dictation key, and has to be told apart from the user's own keys
    /// there: read as one, it would end the one-key hold of the next dictation, and wipe the
    /// memory above the instant it was written.
    static let syntheticMark: Int64 = 0x4445_5454 // "DETT"

    // MARK: - Accessibility

    /// What has the keyboard in the app, and how the app answered. "Nothing" and "no answer"
    /// are kept apart: the first means the text has nowhere to go, the second only that the
    /// app was busy for a third of a second.
    private static func focusedElement(of app: NSRunningApplication) -> (AXUIElement?, Delivery.Focus) {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.35)

        var focusedRef: CFTypeRef?
        let answer = AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focusedRef)
        guard answer == .success, let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return (nil, answer == .noValue ? .none : .unanswered)
        }
        let element = focusedRef as! AXUIElement
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        return (element, .element(role: role as? String))
    }

    /// The field's own account of what it holds. See `FieldProbe`.
    fileprivate static func probe(_ element: AXUIElement) -> FieldProbe {
        func read(_ name: String) -> Any? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &ref) == .success else { return nil }
            return ref
        }
        return FieldProbe(characters: read(kAXNumberOfCharactersAttribute) as? Int,
                          value: read(kAXValueAttribute) as? String)
    }

    /// The character just before the caret, when the app will say.
    ///
    /// On a short leash: this runs on the main thread right before the insert, and an app that
    /// is slow to answer must not add a visible wait for the sake of one space.
    private static func caret(of element: AXUIElement) -> Spacing.Caret {
        AXUIElementSetMessagingTimeout(element, 0.12)
        defer { AXUIElementSetMessagingTimeout(element, 0.35) }

        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID() else { return .unknown }
        var range = CFRange()
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &range), range.location != kCFNotFound else { return .unknown }
        guard range.location > 0 else { return .startOfField }

        var before = CFRange(location: range.location - 1, length: 1)
        if let wrapped = AXValueCreate(.cfRange, &before) {
            var value: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, wrapped, &value
            ) == .success, let character = (value as? String)?.last {
                return .after(character)
            }
        }
        // Plain text fields answer the range question less often than they hand over the value.
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
           let units = (value as? String).map({ Array($0.utf16) }), range.location <= units.count {
            let unit = units[range.location - 1]
            // Half of an emoji is not whitespace, which is all that matters here.
            return .after(Unicode.Scalar(unit).map(Character.init) ?? "\u{FFFD}")
        }
        return .unknown
    }

    private static func insertViaAccessibility(_ text: String, into focused: AXUIElement, before: FieldProbe) -> Bool {
        if isSettable(focused, kAXSelectedTextAttribute),
           AXUIElementSetAttributeValue(focused, kAXSelectedTextAttribute as CFString, text as CFString) == .success,
           wroteThrough(focused, since: before) {
            return true
        }

        // Empty field: writing the value outright is safe and still keeps the clipboard clean.
        if before.value?.isEmpty == true, isSettable(focused, kAXValueAttribute),
           AXUIElementSetAttributeValue(focused, kAXValueAttribute as CFString, text as CFString) == .success,
           wroteThrough(focused, since: before) {
            return true
        }
        return false
    }

    /// Electron and Catalyst apps (WhatsApp among them) answer `.success` to an Accessibility
    /// write and then ignore it, so the write has to be read back. Elements that expose no
    /// AXValue are checked on AXNumberOfCharacters instead; one that exposes neither cannot
    /// be verified, and an unverifiable write counts as a failure so the paste path runs.
    ///
    /// Stricter than `FieldProbe.changed` on purpose, and not to be merged with it: a value
    /// that is empty before and after counts here as "not written", which sends the text down
    /// the paste path, where the same pair of looks means only "cannot tell".
    private static func wroteThrough(_ element: AXUIElement, since before: FieldProbe) -> Bool {
        let now = probe(element)
        if before.value != nil || now.value != nil { return now.value != before.value }
        if let characters = before.characters, let after = now.characters { return after != characters }
        return false
    }

    private static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }

    // MARK: - Clipboard fallback

    private static func pasteViaClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        let snapshot = pasteboard.pasteboardItems?.map { item -> [NSPasteboard.PasteboardType: Data] in
            var copy: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { copy[type] = data }
            }
            return copy
        } ?? []

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        // Give the receiving app a moment to see the new pasteboard generation.
        usleep(30_000)
        postCommandV()

        // The paste is asynchronous in the target app; restoring too early pastes the old
        // clipboard instead. 400 ms is slow enough for every app tried and invisible to the user.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard !snapshot.isEmpty else { return }
            pasteboard.clearContents()
            pasteboard.writeObjects(snapshot.map { entry in
                let item = NSPasteboardItem()
                for (type, data) in entry { item.setData(data, forType: type) }
                return item
            })
        }
    }

    /// Real modifier events around the V, posted to the HID tap. Setting `.maskCommand` on a
    /// lone key event is enough for AppKit apps but not for Electron or Catalyst ones, which
    /// track the modifier state themselves and drop a paste that never saw Command go down.
    private static func postCommandV() {
        let command: CGKeyCode = 55
        let v: CGKeyCode = 9
        let source = CGEventSource(stateID: .combinedSessionState)

        func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: syntheticMark)
            event.post(tap: .cghidEventTap)
            usleep(8_000)
        }

        post(command, down: true, flags: .maskCommand)
        post(v, down: true, flags: .maskCommand)
        post(v, down: false, flags: .maskCommand)
        post(command, down: false, flags: [])
    }
}
