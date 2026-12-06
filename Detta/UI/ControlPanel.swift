import AppKit
import SwiftUI

/// The window of the floating control, and everything drawn in it.
///
/// Apart from `FloatingControl`, which decides what to show and when, so that this half can be
/// built and driven on its own: it knows nothing of dictation, only of a bead that opens into
/// a capsule and closes again.
///
/// How it opens is the whole point of this file. The first version sized the window to
/// whatever SwiftUI reported while it animated, and when the last report never came the window
/// stayed a few points short: the capsule came out with one end sliced off, and the bead it
/// closed back to was a squashed bubble. So nothing here is sized from a live layout:
///
/// - the window is a fixed transparent stage, bigger than anything shown in it, and never
///   changes size;
/// - the size of each state is measured once, on a copy of the content that is not on screen
///   and not animating;
/// - the glass is given, at once, the larger of the shape it has and the shape it is going to,
///   and the change itself is a mask animated between the two in the render server. The old
///   capsule opened the same way for the same reason: glass relaid out mid-animation lags.
///
/// A stage that large would swallow clicks meant for whatever is under it, so the window
/// ignores the mouse entirely except while the pointer is on the capsule itself.
@MainActor
final class ControlPanel: NSPanel {
    /// The control with nothing to say: a ball.
    static let bead = CGSize(width: 38, height: 38)
    /// Room for the longest thing it ever says, a three-line error.
    static let stage = CGSize(width: 460, height: 110)
    /// From the stage's edge to the capsule on the side it is anchored to.
    private static let inset: CGFloat = 12
    private static let maxRadius: CGFloat = bead.height / 2

    let model = ControlModel()
    var onPointerMoved: () -> Void = {}
    var onClick: (_ point: NSPoint, _ capsule: CGSize) -> Void = { _, _ in }
    /// The little cross that sits on the ball while something is waiting to be fetched.
    var onBadge: () -> Void = {}
    var onMenu: (NSEvent) -> Void = { _ in }
    /// Asked whether a drag may start; false leaves the control where it is.
    var onDragBegan: () -> Bool = { true }
    var onDragMoved: () -> Void = {}
    var onDragEnded: () -> Void = {}

    private let surface = ControlSurface()
    private let glass = NSGlassEffectView()
    private let edge = CAShapeLayer()
    private let badge = CALayer()
    private let badgeDisc = CAShapeLayer()
    private static let badgeSize: CGFloat = 16
    private(set) var badgeShown = false
    private let hosting: NSHostingView<ControlStageContent>
    /// The shape the capsule has, or is on its way to. In the surface's coordinates.
    private(set) var capsule: CGRect
    private var transition = 0

    init() {
        hosting = NSHostingView(rootView: ControlStageContent(model: model))
        capsule = Self.rect(for: Self.bead, side: .right)
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.stage),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        // One above the light round the screen's edges, which is at `.statusBar`.
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        // Until the pointer is on the capsule. See `setInteractive`.
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        surface.frame = NSRect(origin: .zero, size: Self.stage)
        surface.wantsLayer = true
        surface.panel = self

        // An `NSGlassEffectView`, as in the old capsule and for the same reason: it samples
        // through the window onto whatever is underneath, where SwiftUI's own modifier, alone
        // in a transparent panel, had nothing to sample and came out flat.
        glass.style = .regular
        glass.wantsLayer = true
        glass.contentView = hosting
        surface.addSubview(glass)

        // A hairline of light all the way round, with a soft shadow under it. On a dark
        // window, where this lives most of the day, dark glass on black had no edge at all
        // and read as a smudge on the screen. A layer of its own, not part of the content, so
        // that it follows the very same animated path as the glass.
        edge.fillColor = nil
        edge.strokeColor = NSColor.white.withAlphaComponent(0.26).cgColor
        edge.lineWidth = 0.8
        edge.shadowColor = NSColor.black.cgColor
        edge.shadowOpacity = 0.32
        edge.shadowRadius = 5
        edge.shadowOffset = CGSize(width: 0, height: -1)
        surface.layer?.addSublayer(edge)

