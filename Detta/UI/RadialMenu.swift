import AppKit
import SwiftUI

/// The round menu: what the ball offers on a right click (or a two-finger click), as round
/// buttons that spring out of it on rings, each with an icon and its name on hover.
///
/// Replaces the list menu on 23/11 at the user's request. `ControlMenu` stays: it is the
/// reference for what is offered and its wording, it still draws "Dettature precedenti" as a
/// list (a list is what that is), and `defaults write <bundle id> radialMenu
/// -bool false` brings the whole list menu back.
///
/// Built on the same plumbing as `ControlPanel`, the only window of this app proven to take
/// clicks on this Mac without ever taking the keyboard: a borderless, non-activating panel,
/// one plain view that does its own hit testing and tracking with `.activeAlways`, and
/// SwiftUI only for drawing.
@MainActor
final class RadialMenu {
    struct Item: Equatable {
        enum Glyph: Equatable {
            case symbol(String)
            /// A few characters instead of an icon: "1′", "10′".
            case text(String)
        }
        var id: String
        var glyph: Glyph
        var label: String
        var tint: Tint = .plain
        enum Tint: Equatable { case plain, yellow, quiet }
    }

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "radialMenu") as? Bool ?? true
    }

    /// Called with the chosen item's id. The menu has already closed.
    var onChoose: (String, _ at: CGPoint) -> Void = { _, _ in }
    /// After it has gone, however it went.
    var onClose: () -> Void = {}
    /// Asked for the items of a second level ("hide" opens the durations). Nil: a leaf.
    var children: (String) -> [Item]? = { _ in nil }

    private let model = RadialModel()
    private var panel: RadialPanel?
    private var outsideMonitor: Any?
    private var keyMonitor: Any?
    private var ball: CGPoint = .zero
    private var screen: CGRect = .zero
    private(set) var isOpen = false

    func open(items: [Item], around ball: CGPoint, on screen: NSScreen) {
        close(animated: false)
        self.ball = ball
        self.screen = screen.visibleFrame
        let panel = RadialPanel(model: model)
        panel.surface.onMove = { [weak self] point in self?.hover(at: point) }
        panel.surface.onClick = { [weak self] point in self?.click(at: point) }
        panel.setFrame(NSRect(x: ball.x - RadialPanel.side / 2, y: ball.y - RadialPanel.side / 2,
                              width: RadialPanel.side, height: RadialPanel.side), display: false)
        self.panel = panel
        show(items, level: 0)
        panel.orderFrontRegardless()
        isOpen = true

        // Closes on any click elsewhere and on Escape, without ever taking the keyboard.
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close(animated: true) }
        }
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.close(animated: true) }
        }
        RunLog.append(["event": "control: round menu", "at": ISO8601DateFormatter().string(from: Date()),
                       "items": items.map(\.id)])
    }

    func close(animated: Bool) {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        outsideMonitor = nil
        keyMonitor = nil
        guard let panel else { return }
        self.panel = nil
        isOpen = false
        onClose()
        guard animated else { panel.orderOut(nil); return }
        withAnimation(.easeIn(duration: 0.14)) { model.isOut = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { panel.orderOut(nil) }
    }

    private func show(_ items: [Item], level: Int) {
        guard let panel else { return }
        let centers = RadialLayout.centers(count: items.count, around: ball, in: screen)
        let origin = panel.frame.origin
        model.isOut = false
        model.hovered = nil
        model.level = level
        model.ballInPanel = CGPoint(x: ball.x - origin.x, y: ball.y - origin.y)
        model.buttons = zip(items, centers).map { item, center in
            RadialModel.Button(item: item, center: CGPoint(x: center.x - origin.x, y: center.y - origin.y))
        }
        screenCenters = centers
        current = items
        // Out of the ball, one after another: the next frame, so SwiftUI sees them start there.
        DispatchQueue.main.async { [model] in
            withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) { model.isOut = true }
        }
    }

    private func index(at point: CGPoint) -> Int? {
        model.buttons.firstIndex { hypot($0.center.x - point.x, $0.center.y - point.y) <= RadialLayout.button / 2 + 3 }
    }

    private func hover(at point: CGPoint) {
        let found = index(at: point)
        guard found != model.hovered else { return }
        if let found, let origin = panel?.frame.origin {
            let label = RadialLayout.labelCenter(for: found, centers: screenCenters, around: ball, in: screen,
                                                 size: Self.labelSize(model.buttons[found].item.label))
            model.caption = CGPoint(x: label.x - origin.x, y: label.y - origin.y)
        }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.7)) { model.hovered = found }
    }

    private func click(at point: CGPoint) {
        guard let found = index(at: point) else {
            close(animated: true)
            return
        }
        let item = model.buttons[found].item
        RunLog.append(["event": "control: round menu chose", "at": ISO8601DateFormatter().string(from: Date()), "item": item.id])
        if item.id == "back" {
            show(levelZero, level: 0)
            return
        }
        if let next = children(item.id) {
            levelZero = model.buttons.map(\.item)
            show(next + [Item(id: "back", glyph: .symbol("chevron.backward"), label: "Indietro", tint: .quiet)], level: 1)
            return
        }
        let at = CGPoint(x: (panel?.frame.minX ?? 0) + model.buttons[found].center.x,
                         y: (panel?.frame.minY ?? 0) + model.buttons[found].center.y)
        close(animated: true)
        onChoose(item.id, at)
    }

    private var levelZero: [Item] = []
    private var screenCenters: [CGPoint] = []
    private var current: [Item] = []

    /// The name's size, close enough to keep it clear of the other buttons: 12 pt semibold
    /// plus its padding.
    static func labelSize(_ text: String) -> CGSize {
        CGSize(width: CGFloat(text.count) * 7.0 + 22, height: 26)
    }

    /// The ball is being dragged: the whole menu travels with it, as one thing.
    func follow(_ ball: CGPoint) {
        guard let panel, isOpen else { return }
        let dx = ball.x - self.ball.x, dy = ball.y - self.ball.y
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX + dx, y: panel.frame.minY + dy))
        self.ball = ball
        screenCenters = screenCenters.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    /// Dropped somewhere new: the buttons fan out again to fit where it landed.
    func settle(around ball: CGPoint, on screen: NSScreen) {
        guard let panel, isOpen else { return }
        self.ball = ball
        self.screen = screen.visibleFrame
        panel.setFrame(NSRect(x: ball.x - RadialPanel.side / 2, y: ball.y - RadialPanel.side / 2,
                              width: RadialPanel.side, height: RadialPanel.side), display: true)
        show(current, level: model.level)
    }

    // MARK: - For looking at it without running the app

    /// The menu drawn as it is on screen, open, with one button under the pointer.
    static func preview(items: [Item], ball: CGPoint, screen: CGRect, hovered: Int?) -> some View {
        let model = RadialModel()
        let origin = CGPoint(x: ball.x - RadialPanel.side / 2, y: ball.y - RadialPanel.side / 2)
        model.ballInPanel = CGPoint(x: ball.x - origin.x, y: ball.y - origin.y)
        let centers = RadialLayout.centers(count: items.count, around: ball, in: screen)
        model.buttons = zip(items, centers).map {
            RadialModel.Button(item: $0, center: CGPoint(x: $1.x - origin.x, y: $1.y - origin.y))
        }
        if let hovered {
            let label = RadialLayout.labelCenter(for: hovered, centers: centers, around: ball, in: screen,
                                                 size: labelSize(items[hovered].label))
            model.caption = CGPoint(x: label.x - origin.x, y: label.y - origin.y)
        }
        model.isOut = true
        model.hovered = hovered
        return RadialView(model: model)
    }
}

