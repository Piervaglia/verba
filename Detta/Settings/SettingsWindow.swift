import AppKit
import SwiftUI

/// The panes of the settings window.
///
/// The tab bar is an `NSToolbar` in preference style rather than a SwiftUI `TabView`: on macOS
/// a `TabView` draws a segmented control, which belongs inside a document window, not at the
/// top of a settings window. The preference toolbar is also what macOS 26 renders as Liquid
/// Glass chrome on its own, so the window picks up the system look with no custom drawing.
enum SettingsPane: String, CaseIterable {
    // In the order a new user meets them: how to dictate, the words it should know, how it
    // looks, what AI adds. Then what was said and how much, and last what is set once and
    // left alone. Activity is reached from Advanced: it is for finding out what went wrong.
    case general, vocabulary, look, ai, prompts, history, stats, advanced, activity

    /// The panes with a button in the toolbar.
    static let toolbar: [SettingsPane] = [.general, .vocabulary, .look, .ai, .prompts, .history, .stats, .advanced]

    var title: String {
        switch self {
        case .general: return "General"
        case .vocabulary: return "Dictionary"
        case .look: return "Look"
        case .ai: return "AI"
        case .prompts: return "Styles"
        case .history: return "History"
        case .stats: return "Stats"
        case .advanced: return "Advanced"
        case .activity: return "Activity"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .vocabulary: return "character.book.closed"
        case .look: return "paintpalette"
        case .ai: return "sparkles"
        case .prompts: return "text.bubble"
        case .history: return "clock.arrow.circlepath"
        case .stats: return "chart.bar.xaxis"
        case .advanced: return "slider.horizontal.3"
        case .activity: return "waveform.badge.magnifyingglass"
        }
    }

    var itemIdentifier: NSToolbarItem.Identifier { .init(rawValue) }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
    /// One size for every pane, and the user can resize from there.
    ///
    /// Sizing each pane separately is what Apple's own settings windows do, but it made every
    /// tab click re-lay-out the content while the frame animated, which reads as the window
    /// lurching. A window that never moves when you switch tabs is worth more than a window
    /// that hugs each pane.
    private static let defaultSize = NSSize(width: 760, height: 620)
    private static let minimumSize = NSSize(width: 700, height: 480)

    private let dictation: DictationController
    /// The panes are swapped inside this, never by reassigning the window's content view
    /// controller: doing that resizes the window to the incoming controller's preferred size,
    /// which is how the window ended up one point wide.
    private let container = NSView()

    init(dictation: DictationController) {
        self.dictation = dictation
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.contentMinSize = Self.minimumSize
        window.setFrameAutosaveName("SettingsWindow")
        super.init(window: window)

        let toolbar = NSToolbar(identifier: "settings")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconAndLabel
        window.toolbarStyle = .preference
        window.toolbar = toolbar

        show(.general)
        if window.setFrameUsingName("SettingsWindow") == false { window.center() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Opens on a given pane, for the floating control's menu.
    func open(_ pane: SettingsPane) { show(pane) }

    private func show(_ pane: SettingsPane) {
        guard let window else { return }
        window.title = pane.title
        window.toolbar?.selectedItemIdentifier = pane.itemIdentifier

        let host = NSHostingView(rootView: SettingsPaneView(pane: pane, dictation: dictation))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.subviews.forEach { $0.removeFromSuperview() }
        container.addSubview(host)
    }

    @objc private func selectPane(_ sender: NSToolbarItem) {
        guard let picked = SettingsPane(rawValue: sender.itemIdentifier.rawValue) else { return }
        show(picked)
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.toolbar.map(\.itemIdentifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let pane = SettingsPane(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = pane.title
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(selectPane(_:))
        return item
    }
}