        // The cross that dismisses what is waiting. It overlaps the rim of the ball, half in
        // and half out, the way a badge sits on an icon, so it cannot be part of the content:
        // the glass clips to the capsule. A layer of its own on the surface, like the edge.
        let box = CGRect(x: 0, y: 0, width: Self.badgeSize, height: Self.badgeSize)
        badge.bounds = box
        badge.zPosition = 10
        badge.opacity = 0
        badge.shadowColor = NSColor.black.cgColor
        badge.shadowOpacity = 0.35
        badge.shadowRadius = 2
        badge.shadowOffset = CGSize(width: 0, height: -0.5)
        badgeDisc.frame = box
        badgeDisc.path = CGPath(ellipseIn: box.insetBy(dx: 0.5, dy: 0.5), transform: nil)
        badgeDisc.strokeColor = NSColor.white.withAlphaComponent(0.42).cgColor
        badgeDisc.lineWidth = 0.8
        badge.addSublayer(badgeDisc)
        let cross = CAShapeLayer()
        cross.frame = box
        let arms = CGMutablePath()
        let near: CGFloat = 5.3, far = Self.badgeSize - 5.3
        arms.move(to: CGPoint(x: near, y: near))
        arms.addLine(to: CGPoint(x: far, y: far))
        arms.move(to: CGPoint(x: near, y: far))
        arms.addLine(to: CGPoint(x: far, y: near))
        cross.path = arms
        cross.fillColor = nil
        cross.strokeColor = NSColor.white.withAlphaComponent(0.94).cgColor
        cross.lineWidth = 1.5
        cross.lineCap = .round
        badge.addSublayer(cross)
        surface.layer?.addSublayer(badge)
        setBadgeHot(false)