@MainActor
final class RadialModel: ObservableObject {
    struct Button: Equatable {
        var item: RadialMenu.Item
        /// In the panel's own coordinates, origin bottom left.
        var center: CGPoint
    }
    @Published var buttons: [Button] = []
    @Published var hovered: Int?
    @Published var isOut = false
    @Published var level = 0
    @Published var ballInPanel: CGPoint = .zero
    /// Where the hovered button's name is shown, in the panel's coordinates.
    @Published var caption: CGPoint = .zero
}

/// The drawing. Coordinates come in with the origin bottom left, as AppKit has them, and are
/// flipped here once.
struct RadialView: View {
    @ObservedObject var model: RadialModel

    var body: some View {
        let side = RadialPanel.side
        ZStack {
            ForEach(Array(model.buttons.enumerated()), id: \.element.item.id) { index, button in
                let hot = model.hovered == index
                let from = model.ballInPanel
                let at = model.isOut ? button.center : from
                RadialButton(item: button.item, hot: hot)
                    .scaleEffect(model.isOut ? (hot ? 1.14 : 1) : 0.3)
                    .opacity(model.isOut ? 1 : 0)
                    .position(x: at.x, y: side - at.y)
                    .animation(.spring(response: 0.34, dampingFraction: 0.72).delay(model.isOut ? Double(index) * 0.025 : 0),
                               value: model.isOut)
            }

            if let index = model.hovered, model.buttons.indices.contains(index) {
                let button = model.buttons[index]
                let away = model.caption
                Text(button.item.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.96)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                    .fixedSize()
                    .position(x: away.x, y: side - away.y)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .id(button.item.id)
            }
        }
        .frame(width: side, height: side)
    }

}

