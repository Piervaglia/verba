import AVFoundation
import AppKit
import Foundation
import NaturalLanguage
import SwiftUI

/// The whole product in one object: hold the hotkey, speak, get styled text at the cursor.
@MainActor
final class DictationController: ObservableObject {
    static let shared = DictationController()

    enum Phase: Equatable {
        case idle
        case recording
        case thinking
        case failed(String)
    }

    /// The LifeOS agent, which runs beside dictation rather than inside it: once the words
    /// are heard the hotkey is free again, so the next dictation can start while the agent
    /// is still busy in another app.
    enum AgentState: Equatable {
        /// Acting in `app` ("browser" for the default one), described by `label`.
        case working(app: String?, label: String)
        case done(String)
        case failed(String)
    }

    @Published private(set) var agent: AgentState?
    /// Where the agent wants to show something ("click here"), in screen coordinates.
    @Published private(set) var agentPoint: NSPoint?
    private var screenshotTask: Task<ScreenShot.Shot?, Never>?
    private let speech = AVSpeechSynthesizer()

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastInsertion: String?
    /// What Parakeet has heard so far, shown in the badge while recording. Nil with any other
    /// engine, and in verbatim, which never goes to Parakeet.
    @Published private(set) var liveText: String?
    /// Live input level, 0...1, for the recording indicator.
    @Published private(set) var level: Float = 0
    /// What the utterance in flight is for. Published because the badge has to say which mode
    /// is armed: the chords differ by one modifier, and the cost of getting it wrong is an
    /// instruction typed into an email.
    @Published private(set) var mode: PushToTalk.Mode = .dictate
    /// The run was started hands free and keeps going until the chord is pressed again.
    @Published private(set) var isLatched = false
    /// What the last dictation actually saw and did. The only honest way to tell whether the
    /// Accessibility side is working: it reports the app, the context it read and the path
    /// the text took in.
    @Published private(set) var lastRun: RunReport?
    /// Groq quota, keyed by model, as reported by the last response from each.
    @Published private(set) var quota: [String: GroqClient.RateLimit] = [:]
    /// What the correction learner saw and decided after the last dictation. Published so the
    /// Activity tab can say why a word was or was not picked up, instead of leaving the user
    /// unable to tell a working learner from a broken one.
    @Published private(set) var lastLearning: CorrectionLearner.Report?
    /// Archived recording of the last dictation, which is the one a correction belongs to.
    private var lastAudio: String?
    /// Dictations that did not get to where they were going, oldest first, until their text
    /// is taken or they are dismissed. The floating control shows a yellow chip for them.
    @Published private(set) var recoverable: [History.Entry] = []
    /// A recording shorter than this that came to nothing was a key let go, not a loss.
    private static let worthKeeping = 3.0
    /// Why the last style pass failed, or nil when it worked.
    ///
    /// Falling back to the raw transcript is right, losing the words would be worse. Doing it
    /// silently is not: Groq retired the model this app asked for and every dictation came out
    /// unstyled for days with nothing anywhere saying so.
    @Published private(set) var styleFailure: String?
    @Published var rules: StyleRules = .load() {
        didSet { try? rules.save() }
    }

    /// The language sent to Whisper. Empty means let it detect, which is a worse default than
    /// it sounds and is offered mainly so it can be ruled out.
    ///
    /// Measured against the live API on short Italian clips: the `language` parameter is the
    /// only thing that moves detection. Wrapping the vocabulary prompt in Italian did nothing,
    /// and a clip detected as English came back as "Sembra Hesera Abistanza Bravo Dai". Pinning
    /// costs almost nothing in the other direction: clear English pinned to Italian still
    /// transcribes as correct English, it is merely labelled Italian. So one pinned language
    /// beats free detection for a bilingual speaker, which is why the old multi-select is gone.
    @Published var language: String = DictationController.storedLanguage {
        didSet {
            UserDefaults.standard.set(language, forKey: DictationController.languageKey)
            guard language != oldValue else { return }
            // A new language needs its own model, fetched now rather than at the next launch:
            // without a key that was dictation dead until a relaunch.
            localFormat = nil
            let code = language
            Task { [weak self] in
                guard let locale = await LocalTranscriber.locale(for: code) else { return }
                await LocalTranscriber.prepare(for: locale)
                if self?.language == code { self?.localFormat = await LocalTranscriber.inputFormat(for: locale) }
                await LocalTranscriber.prepareInformed(for: locale)
            }
        }
    }

    private static let languageKey = "transcriptionLanguage"

    /// Defaults to English, which the welcome asks about straight away, and carries over the
    /// first entry of the old multi-select list if one was saved.
    private static var storedLanguage: String {
        if let saved = UserDefaults.standard.string(forKey: languageKey) { return saved }
        if let legacy = UserDefaults.standard.stringArray(forKey: "transcriptionLanguages")?.first {
            return legacy
        }
        let chosen = "en"
        // Written down straight away, so the choice stays put until the user changes it.
        UserDefaults.standard.set(chosen, forKey: languageKey)
        return chosen
    }

    private var pinnedLanguage: String? {
        language.isEmpty ? nil : language
    }

    private let hotkey = PushToTalk()
    private let audio = AudioCapture()
    private let local = LocalTranscriber()
    private let scribe = LiveScribe()
    /// Set up once at launch: asking for it is async and the answer never changes.
    private var localFormat: AVAudioFormat?
    private var localStart: Task<Void, Never>?
    private var localIsRunning = false
    private var contextTask: Task<FocusContext?, Never>?
    /// Whether, when the key went down, the keyboard belonged to something other than the app
    /// in front: a launcher or a search panel being dictated into on purpose.
    private var overlayAnswer: Answer?

    /// An answer that another thread writes once and the main thread reads when it needs it,
    /// without waiting: if the app asked has not answered by then, there is no answer. A
    /// task awaited with a time limit is no limit at all, since the wait only ends when the
    /// call does, and a call into an app that hangs is what the limit was for.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool?