        contentView = surface
        settle(on: capsule)
    }

    /// Never key, never main: the app that receives the dictated text must keep focus.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // MARK: - Geometry

    private(set) var side: ControlPlacement.Side = .right

    private static func rect(for size: CGSize, side: ControlPlacement.Side) -> CGRect {
        let y = (stage.height - size.height) / 2
        switch side {
        case .right: return CGRect(x: stage.width - inset - size.width, y: y, width: size.width, height: size.height)
        case .left: return CGRect(x: inset, y: y, width: size.width, height: size.height)
        case .center: return CGRect(x: (stage.width - size.width) / 2, y: y, width: size.width, height: size.height)
        }
    }

    /// Where the window has to be for the bead's centre to sit on `anchor`, on a given side.
    static func stageFrame(beadCenter anchor: CGPoint, side: ControlPlacement.Side) -> CGRect {
        let bead = rect(for: Self.bead, side: side)
        return CGRect(x: anchor.x - bead.midX, y: anchor.y - bead.midY, width: stage.width, height: stage.height)
    }

    /// The centre of the bead on screen, wherever the window has been dragged to.
    var beadCenterOnScreen: CGPoint {
        let bead = Self.rect(for: Self.bead, side: side)
        return CGPoint(x: frame.minX + bead.midX, y: frame.minY + bead.midY)
    }

    /// The capsule on screen, for telling whether the pointer is on it.
    var capsuleOnScreen: CGRect {
        capsule.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    /// Which side of the screen the control is parked on: it grows away from that side, and
    /// its content is lined up against it. Changes the layout at once, with no animation.
    func setSide(_ newSide: ControlPlacement.Side) {
        guard newSide != side else { return }
        side = newSide
        model.side = newSide
        transition += 1
        settle(on: Self.rect(for: capsule.size, side: newSide))
    }

    // MARK: - What it shows

    /// Shows a state, opening or closing the capsule to fit it.
    func show(_ display: ControlModel.Display, animated: Bool = true) {
        guard display != model.display else { return }
        model.display = display
        morph(to: Self.rect(for: measure(display), side: side), animated: animated)
        refreshBadge()
    }

    /// Something is waiting to be fetched, or no longer is. Not a state of its own: it is the
    /// ball at rest wearing a yellow glyph and a cross, and recording, thinking and a learned
    /// word all come and go over it and hand the ball back as they found it.
    func setPending(_ pending: ControlModel.Pending?) {
        guard pending != model.pending else { return }
        model.pending = pending
        refreshBadge()
    }

    // MARK: - The cross

    /// Only on the ball at rest and on the capsule that says what is waiting. Never over
    /// bars that are listening, where it would read as "stop recording".
    private var wantsBadge: Bool {
        guard model.pending != nil else { return false }
        switch model.display {
        case .rest, .recover: return true
        default: return false
        }
    }

    private func refreshBadge() {
        let shown = wantsBadge
        guard shown != badgeShown else { return }
        badgeShown = shown
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badge.opacity = shown ? 1 : 0
        CATransaction.commit()
        guard isVisible else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = shown ? 0 : 1
        fade.toValue = shown ? 1 : 0
        fade.duration = 0.16
        badge.add(fade, forKey: "fade")
        if shown {
            // It lands a beat after the glyph, small to full, so the eye is led from "there
            // is something here" to "and this is how to send it away".
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.3
            pop.toValue = 1
            pop.damping = 13
            pop.stiffness = 260
            pop.duration = pop.settlingDuration
            badge.add(pop, forKey: "pop")
        }
    }

    /// On the rim of the end the control is parked on, up and outwards at 45 degrees: the end
    /// that never moves when the capsule opens, so the cross stays under a pointer aimed at it.
    private func badgeCenter(on rect: CGRect) -> CGPoint {
        let radius = min(rect.height / 2, Self.maxRadius)
        let reach = radius * (1 - CGFloat(0.5).squareRoot())
        return CGPoint(x: side == .left ? rect.minX + reach : rect.maxX - reach, y: rect.maxY - reach)
    }

    /// Where a click counts as a click on the cross: a little more than what is drawn, a
    /// sixteen-point target being about as small as a pointer can be asked to hit.
    private var badgeTarget: CGRect? {
        guard badgeShown else { return nil }
        let half = Self.badgeSize / 2 + 4
        return CGRect(x: badge.position.x - half, y: badge.position.y - half, width: half * 2, height: half * 2)
    }

    fileprivate func isOnBadge(_ point: NSPoint) -> Bool { badgeTarget?.contains(point) == true }

    /// Brighter under the pointer, which is all the feedback a target this small can give.
    func setBadgeHot(_ hot: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badgeDisc.fillColor = NSColor(white: hot ? 0.36 : 0.13, alpha: 0.95).cgColor
        CATransaction.commit()
    }

    /// Whether a point on screen is on the control: the capsule, or the cross on its rim.
    func covers(_ screenPoint: CGPoint) -> Bool {
        contains(NSPoint(x: screenPoint.x - frame.minX, y: screenPoint.y - frame.minY))
    }

    func badgeCovers(_ screenPoint: CGPoint) -> Bool {
        isOnBadge(NSPoint(x: screenPoint.x - frame.minX, y: screenPoint.y - frame.minY))
    }

    /// The size a state needs, measured on a copy of the content that is not on screen and is
    /// not animating, so the answer is the final one and is there immediately.
    private func measure(_ display: ControlModel.Display) -> CGSize {
        switch display {
        case .rest, .recording, .thinking:
            return Self.bead
        case .learned, .undone, .failed, .recover, .copied:
            let probe = ControlModel()
            probe.display = display
            probe.side = side
            probe.pending = model.pending
            let size = NSHostingView(rootView: ControlContent(model: probe)).fittingSize
            return CGSize(
                width: min(max(ceil(size.width), Self.bead.width), Self.stage.width - 2 * Self.inset),
                height: min(max(ceil(size.height), Self.bead.height), Self.stage.height - 2 * Self.inset)
            )
        }
    }

    private func path(_ rect: CGRect) -> CGPath {
        let radius = min(min(rect.width, rect.height) / 2, Self.maxRadius)
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// Puts glass and edge exactly on a shape, with nothing in flight.
    private func settle(on rect: CGRect) {
        capsule = rect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glass.layer?.mask = nil
        glass.frame = rect
        glass.cornerRadius = min(rect.height / 2, Self.maxRadius)
        edge.removeAllAnimations()
        edge.frame = rect
        edge.path = path(CGRect(origin: .zero, size: rect.size))
        badge.removeAnimation(forKey: "move")
        badge.position = badgeCenter(on: rect)
        CATransaction.commit()
    }

    /// Opens or closes the capsule from the shape it has to another.
    private func morph(to target: CGRect, animated: Bool) {
        let from = capsule
        transition += 1
        let id = transition
        guard animated, isVisible, from != target else {
            settle(on: target)
            return
        }

        // The glass takes the larger of the two shapes for the whole animation. It is laid
        // out once, and whatever is shown is inside it from the first frame to the last.
        let outer = from.union(target)
        let start = path(from.offsetBy(dx: -outer.minX, dy: -outer.minY))
        let end = path(target.offsetBy(dx: -outer.minX, dy: -outer.minY))
        capsule = target

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glass.frame = outer
        glass.cornerRadius = min(outer.height / 2, Self.maxRadius)
        let mask = CAShapeLayer()
        mask.frame = CGRect(origin: .zero, size: outer.size)
        mask.path = end
        glass.layer?.mask = mask
        edge.removeAllAnimations()
        edge.frame = outer
        edge.path = end
        // The cross rides the corner it sits on. Parked left or right that corner stays put;
        // in the middle the capsule opens both ways and the corner travels with it.
        let crossFrom = badgeCenter(on: from), crossTo = badgeCenter(on: target)
        badge.position = crossTo
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            // Only if nothing has started since: a later change owns the glass now.
            guard let self, self.transition == id else { return }
            self.settle(on: target)
        }
        let shape = CABasicAnimation(keyPath: "path")
        shape.fromValue = start
        shape.toValue = end
        shape.duration = 0.38
        // Quick to leave, slow to arrive: the concertina opening without a bounce.
        shape.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        mask.add(shape, forKey: "shape")
        edge.add(shape, forKey: "shape")
        if crossFrom != crossTo {
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = NSValue(point: crossFrom)
            move.toValue = NSValue(point: crossTo)
            move.duration = shape.duration
            move.timingFunction = shape.timingFunction
            badge.add(move, forKey: "move")
        }
        CATransaction.commit()
    }

    // MARK: - Pointer

    /// Whether the window takes the mouse at all. Off, the whole stage is click-through.
    func setInteractive(_ interactive: Bool) {
        if ignoresMouseEvents == interactive { ignoresMouseEvents = !interactive }
    }

    fileprivate func contains(_ point: NSPoint) -> Bool {
        capsule.insetBy(dx: -3, dy: -3).contains(point) || isOnBadge(point)
    }
}

