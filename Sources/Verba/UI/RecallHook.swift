import AppKit
import SwiftUI

/// How the ball says goodbye, and where it waits. When it goes, a small half-disc peeks in from
/// the edge it went over, with a ring that runs down and a line saying when it comes back; a
/// couple of seconds later it slips behind the edge too and nothing is left on screen. It is
/// still there, just past the edge: bring the pointer to that spot and it peeks out again, and
/// a click brings the ball back at once. The menu bar icon counts down meanwhile.
///
/// Nothing stays on screen on purpose: the ball is thrown away to take a screenshot. The first
/// version (23/11) left the hook up the whole time, and it was "still in the way".
@MainActor
final class RecallHook {
    var onRecall: () -> Void = {}

    private let disc = HookPanel(size: CGSize(width: HookModel.disc + 12, height: HookModel.disc + 12), clickable: true)
    private let note = HookPanel(size: CGSize(width: 300, height: 34), clickable: false)
    private let model = HookModel()
    private var noteWork: DispatchWorkItem?
    private var tuckWork: DispatchWorkItem?
    private var pointerMonitor: Any?
    /// Waiting past the edge (true for the whole time the ball is away).
    private(set) var isShown = false
    /// Peeking in: on screen right now.
    private var isPeeking = false
    private var isSuppressed = false
    private var spot: CGPoint = .zero

    init() {
        disc.setContent(HookDisc(model: model))
        note.setContent(HookNote(model: model))
        disc.surface.onClick = { [weak self] in self?.onRecall() }
        disc.surface.onHover = { [weak self] inside in
            guard let self else { return }
            self.model.hovering = inside
            if inside { self.peek() } else { self.tuck(after: 0.7) }
        }
    }

    /// Puts the hook on the edge of `screen` that `direction` points at from `ball`, or the
    /// edge nearest the ball when there is no direction. `until` nil: no countdown.
    func show(leaving ball: CGPoint, direction: CGVector?, on screen: CGRect, until: Date?, total: TimeInterval) {
        let spot = Self.edgePoint(from: ball, direction: direction, in: screen)
        model.until = until
        model.total = total
        model.inward = spot.inward
        model.gone = false
        let size = disc.frame.size
        disc.setFrame(NSRect(x: spot.point.x - size.width / 2, y: spot.point.y - size.height / 2,
                             width: size.width, height: size.height), display: true)
        // The note sits inside the screen, beside the half-disc.
        let noteSize = note.frame.size
        let reach: CGFloat = HookModel.disc / 2 + 10
        var origin = CGPoint(x: spot.point.x + spot.inward.dx * reach, y: spot.point.y + spot.inward.dy * reach - noteSize.height / 2)
        if spot.inward.dx < 0 { origin.x -= noteSize.width }
        if spot.inward.dx == 0 { origin.x -= noteSize.width / 2 }
        origin.x = min(max(origin.x, screen.minX + 6), screen.maxX - noteSize.width - 6)
        note.setFrameOrigin(origin)
        model.noteAlignment = spot.inward.dx < 0 ? .trailing : spot.inward.dx > 0 ? .leading : .center

        self.spot = spot.point
        isShown = true
        isSuppressed = false
        peek()
        tuck(after: 2.6)
        // The pointer at that spot of the edge calls it out again. Watched from outside: while
        // it is tucked away there is no window there to notice the pointer.
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        RunLog.append(["event": "control: hook shown", "at": ISO8601DateFormatter().string(from: Date()),
                       "at point": NSStringFromPoint(spot.point), "countdown": until != nil])
    }

    /// The ball is back: the hook swells and fades, as if it were letting the ball go.
    func dismiss() {
        guard isShown else { return }
        isShown = false
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        pointerMonitor = nil
        tuckWork?.cancel()
        noteWork?.cancel()
        note.orderOut(nil)
        guard isPeeking else { disc.orderOut(nil); return }
        isPeeking = false
        withAnimation(.easeOut(duration: 0.32)) { model.gone = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) { [disc] in disc.orderOut(nil) }
    }