        func set(_ answer: Bool) { lock.withLock { value = answer } }
        var current: Bool? { lock.withLock { value } }
    }
    /// The emoji panel was already open when the key went down, so it is the user's own.
    private var panelUpAtStart = false
    private var trustTimer: Timer?
    /// False on a first launch, where the welcome guide raises the system prompt itself.
    var asksForAccessAtLaunch = true

    /// How loud the voice is this instant, as root mean square: see `AudioCapture.loudnessNow`.
    var loudnessNow: Double { audio.loudnessNow }

    var hasAPIKey: Bool { Keychain.groqAPIKey?.isEmpty == false }
    var isHotkeyActive: Bool { hotkey.isTrusted }

    /// Why this utterance cannot run with the keys there are, or nil when it can.
    ///
    /// A Groq key used to be demanded before anything was recorded, whatever the engine. It is
    /// only needed where Groq does the work: Scribe, and hearing when the engine is Groq, or
    /// ElevenLabs without a key of its own. Apple's analyzer and Parakeet hear on this Mac, so
    /// with either of them dictation needs no account at all: the words are inserted as heard,
    /// without the rewrite.
    private func missingKey(for mode: PushToTalk.Mode) -> String? {
        guard !hasAPIKey else { return nil }
        if mode == .command { return "Scribe needs a Groq API key. Add one in Verba › Settings." }
        switch TranscriptionEngine.current {
        case .onDevice, .parakeet: return nil
        case .elevenLabs where Keychain.elevenLabsAPIKey != nil: return nil
        case .groq, .elevenLabs: return GroqClient.Failure.missingAPIKey.localizedDescription
        }
    }

    /// True while dictation cannot work yet: a permission is missing, or the chosen engine has
    /// no key. The Settings window opens at launch for exactly as long as this holds.
    var needsSetup: Bool {
        !hotkey.isTrusted
            || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized
            || missingKey(for: .dictate) != nil
    }

    func startListeningForHotkey() {
        hotkey.onPress = { [weak self] mode, latched in self?.beginRecording(mode, latched: latched) }
        hotkey.onRelease = { [weak self] in self?.finishRecording() }
        hotkey.onCancel = { [weak self] in self?.cancelRecording() }
        hotkey.onLatch = { [weak self] in
            guard let self, self.phase == .recording else { return }
            self.isLatched = true
        }
        hotkey.onCommit = { MainActor.assumeIsolated { CorrectionLearner.commit() } }
        hotkey.onUserInput = { isReturn, isKey in
            TextInserter.userDidInput(isReturn: isReturn)
            // Return has its own path (`onCommit`), which knows a send from a new line.
            if isKey, !isReturn { MainActor.assumeIsolated { CorrectionLearner.userTyped() } }
        }
        hotkey.onTapDisabled = {
            RunLog.append(["event": "tap disabled by timeout", "at": ISO8601DateFormatter().string(from: Date())])
        }
        hotkey.onHoldDiscarded = { seconds, cause in
            RunLog.append([
                "event": "hold discarded",
                "at": ISO8601DateFormatter().string(from: Date()),
                "after": seconds,
                "key": HoldKey.current.rawValue,
                // "mouse" for a click, "tap" for another key, "escape" for Escape.
                "cause": cause,
            ])
        }
        CorrectionLearner.onReport = { [weak self] report in
            self?.lastLearning = report
            // Hand fixes are the closest thing to a true transcript, so the bench can score a
            // transcriber on the words the user had to put right, not only against Groq.
            guard !report.outcomes.isEmpty else { return }
            RunLog.append([
                "event": "correction",
                "at": ISO8601DateFormatter().string(from: report.at),
                "audio": self?.lastAudio as Any,
                "inserted": report.inserted,
                "observed": report.observed as Any,
                "pairs": report.outcomes.map { [$0.heard, $0.corrected, $0.verdict] },
            ])
        }
        audio.levelHandler = { [weak self] level in self?.level = level }

        // Fetch the analyzer's format and pull down the language model, both once, in the
        // background. Doing either on the first dictation would show up as a stall.
        Task { [weak self] in
            guard let code = self?.language, let locale = await LocalTranscriber.locale(for: code) else { return }
            await LocalTranscriber.prepare(for: locale)
            self?.localFormat = await LocalTranscriber.inputFormat(for: locale)
            await LocalTranscriber.prepareInformed(for: locale)
        }
        if TranscriptionEngine.current == .parakeet {
            Task { try? await ParakeetTranscriber.shared.prepare() }
        }
        // The name recogniser loads its model on first use, about 80 ms measured, and its first
        // use would otherwise be between a key coming up and the text landing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [language] in
            _ = CommonWord.isCommon("Prova", in: "una Prova", language: language, known: [])
            // And the history is read from the log now, not on the first dictation.
            MainActor.assumeIsolated { _ = History.recent(limit: 1) }
        }

        AudioArchive.prune()
        if asksForAccessAtLaunch { hotkey.requestTrust() }
        let active = activateHotkey()
        logState("launch")
        if active { return }

        // On a first launch the welcome guide asks for it, with the reason; an error on the
        // ball before the guide has even said what Accessibility is would only alarm.
        if asksForAccessAtLaunch { phase = .failed("Grant Accessibility access to Verba in System Settings.") }
        // Trust is granted outside the app and lands without a relaunch, but nothing tells us
        // when. Poll until the tap takes, then drop the timer.
        trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.activateHotkey() else { return }
                timer.invalidate()
                self.trustTimer = nil
                self.clearError()
                self.logState("hotkey active")
            }
        }
    }

    /// Where the app stands, written to the run log at launch and again when the shortcut
    /// comes alive. "The key does nothing" has three causes that look the same from outside:
    /// Accessibility not granted, granted to an earlier build, or the tap refused. This line
    /// tells them apart without anyone having to describe a settings window.
    private func logState(_ event: String) {
        let microphone: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone = "authorized"
        case .denied: microphone = "denied"
        case .restricted: microphone = "restricted"
        case .notDetermined: microphone = "not asked yet"
        @unknown default: microphone = "unknown"
        }
        RunLog.append([
            "event": event,
            "at": ISO8601DateFormatter().string(from: Date()),
            "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?",
            "accessibility": hotkey.isTrusted,
            "tap": hotkey.isRunning,
            "microphone": microphone,
            "engine": TranscriptionEngine.current.rawValue,
            "language": language,
            "holdKey": HoldKey.current.rawValue,
            "groqKey": hasAPIKey,
            // What macOS does with a lone tap of fn. See `GlobeKey`: 3 is "do nothing".
            "globeKey": GlobeKey.usage as Any,
        ])
    }

    func stopListeningForHotkey() {
        trustTimer?.invalidate()
        trustTimer = nil
        hotkey.stop()
    }

    private func activateHotkey() -> Bool {
        hotkey.isTrusted && hotkey.start()
    }

    // MARK: - Capture

    private func beginRecording(_ mode: PushToTalk.Mode = .dictate, latched: Bool = false) {
        guard phase != .recording else { return }
        if let missing = missingKey(for: mode) {
            phase = .failed(missing)
            return
        }

        // Whatever was corrected by hand since the last dictation is learned while this one is
        // being spoken, so it is already applied when the words land.
        CorrectionLearner.lookBeforeDictating()

        // Read the focus off the main thread while the user is still speaking: walking a web
        // page can take a few hundred IPC round trips, and the indicator must not stutter.
        // Scribe reads deeper: the material an instruction acts on is rarely in the field
        // being typed into.
        let deep = mode == .command || mode == .agent
        contextTask = Task.detached(priority: .userInitiated) { FocusContext.current(deep: deep) }
        let frontApp = NSWorkspace.shared.frontmostApplication
        let front = frontApp?.processIdentifier
        let answer = Answer()
        overlayAnswer = answer
        Task.detached(priority: .userInitiated) {
            // An app that says nothing has the keyboard may only have its accessibility
            // switched off. Asked now, while the words are being spoken, it has the length
            // of the dictation to get its answers ready.
            if let frontApp, let outcome = TextInserter.wake(frontApp) {
                RunLog.append(["event": "accessibility asked for", "at": ISO8601DateFormatter().string(from: Date()),
                               "app": frontApp.bundleIdentifier ?? "unknown", "outcome": outcome])
            }
            guard let owner = TextInserter.keyboardOwner(), let front else { return }
            answer.set(owner != front)
        }
        panelUpAtStart = EmojiPanel.isUp
        // A new utterance silences the last answer: talking over it is the way to interrupt.
        speech.stopSpeaking(at: .immediate)
        // The screen as it is when the key goes down, before the badge or the agent changes it.
        screenshotTask = mode == .agent ? Task { await ScreenShot.capture() } : nil
        self.mode = mode
        isLatched = latched

        // Attached per run, not once. The analyzer queues whatever arrives before it has
        // finished starting, so feeding it during a run that will never start it leaves that
        // audio in the queue, waiting to be flushed into the front of the next dictation.
        let scribe = self.scribe
        audio.bufferHandler = usesLiveScribe ? { buffer in scribe.append(buffer) }
            : usesLocalTranscriber ? { [weak self] buffer in self?.local.append(buffer) } : nil
        if usesLocalTranscriber, TranscriptionEngine.showsWordsWhileSpeaking {
            // The fixes taught by hand are applied to the running text too, read once per
            // run: the badge showing "casa" while "KaSa" is what lands reads as a mistake.
            let taught = Replacements.pairs
            local.onPartial = { [weak self] text in
                let shown = Replacements.applying(taught, to: text)
                Task { @MainActor in
                    guard let self, self.phase == .recording else { return }
                    self.liveText = shown
                }
            }
        }
        if usesLiveScribe, let key = Keychain.elevenLabsAPIKey {
            // The badge's running text: the same reading the final commit will give.
            scribe.onPartial = { [weak self] text in
                Task { @MainActor in
                    guard let self, self.phase == .recording else { return }
                    self.liveText = text
                }
            }
            scribe.start(apiKey: key, language: pinnedLanguage, terms: Vocabulary.terms)
        }

        // The badge goes up first, then the audio stack, and neither the chime nor the session
        // start runs on the main thread: both block for 100-330 ms and the badge animates
        // through exactly that window. The session start is queued now, not later, so the
        // first words are not clipped.
        phase = .recording
        Feedback.playStart()
        audio.startInBackground { [weak self] error in
            guard let self, self.phase == .recording else { return }
            self.localStart?.cancel()
            self.local.cancel()
            self.scribe.cancel()
            _ = self.stopLivePreview()
            self.phase = .failed(error.localizedDescription)
        }
        startLocalTranscription()
        startLivePreview()
    }

    private var livePreview: Task<Void, Never>?
    private var liveRuns = 0, liveFailures = 0, liveSeconds = 0.0

    /// Transcribes the recording so far every half second while the key is held, when the
    /// final transcript will come from Parakeet too, so what the badge shows is what lands.
    ///
    /// The whole clip again each time rather than a streaming model: Parakeet takes 0.05 s on
    /// a dictation, so it is cheap, and it is the same reading the final pass will make.
    /// ponytail: only the last 10 s are re-read, which keeps the cost flat on long dictations;
    /// the badge shows the tail of one line anyway.
    private func startLivePreview() {
        liveText = nil
        liveRuns = 0
        liveFailures = 0
        liveSeconds = 0
        guard !verbatimOnGroq, TranscriptionEngine.current == .parakeet else { return }
        livePreview = Task { [weak self] in
            var heard = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled, self.phase == .recording else { return }
                let (wav, total) = self.audio.recent(seconds: 10)
                // Nothing new, or under half a second: nothing worth reading yet.
                guard total != heard, total >= WAV.sampleRate else { continue }
                heard = total
                let began = Date()
                do {
                    let text = try await ParakeetTranscriber.shared.transcribe(wav: wav)
                    guard !Task.isCancelled else { return }
                    self.liveRuns += 1
                    self.liveSeconds += Date().timeIntervalSince(began)
                    if let text { self.liveText = text }
                } catch {
                    self.liveFailures += 1
                }
            }
        }
    }

    /// Stops the preview and says how it went, for the run log.
    private func stopLivePreview() -> String? {
        livePreview?.cancel()
        livePreview = nil
        liveText = nil
        guard liveRuns + liveFailures > 0 else { return nil }
        return String(format: "%d previews, %.2fs each, %d failed",
                      liveRuns, liveRuns > 0 ? liveSeconds / Double(liveRuns) : 0, liveFailures)
    }

    /// Transcribes while the user is still talking, so the key release costs only the tail.
    ///
    /// Buffers reach `local` from the audio tap regardless; they queue until this finishes
    /// starting, which is why the first word survives the async setup.
    /// Verbatim always goes to Groq, whatever the engine setting says: with no rewrite behind
    /// it there is nothing to tidy a rougher transcript, so the mode that inserts the words
    /// untouched is the one that needs the better transcriber.
    /// Streams to ElevenLabs while the key is held, in every mode: unlike the on-device engine
    /// it is the more accurate transcriber, so verbatim has no reason to avoid it.
    private var usesLiveScribe: Bool {
        TranscriptionEngine.current == .elevenLabs && Keychain.elevenLabsAPIKey != nil
    }

    private var usesLocalTranscriber: Bool {
        !verbatimOnGroq && TranscriptionEngine.current == .onDevice
    }

    /// Verbatim prefers Groq for the reason above, which only holds while there is a key.
    /// Without one it is heard by the chosen engine like everything else.
    private var verbatimOnGroq: Bool { mode == .raw && hasAPIKey && mayUploadAudio }

    /// Whether a recording may go to Groq at all: always when Groq or ElevenLabs is the engine
    /// chosen, since that is what choosing them means, and otherwise only if the user has not
    /// asked for their voice to stay on this Mac. See `VoicePrivacy`.
    private var mayUploadAudio: Bool {
        switch TranscriptionEngine.current {
        case .groq, .elevenLabs: return true
        case .onDevice, .parakeet: return !VoicePrivacy.keepsRecordingsOnThisMac
        }
    }

    private func startLocalTranscription() {
        localIsRunning = false
        // Until the language model is on this Mac there is no format to ask for; the download
        // starts at launch and takes a minute or two the first time.
        localStatus = usesLocalTranscriber ? "starting" : "off"
        guard usesLocalTranscriber else { return }
        let began = Date()
        localStart = Task { [weak self] in
            guard let self, let locale = await LocalTranscriber.locale(for: self.language) else {
                self?.localStatus = "no model for this language"
                return
            }
            // Asked again here when the fetch at launch came back empty, which it does while
            // the language model is still downloading. It used to be asked once: fine with
            // Groq behind it, but with no key that left dictation dead until a relaunch.
            if self.localFormat == nil {
                self.localFormat = await LocalTranscriber.inputFormat(for: locale)
            }
            guard let format = self.localFormat else {
                self.localStatus = "the speech model for this language is not ready yet"
                return
            }
            do {
                try await self.local.start(locale: locale, format: format,
                                           live: TranscriptionEngine.showsWordsWhileSpeaking,
                                           listenFor: Vocabulary.appleListensForWords
                                               ? Vocabulary.listenFor(terms: Vocabulary.terms, fixes: Replacements.pairs) : [])
                self.localIsRunning = true
                self.localStatus = String(format: "started in %.2fs", Date().timeIntervalSince(began))
            } catch {
                // Falls through to Groq, which still has the whole recording.
                self.localIsRunning = false
                self.localStatus = "failed: \(error.localizedDescription)"
            }
        }
    }

    /// What became of the on-device transcriber on the last run, for the run log. It falls
    /// back to Groq silently by design, which also made it impossible to tell it had stopped.
    private var localStatus = "off"

    func cancelRecording() {
        contextTask?.cancel()
        localStart?.cancel()
        local.cancel()
        scribe.cancel()
        localIsRunning = false
        _ = stopLivePreview()
        // Thrown away, not destroyed. Escape hit by mistake two minutes into a locked run
        // must not cost the two minutes: the recording goes to the history, where it can be
        // transcribed after all. A hold of a second that turned out to be a shortcut is
        // under the limit and leaves nothing. Only where recordings are kept anyway: with
        // that off, Escape means what it says, and nothing of what was said stays behind.
        if let wav = audio.stop(minimumDuration: AudioArchive.keepsEverything ? Self.worthKeeping : .infinity),
           mode != .agent {
            let at = Date()
            History.record(
                History.Entry(id: Self.stamp(at), at: at, audio: AudioArchive.rescue(wav, at: at),
                              seconds: Self.seconds(of: wav),
                              app: NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown",
                              state: .cancelled),
                event: "recording discarded")
        }
        Feedback.playStop()
        level = 0
        phase = .idle
    }

    private static func stamp(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    private static func seconds(of wav: Data) -> Double { Double(max(0, wav.count - 44)) / 32_000 }

    private func finishRecording() {
        // The clock the user feels starts here, at the key coming up, not where `process`
        // starts: by then the transcriber has already finished, and that is part of the wait.
        let releasedAt = Date()
        let wav = audio.stop()
        let live = stopLivePreview()
        Feedback.playStop()
        level = 0
        guard let wav else {
            phase = .idle
            return
        }
        phase = .thinking
        let pending = contextTask
        let overlay = overlayAnswer
        let panelWasUp = panelUpAtStart
        let language = pinnedLanguage
        let vocabulary = Vocabulary.promptHint
        let terms = Vocabulary.terms

        let starting = localStart
        let mode = self.mode
        let holdEnd = hotkey.lastHoldEnd
        // Whether this run was locked on, hands free. Nothing else records that the lock
        // worked: a lock that is not recognised just looks like an ordinary hold.
        let wasLatched = isLatched
        let streamed = usesLiveScribe
        Task { [weak self] in
            // The analyzer has to have finished starting before it can be finished.
            await starting?.value
            guard let self else { return }
            var heard: (text: String, model: String)?
            if streamed {
                heard = await self.scribe.finish().map { ($0, LiveScribe.modelName) }
                self.localStatus = "elevenlabs: \(self.scribe.status)"
            } else if self.localIsRunning, let text = await self.local.finish() {
                // The capitals the analyzer puts after a pause in mid-sentence come off here,
                // where the pieces are still apart.
                heard = (self.rescued(self.joined(self.local.pieces, or: text, terms: terms), from: self.local), "on this Mac")
            } else if !self.localIsRunning {
                // The analyzer never started, so this utterance is still sitting in its queue,
                // and would be flushed into the front of the next dictation that does start.
                self.local.cancel()
            }
            self.localIsRunning = false
            let context = await pending?.value ?? nil
            let match = self.rules.match(for: context)
            await self.process(
                wav: wav, context: context, rule: match.label,
                prompt: match.prompt, language: language, vocabulary: vocabulary,
                terms: terms, alreadyHeard: heard, mode: mode, live: live, holdEnd: holdEnd,
                releasedAt: releasedAt, latched: wasLatched,
                intoOverlay: overlay?.current ?? false, panelWasUp: panelWasUp
            )
        }
    }

    private func process(
        wav: Data, context: FocusContext?, rule: String,
        prompt: String, language: String?, vocabulary: String?, terms: [String],
        alreadyHeard: (text: String, model: String)?, mode: PushToTalk.Mode, live: String?,
        holdEnd: String?, releasedAt: Date, latched: Bool, intoOverlay: Bool, panelWasUp: Bool
    ) async {
        let startedAt = Date()
        let audioFile = AudioArchive.save(wav, at: startedAt)
        lastAudio = audioFile
        do {
            // Nil without a key, which is a supported way to run: see `missingKey`. Each step
            // below that would have used Groq says what it does instead.
            var client = try? GroqClient(apiKey: Keychain.groqAPIKey ?? "")
            client?.onRateLimit = { [weak self] limit in
                Task { @MainActor in self?.quota[limit.model] = limit }
            }
            // Already done locally while the user spoke, in which case the upload is skipped
            // entirely. An empty local result means falling back to Groq, which still holds the
            // whole recording, rather than losing the utterance.
            // The same client, but only where the recording itself is allowed to be uploaded.
            let listener = mayUploadAudio ? client : nil
            var heard: (text: String, model: String)
            if let alreadyHeard {
                heard = alreadyHeard
            } else if !(mode == .raw && listener != nil), TranscriptionEngine.current == .parakeet,
                      let text = await parakeet(wav) {
                heard = (text, ParakeetTranscriber.modelName)
            } else if let listener {
                heard = try await listener.transcribe(wav: wav, language: language, vocabulary: vocabulary)
            } else {
                // Nothing came back and there is no Groq to ask. A transcriber that ran and
                // heard silence is not an error, the key was let go over nothing; one that
                // never ran has to say so, or dictation just looks dead.
                let silence = localStatus.hasPrefix("started") || localStatus == "parakeet heard nothing"
                    || localStatus == "elevenlabs: done"
                // A recording of some length with a voice in it and no text is a dictation
                // lost, whatever the engine says about it: the engine that never started, and
                // the one that ran and came back empty-handed. Its audio is kept whatever the
                // setting, and the control offers another go at it. With no voice in it there
                // is nothing to go back for, and nothing is offered.
                let seconds = Self.seconds(of: wav)
                let voiced = WAV.voicedShare(pcm: wav.dropFirst(44))
                let isLost = mode != .agent && seconds >= Self.worthKeeping && voiced >= History.voicedEnough
                let kept = audioFile ?? (isLost ? AudioArchive.rescue(wav, at: startedAt) : nil)
                // Logged either way: with nothing inserted, this line is all there is to tell a
                // quiet room from an engine that is not running.
                RunLog.append([
                    "event": "nothing transcribed",
                    "at": Self.stamp(startedAt),
                    "mode": "\(mode)",
                    "app": context?.bundleID ?? "unknown",
                    "pinned": language ?? "auto",
                    "engine": TranscriptionEngine.current.rawValue,
                    "local": localStatus,
                    "live": live as Any,
                    "audioSeconds": seconds,
                    "audio": kept as Any,
                    "voiced": voiced,
                ])
                if let kept, seconds >= 2, voiced >= History.voicedEnough {
                    let entry = History.Entry(id: Self.stamp(startedAt), at: startedAt, audio: kept, seconds: seconds,
                                              app: context?.bundleID ?? "unknown", state: .untranscribed(localStatus))
                    History.note(entry)
                    if isLost { offerRecovery(entry) }
                }
                // With the chip up there is no need for the paragraph as well.
                phase = silence || (isLost && FloatingControl.isEnabled) ? .idle : .failed(client == nil
                    ? "Nothing was transcribed (\(localStatus)). If you just picked a language, its download may still be going: try again in a minute."
                    : "Nothing was transcribed (\(localStatus)), and the recording stays on this Mac.")
                return
            }
            // One pinned language is right for most utterances and wrong for the odd one in
            // another language, which the transcriber bends towards the pinned one. When the
            // text shows that, the same audio goes again in the other language, and the second
            // reading wins only if it comes back cleanly in that language.
            let firstReading = heard
            let stray = language.flatMap { FocusContext.strayLanguage(in: heard.text, pinned: $0) }
            var retry: String?
            if let listener, let other = stray, SpokenLanguage.supported.contains(where: { $0.code == other }),
               let again = try? await listener.transcribe(wav: wav, language: other, vocabulary: vocabulary) {
                retry = again.text
                if let name = Locale(identifier: "en_US").localizedString(forLanguageCode: other),
                   FocusContext.languageNames(of: again.text, above: 0.8) == [name] {
                    heard = (again.text, "\(again.model), again in \(name)")
                }
            }
            // The user's own words, put back where the transcriber got them wrong: first the
            // swaps they taught by hand, to the letter, then the terms of the vocabulary. The
            // only place either reaches an engine that takes no vocabulary, Apple's among them.
            let (transcript, fullStop) = polish(heard.text, terms: terms, mode: mode)
            guard !transcript.isEmpty else {
                phase = .idle
                return
            }
            if mode == .agent {
                phase = .idle
                let shot = await screenshotTask?.value
                startAgent(transcript, heardAt: startedAt, context: context, shot: shot)
                return
            }

            // A failed style pass must never eat the words: insert the raw transcript
            // instead, and say so rather than letting a broken pass look like a working one.
            // Scribe is the opposite: there the transcript is the instruction, so inserting it
            // would type "reply to this saying I am away" into the email. A failure there has
            // to stay a failure.
            var styled = transcript
            var styleModel: String?
            // No key, no rewrite: the words go in as heard, which is what a failed rewrite
            // falls back to anyway. Not reported as a failure, because nothing is failing.
            let skipsRewrite = mode == .raw
                || (mode == .dictate && rule == "default" && !StyleRules.rewritesWithoutRule)
                || (mode == .dictate && client == nil)
            if !skipsRewrite, client == nil {
                // Only Scribe gets here, and only if the key went away mid-utterance.
                phase = .failed(missingKey(for: mode) ?? GroqClient.Failure.missingAPIKey.localizedDescription)
                return
            }
            if !skipsRewrite, let client {
                do {
                    let written = mode == .command
                        ? try await client.execute(instruction: transcript, context: context, vocabulary: terms)
                        : try await client.restyle(
                            transcript: transcript,
                            systemPrompt: prompt,
                            context: context,
                            vocabulary: terms
                        )
                    styled = written.text
                    styleModel = written.model
                    styleFailure = nil
                } catch {
                    guard mode != .command else {
                        // Not `styleFailure`: that banner says the rewrite is degrading, and
                        // here nothing was inserted at all.
                        phase = .failed(error.localizedDescription)
                        return
                    }
                    styleFailure = error.localizedDescription
                }
            }

            // A locked run ended by tapping fn on its own is the one moment macOS may be
            // opening its emoji panel over the field: it takes a lone tap of fn for its own
            // shortcut. The panel is given the time it needs to show itself, so that it can
            // be found and closed before the paste instead of swallowing it.
            let endedByLoneTap = latched && holdEnd?.hasPrefix("tap") == true && HoldKey.current == .fn
            if endedByLoneTap, GlobeKey.actsOnTap {
                let since = Date().timeIntervalSince(releasedAt)
                if since < 0.4 { try? await Task.sleep(for: .seconds(0.4 - since)) }
            }
            // Ended with the two keys that locked it, the run is over the instant the second
            // goes down, with both still held. The paste is a ⌘V, and ⌃⌘V is something else
            // in more than one app: so the keys are given the moment they need to come up.
            if holdEnd == "lock chord" {
                for _ in 0..<25 where TextInserter.modifiersAreDown { try? await Task.sleep(for: .milliseconds(20)) }
            }
            let panel = await EmojiPanel.clear(wasUpAtStart: panelWasUp)
            let inserted = panel.clear ? TextInserter.insert(styled) : TextInserter.Outcome(method: .skipped)
            let method = inserted.method
            let sinceRelease = Date().timeIntervalSince(releasedAt)
            // Not for Scribe: its answer is not a transcript of anything, so a later edit of it
            // says nothing about how a word was heard. Raw dictation still teaches, being the
            // closest thing there is to what the microphone actually heard.
            if mode != .command, panel.clear { CorrectionLearner.watch(inserted: styled) }
            lastInsertion = styled

            // Whether it arrived. Some of that is known at once (written through Accessibility
            // and read back, nothing had the keyboard, the panel would not go); the rest takes
            // a second look at the field, a moment from now.
            let place = DeliveryBlindSpots.place(bundleID: context?.bundleID, url: context?.url)
            var delivery = Delivery.judge(
                viaAccessibility: method == .accessibility, before: inserted.before, after: nil,
                returnPressed: false, panelStayed: !panel.clear)
            // Dictated into a panel that floats over the app in front (Spotlight, a launcher):
            // the paste went to the panel, and the field underneath staying as it was proves
            // nothing. Only when it was already so at key-down; a panel that turned up during
            // the dictation is the one that steals the paste, and is judged like any other.
            if intoOverlay, panel.clear { delivery = .unknown }
            let justWoken = TextInserter.wasJustWoken(NSWorkspace.shared.frontmostApplication?.processIdentifier)
            let looksAgain = !intoOverlay && !justWoken && delivery == .unknown
                && FieldProbe.changed(from: inserted.before, to: inserted.before) != nil
            let entry = History.Entry(
                id: Self.stamp(startedAt), at: startedAt, text: styled, audio: audioFile,
                seconds: Self.seconds(of: wav), app: context?.bundleID ?? "unknown",
                state: { if case .missed(let reason) = delivery { return .missed(reason.rawValue) } else { return .inserted } }(),
                place: place)
            History.note(entry)
            lastRun = RunReport(
                at: startedAt,
                appName: context?.appName ?? "unknown",
                bundleID: context?.bundleID ?? "unknown",
                url: context?.url,
                contextCharacters: context?.snippet?.count ?? 0,
                contextSource: (context?.source ?? .none).rawValue,
                focusedRole: context?.focusedRole,
                rule: mode == .command ? "scribe"
                    : mode == .raw ? "none, verbatim"
                    : skipsRewrite ? "\(rule), not rewritten" : rule,
                transcript: transcript,
                result: styled,
                insertion: method,
                transcriptionModel: heard.model,
                styleModel: styleModel,
                mode: mode,
                styleError: styleFailure,
                seconds: Date().timeIntervalSince(startedAt)
            )
            RunLog.append([
                "at": ISO8601DateFormatter().string(from: startedAt),
                "mode": "\(mode)",
                "app": context?.bundleID ?? "unknown",
                "pinned": language ?? "auto",
                "heard": firstReading.text,
                "heardBy": firstReading.model,
                "languages": FocusContext.languageNames(of: firstReading.text, above: 0.01),
                "stray": stray as Any,
                "retry": retry as Any,
                "transcript": transcript,
                "result": styled,
                "styleModel": styleModel as Any,
                "local": localStatus,
                "live": live as Any,
                "audioSeconds": Double(wav.count - 44) / 32_000,
                "audio": audioFile as Any,
                "seconds": Date().timeIntervalSince(startedAt),
                "insertion": method.rawValue,
                "caret": inserted.caret.description,
                "spaced": inserted.spaced,
                "holdEnd": holdEnd as Any,
                "latched": latched,
                // Whether the text arrived, and what that was judged on. "pending" is settled
                // by a "delivery" line a second later.
                "delivered": looksAgain ? "pending" : delivery.stored,
                "place": place,
                "focus": Self.describe(inserted.focus),
                // What the focus alone suggests. Logged, never acted on: see `Delivery.hunch`.
                "hunch": Delivery.hunch(focus: inserted.focus, caretKnown: inserted.caret != .unknown) as Any,
                "chars": inserted.before?.characters as Any,
                "panel": panel.was as Any,
                "overlay": intoOverlay,
                // After a locked run only: if macOS put a panel up that is not the one looked
                // for, these name whoever owns it and whoever had the keyboard.
                "windows": (latched ? EmojiPanel.ownersOnScreen : nil) as Any,
                "fullStop": fullStop,
                // Key up to text in the field: the whole wait, which "seconds" above is not.
                "sinceRelease": sinceRelease,
                "paddedTail": local.paddedTail,
                "segmentOpeners": local.segmentOpeners,
            ])
            DictationStats.record(
                at: startedAt, app: context?.bundleID ?? "unknown", transcript: transcript,
                audioSeconds: Double(wav.count - 44) / 32_000, waitSeconds: Date().timeIntervalSince(startedAt)
            )
            phase = .idle
            if latched {
                // Who had the keyboard just after a locked run, asked off the main thread: a
                // panel that has just opened may be slow to say, and a main thread kept
                // waiting is how the key tap got switched off before.
                let id = entry.id
                Task.detached(priority: .utility) {
                    RunLog.append(["event": "keyboard after lock", "id": id, "at": ISO8601DateFormatter().string(from: Date()),
                                   "owner": Self.keyboardOwnerName() as Any])
                }
            }
            if case .missed = delivery {
                offerRecovery(entry)
            } else if looksAgain {
                confirmDelivery(of: inserted, id: entry.id, place: place)
            }
        } catch {
            // The transcriber could not be reached, which only an engine on the network can
            // do. The recording is still here: kept, and offered for another go.
            let seconds = Self.seconds(of: wav)
            if mode != .agent, seconds >= 1 {
                let entry = History.Entry(
                    id: Self.stamp(startedAt), at: startedAt, audio: audioFile ?? AudioArchive.rescue(wav, at: startedAt),
                    seconds: seconds, app: context?.bundleID ?? "unknown",
                    state: .untranscribed(error.localizedDescription))
                History.record(entry, event: "dictation failed", why: error.localizedDescription)
                offerRecovery(entry)
            }
            phase = .failed(error.localizedDescription)
        }
    }

    /// The user's own words, put back where the transcriber got them wrong: first the swaps
    /// they taught by hand, to the letter, then the terms of the vocabulary. The only place
    /// either reaches an engine that takes no vocabulary, Apple's among them. Then the full
    /// stop a dictation ends with. One function, because a recording transcribed again from
    /// the history has to come out the way it would have the first time.
    private func polish(_ heard: String, terms: [String], mode: PushToTalk.Mode) -> (text: String, fullStop: String) {
        var transcript = Vocabulary.correcting(
            Replacements.applying(Replacements.pairs, to: heard),
            with: terms, isOrdinaryWord: { CorrectionLearner.isDictionaryWord($0) })
        // Who put the last full stop there, for the run log.
        var fullStop = transcript.last.map { ".?!…".contains($0) } == true ? "transcriber" : "none"
        if mode == .dictate, FullStop.isEnabled, fullStop == "none" {
            let closed = FullStop.closing(transcript)
            if closed != transcript {
                transcript = closed
                fullStop = "added"
            }
        }
        return (transcript, fullStop)
    }

    /// The user's listed words, taken from the second recogniser where the first misheard
    /// them (`TermRescue`). Said in the run log, so a wrong rescue can be traced.
    private func rescued(_ text: String, from run: LocalTranscriber) -> String {
        guard let informed = run.informedText, !informed.isEmpty else { return text }
        let words = Vocabulary.listenFor(terms: Vocabulary.terms, fixes: Replacements.pairs)
        let result = TermRescue.merge(base: text, informed: informed, terms: words,
                                      isOrdinaryWord: { CorrectionLearner.isDictionaryWord($0) })
        if !result.rescued.isEmpty {
            localStatus += " · listened for: \(result.rescued.joined(separator: ", "))"
        }
        return result.text
    }

    /// The pieces the analyzer cut a dictation into, joined with the capitals it puts after a
    /// pause in mid-sentence taken off again.
    private func joined(_ pieces: [String], or text: String, terms: [String]) -> String {
        guard pieces.count > 1 else { return text }
        let joined = SegmentCapitals.joining(pieces, isCommonWord: { word, sentence in
            CommonWord.isCommon(word, in: sentence, language: self.language,
                                known: terms + Array(Replacements.pairs.values))
        }).trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? text : joined
    }

    // MARK: - Getting a dictation back

    private nonisolated static func keyboardOwnerName() -> String? {
        TextInserter.keyboardOwner().flatMap { NSRunningApplication(processIdentifier: $0) }
            .map { $0.bundleIdentifier ?? $0.localizedName ?? "pid \($0.processIdentifier)" }
    }

    private static func describe(_ focus: Delivery.Focus) -> String {
        switch focus {
        case .element(let role): return role ?? "element"
        case .none: return "nothing focused"
        case .unanswered: return "no answer"
        }
    }

    /// Looks at the field again after a paste, and settles whether the text arrived.
    ///
    /// Three times if it keeps finding the field untouched, over a little more than two
    /// seconds: some apps take a paste late, and web views report their own contents later
    /// still. A chip saying "this did not arrive" over text that then appears is a lie told
    /// in yellow, and one of those teaches the user to ignore all the true ones. Off the main
    /// thread, where a slow app cannot hold up a key.
    private func confirmDelivery(of inserted: TextInserter.Outcome, id: String, place: String) {
        Task { [weak self] in
            var verdict = Delivery.unknown
            var after: FieldProbe?
            for wait in [0.45, 0.75, 1.0] {
                try? await Task.sleep(for: .seconds(wait))
                after = await Task.detached { inserted.probeNow() }.value
                verdict = Delivery.judge(
                    viaAccessibility: false, before: inserted.before, after: after,
                    returnPressed: TextInserter.returnsPressed != inserted.returnsAtInsert, panelStayed: false)
                if !verdict.isWorthASecondLook { break }
            }
            guard let self else { return }
            // Seen to change: the place can be read just now, and its chips are to be believed.
            if verdict == .landed { DeliveryBlindSpots.recovered(at: place) }
            if case .missed = verdict, DeliveryBlindSpots.isBlind(place) { verdict = .unknown }
            History.settle(id, delivery: verdict, evidence: ["charsAfter": after?.characters as Any])
            if case .missed = verdict, let entry = History.entry(id) { self.offerRecovery(entry) }
        }
    }

    private func offerRecovery(_ entry: History.Entry) {
        recoverable.removeAll { $0.id == entry.id }
        recoverable.append(entry)
        RunLog.append(["event": "recovery offered", "at": Self.stamp(Date()), "id": entry.id,
                       "kind": entry.text == nil ? "retry" : "copy"])
    }

    /// The chip was clicked: everything waiting goes on the clipboard, oldest first, as one
    /// text. A piece that is still only a recording is transcribed first. Returns what was
    /// copied, or nil when there was nothing to be had, in which case the recordings stay in
    /// the history and the chip goes: a chip that cannot deliver must not stay up asking.
    func recoverAll() async -> String? {
        let waiting = recoverable
        guard !waiting.isEmpty else { return nil }
        var texts: [String] = []
        var taken: [String] = []
        for entry in waiting {
            guard let text = await text(of: entry) else { continue }
            texts.append(text)
            taken.append(entry.id)
            if let place = entry.place { DeliveryBlindSpots.recovered(at: place) }
        }
        recoverable.removeAll { item in waiting.contains { $0.id == item.id } }
        guard !texts.isEmpty else { return nil }
        let whole = texts.joined(separator: " ")
        TextInserter.copy(whole)
        History.settled(taken, what: "copied")
        lastInsertion = whole
        return whole
    }

    /// The cross on the chip. Closing it without taking the text, in a place where the text
    /// did arrive after all, is how that place stops being judged. See `DeliveryBlindSpots`.
    func dismissRecoverable() {
        for entry in recoverable {
            guard let place = entry.place, case .missed(let reason) = entry.state,
                  reason == Delivery.Reason.unchanged.rawValue else { continue }
            DeliveryBlindSpots.dismissed(at: place)
        }
        History.settled(recoverable.map(\.id), what: "dismissed")
        recoverable = []
    }

    /// One entry of the history on the clipboard, transcribed first if it never was.
    @discardableResult
    func copy(_ entry: History.Entry) async -> String? {
        guard let text = await text(of: entry) else { return nil }
        TextInserter.copy(text)
        History.settled([entry.id], what: "copied")
        recoverable.removeAll { $0.id == entry.id }
        lastInsertion = text
        return text
    }

    private func text(of entry: History.Entry) async -> String? {
        if let text = entry.text ?? History.entry(entry.id)?.text { return text }
        return await retranscribe(entry)
    }

    /// Another go at a recording from the archive, through the same steps as the first time.
    ///
    /// On this Mac first, whatever the engine: it needs no network, which is the usual reason
    /// a dictation heard elsewhere came to nothing. With its own analyzer, never the one a
    /// dictation in progress is using, and with no learning and no statistics: this is the
    /// same dictation, not a new one.
    func retranscribe(_ entry: History.Entry) async -> String? {
        guard phase != .recording, let name = entry.audio,
              let wav = try? Data(contentsOf: AudioArchive.url(for: name)), wav.count > 44 else { return nil }
        let terms = Vocabulary.terms
        var heard: String?
        if let locale = await LocalTranscriber.locale(for: language) {
            if localFormat == nil { localFormat = await LocalTranscriber.inputFormat(for: locale) }
            if let format = localFormat, let buffers = LocalTranscriber.buffers(wav: wav, in: format) {
                let again = LocalTranscriber()
                let words = Vocabulary.appleListensForWords ? Vocabulary.listenFor(terms: terms, fixes: Replacements.pairs) : []
                if (try? await again.start(locale: locale, format: format, listenFor: words)) != nil {
                    for buffer in buffers { again.append(buffer) }
                    if let text = await again.finish() { heard = rescued(joined(again.pieces, or: text, terms: terms), from: again) }
                }
            }
        }
        if heard == nil, TranscriptionEngine.current == .parakeet {
            heard = (try? await ParakeetTranscriber.shared.transcribe(wav: wav)) ?? nil
        }
        if heard == nil, mayUploadAudio, let client = try? GroqClient(apiKey: Keychain.groqAPIKey ?? "") {
            heard = try? await client.transcribe(wav: wav, language: pinnedLanguage, vocabulary: Vocabulary.promptHint).text
        }
        let text = heard.map { polish($0, terms: terms, mode: .dictate).text } ?? ""
        RunLog.append(["event": "transcribed again", "at": Self.stamp(Date()), "id": entry.id, "ok": !text.isEmpty])
        guard !text.isEmpty else { return nil }
        History.transcribed(entry.id, text: text)
        return text
    }

    /// Parakeet's reading of the clip, or nil to fall back to Groq, which has the same
    /// recording. Verbatim never gets here: it stays on Groq for the same reason as above.
    private func parakeet(_ wav: Data) async -> String? {
        let began = Date()
        do {
            let text = try await ParakeetTranscriber.shared.transcribe(wav: wav)
            localStatus = text == nil
                ? "parakeet heard nothing"
                : String(format: "parakeet in %.2fs", Date().timeIntervalSince(began))
            return text
        } catch {
            localStatus = "parakeet failed: \(error.localizedDescription)"
            return nil
        }
    }

    /// Hands the words to `life agente --passi`, which owns the model, the account and the
    /// narrow tool list, and reads its steps live. Detta only carries the voice and shows
    /// where the agent is: keeping the agent in LifeOS means the same sentence works from the
    /// terminal, and Detta never learns about Claude.
    private func startAgent(_ sentence: String, heardAt: Date, context: FocusContext?, shot: ScreenShot.Shot?) {
        agent = .working(app: nil, label: "Working…")
        agentPoint = nil
        let process = Process()
        process.executableURL = LifeAgent.executable
        process.arguments = ["agente", "--passi", sentence]
        // Detta's Groq key lets simple commands skip Claude (about 2 s instead of 7); LifeOS
        // keeps no copy of its own, so it travels with the process, never on disk.
        var environment = ProcessInfo.processInfo.environment
        if let key = Keychain.groqAPIKey, !key.isEmpty { environment["GROQ_API_KEY"] = key }
        // What "this" refers to: the front app, its page and its text, and the screenshot.
        let seen: [String: String] = [
            "app": context?.appName ?? "", "url": context?.url ?? "", "testo": context?.material ?? "",
        ]
        if let data = try? JSONSerialization.data(withJSONObject: seen) {
            environment["DETTA_CONTESTO"] = String(decoding: data, as: UTF8.self)
        }
        if let shot {
            environment["DETTA_SCHERMO"] = shot.url.path
            environment["DETTA_SCHERMO_PX"] = "\(shot.width) \(shot.height)"
        }
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        // Lines can arrive split across reads; only whole ones are parsed.
        var pending = ""
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            pending += String(decoding: handle.availableData, as: UTF8.self)
            while let newline = pending.firstIndex(of: "\n") {
                let line = String(pending[..<newline])
                pending.removeSubrange(...newline)
                let fields = line.components(separatedBy: "\t")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        switch fields.first {
                        case "PASSO" where fields.count == 3:
                            self?.agent = .working(app: fields[1].isEmpty ? nil : fields[1], label: fields[2])
                        case "FATTO" where fields.count >= 2:
                            self?.finishAgent(.done(fields[1...].joined(separator: " ")), sentence, heardAt)
                        case "RISPOSTA" where fields.count >= 2:
                            let answer = fields[1...].joined(separator: " ")
                            self?.speak(answer)
                            self?.finishAgent(.done(answer), sentence, heardAt)
                        case "PUNTA" where fields.count == 3:
                            if let shot, let fx = Double(fields[1]), let fy = Double(fields[2]) {
                                self?.agentPoint = ScreenShot.screenPoint(fx, fy, in: shot.frame)
                            }
                        default:
                            break
                        }
                    }
                }
            }
        }
        process.terminationHandler = { [weak self] finished in
            out.fileHandleForReading.readabilityHandler = nil
            guard finished.terminationStatus != 0 else { return }
            let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "⚠️  Agente: ", with: "")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.finishAgent(.failed(message.isEmpty ? "Agent failed" : message), sentence, heardAt)
                }
            }
        }
        do {
            try process.run()
        } catch {
            finishAgent(.failed(error.localizedDescription), sentence, heardAt)
        }
    }

    private func finishAgent(_ end: AgentState, _ sentence: String, _ heardAt: Date) {
        agent = end
        let result: String
        switch end {
        case .done(let text), .failed(let text): result = text
        case .working: result = ""
        }
        RunLog.append([
            "at": ISO8601DateFormatter().string(from: heardAt),
            "mode": "agent",
            "transcript": sentence,
            "result": result,
            "ok": end != .failed(result),
            "seconds": Date().timeIntervalSince(heardAt),
        ])
        // Long enough to read a line, or to hear it and find the spot pointed at; then the
        // badge and the cursor go away.
        let linger: TimeInterval = agentPoint != nil || speech.isSpeaking ? 10 : 5
        DispatchQueue.main.asyncAfter(deadline: .now() + linger) { [weak self] in
            MainActor.assumeIsolated {
                if self?.agent == end {
                    self?.agent = nil
                    self?.agentPoint = nil
                }
            }
        }
    }

    /// Answers are spoken, as HeyClicky does: an opinion does not fit a three-line badge.
    /// The best Italian voice installed wins; a Premium one, if downloaded in System Settings ›
    /// Accessibility › Spoken Content, is picked up without any change here.
    private func speak(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("it") }
            .max { $0.quality.rawValue < $1.quality.rawValue }
        speech.speak(utterance)
    }

    struct RunReport {
        var at: Date
        var appName: String
        var bundleID: String
        var url: String?
        var contextCharacters: Int
        var contextSource: String
        var focusedRole: String?
        var rule: String
        var transcript: String
        var result: String
        var insertion: TextInserter.Method
        /// Which model actually answered. With a fallback chain these are not always the first
        /// choice, and quality differs between them, so the run has to say which one ran.
        var transcriptionModel: String
        var styleModel: String?
        /// Which of the three chords ran this.
        var mode: PushToTalk.Mode = .dictate
        var styleError: String?
        var seconds: TimeInterval
    }

    func clearError() {
        if case .failed = phase { phase = .idle }
    }
}