/// The one view that takes the mouse, and only where the capsule is.
private final class ControlSurface: NSView {
    weak var panel: ControlPanel?

    private var pressedAt: NSPoint?
    private var originAtPress: NSPoint = .zero
    private var isDragging = false
    private var tracking: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let panel else { return nil }
        return panel.contains(convert(point, from: superview)) ? self : nil
    }

    /// The window is never key, so every click on it is a "first" click: take it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { panel?.onPointerMoved() }
    override func mouseExited(with event: NSEvent) { panel?.onPointerMoved() }
    override func mouseMoved(with event: NSEvent) { panel?.onPointerMoved() }

    override func mouseDown(with event: NSEvent) {
        guard let panel else { return }
        if event.modifierFlags.contains(.control) {
            panel.onMenu(event)
            return
        }
        pressedAt = NSEvent.mouseLocation
        originAtPress = panel.frame.origin
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedAt, let panel else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - pressedAt.x, dy = now.y - pressedAt.y
        // A few points of slack, or every click with a trembling finger would be a drag.
        if !isDragging {
            guard hypot(dx, dy) > 4 else { return }
            guard panel.onDragBegan() else {
                self.pressedAt = nil
                return
            }
            isDragging = true
        }
        panel.setFrameOrigin(NSPoint(x: originAtPress.x + dx, y: originAtPress.y + dy))
        panel.onDragMoved()
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedAt = nil; isDragging = false }
        guard pressedAt != nil, let panel else { return }
        if isDragging {
            panel.onDragEnded()
        } else {
            let point = convert(event.locationInWindow, from: nil)
            if panel.isOnBadge(point) {
                panel.onBadge()
                return
            }
            panel.onClick(NSPoint(x: point.x - panel.capsule.minX, y: point.y - panel.capsule.minY), panel.capsule.size)
        }
    }

    override func rightMouseDown(with event: NSEvent) { panel?.onMenu(event) }
}

