import AppKit
import Combine
import SwiftUI

/// The small glass control that is Detta's whole presence on screen.
///
/// It replaces the capsule that opened at the bottom centre for each dictation. That one was
/// only there while something happened, always in the same place, and could not be touched.
/// This one stays: a ball of glass with five bars in it, half faded at rest, parked bottom
/// right. It comes to full strength under the pointer and while dictating, when the bars move
/// with the voice. It can be dragged, clicks into a few fixed places, opens a menu on a right
/// click, and is where a learned correction is confirmed: the ball opens sideways into a
/// capsule with a green tick, the word, a border that runs down like a fuse and an arrow to
/// take it back, then closes back into the ball.
///
/// It is also where a dictation that went astray is handed back. When the text did not get
/// into a field, or a recording came to no text at all, the bars give way to a yellow disc
/// with a copy glyph (or a retry one) and a small cross on the rim. A click puts the text on
/// the clipboard; the cross sends it away. It stays until one of the two is done: something
/// said and not delivered is not news that expires.
///
/// It must never take the keyboard: the text being dictated belongs to another app. So the
/// panel is non-activating and refuses to be key.
///
/// This half decides what to show and when. `ControlPanel` draws it and animates it.
/// Written without being able to see it run, so it keeps a record: where it was placed, every
/// drop and every word shown go to the run log. `defaults write … floatingControl -bool false`
/// brings the old capsule back.
@MainActor
final class FloatingControl: NSObject {
    private static let enabledKey = "floatingControl"
    private static let restKey = "controlShowsAtRest"
    private static let positionKey = "controlPosition"
    private static let guidesKey = "controlShowsGuides"
    private static let everywhereKey = "controlMagnetsEverywhere"

    /// Posted when one of the settings below changes, so the control on screen follows.
    static let changed = Notification.Name("FloatingControl.changed")

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static var showsAtRest: Bool {
        get { UserDefaults.standard.object(forKey: restKey) as? Bool ?? true }
        set { store(newValue, restKey) }
    }

    /// Whether the places it clicks into are drawn while it is dragged.
    static var showsGuides: Bool {
        get { UserDefaults.standard.object(forKey: guidesKey) as? Bool ?? true }
        set { store(newValue, guidesKey) }
    }

    /// Whether every edge of the screen has a place that catches it, or only its home corner.
    static var magnetsEverywhere: Bool {
        get { UserDefaults.standard.object(forKey: everywhereKey) as? Bool ?? true }
        set { store(newValue, everywhereKey) }
    }