private struct RadialButton: View {
    let item: RadialMenu.Item
    let hot: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(fill)
                .shadow(color: .black.opacity(hot ? 0.34 : 0.24), radius: hot ? 9 : 6, y: hot ? 3 : 2)
            Circle()
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7)
            glyph
                .foregroundStyle(ink)
        }
        .frame(width: RadialLayout.button, height: RadialLayout.button)
    }

    @ViewBuilder private var glyph: some View {
        switch item.glyph {
        case .symbol(let name):
            Image(systemName: name).font(.system(size: 16, weight: .semibold))
        case .text(let text):
            Text(text).font(.system(size: 14, weight: .bold, design: .rounded)).monospacedDigit()
        }
    }

    private var fill: AnyShapeStyle {
        switch item.tint {
        case .yellow: return AnyShapeStyle(Color(nsColor: .systemYellow))
        case .quiet, .plain:
            return hot ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(nsColor: .windowBackgroundColor).opacity(0.97))
        }
    }

    private var ink: Color {
        switch item.tint {
        case .yellow: return Color.black.opacity(0.85)
        case .quiet: return hot ? .white : .secondary
        case .plain: return hot ? .white : .primary
        }
    }
}

/// The window: transparent, never key, taking every click on it (a click off the buttons
/// closes the menu).
@MainActor
final class RadialPanel: NSPanel {
    /// Big enough for three rings and the names beyond them.
    static let side: CGFloat = 820
    let surface = RadialSurface()

    init(model: RadialModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.side, height: Self.side),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: RadialView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: Self.side, height: Self.side)
        surface.frame = host.frame
        surface.addSubview(host)
        contentView = surface
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// One view over the whole panel that does the hit testing itself, like `ControlSurface`.
final class RadialSurface: NSView {
    var onMove: (CGPoint) -> Void = { _ in }
    var onClick: (CGPoint) -> Void = { _ in }
    private var tracking: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) { onMove(convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { onMove(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { onMove(CGPoint(x: -999, y: -999)) }
    override func mouseUp(with event: NSEvent) { onClick(convert(event.locationInWindow, from: nil)) }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) { onClick(convert(event.locationInWindow, from: nil)) }
    override func rightMouseDown(with event: NSEvent) {}
}