// MARK: - Snap guides

/// The outlines of the places the control clicks into, drawn across the screen for as long as
/// it is being dragged. Click-through, and gone on the drop.
@MainActor
final class SnapGuides {
    private var panel: NSPanel?
    private var view: GuidesView?

    func show(on screen: NSScreen, snaps: [ControlPlacement.Snap], bead: CGSize) {
        hide()
        guard !snaps.isEmpty else { return }
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        // Under the control, and under the light round the edges at `.statusBar`.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = GuidesView(frame: NSRect(origin: .zero, size: screen.frame.size))
        let visible = screen.visibleFrame
        view.targets = snaps.map { snap in
            let anchor = ControlPlacement.anchor(snap, in: visible, bead: bead)
            // Screen coordinates to this view's own, whose origin is the screen's.
            let rect = NSRect(x: anchor.x - bead.width / 2 - screen.frame.minX,
                              y: anchor.y - bead.height / 2 - screen.frame.minY,
                              width: bead.width, height: bead.height)
            return (snap, rect)
        }
        panel.contentView = view
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 1
        }
        self.panel = panel
        self.view = view
    }

    func highlight(_ snap: ControlPlacement.Snap?) {
        guard let view, view.highlighted != snap else { return }
        view.highlighted = snap
        view.needsDisplay = true
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
        view = nil
    }
}

private final class GuidesView: NSView {
    var targets: [(snap: ControlPlacement.Snap, rect: NSRect)] = []
    var highlighted: ControlPlacement.Snap?

    /// Faint on purpose. They are a hint of where the control would land, not furniture: the
    /// first version drew them as grey blocks and they took over the screen for the length of
    /// a drag. Only the one about to catch the control is drawn with any weight.
    override func draw(_ dirtyRect: NSRect) {
        for target in targets {
            let isNear = target.snap == highlighted
            let rect = target.rect.insetBy(dx: isNear ? -2 : 1, dy: isNear ? -2 : 1)
            let path = NSBezierPath(ovalIn: rect)
            // A dark line under a light one, so the outline reads on any wallpaper or window.
            NSColor.black.withAlphaComponent(isNear ? 0.28 : 0.10).setStroke()
            path.lineWidth = isNear ? 2.6 : 1.8
            path.setLineDash(isNear ? [] : [3, 4], count: isNear ? 0 : 2, phase: 0)
            path.stroke()
            (isNear ? NSColor.systemYellow.withAlphaComponent(0.9) : NSColor.white.withAlphaComponent(0.32)).setStroke()
            path.lineWidth = isNear ? 1.6 : 1
            path.stroke()
        }
    }
}

// MARK: - Content

final class ControlModel: ObservableObject {
    enum Display: Equatable {
        case rest
        case recording
        case thinking
        case learned([String])
        /// A learned word just taken back, shown struck through for a moment.
        case undone([String])
        case failed(String)
        /// The ball opened to say what is waiting to be fetched.
        case recover(Pending)
        /// What was waiting is on the clipboard.
        case copied
    }

    /// A dictation that did not get to where it was going, and what can be done about it.
    struct Pending: Equatable {
        enum Kind: Equatable {
            /// There is text: a click copies it.
            case copy
            /// There is only the recording: a click transcribes it again, then copies it.
            case retry
        }

        var kind: Kind
        /// Said beside the verb when the ball is open: how the text begins, or how much
        /// audio is waiting.
        var detail: String

        var verb: String { kind == .copy ? "Copia" : "Riprova" }
    }