    /// Out of the way while the ball itself is on screen (a dictation during the hide).
    func setSuppressed(_ suppressed: Bool) {
        guard isShown, suppressed != isSuppressed else { return }
        isSuppressed = suppressed
        if suppressed { tuck(after: 0) }
    }

    /// Out from behind the edge.
    private func peek() {
        tuckWork?.cancel()
        guard isShown, !isSuppressed else { return }
        if !isPeeking {
            isPeeking = true
            model.gone = false
            model.appeared = false
            disc.alphaValue = 1
            disc.orderFrontRegardless()
            DispatchQueue.main.async { [model] in
                withAnimation(.spring(response: 0.42, dampingFraction: 0.68)) { model.appeared = true }
            }
        }
        showNote()
    }

    /// Back behind the edge: it shrinks into it and is gone from the screen.
    private func tuck(after seconds: TimeInterval) {
        tuckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isPeeking, !self.model.hovering || self.isSuppressed else { return }
                self.isPeeking = false
                self.hideNoteSoon(after: 0)
                withAnimation(.easeIn(duration: 0.3)) { self.model.appeared = false }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, !self.isPeeking else { return }
                        self.disc.orderOut(nil)
                    }
                }
            }
        }
        tuckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Close to where it went: it peeks out. Away again: it goes back.
    private func pointerMoved() {
        guard isShown else { return }
        let pointer = NSEvent.mouseLocation
        let distance = hypot(pointer.x - spot.x, pointer.y - spot.y)
        if distance < 46 {
            if !isPeeking { RunLog.append(["event": "control: hook peeked", "at": ISO8601DateFormatter().string(from: Date())]) }
            peek()
        } else if isPeeking, distance > 110, !model.hovering {
            tuck(after: 0.5)
        }
    }

    /// Where the hook goes: where the throw would cross the edge, or the nearest edge, kept
    /// clear of the corners. `inward` points from that edge into the screen.
    static func edgePoint(from ball: CGPoint, direction: CGVector?, in screen: CGRect) -> (point: CGPoint, inward: CGVector) {
        let margin: CGFloat = 40
        var hit: CGPoint
        var inward: CGVector
        if let direction, hypot(direction.dx, direction.dy) > 0 {
            // The first edge the ray from the ball meets.
            var best: (t: CGFloat, point: CGPoint, inward: CGVector)?
            func consider(_ t: CGFloat, _ inward: CGVector) {
                guard t > 0 else { return }
                let p = CGPoint(x: ball.x + direction.dx * t, y: ball.y + direction.dy * t)
                guard p.x >= screen.minX - 1, p.x <= screen.maxX + 1, p.y >= screen.minY - 1, p.y <= screen.maxY + 1 else { return }
                if best == nil || t < best!.t { best = (t, p, inward) }
            }
            if direction.dx > 0 { consider((screen.maxX - ball.x) / direction.dx, CGVector(dx: -1, dy: 0)) }
            if direction.dx < 0 { consider((screen.minX - ball.x) / direction.dx, CGVector(dx: 1, dy: 0)) }
            if direction.dy > 0 { consider((screen.maxY - ball.y) / direction.dy, CGVector(dx: 0, dy: -1)) }
            if direction.dy < 0 { consider((screen.minY - ball.y) / direction.dy, CGVector(dx: 0, dy: 1)) }
            hit = best?.point ?? ball
            inward = best?.inward ?? CGVector(dx: -1, dy: 0)
        } else {
            let distances: [(CGFloat, CGPoint, CGVector)] = [
                (screen.maxX - ball.x, CGPoint(x: screen.maxX, y: ball.y), CGVector(dx: -1, dy: 0)),
                (ball.x - screen.minX, CGPoint(x: screen.minX, y: ball.y), CGVector(dx: 1, dy: 0)),
                (screen.maxY - ball.y, CGPoint(x: ball.x, y: screen.maxY), CGVector(dx: 0, dy: -1)),
                (ball.y - screen.minY, CGPoint(x: ball.x, y: screen.minY), CGVector(dx: 0, dy: 1)),
            ]
            let nearest = distances.min { $0.0 < $1.0 }!
            hit = nearest.1
            inward = nearest.2
        }
        hit.x = min(max(hit.x, screen.minX + margin), screen.maxX - margin)
        hit.y = min(max(hit.y, screen.minY + margin), screen.maxY - margin)
        // Exactly on the edge line, so half of the disc is on screen.
        if inward.dx < 0 { hit.x = screen.maxX }
        if inward.dx > 0 { hit.x = screen.minX }
        if inward.dy < 0 { hit.y = screen.maxY }
        if inward.dy > 0 { hit.y = screen.minY }
        return (hit, inward)
    }

    private func showNote() {
        noteWork?.cancel()
        guard isShown else { return }
        note.alphaValue = 0
        note.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            note.animator().alphaValue = 1
        }
    }

    private func hideNoteSoon(after seconds: TimeInterval) {
        noteWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.model.hovering else { return }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.35
                    self.note.animator().alphaValue = 0
                } completionHandler: { [note = self.note] in
                    MainActor.assumeIsolated { note.orderOut(nil) }
                }
            }
        }
        noteWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: - For looking at it without running the app

    static func preview(remaining: TimeInterval, total: TimeInterval, inward: CGVector) -> some View {
        let model = HookModel()
        model.until = Date().addingTimeInterval(remaining)
        model.total = total
        model.inward = inward
        model.appeared = true
        return HStack(spacing: 12) {
            HookDisc(model: model)
            HookNote(model: model)
        }
    }
}