    private static func store(_ value: Bool, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    // MARK: Put away for a while

    private static let flingKey = "controlFlingSeconds"

    /// How long a fling sends the ball away. Thirty seconds unless chosen otherwise in
    /// Settings (it was a minute until 23/11): enough for a screenshot, short enough that
    /// nobody wonders where it went.
    static var flingSeconds: TimeInterval {
        get {
            let stored = UserDefaults.standard.double(forKey: flingKey)
            return stored > 0 ? stored : 30
        }
        set {
            UserDefaults.standard.set(newValue, forKey: flingKey)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// Until when the ball stays away even though it is meant to show at rest. `distantFuture`
    /// is "until I bring it back". Not saved: a relaunch brings it back, which is what anyone
    /// relaunching would want.
    private(set) static var hiddenUntil: Date?
    /// How long this hide was set for, so the menu bar can show how much of it is left.
    private(set) static var hiddenFor: TimeInterval = 0

    /// What is left of the hide, 1 at the start and 0 at the end. Nil: no countdown.
    static var hiddenFraction: Double? {
        guard isHidden, hiddenFor > 0, let hiddenUntil else { return nil }
        return max(0, min(1, hiddenUntil.timeIntervalSinceNow / hiddenFor))
    }
    private static var hideWork: DispatchWorkItem?

    static var isHidden: Bool {
        guard let hiddenUntil else { return false }
        return hiddenUntil > Date()
    }

    /// Puts the ball away. Zero seconds means until `showAgain()`. Dictating still shows it
    /// while it happens, and something waiting to be copied brings it back for good: a cue
    /// that cannot be seen is no cue.
    static func hide(for seconds: TimeInterval, by how: String) {
        hideWork?.cancel()
        hiddenUntil = seconds > 0 ? Date().addingTimeInterval(seconds) : .distantFuture
        hiddenFor = seconds
        if seconds > 0 {
            let work = DispatchWorkItem { MainActor.assumeIsolated { showAgain(by: "timer") } }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
        RunLog.append(["event": "control: hidden", "at": ISO8601DateFormatter().string(from: Date()),
                       "seconds": seconds, "by": how])
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// Where the ball comes back from when it is called back from outside, like the menu bar
    /// icon: it flies out of that icon. Nil: from where it disappeared.
    static var returnFrom: CGPoint?

    static func showAgain(from point: CGPoint? = nil, by how: String) {
        guard hiddenUntil != nil else { return }
        returnFrom = point
        hideWork?.cancel()
        hideWork = nil
        hiddenUntil = nil
        RunLog.append(["event": "control: back", "at": ISO8601DateFormatter().string(from: Date()), "by": how])
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The places that catch a drop. None since 23/11: the magnetic spots on the edges were
    /// never used, and the ball now stays exactly where it is let go. `ControlPlacement` keeps
    /// the snaps for the positions saved before, so nobody's ball moves on update.
    private static var snaps: [ControlPlacement.Snap] { [] }

    /// How faded it is when nothing is happening and the pointer is elsewhere.
    private static let restAlpha: CGFloat = 0.5
    /// How long a learned word stays up, pointer away.
    private static let toastSeconds: TimeInterval = 6

    private let panel = ControlPanel()
    private let radial = RadialMenu()
    private let hook = RecallHook()
    /// Where the hook is while the ball is away: it comes back from there.
    private var hookPoint: CGPoint?
    private var model: ControlModel { panel.model }
    private let guides = SnapGuides()
    private var cancellables = Set<AnyCancellable>()
    private var pointerMonitor: Any?

    private var phase: DictationController.Phase = .idle
    private var position: ControlPlacement.Position
    private var isDragging = false
    /// Where the ball was in the last moments of a drag, to tell a throw from a drop.
    private var dragTrail: [(time: TimeInterval, point: CGPoint)] = []
    /// The ball is flying off after a throw: nothing else moves or fades it meanwhile.
    private var isFlinging = false
    /// Words learned while a dictation had the control, shown the moment it ends.
    private var queuedLearned: [String] = []
    /// Words already put back once after a dictation cut their moment short. Once is enough:
    /// without this a word came back after every dictation for as long as one followed another.
    private var reshown: Set<String> = []
    /// What learning each word on show (or waiting to be) changed, so the arrow can undo it.
    private var changesByWord: [String: [CorrectionLearner.Change]] = [:]
    private var toastTimer: Timer?
    private var toastRemaining: TimeInterval = 0
    private var failureWork: DispatchWorkItem?

    private let dictation: DictationController
    /// The newest thing waiting, to tell a new arrival from the same list published again.
    private var lastPendingID: String?
    /// Something arrived that has not been said out loud yet: the ball opens once to say it.
    private var needsAnnouncing = false
    /// Closes the capsule that announced it, unless the pointer is holding it open.
    private var announceWork: DispatchWorkItem?
    /// A click on the chip is being carried out, which for a recording takes a moment.
    private var isRecovering = false
    /// How long the ball stays open the first time, to say what is waiting.
    private static let announceSeconds: TimeInterval = 5

    init(dictation: DictationController) {
        self.dictation = dictation
        position = UserDefaults.standard.string(forKey: Self.positionKey)
            .flatMap(ControlPlacement.Position.init(stored:)) ?? .standard
        super.init()

        panel.onPointerMoved = { [weak self] in self?.pointerMoved() }
        panel.onClick = { [weak self] point, capsule in self?.click(at: point, in: capsule) }
        panel.onBadge = { [weak self] in self?.dismissPending() }
        panel.onMenu = { [weak self] event in self?.openMenu(with: event) }
        panel.onDragBegan = { [weak self] in self?.dragBegan() ?? false }
        panel.onDragMoved = { [weak self] in self?.dragMoved() }
        panel.onDragEnded = { [weak self] in self?.dragEnded() }
        radial.onChoose = { [weak self] id, at in self?.chose(id, at: at) }
        radial.children = { id in id == "hide" ? Self.hideItems : nil }
        radial.onClose = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshVisibility() } }
        }
        hook.onRecall = { Self.showAgain(by: "hook") }

        // No `receive(on:)`: all of these already fire on the main actor.
        dictation.$phase
            .sink { [weak self] phase in MainActor.assumeIsolated { self?.apply(phase) } }
            .store(in: &cancellables)
        dictation.$level
            .sink { [weak self] level in MainActor.assumeIsolated { self?.model.level = level } }
            .store(in: &cancellables)
        dictation.$mode
            .sink { [weak self] mode in MainActor.assumeIsolated { self?.model.isVerbatim = mode == .raw } }
            .store(in: &cancellables)
        dictation.$isLatched
            .sink { [weak self] latched in MainActor.assumeIsolated { self?.model.isLatched = latched } }
            .store(in: &cancellables)
        dictation.$lastLearning
            .sink { [weak self] report in MainActor.assumeIsolated { self?.announce(report) } }
            .store(in: &cancellables)
        dictation.$recoverable
            .sink { [weak self] entries in MainActor.assumeIsolated { self?.applyPending(entries) } }
            .store(in: &cancellables)

        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place(animated: false) }
        }
        center.addObserver(forName: Self.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVisibility() }
        }

        // The stage is far larger than the ball and ignores the mouse, so that it never eats
        // a click meant for what is under it. It starts taking the mouse when the pointer
        // reaches the ball, and the only way to know that while ignoring the mouse is to watch
        // the pointer from outside.
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.note("pointer watcher alive")
                self?.pointerMoved()
            }
        }

        place(animated: false)
        refreshVisibility()
        verifyOnScreen()
    }

    // MARK: - What it shows

    private func apply(_ phase: DictationController.Phase) {
        self.phase = phase
        failureWork?.cancel()
        switch phase {
        case .recording:
            radial.close(animated: true)
            // A dictation takes the control back. A word that had barely appeared is shown
            // again when the dictation is over, once; one that had been up a while was seen.
            if case .learned(let words) = model.display {
                let again = toastRemaining > Self.toastSeconds * 0.6 ? words.filter { reshown.insert($0).inserted } : []
                queuedLearned = again + queuedLearned
                for word in words where !again.contains(word) { changesByWord[word] = nil }
            }
            stopToastTimer()
            // Cut short, the announcement is not made again: the glyph is there afterwards.
            if case .recover = model.display { needsAnnouncing = false }
            announceWork?.cancel()
            announceWork = nil
            panel.show(.recording)
        case .thinking:
            panel.show(.thinking)
        case .failed(let message):
            panel.show(.failed(message))
            closeFailure(after: 6)
        case .idle:
            if queuedLearned.isEmpty {
                // Not over a word that is on show: dictation going idle is not its cue to go.
                switch model.display {
                case .learned, .undone, .recover, .copied: break
                default: panel.show(.rest)
                }
                announceIfIdle()
            } else {
                let words = queuedLearned
                queuedLearned = []
                showLearned(words)
            }
        }
        refreshVisibility()
    }

    /// A correction went into the vocabulary or the learned fixes.
    private func announce(_ report: CorrectionLearner.Report?) {
        guard let report, !report.learned.isEmpty else { return }
        for change in report.changes { changesByWord[change.word, default: []].append(change) }
        // While a dictation is being spoken or written the control is busy saying so.
        guard phase == .idle else {
            queuedLearned += report.learned
            return
        }
        showLearned(report.learned)
    }

    /// The green tick. No sound: the tick is the news, and a chime after every correction was
    /// one thing too many.
    private func showLearned(_ words: [String]) {
        var shown: [String] = []
        if case .learned(let current) = model.display { shown = current }
        for word in words where !shown.contains(word) { shown.append(word) }
        panel.show(.learned(shown))
        model.toastProgress = 1
        toastRemaining = Self.toastSeconds
        stopToastTimer()
        let step = 1.0 / 30
        let timer = Timer(timeInterval: step, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The pointer on it holds it: someone reading the word is not done with it.
                // Asked of the pointer itself, because the capsule changes size under a
                // pointer that is not moving, and then nothing reports it leaving.
                self.pointerMoved()
                if !self.model.isHovering { self.toastRemaining -= step }
                self.model.toastProgress = max(0, self.toastRemaining / Self.toastSeconds)
                if self.toastRemaining <= 0 { self.endToast(reason: "timer") }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        toastTimer = timer
        refreshVisibility()
        RunLog.append(["event": "control: learned shown", "at": Self.now(), "words": shown])
    }

    private func stopToastTimer() {
        toastTimer?.invalidate()
        toastTimer = nil
    }

    private func endToast(reason: String) {
        stopToastTimer()
        guard case .learned(let words) = model.display else { return }
        // Their time is up and nobody objected: they stay learned, and can no longer be
        // taken back from here.
        for word in words { changesByWord[word] = nil }
        panel.show(phase == .recording ? .recording : .rest)
        RunLog.append(["event": "control: learned closed", "at": Self.now(), "by": reason])
        announceIfIdle()
        refreshVisibility()
    }

    /// An error on show goes back to the ball after a while.
    private func closeFailure(after seconds: TimeInterval) {
        failureWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, case .failed = self.model.display else { return }
            self.panel.show(.rest)
            self.announceIfIdle()
            self.refreshVisibility()
        }
        failureWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: - Something to fetch

    /// What the ball wears for a list of dictations waiting to be fetched.
    static func pending(for entries: [History.Entry]) -> ControlModel.Pending? {
        guard let newest = entries.last else { return nil }
        let needsTranscribing = entries.contains { $0.text == nil }
        let detail: String
        if entries.count > 1 {
            detail = "\(entries.count) dettature da recuperare"
        } else if let text = newest.text {
            detail = "“\(History.snippet(text, upTo: 27))”"
        } else {
            detail = "\(History.length(newest.seconds)) non trascritti"
        }
        return ControlModel.Pending(kind: needsTranscribing ? .retry : .copy, detail: detail)
    }

    /// Something is waiting to be fetched, or no longer is.
    private func applyPending(_ entries: [History.Entry]) {
        let pending = Self.pending(for: entries)
        let newest = entries.last?.id
        if pending != nil, newest != lastPendingID { needsAnnouncing = true }
        lastPendingID = newest
        panel.setPending(pending)
        if let pending {
            // Already open on the one before: say the new one in its place.
            if case .recover = model.display { panel.show(.recover(pending)) }
            announceIfIdle()
        } else {
            needsAnnouncing = false
            announceWork?.cancel()
            announceWork = nil
            // While a click is being carried out the capsule stays as it is, and goes
            // straight to "copied" from there instead of closing and opening again.
            if case .recover = model.display, !isRecovering { panel.show(.rest) }
        }
        refreshVisibility()
    }

    /// Opens the ball once to say what is waiting, then leaves the glyph to do the reminding.
    ///
    /// Said once, at full size, because a new glyph in the corner of the screen is easy to
    /// take for decoration; then it shrinks back, because a line of text that stayed would be
    /// read once and be in the way for the rest of the afternoon. Not while a dictation or a
    /// learned word has the control: it waits its turn and is said when they are done.
    private func announceIfIdle() {
        guard needsAnnouncing, phase == .idle, let pending = model.pending, model.display == .rest else { return }
        needsAnnouncing = false
        panel.show(.recover(pending))
        RunLog.append(["event": "control: recovery shown", "at": Self.now(), "kind": "\(pending.kind)"])
        announceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.announceWork = nil
            self.pointerMoved()
            if case .recover = self.model.display, !self.model.isHovering {
                self.panel.show(.rest)
                self.refreshVisibility()
            }
        }
        announceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.announceSeconds, execute: work)
        refreshVisibility()
    }

    /// The pointer came onto the ball or left it: open to say what is waiting, close again.
    private func hoverChanged() {
        guard let pending = model.pending, phase == .idle, !isDragging, !isRecovering else { return }
        if model.isHovering, model.display == .rest {
            panel.show(.recover(pending))
        } else if !model.isHovering, case .recover = model.display, announceWork == nil {
            panel.show(.rest)
        }
    }

    /// A click on the chip: the text goes on the clipboard, after being transcribed if it
    /// never was, and the control says so.
    private func recover() {
        guard let pending = model.pending, !isRecovering else { return }
        isRecovering = true
        announceWork?.cancel()
        announceWork = nil
        if pending.kind == .retry { panel.show(.thinking) }
        RunLog.append(["event": "control: recovery clicked", "at": Self.now(), "kind": "\(pending.kind)"])
        Task { @MainActor [weak self] in
            guard let self else { return }
            let text = await self.dictation.recoverAll()
            self.isRecovering = false
            self.showOutcome(copied: text != nil)
        }
    }

    /// "Copied", or that there was nothing to copy. Not over a dictation that has started
    /// meanwhile: the clipboard has the text either way.
    private func showOutcome(copied: Bool) {
        guard phase == .idle else { return }
        if copied {
            panel.show(.copied)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, case .copied = self.model.display else { return }
                    self.panel.show(.rest)
                    self.announceIfIdle()
                    self.refreshVisibility()
                }
            }
        } else {
            panel.show(.failed("Non c'è niente di riconoscibile in quella registrazione. Resta nella cronologia."))
            closeFailure(after: 5)
        }
        refreshVisibility()
    }

    /// The cross on the rim.
    private func dismissPending() {
        guard model.pending != nil, !isRecovering else { return }
        RunLog.append(["event": "control: recovery dismissed", "at": Self.now()])
        dictation.dismissRecoverable()
    }

    /// The arrow on a learned word: unlearn it, now, and say so.
    private func undoLearned() {
        guard case .learned(let words) = model.display else { return }
        stopToastTimer()
        let changes = words.flatMap { changesByWord[$0] ?? [] }
        CorrectionLearner.undo(changes)
        for word in words {
            changesByWord[word] = nil
            reshown.insert(word)
        }
        queuedLearned.removeAll { words.contains($0) }
        RunLog.append(["event": "correction undone", "at": Self.now(), "words": words, "changes": changes.count])
        panel.show(.undone(words))
        refreshVisibility()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, case .undone = self.model.display else { return }
                self.panel.show(self.phase == .recording ? .recording : .rest)
                self.announceIfIdle()
                self.refreshVisibility()
            }
        }
    }

    // MARK: - Pointer

    /// Where the pointer is, asked of the pointer. Decides both whether the window takes the
    /// mouse and whether the control is at full strength.
    private func pointerMoved() {
        let pointer = NSEvent.mouseLocation
        let inside = panel.isVisible && panel.covers(pointer)
        panel.setBadgeHot(inside && panel.badgeCovers(pointer))
        let took = !panel.ignoresMouseEvents
        panel.setInteractive(inside || isDragging)
        // The failure to look for is the stage still taking clicks after the pointer has
        // left the ball. So the first of each is written down: taking the mouse, and letting
        // it go again.
        if !took, !panel.ignoresMouseEvents { note("takes the mouse") }
        if took, panel.ignoresMouseEvents { note("lets the mouse go") }
        guard inside != model.isHovering else { return }
        model.isHovering = inside
        hoverChanged()
        refreshVisibility()
    }

    /// A click that was not a drag. On a learned word, the arrow at the right end of the
    /// capsule takes the lesson back. On the yellow chip, anywhere at all fetches the text:
    /// the whole control is the button, because it is the only thing there is to do with it.
    private func click(at point: NSPoint, in capsule: CGSize) {
        switch model.display {
        case .learned:
            if point.x >= capsule.width - 36 { undoLearned() }
        case .recover:
            recover()
        case .rest where model.pending != nil:
            recover()
        default:
            break
        }
    }

    /// Only the ball is dragged. With a word or an error on show the thing in the hand would
    /// be a capsule, and a capsule has no single place it belongs.
    private func dragBegan() -> Bool {
        // Open only because the pointer is on it: it closes back to the ball to be carried.
        if case .recover = model.display {
            announceWork?.cancel()
            announceWork = nil
            panel.show(.rest, animated: false)
        }
        guard !isFlinging, model.display == .rest || model.display == .recording else { return false }
        isDragging = true
        dragTrail = [(ProcessInfo.processInfo.systemUptime, panel.beadCenterOnScreen)]
        refreshVisibility()
        return true
    }

    private func dragMoved() {
        radial.follow(panel.beadCenterOnScreen)
        let now = ProcessInfo.processInfo.systemUptime
        dragTrail.append((now, panel.beadCenterOnScreen))
        dragTrail.removeAll { now - $0.time > Self.throwWindow }
        guard let screen = screen(at: panel.beadCenterOnScreen) else { return }
        let close = ControlPlacement.nearest(to: panel.beadCenterOnScreen, in: screen.visibleFrame,
                                             bead: ControlPanel.bead, among: Self.snaps)
        guides.highlight(close.flatMap { $0.distance <= ControlPlacement.snapRadius ? $0.snap : nil })
    }

    /// How far back the release speed is measured, and how fast counts as a throw. A drop,
    /// even a brisk one, slows down before the button comes up; a throw does not.
    private static let throwWindow: TimeInterval = 0.08
    private static let throwSpeed: CGFloat = 1600

    /// The speed and direction at the moment of release, in points a second.
    private func releaseVelocity() -> CGVector? {
        let now = ProcessInfo.processInfo.systemUptime
        let recent = dragTrail.filter { now - $0.time <= Self.throwWindow }
        guard let first = recent.first, let last = recent.last, last.time - first.time > 0.01 else { return nil }
        let dt = CGFloat(last.time - first.time)
        return CGVector(dx: (last.point.x - first.point.x) / dt, dy: (last.point.y - first.point.y) / dt)
    }

    /// Thrown, not dropped: the ball keeps going the way it was thrown, fades out on the way
    /// and stays away for `flingSeconds`. Its place is not touched: it comes back where it was.
    private func fling(_ velocity: CGVector) {
        isFlinging = true
        let start = panel.beadCenterOnScreen
        let speed = hypot(velocity.dx, velocity.dy)
        let travel: CGFloat = 220
        let delta = CGVector(dx: velocity.dx / speed * travel, dy: velocity.dy / speed * travel)
        var frame = panel.frame
        frame.origin.x += delta.dx
        frame.origin.y += delta.dy
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panel.orderOut(nil)
                self.isFlinging = false
                self.putAway(for: Self.flingSeconds, by: "fling",
                             leaving: CGPoint(x: start.x + delta.dx, y: start.y + delta.dy), direction: velocity)
                self.place(animated: false)
            }
        }
    }

    private func dragEnded() {
        isDragging = false
        guides.hide()
        if model.display == .rest, model.pending == nil, let velocity = releaseVelocity(),
           hypot(velocity.dx, velocity.dy) >= Self.throwSpeed {
            dragTrail = []
            radial.close(animated: true)
            fling(velocity)
            return
        }
        dragTrail = []
        let center = panel.beadCenterOnScreen
        let screen = screen(at: center)
        if let screen {
            position = ControlPlacement.position(forDrop: center, in: screen.visibleFrame,
                                                 bead: ControlPanel.bead, among: Self.snaps)
            UserDefaults.standard.set(position.stored, forKey: Self.positionKey)
        }
        place(animated: true, on: screen)
        if radial.isOpen, let screen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.radial.settle(around: self.panel.beadCenterOnScreen, on: screen)
                }
            }
        }
        // After the glide has landed, where the ball really is: the fixed places on an edge
        // leave most of the stage off the screen, and that is the case to keep an eye on.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                RunLog.append(["event": "control: moved", "at": Self.now(), "to": self.position.stored,
                               "ball": NSStringFromRect(self.panel.capsuleOnScreen), "side": "\(self.panel.side)",
                               "drawn": self.panel.occlusionState.contains(.visible)])
            }
        }
        pointerMoved()
        refreshVisibility()
    }

    /// The screen a point is on, which after a drag across displays is not the one the control
    /// started on.
    private func screen(at point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? panel.screen ?? NSScreen.main
    }

    // MARK: - Menu

    private func openMenu(with event: NSEvent) {
        // The same gesture closes it: open, closed, open, closed.
        if radial.isOpen {
            radial.close(animated: true)
            return
        }
        if RadialMenu.isEnabled, let screen = screen(at: panel.beadCenterOnScreen) {
            radial.open(items: radialItems, around: panel.beadCenterOnScreen, on: screen)
            refreshVisibility()
            return
        }
        let menu = ControlMenu.build(menuContent, actions: Self.menuActions, target: self)
        RunLog.append(["event": "control: menu", "at": Self.now()])
        if let view = panel.contentView { NSMenu.popUpContextMenu(menu, with: event, for: view) }
    }

    private var menuContent: ControlMenu.Content {
        ControlMenu.Content(
            pending: model.pending, history: History.recent(limit: 40),
            holdKey: HoldKey.current, globeActsOnTap: GlobeKey.actsOnTap,
            flingSeconds: Self.flingSeconds)
    }

    private static let menuActions = ControlMenu.Actions(
        recover: #selector(recoverFromMenu), dismiss: #selector(dismissFromMenu),
        copyEntry: #selector(copyEntry(_:)), history: #selector(openHistory),
        hide: #selector(hideFromMenu(_:)), settings: #selector(openSettings),
        keyboardSettings: #selector(openKeyboardSettings), quit: #selector(quit))

    @objc private func openSettings() { (NSApp.delegate as? AppDelegate)?.showSettings(pane: .general) }
    @objc private func hideFromMenu(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? TimeInterval else { return }
        // Faded out rather than snapped off: the same exit as a throw, without the travel.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.putAway(for: seconds, by: "menu", leaving: self.panel.beadCenterOnScreen, direction: nil)
            }
        }
    }
    @objc private func openHistory() { (NSApp.delegate as? AppDelegate)?.showSettings(pane: .history) }
    @objc private func openKeyboardSettings() { GlobeKey.openKeyboardSettings() }
    @objc private func recoverFromMenu() { recover() }
    @objc private func dismissFromMenu() { dismissPending() }

    @objc private func copyEntry(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let entry = History.entry(id), !isRecovering else { return }
        isRecovering = true
        if entry.text == nil, phase == .idle { panel.show(.thinking) }
        RunLog.append(["event": "control: history copied", "at": Self.now(), "id": id])
        Task { @MainActor [weak self] in
            guard let self else { return }
            let text = await self.dictation.copy(entry)
            self.isRecovering = false
            self.showOutcome(copied: text != nil)
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - Round menu

    /// The same offer as `ControlMenu`, as round buttons. Something waiting comes first.
    private var radialItems: [RadialMenu.Item] {
        let content = menuContent
        var items: [RadialMenu.Item] = []
        if let pending = content.pending {
            let copies = pending.kind == .copy
            items.append(.init(id: "recover", glyph: .symbol(copies ? "doc.on.doc.fill" : "arrow.clockwise"),
                               label: copies ? "Copia il testo non inserito" : "Ritrascrivi e copia", tint: .yellow))
            items.append(.init(id: "dismiss", glyph: .symbol("xmark"), label: "Non mi serve", tint: .quiet))
        }
        if content.history.contains(where: { $0.text != nil }) {
            items.append(.init(id: "copyLast", glyph: .symbol("doc.on.doc"), label: "Copia l'ultima dettatura"))
        }
        // Older dictations are in Settings › History: a list to read, not a button to reach for.
        items.append(.init(id: "hide", glyph: .symbol("eye.slash"), label: "Nascondi la pallina"))
        // The fn emoji fix lives in Settings › General, quitting in the menu bar: neither is
        // something reached for in the middle of work.
        items.append(.init(id: "settings", glyph: .symbol("gearshape"), label: "Impostazioni"))
        return items
    }

    static let hideItems: [RadialMenu.Item] = [
        .init(id: "hide:60", glyph: .text("1′"), label: "Nascondi per 1 minuto"),
        .init(id: "hide:600", glyph: .text("10′"), label: "Nascondi per 10 minuti"),
        .init(id: "hide:3600", glyph: .text("1h"), label: "Nascondi per 1 ora"),
        .init(id: "hide:0", glyph: .symbol("infinity"), label: "Finché non la richiamo"),
    ]

    private func chose(_ id: String, at point: CGPoint) {
        switch id {
        case "recover": recover()
        case "dismiss": dismissPending()
        case "copyLast":
            guard let last = History.recent(limit: 40).first(where: { $0.text != nil }) else { return }
            let item = NSMenuItem()
            item.representedObject = last.id
            copyEntry(item)
        case "history":
            let menu = ControlMenu.historyMenu(History.recent(limit: 40), actions: Self.menuActions, target: self)
            menu.popUp(positioning: nil, at: point, in: nil)
        case "emoji": openKeyboardSettings()
        case "settings": openSettings()
        case "quit": quit()
        default:
            guard id.hasPrefix("hide:"), let seconds = TimeInterval(id.dropFirst(5)) else { return }
            let item = NSMenuItem()
            item.representedObject = seconds
            hideFromMenu(item)
        }
    }

    // MARK: - Away

    /// Hides the ball, remembering the exact spot where it vanished: on its own it comes
    /// back from there, along the same line it left by.
    ///
    /// Nothing is left on screen meanwhile (23/11, third round): even a hook that tucked
    /// itself away after a moment was "too long around". The menu bar icon counts the wait
    /// down and brings it back early. `RecallHook` stays for if that ever changes.
    private func putAway(for seconds: TimeInterval, by how: String, leaving point: CGPoint, direction: CGVector?) {
        Self.hide(for: seconds, by: how)
        guard Self.hiddenUntil != nil else { return }
        hookPoint = point
        _ = direction
    }

    // MARK: - Place and visibility

    /// Puts the ball where the stored position says. The window itself never changes size:
    /// only where it is, and which end of it the ball sits at.
    private func place(animated: Bool, on target: NSScreen? = nil) {
        guard !isDragging, let screen = target ?? panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let anchor = ControlPlacement.anchor(position, in: visible, bead: ControlPanel.bead)
        let side = ControlPlacement.side(of: anchor, in: visible)
        if side != panel.side {
            // The ball sits at the other end of the stage now. Moving the window by the same
            // amount at once keeps it where it is on screen, so all that is seen is the glide
            // to its place that follows.
            let before = panel.beadCenterOnScreen
            panel.setSide(side)
            panel.setFrameOrigin(ControlPanel.stageFrame(beadCenter: before, side: side).origin)
        }
        let frame = ControlPanel.stageFrame(beadCenter: anchor, side: side)
        guard frame != panel.frame else { return }
        if animated, panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.26
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    /// On screen or not, and how strongly. Faded when idle and left alone, full otherwise.
    private func refreshVisibility() {
        // Something waiting keeps it on screen and at full strength even for someone who has
        // it hidden between dictations: a cue that cannot be seen is no cue.
        guard !isFlinging else { return }
        let isBusy = model.display != .rest || model.pending != nil
        // Something waiting to be copied ends a hide outright: it must not vanish again the
        // moment it has been dealt with and the ball would otherwise go back into hiding.
        if model.pending != nil, Self.hiddenUntil != nil { Self.showAgain(by: "pending") }
        // Put away means away, dictating included: the light round the screen says it is
        // listening. Only text that did not arrive brings it back (that ends the hide, above).
        let shouldShow = model.pending != nil || isDragging || radial.isOpen
            || (!Self.isHidden && (isBusy || Self.showsAtRest))
        // Back from away: the hook lets go, and the ball glides home from where the hook was.
        var comingFrom: CGPoint?
        if hookPoint != nil || Self.returnFrom != nil, !Self.isHidden {
            comingFrom = Self.returnFrom ?? hookPoint
            hookPoint = nil
            Self.returnFrom = nil
            hook.dismiss()
        }
        hook.setSuppressed(shouldShow && Self.isHidden)
        if shouldShow {
            if !panel.isVisible {
                place(animated: false)
                panel.alphaValue = 0
                if let comingFrom {
                    let home = panel.frame
                    let at = panel.beadCenterOnScreen
                    panel.setFrameOrigin(NSPoint(x: home.minX + comingFrom.x - at.x, y: home.minY + comingFrom.y - at.y))
                    panel.orderFrontRegardless()
                    // A clear entrance: it fades in on the way and lands with a slight overshoot,
                    // so the eye follows it from where it was to where it lives.
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.6
                        context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.25, 0.5, 1)
                        panel.animator().setFrame(home, display: true)
                    }
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.35
                        panel.animator().alphaValue = 1
                    }
                    RunLog.append(["event": "control: came back", "at": Self.now(), "from": NSStringFromPoint(comingFrom)])
                    // Landed: settle to its usual strength (faded at rest, unless the pointer is on it).
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                        MainActor.assumeIsolated { self?.refreshVisibility() }
                    }
                    return
                } else {
                    panel.orderFrontRegardless()
                }
            }
            let alpha: CGFloat = isBusy || isDragging || radial.isOpen || model.isHovering ? 1 : Self.restAlpha
            guard panel.alphaValue != alpha else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                panel.animator().alphaValue = alpha
            }
        } else if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    /// Whether the window server is really drawing it, a moment after launch. AppKit's own
    /// flag is not proof: the old capsule once stayed "visible" while drawn nowhere.
    private func verifyOnScreen() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                RunLog.append([
                    "event": "control: placed",
                    "at": Self.now(),
                    "position": self.position.stored,
                    "ball": NSStringFromRect(self.panel.capsuleOnScreen),
                    "side": "\(self.panel.side)",
                    "screen": self.panel.screen?.localizedName ?? "none",
                    "visible": self.panel.isVisible,
                    "drawn": self.panel.occlusionState.contains(.visible),
                    "atRest": Self.showsAtRest,
                ])
            }
        }
    }

    private var noted: Set<String> = []

    /// One line in the run log the first time something happens, and never again: these fire
    /// on every movement of the pointer.
    private func note(_ what: String) {
        guard noted.insert(what).inserted else { return }
        RunLog.append(["event": "control: \(what)", "at": Self.now()])
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
}