    @Published var display: Display = .rest
    /// Shown on the ball at rest, in place of the bars, for as long as it is not nil.
    @Published var pending: Pending?
    @Published var level: Float = 0
    @Published var isLatched = false
    @Published var isVerbatim = false
    @Published var isHovering = false
    /// How much of a learned word's time is left, 1 down to 0, drawn as its border.
    @Published var toastProgress: Double = 1
    /// Which side of the screen the control is on, for lining its content up against it.
    @Published var side: ControlPlacement.Side = .right
}

/// What the panel hosts: the content, held against the side the control grows away from.
///
/// The glass is at times larger than what is shown (the larger of two shapes, for the length
/// of a change), and the content has to stay where the bead is, not drift to the middle of it.
struct ControlStageContent: View {
    @ObservedObject var model: ControlModel

    var body: some View {
        ControlContent(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }

    private var alignment: Alignment {
        switch model.side {
        case .left: return .leading
        case .right: return .trailing
        case .center: return .center
        }
    }
}

/// The content at its own natural size, which is also what gets measured.
struct ControlContent: View {
    @ObservedObject var model: ControlModel

    private var voiceColor: Color { model.isVerbatim ? Color(nsColor: .systemTeal) : Accent.current.color }

    var body: some View {
        content
            .overlay { fuse }
            .fixedSize()
            // The content only cross-fades. The shape around it is the panel's to animate.
            .animation(.easeOut(duration: 0.16), value: model.display)
    }

    @ViewBuilder
    private var content: some View {
        switch model.display {
        case .rest:
            if let pending = model.pending {
                ball { PendingGlyph(kind: pending.kind) }
            } else {
                ball { Bars(level: 0, isLive: false, color: Color.primary.opacity(0.82)) }
            }
        case .recording:
            ball { Bars(level: model.level, isLive: true, color: voiceColor) }
                .overlay {
                    // Hands free: no key is held, so something has to say the microphone is
                    // still open. A ring, because there is no room in a ball for a padlock.
                    if model.isLatched {
                        Circle().strokeBorder(voiceColor.opacity(0.9), lineWidth: 1.3).padding(3)
                    }
                }
        case .thinking:
            ball { Bars(level: 0.08, isLive: true, color: voiceColor.opacity(0.75)) }
        case .learned(let words):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemGreen))
                    .symbolEffect(.bounce, value: words)
                let label = words.count > 1 ? "\(words[0]) +\(words.count - 1)" : words.first ?? ""
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: Self.width(of: label, size: 13, upTo: 220), alignment: .leading)
                // Not a cross. Left alone the tick goes away by itself and the word stays
                // learned; this is for the other case, a lesson that should not have been one,
                // and an arrow turning back says so where a cross only says "close".
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(model.isHovering ? .primary : .secondary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.primary.opacity(model.isHovering ? 0.20 : 0.09)))
            }
            .padding(.leading, 12)
            .padding(.trailing, 9)
            .frame(height: ControlPanel.bead.height)
            .transition(.opacity)
        case .undone(let words):
            HStack(spacing: 8) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                let label = words.count > 1 ? "\(words[0]) +\(words.count - 1)" : words.first ?? ""
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .strikethrough()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: Self.width(of: label, size: 13, upTo: 220), alignment: .leading)
            }
            .padding(.leading, 12)
            .padding(.trailing, 14)
            .frame(height: ControlPanel.bead.height)
            .transition(.opacity)
        case .recover(let pending):
            opened(glyph: PendingGlyph(kind: pending.kind)) {
                Text(pending.verb)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(pending.detail)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: Self.width(of: pending.detail, size: 13, upTo: 210), alignment: .leading)
            }
        case .copied:
            opened(glyph: Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color(nsColor: .systemGreen))) {
                Text("Copiato")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("⌘V per incollare")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        case .failed(let message):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemOrange))
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .frame(width: Self.width(of: message, size: 12, upTo: 300), alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: ControlPanel.bead.height)
            .transition(.opacity)
        }
    }

    /// The width a line of text gets: its own, up to a limit, past which it wraps or is cut.
    ///
    /// Worked out here and given to the text as a fixed width. Left to a maximum instead, the
    /// text was measured at its full one-line width, laid out that wide and merely reported as
    /// narrower, so a long error stayed on one line and ran out of its capsule.
    private static func width(of text: String, size: CGFloat, upTo limit: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: .medium)
        return min(limit, ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1)
    }

    private func ball<Inside: View>(@ViewBuilder _ inside: () -> Inside) -> some View {
        inside()
            .frame(width: ControlPanel.bead.width, height: ControlPanel.bead.height)
            .transition(.opacity)
    }

    /// The ball opened sideways, with its glyph left exactly where it was.
    ///
    /// The glyph keeps the ball's own slot at the end the control is parked on, and the words
    /// come out beside it. So nothing the eye was resting on moves when the capsule opens:
    /// the yellow disc stays put and the capsule grows out of it, which reads as one object
    /// saying more, not as one thing replaced by another.
    private func opened<Glyph: View, Words: View>(glyph: Glyph, @ViewBuilder words: () -> Words) -> some View {
        let slot = glyph.frame(width: ControlPanel.bead.width, height: ControlPanel.bead.height)
        let said = HStack(spacing: 6) { words() }
        return HStack(spacing: 0) {
            if model.side == .right {
                said.padding(.leading, 15).padding(.trailing, 1)
                slot
            } else {
                slot
                said.padding(.trailing, 15).padding(.leading, 1)
            }
        }
        .frame(height: ControlPanel.bead.height)
        .transition(.opacity)
    }

    /// The border of a learned word, burning down as its time runs out and holding still under
    /// the pointer.
    @ViewBuilder
    private var fuse: some View {
        if case .learned = model.display {
            Capsule()
                .inset(by: 1)
                .trim(from: 0, to: model.toastProgress)
                .stroke(Color(nsColor: .systemGreen).opacity(0.9), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .animation(.linear(duration: 1.0 / 30), value: model.toastProgress)
                .transition(.opacity)
        }
    }
}

