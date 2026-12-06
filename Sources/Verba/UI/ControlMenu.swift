import AppKit

/// The menu that opens on a right click of the floating control.
///
/// Built here, away from the control, from plain values: so it can be listed and checked
/// without a control on screen, and so its wording is all in one place.
///
/// Three rules, after the first version broke each of them. Every item has an icon, or the
/// titles of a section do not line up: macOS indents a whole section as soon as one item in
/// it has one, and the first version had exactly one. A title is what the item does, in as
/// few words as that takes, and whatever needs explaining goes in the smaller line under it.
/// And nothing is listed that cannot be clicked.
///
/// Second version (23/11): only what is reached for in the middle of work. Copy the last
/// text, find an older one, get the ball out of the way for a while, settings. Moving the
/// ball is a drag, and the switches (always visible, edge light) and the learned words live
/// in Settings, where they were already.
enum ControlMenu {
    /// What the menu needs to know, and nothing of how it is known.
    struct Content {
        var pending: ControlModel.Pending?
        var history: [History.Entry]
        var holdKey: HoldKey
        var globeActsOnTap: Bool
        /// How long a fling sends the ball away, so the menu can say it.
        var flingSeconds: TimeInterval
    }

    /// The selectors the items send, to whoever is given as their target.
    struct Actions {
        var recover: Selector
        var dismiss: Selector
        var copyEntry: Selector
        var history: Selector
        var hide: Selector
        var settings: Selector
        var keyboardSettings: Selector
        var quit: Selector
    }

    /// The ways to put the ball away, in seconds. Zero is "until I bring it back".
    static let hideChoices: [(title: String, seconds: TimeInterval, symbol: String)] = [
        ("For 1 minute", 60, "1.circle"),
        ("For 10 minutes", 600, "10.circle"),
        ("For 1 hour", 3600, "clock"),
        ("Until I bring it back", 0, "eye.slash"),
    ]

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func build(_ content: Content, actions: Actions, target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, _ symbol: String, _ action: Selector?, note: String? = nil, tint: NSColor? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = action == nil ? nil : target
            item.image = Self.symbol(symbol, tint: tint)
            if let note { item.subtitle = note }
            return item
        }

        // Something waiting comes first: it is why the menu was opened, if it was.
        if let pending = content.pending {
            let copies = pending.kind == .copy
            menu.addItem(item(copies ? "Copy the text that did not arrive" : "Transcribe again and copy",
                              copies ? "doc.on.doc.fill" : "arrow.clockwise", actions.recover,
                              note: pending.detail, tint: .systemYellow))
            menu.addItem(item("Not needed", "xmark", actions.dismiss, note: "It stays in your recent dictations"))
            menu.addItem(.separator())
        }

        // The one thing done most: the last text again, one click, with its first words
        // under it so it is clear which one.
        if let last = content.history.first(where: { $0.text != nil }), let text = last.text {
            let copy = item("Copy the last dictation", "doc.on.doc", actions.copyEntry,
                            note: History.snippet(text, upTo: 46))
            copy.representedObject = last.id
            copy.toolTip = text
            menu.addItem(copy)
        }
        let recent = item("Recent dictations", "clock.arrow.circlepath", nil)
        recent.submenu = historyMenu(content.history, actions: actions, target: target)
        menu.addItem(recent)
        menu.addItem(.separator())

        let hide = item("Hide the ball", "eye.slash", nil,
                        note: "Or throw it away: it hides for \(Self.spoken(content.flingSeconds))")
        let choices = NSMenu()
        for choice in hideChoices {
            let entry = NSMenuItem(title: choice.title, action: actions.hide, keyEquivalent: "")
            entry.target = target
            entry.representedObject = choice.seconds
            entry.image = symbol(choice.symbol)
            if choice.seconds == 0 { entry.subtitle = "Bring it back from the menu bar icon" }
            choices.addItem(entry)
        }
        hide.submenu = choices
        menu.addItem(hide)
        menu.addItem(.separator())

        // The one fix for the emoji panel that is certain is a system setting, which only the
        // user may change. Said here, where the control is, for as long as it applies.
        if content.holdKey == .fn, content.globeActsOnTap {
            menu.addItem(item("Stop fn from opening emojis…", "globe", actions.keyboardSettings,
                              note: "Keyboard › Press 🌐 key to › Do Nothing", tint: .systemYellow))
            menu.addItem(.separator())
        }

        menu.addItem(item("Settings…", "gearshape", actions.settings))
        menu.addItem(item("Quit Verba", "power", actions.quit))
        return menu
    }

    /// "1 minute", "10 minuti", "1 hour": for the line under "Hide the ball".
    static func spoken(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes >= 60, minutes % 60 == 0 { return minutes == 60 ? "1 hour" : "\(minutes / 60) hours" }
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    /// The last dictations, newest first. A click copies one; the icon says so, or says that
    /// the click will transcribe first. The ones still asking for attention are in yellow, so
    /// they are found without reading a line.
    static func historyMenu(_ entries: [History.Entry], actions: Actions, target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        let shown = entries.filter { $0.text != nil || $0.audio != nil }.prefix(12)
        if shown.isEmpty {
            let none = NSMenuItem(title: "No dictations yet", action: nil, keyEquivalent: "")
            none.image = symbol("waveform")
            menu.addItem(none)
        }
        for entry in shown {
            let time = entry.at.map(clock.string(from:)) ?? ""
            let words = entry.text.map { History.snippet($0, upTo: 52) }
                ?? "\(History.length(entry.seconds)) to transcribe again"
            let line = NSMenuItem(title: "\(time)   \(words)", action: actions.copyEntry, keyEquivalent: "")
            line.target = target
            line.representedObject = entry.id
            line.toolTip = entry.text
            line.image = symbol(entry.text == nil ? "arrow.clockwise" : "doc.on.doc",
                                tint: entry.needsAttention ? .systemYellow : nil)
            menu.addItem(line)
        }
        menu.addItem(.separator())
        let all = NSMenuItem(title: "All history…", action: actions.history, keyEquivalent: "")
        all.target = target
        all.image = symbol("list.bullet.rectangle")
        menu.addItem(all)
        return menu
    }

    private static func symbol(_ name: String, tint: NSColor? = nil) -> NSImage? {
        var configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        if let tint { configuration = configuration.applying(NSImage.SymbolConfiguration(paletteColors: [tint])) }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

    /// The menu as lines of text, for checking it without opening it: every item must have
    /// an icon, and this is where a missing one shows.
    static func listing(_ menu: NSMenu, indent: String = "") -> [String] {
        menu.items.flatMap { item -> [String] in
            guard !item.isSeparatorItem else { return ["\(indent)────"] }
            let mark = item.image == nil ? "NO ICON" : "icon"
            let note = item.subtitle.map { "  (\($0))" } ?? ""
            let state = item.state == .on ? " ✓" : ""
            let line = "\(indent)[\(mark)] \(item.title)\(state)\(note)\(item.action == nil && item.submenu == nil ? "  — not clickable" : "")"
            return [line] + (item.submenu.map { listing($0, indent: indent + "    ") } ?? [])
        }
    }
}
