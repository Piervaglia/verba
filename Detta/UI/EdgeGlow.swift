import AppKit
import Combine
import QuartzCore

/// The edges of the screen light up while Detta is listening.
///
/// The ball in the corner says the same thing, but it is small and out of the way on purpose,
/// and someone speaking looks at what they are writing, not at a corner. The light comes to
/// where the eyes already are: every edge of the screen at once, seen without being looked at.
///
/// It follows the voice frame by frame. The first versions stepped twenty times a second
/// behind a meter that was itself late, then eased each step over another tenth of a second:
/// a fifth of a second all told, which is exactly the gap that makes something feel like it
/// is not listening, and steps that read as flicker. Now every frame the screen draws, the
/// light reads the loudness of the last ten milliseconds of sound and moves toward it, quick
/// to catch a syllable and slow to let it go, so it rises with each word and ebbs between them
/// like something breathing with the voice rather than switching with it.
///
/// Comes up and goes on the same frames as everything else, so the voice and the arrival are
/// one movement and not two animations side by side: present from the first word, settling
/// softly, and going without a flash.
///
/// It never takes a click or the keyboard, and it never covers the middle of the screen.
@MainActor
final class EdgeGlow {
    static let enabledKey = "edgeGlow"

    /// The one the app made, for the settings window to preview with.
    private(set) static weak var current: EdgeGlow?

    /// On unless switched off: it is the feedback asked for.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        /// Borderless windows are kept off the menu bar unless told otherwise; this one
        /// belongs over it.
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// The display link calls an Objective-C selector; this is what it calls.
    private final class Ticker: NSObject {
        var onTick: (CADisplayLink) -> Void = { _ in }
        @objc func tick(_ link: CADisplayLink) { onTick(link) }
    }

    private struct Lit {
        let panel: Panel
        let layers: EdgeGlowArt.Layers
    }

    private enum State { case off, listening, leaving }