/// What the ball wears while a dictation is waiting to be fetched.
///
/// A solid yellow disc with a dark glyph on it, where everything else in the ball is thin
/// lines on glass. Yellow under black is the pair the eye separates fastest, on a white page
/// as well as a black one, where yellow lines alone all but vanish on white. And a filled
/// disc looks like something to press, which bars never did and must not.
struct PendingGlyph: View {
    let kind: ControlModel.Pending.Kind

    var body: some View {
        Image(systemName: kind == .copy ? "doc.on.doc.fill" : "arrow.clockwise")
            .font(.system(size: kind == .copy ? 10.5 : 11.5, weight: .bold))
            .foregroundStyle(Color.black.opacity(0.82))
            .frame(width: 24, height: 24)
            .background(Circle().fill(Color(nsColor: .systemYellow)))
    }
}

/// Five bars, the shape of a sound, small enough for a ball.
///
/// At rest a still little waveform, which reads as "audio" at a glance and as nothing much
/// otherwise. Live, each bar rises with the voice by its own weight, and a slow ripple runs
/// through them so that a pause for thought does not look like a crash.
struct Bars: View {
    let level: Float
    let isLive: Bool
    let color: Color

    private static let weights: [CGFloat] = [0.45, 0.8, 1.0, 0.7, 0.35]
    private static let still: [CGFloat] = [5, 10, 14, 9, 5]
    private static let tallest: CGFloat = 18
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isLive || reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<5, id: \.self) { index in
                    Capsule()
                        .fill(color)
                        .frame(width: 2.5, height: height(index, at: time))
                }
            }
            .frame(width: 22.5, height: Self.tallest)
        }
        .animation(.spring(response: 0.16, dampingFraction: 0.62), value: level)
    }

    private func height(_ index: Int, at time: TimeInterval) -> CGFloat {
        guard isLive else { return Self.still[index] }
        let voice = CGFloat(min(1, level * 2.2))
        let ripple = reduceMotion ? 0 : 1.8 * CGFloat((sin(time * 5.2 - Double(index) * 0.95) + 1) / 2)
        return min(Self.tallest, 3 + ripple + voice * Self.weights[index] * 14)
    }
}