@MainActor
final class HookModel: ObservableObject {
    static let disc: CGFloat = 30
    @Published var until: Date?
    @Published var total: TimeInterval = 60
    @Published var inward = CGVector(dx: -1, dy: 0)
    @Published var appeared = false
    @Published var gone = false
    @Published var hovering = false
    @Published var noteAlignment: Alignment = .center

    func remaining(at date: Date) -> TimeInterval? {
        until.map { max(0, $0.timeIntervalSince(date)) }
    }

    func noteText(at date: Date) -> String {
        guard let left = remaining(at: date) else { return "Hidden · click to bring it back" }
        let seconds = Int(left.rounded(.up))
        let time = seconds >= 120 ? "\(Int((Double(seconds) / 60).rounded())) min" : "\(seconds) s"
        return "Back in \(time) · click to bring it back"
    }
}

/// The half-disc: a dark bead with the five bars, and the ring running down round it.
struct HookDisc: View {
    @ObservedObject var model: HookModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: model.until == nil)) { context in
            let fraction = model.remaining(at: context.date).map { model.total > 0 ? $0 / model.total : 0 } ?? 1
            ZStack {
                Circle()
                    .fill(Color(white: 0.13).opacity(0.92))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.7))
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
                Bars(level: 0, isLive: false, color: Color.white.opacity(0.85))
                    .scaleEffect(0.62)
                if model.until != nil {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(Color(nsColor: .systemYellow), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(-3.5)
                }
            }
            .frame(width: HookModel.disc, height: HookModel.disc)
            .scaleEffect(model.gone ? 1.7 : (model.appeared ? (model.hovering ? 1.15 : 1) : 0.2))
            .opacity(model.gone ? 0 : (model.appeared ? 1 : 0))
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: model.hovering)
        }
        .frame(width: HookModel.disc + 12, height: HookModel.disc + 12)
    }
}

struct HookNote: View {
    @ObservedObject var model: HookModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(model.noteText(at: context.date))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.95))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color(white: 0.13).opacity(0.9)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.6))
                .fixedSize()
        }
        .frame(width: 300, height: 34, alignment: model.noteAlignment)
    }
}

@MainActor
final class HookPanel: NSPanel {
    let surface = HookSurface()

    init(size: CGSize, clickable: Bool) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        ignoresMouseEvents = !clickable
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        surface.frame = NSRect(origin: .zero, size: size)
        contentView = surface
    }

    func setContent<Content: View>(_ view: Content) {
        let host = NSHostingView(rootView: view)
        host.frame = surface.bounds
        surface.subviews.forEach { $0.removeFromSuperview() }
        surface.addSubview(host)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Half of it lives off screen on purpose.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class HookSurface: NSView {
    var onClick: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
    private var tracking: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onClick() }
}