    private var lit: [Lit] = []
    private var state = State.off
    private var look = EdgeGlowArt.Look.load()
    private var phase = DictationController.Phase.idle
    /// Where the sound comes from: the microphone, or a made-up voice for a preview.
    private var loudness: () -> Double = { 0 }
    private var follower = EdgeGlowArt.VoiceFollower()
    private var voice = EdgeGlowArt.Envelope()
    private var angle: CGFloat = 0
    private var lastFrame: CFTimeInterval = 0
    private var frameCount = 0
    /// When it started coming up or going, for the arrival and the departure.
    private var since: CFTimeInterval = 0
    private var presenceAtLeave: Double = 1
    private var grainShift = CGPoint.zero
    private let ticker = Ticker()
    private var link: CADisplayLink?
    private var leaveWork: DispatchWorkItem?
    private var screensChanged = true
    private var cancellables = Set<AnyCancellable>()
    private var previewEnds: CFTimeInterval?

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        ticker.onTick = { [weak self] link in
            MainActor.assumeIsolated { self?.frame(link) }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.screensChanged = true
                if self.state == .listening { self.listen() }
            }
        }
    }

    convenience init(dictation: DictationController) {
        self.init()
        Self.current = self
        // The first two versions' settings were on other scales; the middle of the new ones
        // is where he had set the old. So they go, and the standard look stands for them.
        for key in EdgeGlowArt.Look.oldKeys { UserDefaults.standard.removeObject(forKey: key) }
        // No `receive(on:)`: it already fires on the main actor.
        dictation.$phase
            .sink { [weak self, weak dictation] phase in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if phase == .recording, self.previewEnds == nil {
                        self.loudness = { [weak dictation] in dictation?.loudnessNow ?? 0 }
                    }
                    self.apply(phase)
                }
            }
            .store(in: &cancellables)
        warm()
    }

    /// Draws the pictures of the light now, off the main thread, so that the first dictation
    /// does not wait for them. Measured: eighty milliseconds on the main thread, just as the
    /// microphone was being asked to open.
    ///
    /// The menu bar is the strip the screen keeps above its usable part. It is lit too, and
    /// the top edge's light carries on below it: see `EdgeGlowArt.acrossMenuBar`.
    private func warm() {
        let look = self.look
        let screens = NSScreen.screens.map { ($0.frame.size, Self.menuBar(of: $0)) }
        Task.detached(priority: .utility) {
            for (size, menuBar) in screens {
                _ = EdgeGlowArt.masks(size: size, menuBar: menuBar, look: look)
                _ = EdgeGlowArt.cachedGrain(for: size)
            }
        }
    }

    private func apply(_ phase: DictationController.Phase) {
        self.phase = phase
        switch phase {
        case .recording:
            guard Self.isEnabled else { return }
            if previewEnds != nil {
                // A real dictation takes over from a preview, light and all.
                previewEnds = nil
                return
            }
            // On the next turn of the main thread, not inside this one: the phase changes
            // before the microphone is asked to open, and nothing here may stand in front of
            // that, or the first syllable is lost to a light.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.phase == .recording else { return }
                    self.listen()
                }
            }
        case .thinking, .idle, .failed:
            if previewEnds == nil { leave() }
        }
    }

    // MARK: - Coming and going

    func listen() {
        leaveWork?.cancel()
        leaveWork = nil
        look = EdgeGlowArt.Look.load()
        if screensChanged || lit.isEmpty { build() }
        let wasOff = state != .listening
        let wasLeaving = state == .leaving
        state = .listening
        for item in lit { item.panel.orderFrontRegardless() }
        if wasOff {
            follower = EdgeGlowArt.VoiceFollower(gate: look.gate)
            voice = EdgeGlowArt.Envelope()
            lastFrame = 0
            // Back during its departure: carry on up from where it had got to, not from dark.
            since = CACurrentMediaTime() - (wasLeaving ? inverseArrival(presenceAtLeave) * look.comesIn : 0)
        }
        startFrames()
    }

    /// How far into the arrival a given presence is, so a light called back while going comes
    /// up again from where it is.
    private func inverseArrival(_ presence: Double) -> Double {
        let p = min(1, max(0, presence))
        return 1 - pow(1 - p, 1 / 2.6)
    }

    /// Goes the way it came, a little quicker, on the same frames. No last flash: the words
    /// appearing in the field are the news that they were caught.
    private func leave() {
        guard state == .listening else { return }
        state = .leaving
        presenceAtLeave = presence(at: CACurrentMediaTime())
        since = CACurrentMediaTime()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.state == .leaving else { return }
                self.state = .off
                self.stopFrames()
                // Ordered out but kept: making the windows again at every dictation was a
                // hitch on the first frames, just as it came in.
                for item in self.lit {
                    item.layers.frame(presence: 0, opacity: 0, swell: 0, angle: self.angle, grainShift: .zero)
                    item.panel.orderOut(nil)
                }
            }
        }
        leaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.goes + 0.05, execute: work)
    }

    private static let goes: CFTimeInterval = 0.55

    /// How present the light is, 0 to 1, coming up or going.
    private func presence(at now: CFTimeInterval) -> Double {
        switch state {
        case .listening: return EdgeGlowArt.arrival((now - since) / look.comesIn)
        case .leaving: return presenceAtLeave * EdgeGlowArt.departure((now - since) / Self.goes)
        case .off: return 0
        }
    }

    // MARK: - Every frame

    private func startFrames() {
        guard link == nil, let view = lit.first?.panel.contentView else { return }
        let link = view.displayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
        // Smooth is the point: the whole screen's refresh rate, while it is on.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stopFrames() {
        link?.invalidate()
        link = nil
    }

    private func frame(_ link: CADisplayLink) {
        guard state != .off else { return }
        let now = link.timestamp
        let dt = lastFrame == 0 ? 1.0 / 60 : min(0.1, max(0.001, now - lastFrame))
        lastFrame = now
        frameCount += 1

        let heard = follower.step(rms: loudness(), dt: dt)
        let speaking = voice.step(toward: heard, dt: dt)
        let motion = EdgeGlowArt.motion(voice: speaking, lively: look.lively, reduceMotion: reduceMotion)
        let presence = Float(presence(at: CACurrentMediaTime()) * look.brightness)
        angle -= CGFloat(motion.turns * 2 * Double.pi * dt)
        // The grain shifts a few times a second, faster while the voice is up: a texture that
        // is alive without boiling.
        let every = speaking > 0.15 ? 3 : 6
        if !reduceMotion, frameCount % every == 0 {
            grainShift = CGPoint(x: CGFloat(Int.random(in: -EdgeGlowArt.grainShiftRange...EdgeGlowArt.grainShiftRange)),
                                 y: CGFloat(Int.random(in: -EdgeGlowArt.grainShiftRange...EdgeGlowArt.grainShiftRange)))
        }
        for item in lit {
            item.layers.frame(presence: presence, opacity: motion.opacity, swell: motion.swell, angle: angle, grainShift: grainShift)
        }
        if let ends = previewEnds, CACurrentMediaTime() >= ends {
            previewEnds = nil
            leave()
        }
    }

    // MARK: - Adjusting it

    /// A slider in Settings moved: the light on screen takes the new look at once.
    func lookChanged() {
        look = EdgeGlowArt.Look.load()
        guard state == .listening else {
            warm()
            return
        }
        follower.gate = look.gate
        for item in lit { item.layers.apply(look) }
    }

    /// The light on screen for a few seconds with a voice made up, so that a change in
    /// Settings is seen as it is made. Asked for again while on, it simply stays longer; the
    /// way it comes up is shown only from off, which is the only way to judge it.
    func preview(seconds: Double = 4, fromStart: Bool = false) {
        // Not over a real dictation: that one is the preview.
        guard state != .listening || previewEnds != nil else { return }
        if fromStart, state != .off {
            leaveWork?.cancel()
            state = .off
        }
        let start = CACurrentMediaTime()
        previewEnds = max(previewEnds ?? 0, start + seconds)
        if state == .listening {
            lookChanged()
            return
        }
        loudness = { Self.madeUpVoice(at: CACurrentMediaTime() - start) }
        listen()
    }

    /// Something like speech, as loudness on this Mac's microphone: words of a few syllables
    /// at a few thousandths of full scale, a breath between phrases, the room underneath.
    static func madeUpVoice(at t: Double) -> Double {
        let phrase = max(0, sin(t * 0.9 + 0.5))
        let word = max(0, sin(t * 3.4))
        let syllable = 0.5 + 0.5 * (sin(t * 14) + 1) / 2
        return 0.0003 + 0.012 * phrase * word * syllable
    }

    // MARK: - Windows

    /// One window per screen, the size of the whole screen, menu bar included.
    private func build() {
        stopFrames()
        for item in lit { item.panel.orderOut(nil) }
        lit = NSScreen.screens.compactMap { screen in
            guard let layers = EdgeGlowArt.Layers(size: screen.frame.size, scale: screen.backingScaleFactor,
                                                  menuBar: Self.menuBar(of: screen), look: look)
            else { return nil }
            let panel = Panel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            // Over the menu bar and every window; under the ball, which is one level higher.
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.layer = layers.root
            view.wantsLayer = true
            panel.contentView = view
            panel.setFrame(screen.frame, display: false)
            return Lit(panel: panel, layers: layers)
        }
        screensChanged = false
    }

    /// The strip above the usable part of the screen: the menu bar, and on a screen with a
    /// camera notch, the notch's height. Nothing when the menu bar hides itself.
    private static func menuBar(of screen: NSScreen) -> CGFloat {
        max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top)
    }

    // MARK: - A look at it without dictating

    /// `Detta --glow-demo [seconds]`: the preview, from the command line. To see it, and to
    /// measure what it costs while it runs.
    static func demo(seconds: Double) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let glow = EdgeGlow()
        let began = CACurrentMediaTime()
        glow.preview(seconds: seconds)
        print(String(format: "came up in %.1f ms (windows and layers made)", (CACurrentMediaTime() - began) * 1000))
        RunLoop.main.run(until: Date().addingTimeInterval(seconds + 1))
    }
}
