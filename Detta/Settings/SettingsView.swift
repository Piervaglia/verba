import AVFoundation
import AppKit
import ApplicationServices
import SwiftUI

struct SettingsPaneView: View {
    let pane: SettingsPane
    @ObservedObject var dictation: DictationController

    @ViewBuilder
    var body: some View {
        switch pane {
        case .general: GeneralSettings(dictation: dictation, part: .general)
        case .look: GeneralSettings(dictation: dictation, part: .look)
        case .ai: GeneralSettings(dictation: dictation, part: .ai)
        case .advanced: GeneralSettings(dictation: dictation, part: .advanced)
        case .prompts: PromptSettings(dictation: dictation)
        case .vocabulary: VocabularySettings()
        case .history: HistorySettings(dictation: dictation)
        case .activity: ActivitySettings(dictation: dictation)
        case .stats: StatsSettings()
        }
    }
}

/// TextEditor is the one control on macOS with no bordered style of its own, so its chrome is
/// drawn here once rather than open-coded in every pane that needs a multi-line field.
private struct PromptBox: View {
    @Binding var text: String

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
    }
}

// MARK: - Microphone test

/// A live meter in Settings, so "is this microphone actually recording" is a question the app
/// can answer instead of the user finding out from a dictation that comes back empty.
///
/// Worth its own capture session: the dictation path only runs while a key is held, and the
/// two failures that matter here (a device that hands out silence, a device that refuses to
/// open) both look exactly like a working one until something reads the samples.
@MainActor
private final class MicTester: ObservableObject {
    @Published private(set) var history: [Float] = []
    @Published private(set) var isRunning = false
    @Published private(set) var note: String?
    @Published private(set) var isSilent = false

    private var capture: AudioCapture?
    private var peak: Float = 0
    private var startedAt = Date()

    /// Two seconds of level samples at the 20 Hz the capture emits.
    private static let width = 40
    /// Below this the input is silence, not quiet speech. The built-in mic with the lid shut
    /// reads exactly zero; a quiet room on a real mic still moves.
    private static let floor: Float = 0.02
    /// Nobody needs the meter open longer than this, and an open mic is an orange dot.
    private static let limit: TimeInterval = 60

    func toggle() { isRunning ? stop() : start() }

    func start() {
        let capture = AudioCapture()
        capture.levelHandler = { [weak self] level in
            guard let self else { return }
            self.peak = max(self.peak, level)
            self.history.append(level)
            if self.history.count > Self.width { self.history.removeFirst(self.history.count - Self.width) }
        }
        do {
            try capture.start()
        } catch {
            note = error.localizedDescription
            isSilent = true
            return
        }
        self.capture = capture
        peak = 0
        history = []
        startedAt = Date()
        isRunning = true
        isSilent = false
        note = "Say something. The bars should move."
    }

    func stop() {
        capture?.stop(minimumDuration: .infinity)
        capture = nil
        isRunning = false
        history = []
        note = nil
        isSilent = false
    }

    /// Driven by the pane's existing one-second poll rather than a timer of its own.
    func tick() {
        guard isRunning else { return }
        if Date().timeIntervalSince(startedAt) > Self.limit { stop(); return }
        guard Date().timeIntervalSince(startedAt) > 2 else { return }
        isSilent = peak < Self.floor
        if !isSilent {
            note = "Hearing you."
            return
        }
        note = AudioDevice.selected?.isBuiltIn == true && AudioDevice.isLidClosed
            ? "Nothing at all. The lid is closed, so macOS has switched the built-in mic off: pick another one."
            : "Nothing at all. This microphone is open but sending silence."
    }
}

/// The last two seconds of input level, oldest on the left. History rather than one animated
/// bar, because a waveform that scrolls is the thing that reads as "it is listening".
private struct MicMeter: View {
    let history: [Float]
    let isRunning: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<40, id: \.self) { index in
                Capsule()
                    .fill(color(at: index))
                    .frame(width: 3, height: height(at: index))
            }
        }
        .frame(height: 26, alignment: .center)
    }

    private func level(at index: Int) -> Float {
        // Right-aligned: the newest sample is always the rightmost bar.
        let offset = index - (40 - history.count)
        return offset >= 0 ? history[offset] : 0
    }

    private func height(at index: Int) -> CGFloat {
        CGFloat(3 + min(1, level(at: index) * 1.6) * 23)
    }

    private func color(at index: Int) -> Color {
        guard isRunning else { return Color(nsColor: .quaternaryLabelColor) }
        return level(at: index) > 0 ? Color.accentColor : Color(nsColor: .tertiaryLabelColor)
    }
}

// MARK: - General

/// Two panes out of one set of settings, split by who opens them.
///
/// It used to be a single page that began with two fields for API keys. Whoever dictates on
/// this Mac with no account never fills those in, and had to scroll past them, the engine
/// and a page of measurements to reach the one thing they came for: which key does what.
/// So `everyday` is what gets touched (the keys, the ball, the microphone, sounds) and
/// `advanced` is what gets set once, if ever (engines, accounts, the chords for the modes
/// that need an account). Nothing was removed; it moved.
private struct GeneralSettings: View {
    enum Part { case general, look, ai, advanced }

    @ObservedObject var dictation: DictationController
    var part: Part = .general

    @State private var apiKey = Keychain.groqAPIKey ?? ""
    @State private var elevenLabsKey = Keychain.elevenLabsAPIKey ?? ""
    @State private var soundEnabled = Feedback.isEnabled
    @State private var rewritesWithoutRule = StyleRules.rewritesWithoutRule
    @State private var endsWithFullStop = FullStop.isEnabled
    @State private var keepsVoiceHere = VoicePrivacy.keepsRecordingsOnThisMac
    @State private var showsLiveWords = TranscriptionEngine.showsWordsWhileSpeaking
    @State private var controlAtRest = FloatingControl.showsAtRest
    @State private var edgeGlow = EdgeGlow.isEnabled
    @State private var glowLook = EdgeGlowArt.Look.load()
    @State private var accent = Accent.current
    @State private var controlGuides = FloatingControl.showsGuides
    @State private var controlEverywhere = FloatingControl.magnetsEverywhere
    @State private var controlFling = FloatingControl.flingSeconds
    @State private var agentCursor = AgentCursor.isEnabled
    @State private var startSound = Feedback.startSound
    @State private var stopSound = Feedback.stopSound
    @State private var learnedSound = Feedback.learnedSound
    @State private var engine = TranscriptionEngine.current
    @State private var volume = Feedback.volume
    @State private var microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var accessibilityGranted = AXIsProcessTrusted()
    @State private var inputDevice = AudioDevice.selectedUID
    @State private var inputs = AudioDevice.inputs
    /// Asked of the system when the pane appears, never here. SwiftUI builds this view again
    /// on every change the controller publishes, the input level twenty times a second among
    /// them, and each build runs these initial values: with the login item read here, that was
    /// a blocking round trip to the system per build. It kept the main thread so busy during a
    /// recording that the key coming up never reached the event tap, and the badge stayed on
    /// "Listening".
    @State private var opensAtLogin = false
    @State private var holdKey = HoldKey.current
    /// Whether macOS does something of its own on a lone tap of fn. Read when the pane appears
    /// and when the app comes forward again, which is when the user returns from changing it.
    @State private var globeActs = false
    @State private var loginItemError: String?
    /// What the last export or import did, said under its buttons.
    @State private var portableNote: String?
    @StateObject private var tester = MicTester()

    /// Both permissions are granted outside the app and nothing notifies us, so poll while
    /// this pane is on screen. Stops with the window.
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            switch part {
            case .general: generalSections
            case .look: lookSections
            case .ai: aiSections
            case .advanced: advancedSections
            }
        }
        .formStyle(.grouped)
        .onReceive(poll) { _ in
            tester.tick()
            microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            accessibilityGranted = AXIsProcessTrusted()
            // Headphones connect and disconnect while this pane is open; ride the permission
            // poll rather than add a second listener for it.
            let current = AudioDevice.inputs
            if current != inputs { inputs = current }
        }
        .onAppear {
            opensAtLogin = LoginItem.isEnabled
            globeActs = GlobeKey.actsOnTap
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            globeActs = GlobeKey.actsOnTap
        }
        // Three ways the meter must let go of the microphone: leaving the pane, closing the
        // window (which does not unload the view), and a dictation starting behind it.
        .onDisappear { tester.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            tester.stop()
        }
        .onChange(of: dictation.phase) { _, phase in
            if phase == .recording { tester.stop() }
        }
    }


    // MARK: General

    @ViewBuilder
    private var generalSections: some View {
        // While a permission is missing nothing else on this page matters, so it leads.
        if !(microphoneGranted && accessibilityGranted) {
            Section {
                PermissionRow(title: "Microphone", granted: microphoneGranted, pane: "Privacy_Microphone")
                PermissionRow(title: "Accessibility", granted: accessibilityGranted, pane: "Privacy_Accessibility")
            } header: {
                Text("Verba Needs Two Permissions")
            } footer: {
                Footnote("The microphone to hear you while you hold the key, Accessibility to type the words where your cursor is.")
            }
        }

        Section {
            Picker("Dictate with", selection: $holdKey) {
                ForEach(HoldKey.allCases) { key in
                    Text(key.title).tag(key)
                }
            }
            .onChange(of: holdKey) { _, new in HoldKey.current = new }
            if let lock = holdKey.lockGlyph {
                LabeledContent("Long dictation, hands free") { Text(lock).monospaced().foregroundStyle(.secondary) }
            }
            LabeledContent("Throw away what you are saying") { Text("esc").monospaced().foregroundStyle(.secondary) }
            if holdKey == .fn, globeActs {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.black.opacity(0.8))
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color(nsColor: .systemYellow)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("macOS also reacts to a tap of fn").fontWeight(.medium)
                        Text("Set “Press 🌐 key to” to “Do Nothing” so the emoji panel stops coming up.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Open Keyboard Settings") { GlobeKey.openKeyboardSettings() }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Key")
        } footer: {
            Footnote("Hold the key on its own, speak, let go: the text goes in where the cursor is.",
                     more: "For a long dictation, tap the key next to it while holding yours and let both go. Verba keeps listening with nothing held until you do the same again. Used together with other keys or a click, your key keeps doing what it always did.")
        }

        Section {
            Picker("I speak", selection: $dictation.language) {
                ForEach(SpokenLanguage.supported) { language in
                    Text(language.label).tag(language.code)
                }
                if hasGroqKey {
                    Divider()
                    Text("Detect automatically (online)").tag("")
                }
            }
            Toggle("End a dictation with a full stop", isOn: $endsWithFullStop)
                .onChange(of: endsWithFullStop) { _, new in FullStop.isEnabled = new }
        } header: {
            Text("Language")
        } footer: {
            Footnote("One language at a time keeps it accurate. Say “punto di domanda” or “question mark” for a question mark.",
                     more: "A pinned language bends speech in another language towards it: English came out half Spanish. Detecting automatically handles two languages in the same sentence, at the risk of a very short clip being taken for another language, and it always transcribes online with the Groq key.")
        }

        Section {
            Picker("Microphone", selection: $inputDevice) {
                Text(automaticLabel).tag("")
                Divider()
                ForEach(inputs) { device in
                    Text(deviceLabel(device)).tag(device.uid)
                }
            }
            .onChange(of: inputDevice) { _, new in
                AudioDevice.selectedUID = new
                // The meter is showing the old device otherwise, which is worse than nothing.
                if tester.isRunning { tester.stop() }
            }

            LabeledContent("Test") {
                HStack(spacing: 14) {
                    MicMeter(history: tester.history, isRunning: tester.isRunning)
                    Button(tester.isRunning ? "Stop" : "Listen") { tester.toggle() }
                }
            }
            if let note = tester.note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(tester.isSilent ? Color.orange : Color.secondary)
            }
        } header: {
            Text("Microphone")
        } footer: {
            Footnote("Automatic picks a wired mic over Bluetooth headphones.",
                     more: "Recording through Bluetooth headphones switches them into headset mode, which wrecks whatever is playing for as long as the mic is open and costs time to negotiate at both ends. Automatic avoids that by falling back to a wired mic when the system default is Bluetooth. A chosen device that is not connected falls back the same way.")
        }

        Section {
            Toggle("Open Verba at login", isOn: $opensAtLogin)
                .onChange(of: opensAtLogin) { _, new in
                    // Also fires when a refusal is put back below, by which time the two agree.
                    guard new != LoginItem.isEnabled else { return }
                    do {
                        try LoginItem.set(new)
                        loginItemError = nil
                    } catch {
                        loginItemError = error.localizedDescription
                        opensAtLogin = LoginItem.isEnabled
                    }
                }
            if let loginItemError {
                Text(loginItemError).font(.callout).foregroundStyle(Color.orange)
            }
        } header: {
            Text("Startup")
        } footer: {
            Footnote("Recommended: Verba has no window, so when it is not running the key simply does nothing.")
        }

        if microphoneGranted && accessibilityGranted {
            Section("Permissions") {
                PermissionRow(title: "Microphone", granted: microphoneGranted, pane: "Privacy_Microphone")
                PermissionRow(title: "Accessibility", granted: accessibilityGranted, pane: "Privacy_Accessibility")
            }
        }
    }

    // MARK: Look

    @ViewBuilder
    private var lookSections: some View {
        Section {
            AccentPicker(selection: $accent)
                .onChange(of: accent) { _, new in
                    Accent.current = new
                    EdgeGlow.current?.preview(seconds: 2.5)
                }
        } header: {
            Text("Colour")
        } footer: {
            Footnote("The voice in the ball and the light round the screen.")
        }

        if FloatingControl.isEnabled {
            Section {
                Toggle("Keep the ball on screen between dictations", isOn: $controlAtRest)
                    .onChange(of: controlAtRest) { _, new in FloatingControl.showsAtRest = new }
                Picker("Flicked away, it hides for", selection: $controlFling) {
                    Text("30 seconds").tag(TimeInterval(30))
                    Text("1 minute").tag(TimeInterval(60))
                    Text("5 minutes").tag(TimeInterval(300))
                    Text("10 minutes").tag(TimeInterval(600))
                    Text("1 hour").tag(TimeInterval(3600))
                }
                .onChange(of: controlFling) { _, new in FloatingControl.flingSeconds = new }
            } header: {
                Text("The Ball")
            } footer: {
                Footnote("Drag it anywhere. Flick it to hide it, right-click it for its menu.",
                         more: "Drag it anywhere and it stays where you let it go. Throw it instead, a quick flick in any direction, and it flies off and stays away for the time above, dictation included: the light round the screen shows Verba listening. Handy for a screenshot. Right-click it, or click with two fingers, to hide it for longer. While it is away the Verba icon in the menu bar counts the time down, and its menu brings the ball back early.")
            }
            .onReceive(NotificationCenter.default.publisher(for: FloatingControl.changed)) { _ in
                // The ball's own menu changes one of these behind this pane's back.
                controlAtRest = FloatingControl.showsAtRest
            }
        }

        Section {
            Toggle("Light up the edges of the screen", isOn: $edgeGlow)
                .onChange(of: edgeGlow) { _, new in EdgeGlow.isEnabled = new }
            if edgeGlow {
                GlowSlider(title: "Warmth", low: "Cooler", high: "Warmer", value: $glowLook.warmth, range: 0...1) {
                    Capsule()
                        .fill(LinearGradient(colors: EdgeGlowArt.ring(warmth: glowLook.warmth, accent: accent).map { Color(cgColor: $0) },
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: 44, height: 8)
                }
                GlowSlider(title: "Strength", low: "Faint", high: "Bright", value: $glowLook.strength, range: 0...1)
                GlowSlider(title: "Size", low: "Small", high: "Large", value: $glowLook.size, range: 0...1)
                GlowSlider(title: "Texture", low: "Smooth", high: "Grainy", value: $glowLook.grain, range: 0...1)
                GlowSlider(title: "Reacts to your voice", low: "Steady", high: "Lively", value: $glowLook.liveliness, range: 0...1)
                GlowSlider(title: "Ignores background noise", low: "A little", high: "A lot", value: $glowLook.noiseGate, range: 0...1)
                GlowSlider(title: "Comes in", low: "Quickly", high: "Slowly", value: $glowLook.fadeIn, range: 0...1)
                HStack {
                    Button("Preview") { EdgeGlow.current?.preview(seconds: 4, fromStart: true) }
                    Spacer()
                    Button("Back to Standard") {
                        EdgeGlowArt.Look.reset()
                        glowLook = EdgeGlowArt.Look.load()
                    }
                    .disabled(glowLook == .standard)
                }
            }
            Toggle("Show the words while I speak", isOn: $showsLiveWords)
                .onChange(of: showsLiveWords) { _, new in TranscriptionEngine.showsWordsWhileSpeaking = new }
        } header: {
            Text("While You Dictate")
        } footer: {
            Footnote("A soft warm light round the screen for as long as Verba listens. Moving a slider shows it for a moment.",
                     more: "It follows your voice as you speak, rising with each word and settling between them. Steady noise, a fan or a washing machine, is left out; turn up \"Ignores background noise\" if it still moves with it. Each slider's middle is the standard. Preview shows it coming in. With Reduce Motion on in macOS it stays still.")
        }
        .onChange(of: glowLook) { _, new in
            new.save()
            EdgeGlow.current?.preview(seconds: 2.5)
        }

        Section {
            Toggle("Play a sound on start and stop", isOn: $soundEnabled)
                .onChange(of: soundEnabled) { _, new in Feedback.isEnabled = new }
            if soundEnabled {
                soundPicker("Start", selection: $startSound) { Feedback.startSound = $0 }
                soundPicker("Stop", selection: $stopSound) { Feedback.stopSound = $0 }
                soundPicker("Learned a word", selection: $learnedSound) { Feedback.learnedSound = $0 }
                LabeledContent("Volume") {
                    Slider(value: $volume, in: 0...1) { Text("Volume") }
                        .labelsHidden()
                        .frame(width: 180)
                        .onChange(of: volume) { _, new in
                            Feedback.volume = new
                            Feedback.play(startSound, force: true)
                        }
                }
            }
        } header: {
            Text("Sound")
        } footer: {
            Footnote("Any sound file dropped in ~/Library/Sounds shows up in these lists.")
        }
    }

    // MARK: AI

    @ViewBuilder
    private var aiSections: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.yellow.opacity(0.28)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(hasGroqKey ? "AI is on" : "Optional: Verba already works without this")
                        .font(.headline)
                    Text("With a Groq key, Verba tidies what you said in the tone of each app: friendly in a chat, proper in an email, exact in a terminal. Groq has a free plan; the key takes a minute to get.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            SecureField("Groq API Key", text: $apiKey, prompt: Text("gsk_…"))
                .onChange(of: apiKey) { _, new in
                    Keychain.groqAPIKey = new.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            LabeledContent("No key yet?") {
                Link("Get a free key at console.groq.com", destination: URL(string: "https://console.groq.com/keys")!)
            }
        } header: {
            Text("Rewrite with AI")
        } footer: {
            Footnote("The key stays in this Mac's keychain. With it, the text of each dictation is sent to Groq to be rewritten.",
                     more: "Needed for the rewrite pass and for Scribe, and for transcription unless this Mac is doing it. Without a key, Apple and Parakeet still dictate: the words are inserted as heard, with no rewrite. How each app is rewritten is in Styles.")
        }

        Section {
            Toggle("Rewrite in apps without their own style", isOn: $rewritesWithoutRule)
                .onChange(of: rewritesWithoutRule) { _, new in StyleRules.rewritesWithoutRule = new }
                .disabled(!hasGroqKey)
            Toggle("Never send my voice anywhere", isOn: $keepsVoiceHere)
                .onChange(of: keepsVoiceHere) { _, new in VoicePrivacy.keepsRecordingsOnThisMac = new }
        } header: {
            Text("Privacy")
        } footer: {
            Footnote("With “Never send my voice” on, recordings stay on this Mac even with a key; only text goes to the AI.",
                     more: "While this Mac transcribes (Apple or Parakeet), the recording stays on it even with a Groq key stored. Without this, Groq still gets the audio in three cases: when this Mac hears nothing, when a sentence looks like another language and is tried again, and in Verbatim. It does not stop the rewrite, which sends text, and it does not apply when Transcribe itself is set to Groq or ElevenLabs.\n\nWith the rewrite off, apps that have no style of their own get the text as it was heard, one round trip instead of two: the fastest dictation there is. Apps with a style (Mail, Slack, the terminal) are always rewritten.")
        }

        Section {
            Picker("Turn speech into text with", selection: $engine) {
                ForEach(TranscriptionEngine.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .onChange(of: engine) { _, new in
                TranscriptionEngine.current = new
                // Loaded now, not on the next dictation: the first load is a download.
                Task {
                    if new == .parakeet {
                        try? await ParakeetTranscriber.shared.prepare()
                    } else {
                        await ParakeetTranscriber.shared.unload()
                    }
                }
            }
            if engine == .elevenLabs || !elevenLabsKey.isEmpty {
                SecureField("ElevenLabs API Key", text: $elevenLabsKey, prompt: Text("sk_…"))
                    .onChange(of: elevenLabsKey) { _, new in
                        Keychain.elevenLabsAPIKey = new.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
            }
        } header: {
            Text("Transcription")
        } footer: {
            Footnote(engineSummary, more: engineDetail)
        }
    }

    private var hasGroqKey: Bool { !apiKey.trimmingCharacters(in: .whitespaces).isEmpty }

    private var engineSummary: String {
        switch engine {
        case .onDevice: return "Recommended. Your Mac does it, offline and free, while you speak."
        case .parakeet: return "Another model on this Mac, very fast. Downloads about 600 MB the first time."
        case .groq: return "Online with Whisper, after you let go of the key. Needs the Groq key."
        case .elevenLabs: return "Online and live while you speak, about $0.22 an hour. Needs an ElevenLabs key."
        }
    }

    private var engineDetail: String {
        switch engine {
        case .parakeet: return "Parakeet transcribes on this Mac once you let go of the key: 0.06s per dictation against 0.46s for Groq on 44 real ones, about as accurate. Numbers and codes it writes as words come back as digits (D28, P1, 2025). Your vocabulary is not used, it made Parakeet worse. Verbatim stays on Groq, and if Parakeet fails Groq transcribes instead."
        case .elevenLabs: return "ElevenLabs Scribe transcribes while you speak, so letting go of the key waits only for the last tenth of a second: 0.16-0.25s on real dictations, against 0.38s for Groq, with better punctuation. Your vocabulary goes with it. A Speech to Text only key is enough. If it fails, Groq transcribes instead."
        case .onDevice: return "This Mac transcribes while you speak, so letting go of the key costs only the tail: measured 0.13s against 0.28s for Groq's fastest Whisper on the same clip, and 0.39s against 1.40s on a long one. It works offline and uses no quota. Your dictionary is passed to it as words to listen for. With a key, Groq still does the rewrite. If the language is set to detect automatically, or its model is missing, Groq transcribes instead."
        case .groq: return "Every dictation is uploaded and transcribed after you let go of the key, which is the slower path. Pick this if you find the on-device transcription less accurate on your voice."
        }
    }

    // MARK: Advanced

    @ViewBuilder
    private var advancedSections: some View {
        Section {
            LabeledContent("Dictate") { Text("⌃Space").monospaced() }
            LabeledContent("Verbatim, no rewrite") { Text("⌃⌘Space").monospaced() }
            LabeledContent("Scribe, answers for you") { Text("⌃⌥Space").monospaced() }
            // The agent is LifeOS's, and its rows only mean something where LifeOS is.
            if LifeAgent.isInstalled {
                LabeledContent("Agent") { Text("⌃⌥⌘Space").monospaced() }
            }
            LabeledContent("Hands free") { Text("add ⇧ to any").monospaced() }
            if LifeAgent.isInstalled {
                Toggle("Show the agent's cursor", isOn: $agentCursor)
                    .onChange(of: agentCursor) { _, new in AgentCursor.isEnabled = new }
            }
        } header: {
            Text("More Shortcuts")
        } footer: {
            Footnote("Verbatim and Scribe need the Groq key. If ⌃Space does nothing, macOS is using it to switch input sources.",
                     more: "Verbatim skips the rewrite and types what Whisper heard. With a Groq key it always transcribes on Groq, whatever the engine is set to: with no rewrite behind it there is nothing to tidy a rougher transcript, so that round trip buys accuracy rather than speed. It is the right one for a shell command, a search field, or anywhere the exact words matter more than the punctuation.\n\nHands Free latches: press once to start, once more to stop, so a long dictation needs no held key. macOS may claim ⌃Space for switching input sources; turn that off in Keyboard › Shortcuts › Input Sources if nothing happens.\n\nScribe does not type what you say. It reads the screen, carries out what you asked (\"reply to this saying I am away until Monday\") and types the answer, in the language of what it is answering. Select text first and the answer replaces the selection. If it cannot reach the model nothing is typed at all, because the alternative would be your instruction landing in the email."
                     + (LifeAgent.isInstalled ? "\n\nAgent types nothing either: it hands what you said to `life agente`, which acts on the Mac with Spotify, open and AppleScript. It never sends, buys or deletes." : ""))
        }

        Section {
            LabeledContent("Take your Verba to another Mac") {
                Button("Export…") {
                    if let note = PortableActions.exportWithPanel() { portableNote = note }
                }
            }
            LabeledContent("Bring it in from another Mac") {
                Button("Import…") {
                    guard let result = PortableActions.importWithPanel() else { return }
                    portableNote = result.relaunch ? "\(result.message) Verba starts again to use them." : result.message
                    // Long enough to read what came in before the window goes.
                    if result.relaunch {
                        let imported = result.message
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                            PortableActions.relaunch {
                                portableNote = "\(imported) Verba could not start itself again: quit it from the ball's menu and open it once more to use them."
                            }
                        }
                    }
                }
            }
            if let portableNote {
                Text(portableNote).font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text("Another Mac, or a Friend")
        } footer: {
            Footnote("One small file with your dictionary, learned fixes and settings. Never what you said, recordings or keys.",
                     more: "Copy it to the other Mac with the app and import it there. Importing adds to what that Mac already knows, it never takes away. Whether recordings are kept is decided on each Mac.")
        }

        Section {
            LabeledContent("Welcome guide") {
                Button("Show Again") { (NSApp.delegate as? AppDelegate)?.showOnboarding() }
            }
            LabeledContent("What happened on each dictation") {
                Button("Open Activity") { (NSApp.delegate as? AppDelegate)?.showSettings(pane: .activity) }
            }
            LabeledContent("Dictionary, styles and log") {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppSupport.directory]) }
            }
            LabeledContent("Version") {
                Text(Self.version).foregroundStyle(.secondary).monospacedDigit()
            }
        } header: {
            Text("Help")
        } footer: {
            Footnote("Everything Verba knows about you lives in that folder, on this Mac only.")
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// The built-in mic is worth naming as dead rather than leaving it to be chosen and
    /// silently record nothing: with the lid shut macOS turns it off but still lists it.
    private func deviceLabel(_ device: AudioDevice.Input) -> String {
        if device.isBuiltIn, AudioDevice.isLidClosed { return "\(device.name) (off, lid closed)" }
        return device.isBluetooth ? "\(device.name) (Bluetooth)" : device.name
    }

    /// Automatic is only interesting if it says which mic it lands on.
    private var automaticLabel: String {
        guard let resolved = AudioDevice.automatic(among: inputs) ?? AudioDevice.defaultInput,
              let device = inputs.first(where: { $0.id == resolved })
        else { return "Automatic" }
        return "Automatic (\(device.name))"
    }

    private func soundPicker(_ title: String, selection: Binding<String>, onPick: @escaping (String) -> Void) -> some View {
        Picker(title, selection: selection) {
            ForEach(Feedback.available, id: \.self) { Text($0).tag($0) }
        }
        .onChange(of: selection.wrappedValue) { _, new in
            onPick(new)
            Feedback.play(new, force: true)
        }
    }

}

/// One setting of the light, as a slider between two words that say what each end does.
/// Words rather than numbers: nobody knows what softness 0.6 is, everyone knows soft.
private struct GlowSlider<Accessory: View>: View {
    let title: String
    let low: String
    let high: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    @ViewBuilder var accessory: Accessory

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Text(low).font(.caption).foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
                Slider(value: $value, in: range).frame(width: 170)
                Text(high).font(.caption).foregroundStyle(.secondary).frame(width: 46, alignment: .leading)
            }
        } label: {
            HStack(spacing: 8) {
                Text(title)
                accessory
            }
        }
    }
}

extension GlowSlider where Accessory == EmptyView {
    init(title: String, low: String, high: String, value: Binding<Double>, range: ClosedRange<Double>) {
        self.init(title: title, low: low, high: high, value: value, range: range) { EmptyView() }
    }
}

/// A section's footer: one plain sentence, and the full story one click away. The long
/// explanations were all true and all open at once, which turned every page into a wall of
/// grey text; now they wait behind "More" for whoever wants them.
private struct Footnote: View {
    let short: String
    var more: String?
    @State private var isOpen = false

    init(_ short: String, more: String? = nil) {
        self.short = short
        self.more = more
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(short)
                if more != nil {
                    Button(isOpen ? "Less" : "More") {
                        withAnimation(.smooth(duration: 0.2)) { isOpen.toggle() }
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                }
            }
            if isOpen, let more {
                Text(more)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let granted: Bool
    let pane: String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(granted ? Color.green : Color.orange)
                    .imageScale(.large)
                Text(granted ? "Granted" : "Not granted")
                    .foregroundStyle(.secondary)
                if !granted {
                    Button("Open Settings…") {
                        // Asking again is what puts Detta in the list. After its entry has been
                        // reset, or removed with −, the pane would otherwise open without it and
                        // there would be nothing to switch on until the next launch.
                        if pane == "Privacy_Accessibility" {
                            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                            _ = AXIsProcessTrustedWithOptions(options)
                        }
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                    }
                }
            }
        }
    }
}

// MARK: - Activity

private struct ActivitySettings: View {
    @ObservedObject var dictation: DictationController

    /// Orange when a fallback ran, because the models are not interchangeable: qwen3.8-27b is
    /// the fastest of them but misses terms the other two get right.
    private func isFirstChoice(_ run: DictationController.RunReport) -> Bool {
        // "on this Mac" is the intended path, not a fallback, so it must not read as a warning.
        // Verbatim is pinned to Groq, so the on-device engine is not the expected answer there.
        let expected: String? = TranscriptionEngine.current == .elevenLabs ? LiveScribe.modelName
            : run.mode == .raw ? GroqClient.transcriptionModels.first
            : TranscriptionEngine.current == .onDevice ? "on this Mac"
            : TranscriptionEngine.current == .parakeet ? ParakeetTranscriber.modelName
            : GroqClient.transcriptionModels.first
        guard run.transcriptionModel == expected else { return false }
        guard let style = run.styleModel else { return true } // no style pass ran at all
        return style == (run.mode == .command ? GroqClient.commandModels.first : GroqClient.styleModels.first)
    }

    private func runTitle(_ run: DictationController.RunReport) -> String {
        switch run.mode {
        case .dictate: return "Last dictation"
        case .raw: return "Last verbatim dictation"
        case .command: return "Last Scribe run"
        case .agent: return "Last agent run"
        }
    }

    private func stylePass(_ run: DictationController.RunReport) -> String {
        if let error = run.styleError { return error }
        return run.mode == .raw ? "skipped, verbatim" : "applied"
    }

    private func modelSummary(_ run: DictationController.RunReport) -> String {
        guard let style = run.styleModel else { return run.transcriptionModel }
        return "\(run.transcriptionModel)\n\(style)"
    }

    private func contextSummary(_ run: DictationController.RunReport) -> String {
        guard run.contextCharacters > 0 else { return "nothing (\(run.contextSource))" }
        return "\(run.contextCharacters) characters · \(run.contextSource)"
    }

    var body: some View {
        if dictation.lastRun == nil && dictation.quota.isEmpty && dictation.lastLearning == nil {
            ContentUnavailableView(
                "No dictation yet",
                systemImage: "waveform",
                description: Text("Hold ⌃Space somewhere and the details land here.")
            )
        } else {
            Form {
                if let run = dictation.lastRun {
                    Section {
                        LabeledContent("App") { Text("\(run.appName)  ·  \(run.bundleID)").textSelection(.enabled) }
                        if let url = run.url {
                            LabeledContent("Page") { Text(url).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                        }
                        LabeledContent("Context read") {
                            Text(contextSummary(run))
                                .foregroundStyle(run.contextCharacters > 0 ? Color.primary : Color.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Focused element") {
                            Text(run.focusedRole ?? "none, the app exposes no focus")
                                .foregroundStyle(run.focusedRole == nil ? Color.orange : Color.primary)
                        }
                        LabeledContent(run.mode == .command ? "Instruction" : "Style rule") {
                            Text(run.mode == .command ? run.transcript : run.rule)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                        LabeledContent(run.mode == .command ? "Wrote the answer" : "Style pass") {
                            Text(stylePass(run))
                                .foregroundStyle(run.styleError == nil ? Color.primary : Color.orange)
                                .multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Models") {
                            Text(modelSummary(run))
                                .foregroundStyle(isFirstChoice(run) ? Color.primary : Color.orange)
                                .multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Inserted via") { Text(run.insertion.rawValue) }
                        LabeledContent("Round trip") { Text(String(format: "%.1f s", run.seconds)) }
                    } header: {
                        Text(runTitle(run))
                    } footer: {
                        Text("A \"Focused element\" of none means the app never told macOS what has keyboard focus, so there is nothing to read and nothing to write into: only the clipboard path works there.")
                    }

                    Section("Heard") {
                        Text(run.transcript).textSelection(.enabled).font(.callout)
                    }
                    Section("Inserted") {
                        Text(run.result).textSelection(.enabled).font(.callout)
                    }
                }

                if let learning = dictation.lastLearning {
                    Section {
                        LabeledContent("Read") { Text(learning.trigger) }
                        if learning.outcomes.isEmpty {
                            Text(learning.observed == nil
                                 ? "Nothing to compare: the field was gone by the time it looked."
                                 : "You left the text alone, so there was nothing to learn from.")
                                .foregroundStyle(.secondary)
                                .font(.callout)
                        } else {
                            ForEach(learning.outcomes) { outcome in
                                LabeledContent {
                                    Text(outcome.verdict)
                                        .foregroundStyle(outcome.learned ? Color.green : Color.secondary)
                                        .multilineTextAlignment(.trailing)
                                } label: {
                                    Text("\(outcome.heard)  →  \(outcome.corrected)")
                                        .font(.callout)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    } header: {
                        Text("Learning")
                    } footer: {
                        Text("Every word you swapped after the last dictation, and whether it went into the vocabulary. Runs about 20 seconds after you stop, or the moment you press Return.")
                    }
                }

                if !dictation.quota.isEmpty {
                    Section {
                        ForEach(dictation.quota.keys.sorted(), id: \.self) { model in
                            if let limit = dictation.quota[model] {
                                QuotaRow(limit: limit)
                            }
                        }
                    } header: {
                        Text("Groq quota")
                    } footer: {
                        Text("Reported by Groq on the last call to each model, not a live poll.")
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

private struct QuotaRow: View {
    let limit: GroqClient.RateLimit

    var body: some View {
        LabeledContent(limit.model) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(line(limit.requestsRemaining, limit.requestsLimit, limit.requestsReset, unit: "requests"))
                Text(line(limit.tokensRemaining, limit.tokensLimit, limit.tokensReset, unit: "tokens"))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
        }
    }

    private func line(_ remaining: String?, _ total: String?, _ reset: String?, unit: String) -> String {
        guard let remaining else { return "\(unit): unknown" }
        var text = total.map { "\(remaining) / \($0) \(unit) left" } ?? "\(remaining) \(unit) left"
        if let reset { text += " · resets in \(reset)" }
        return text
    }
}

// MARK: - Vocabulary

private struct VocabularySettings: View {
    /// Filled in when the pane appears, never here: these initial values run again on every
    /// change the controller publishes, twenty times a second during a recording, and reading
    /// three files and parsing the run log that often is how the badge once froze on
    /// "Listening". See `opensAtLogin` in the General pane.
    @State private var terms: [String] = []
    @State private var text = ""
    @State private var isLoaded = false
    @State private var learns = CorrectionLearner.isEnabled
    @State private var pairs: [String: String] = [:]
    @State private var history: [RunLog.Correction] = []
    @State private var newWord = ""
    @State private var editsAsText = false
    @State private var filter = ""
    @State private var showsCorrections = false

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM, HH:mm"
        return formatter
    }()

    /// One row per word: the words of the list, and the words learned fixes write that are
    /// not on it. Each with the ways it was misheard, so "Blaze" shows once with "blase,
    /// blades, blays" beside it instead of five lines of pairs.
    private var words: [(word: String, heard: [String], onList: Bool)] {
        var heardFor: [String: [String]] = [:]
        for (heard, written) in pairs { heardFor[written, default: []].append(heard) }
        var rows: [(String, [String], Bool)] = []
        var seen = Set<String>()
        for term in terms where seen.insert(term.lowercased()).inserted {
            rows.append((term, (heardFor[term] ?? []).sorted(), true))
        }
        for (written, heard) in heardFor where !seen.contains(written.lowercased()) {
            seen.insert(written.lowercased())
            rows.append((written, heard.sorted(), false))
        }
        let sorted = rows.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return sorted }
        return sorted.filter { row in
            row.0.localizedCaseInsensitiveContains(query) || row.1.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    TextField("New word", text: $newWord, prompt: Text("Add a name, a brand, a word…"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.vertical, 2)
                Toggle("Learn when I fix a word by hand", isOn: $learns)
                    .onChange(of: learns) { _, new in CorrectionLearner.isEnabled = new }
            } header: {
                Text("Teach Verba Your Words")
            } footer: {
                Footnote("Verba listens for these words and writes them your way. Fix a misheard name once after dictating and it is learned by itself.",
                         more: "When you fix a name Verba got wrong, the spelling you typed is added to the list and the fix itself is remembered: from the next dictation on, what was heard is replaced with what you wrote. Only near misses of the same word that look like a name count, so rewriting a sentence teaches it nothing. To undo one, change the word back, or remove it here.")
            }

            Section {
                if words.isEmpty, filter.isEmpty {
                    Text("No words yet. Add one above, or just dictate and fix what comes out wrong.")
                        .foregroundStyle(.secondary)
                } else if terms.count + pairs.count > 8 {
                    TextField("Search", text: $filter, prompt: Text("Search your words"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                ForEach(words, id: \.word) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.word).fontWeight(.medium)
                            if !row.heard.isEmpty {
                                Text("fixes “" + row.heard.joined(separator: "”, “") + "”")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        if !row.onList {
                            Text("fix only").font(.caption).foregroundStyle(.tertiary)
                        }
                        Button {
                            remove(row.word)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Forget \(row.word) and the fixes that write it")
                    }
                }
            } header: {
                HStack {
                    Text("Your Words")
                    Spacer()
                    Text("\(words.count)").foregroundStyle(.secondary).monospacedDigit()
                }
            } footer: {
                HStack {
                    Text(budgetLabel).foregroundStyle(overBudget ? Color.orange : Color.secondary)
                    Spacer()
                    Button(editsAsText ? "Done" : "Edit as Text") { editsAsText.toggle() }
                        .buttonStyle(.link)
                }
            }

            if editsAsText {
                Section {
                    PromptBox(text: $text)
                        .frame(minHeight: 220)
                        .onChange(of: text) { _, new in
                            // Not before the stored list is in the editor, or the empty editor
                            // would be saved over it.
                            guard isLoaded else { return }
                            Vocabulary.terms = new.components(separatedBy: .newlines)
                            terms = Vocabulary.terms
                        }
                } header: {
                    Text("The List as Text")
                } footer: {
                    HStack {
                        Text("One word or name per line.")
                        Spacer()
                        Button("Reveal File…") {
                            NSWorkspace.shared.activateFileViewerSelecting([Vocabulary.fileURL])
                        }
                    }
                }
            }

            Section {
                DisclosureGroup(isExpanded: $showsCorrections) {
                    if history.isEmpty {
                        Text("Nothing yet.").foregroundStyle(.secondary)
                    }
                    ForEach(history) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(item.heard)  →  \(item.corrected)")
                            Text([item.at.map(Self.clock.string(from:)), item.verdict].compactMap { $0 }.joined(separator: " · "))
                                .font(.callout)
                                .foregroundStyle(item.verdict == "learned" ? Color.green
                                                 : item.verdict.hasPrefix("name learned") ? Color.orange : Color.secondary)
                        }
                    }
                } label: {
                    Text("What you corrected lately")
                }
            } footer: {
                Footnote("Every word you changed by hand after dictating it, and what Verba made of it.",
                         more: "Learned, or the reason it was not. Verba does not notice its own mistakes. It notices yours being fixed: it reads the field again after you edit it and compares it with what it wrote.")
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The learner writes both files behind this pane's back.
            reload()
        }
    }

    private func reload() {
        isLoaded = false
        terms = Vocabulary.terms
        text = terms.joined(separator: "\n")
        pairs = Replacements.pairs
        history = RunLog.recentCorrections()
        // After this pass of the run loop, so the assignment above is not taken for an edit.
        DispatchQueue.main.async { isLoaded = true }
    }

    private func add() {
        let word = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        if !terms.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
            terms.insert(word, at: 0)
            Vocabulary.terms = terms
        }
        newWord = ""
        reload()
    }

    /// Forgets a word everywhere: off the list, and every learned fix that writes it.
    private func remove(_ word: String) {
        terms.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
        Vocabulary.terms = terms
        pairs = pairs.filter { $0.value.caseInsensitiveCompare(word) != .orderedSame }
        Replacements.pairs = pairs
        reload()
    }

    private var used: Int { Vocabulary.promptHint?.count ?? 0 }
    private var overBudget: Bool { used >= Vocabulary.maxPromptCharacters }
    private var budgetLabel: String {
        overBudget
            ? "The list is long: the words past the first \(Vocabulary.maxPromptCharacters) characters are only fixed afterwards, not listened for."
            : "\(terms.count) words listened for, \(pairs.count) fixes learned."
    }
}

// MARK: - Prompts

/// What the sidebar has selected. The fallback is a real row rather than "nothing selected":
/// a list whose most important entry is its own empty state reads as a bug.
private enum RuleSelection: Hashable {
    case fallback
    case app(String)
    case web(String)
}

private struct PromptSettings: View {
    @ObservedObject var dictation: DictationController

    @State private var selection: RuleSelection = .fallback

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 260)
            Divider()
            detail
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                RuleRow(icon: .symbol("text.alignleft"), title: "Default", subtitle: "Everything else")
                    .tag(RuleSelection.fallback)

                if !installedApps.isEmpty {
                    Section("Apps") {
                        ForEach(installedApps, id: \.self) { key in
                            RuleRow(
                                icon: AppDirectory.icon(for: key).map(RuleIcon.image) ?? .symbol("questionmark.app.dashed"),
                                title: AppDirectory.name(for: key),
                                subtitle: key
                            )
                            .tag(RuleSelection.app(key))
                        }
                    }
                }

                // The built-in rules cover apps this Mac may not have. Kept, because they cost
                // nothing and start working the day the app is installed, but out of the way:
                // a row showing a raw bundle identifier is the plist look worth avoiding.
                if !missingApps.isEmpty {
                    Section("Not on this Mac") {
                        ForEach(missingApps, id: \.self) { key in
                            RuleRow(icon: .symbol("questionmark.app.dashed"), title: key, subtitle: "Not installed")
                                .foregroundStyle(.secondary)
                                .tag(RuleSelection.app(key))
                        }
                    }
                }

                if !webKeys.isEmpty {
                    Section("Web Pages") {
                        ForEach(webKeys, id: \.self) { key in
                            RuleRow(icon: .symbol("globe"), title: key, subtitle: "Page URL contains")
                                .tag(RuleSelection.web(key))
                        }
                    }
                }
            }
            .listStyle(.inset)

            Divider()
            actionBar
        }
    }

    private var actionBar: some View {
        HStack(spacing: 4) {
            Menu {
                Button("Choose App…") { addApp() }
                Button("Add Web Page…") { addWebPage() }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 22)
            .help("Add a rule")

            Button { removeSelected() } label: { Image(systemName: "minus") }
                .buttonStyle(.borderless)
                .disabled(selection == .fallback)
                .help("Remove the selected rule")

            Spacer()

            Menu {
                Button("Reveal Configuration File…") {
                    NSWorkspace.shared.activateFileViewerSelecting([StyleRules.configurationURL])
                }
                Divider()
                Button("Restore Defaults") {
                    dictation.rules = .builtIn
                    selection = .fallback
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 22)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
    }

    // MARK: Detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            PromptBox(text: promptBinding)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var header: some View {
        switch selection {
        case .fallback:
            RuleHeader(icon: .symbol("text.alignleft"), title: "Default") {
                Text("Used when no rule matches the frontmost app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .app(let bundleID):
            RuleHeader(
                icon: AppDirectory.icon(for: bundleID).map(RuleIcon.image) ?? .symbol("questionmark.app.dashed"),
                title: AppDirectory.name(for: bundleID)
            ) {
                Text(bundleID)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        case .web(let fragment):
            RuleHeader(icon: .symbol("globe"), title: nil) {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("example.com", text: webKeyBinding(fragment))
                        .textFieldStyle(.roundedBorder)
                    Text("Matches when the page URL contains this text. The longest match wins.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Rule plumbing

    /// Sorted the way they read, by app name, not by the identifier behind it.
    private var appKeys: [String] {
        dictation.rules.byBundleID.keys.sorted {
            AppDirectory.name(for: $0).localizedStandardCompare(AppDirectory.name(for: $1)) == .orderedAscending
        }
    }

    private var installedApps: [String] { appKeys.filter(AppDirectory.isInstalled) }
    private var missingApps: [String] { appKeys.filter { !AppDirectory.isInstalled($0) } }

    private var webKeys: [String] { dictation.rules.byURLFragment.keys.sorted() }

    private var promptBinding: Binding<String> {
        switch selection {
        case .fallback: return $dictation.rules.fallback
        case .app(let key): return prompt(in: \.byBundleID, for: key)
        case .web(let key): return prompt(in: \.byURLFragment, for: key)
        }
    }

    private func prompt(in table: WritableKeyPath<StyleRules, [String: String]>, for key: String) -> Binding<String> {
        Binding(
            get: { dictation.rules[keyPath: table][key] ?? "" },
            set: { dictation.rules[keyPath: table][key] = $0 }
        )
    }

    private func webKeyBinding(_ key: String) -> Binding<String> {
        Binding(
            get: { key },
            set: { renamed in
                let trimmed = renamed.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, trimmed != key else { return }
                dictation.rules.byURLFragment[trimmed] = dictation.rules.byURLFragment.removeValue(forKey: key)
                selection = .web(trimmed)
            }
        )
    }

    private func addApp() {
        guard let bundleID = AppDirectory.chooseApplication() else { return }
        if dictation.rules.byBundleID[bundleID] == nil {
            dictation.rules.byBundleID[bundleID] = dictation.rules.fallback
        }
        selection = .app(bundleID)
    }

    private func addWebPage() {
        var key = "example.com"
        var suffix = 2
        while dictation.rules.byURLFragment[key] != nil {
            key = "example-\(suffix).com"
            suffix += 1
        }
        dictation.rules.byURLFragment[key] = dictation.rules.fallback
        selection = .web(key)
    }

    private func removeSelected() {
        switch selection {
        case .fallback: return
        case .app(let key): dictation.rules.byBundleID.removeValue(forKey: key)
        case .web(let key): dictation.rules.byURLFragment.removeValue(forKey: key)
        }
        selection = .fallback
    }
}

// MARK: - Rule rows

private enum RuleIcon {
    case image(NSImage)
    case symbol(String)
}

private struct RuleIconView: View {
    let icon: RuleIcon
    let size: CGFloat

    var body: some View {
        switch icon {
        case .image(let image):
            Image(nsImage: image)
                .resizable()
                .frame(width: size, height: size)
        case .symbol(let name):
            Image(systemName: name)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.secondary)
                .frame(width: size * 0.8, height: size * 0.8)
                .frame(width: size, height: size)
        }
    }
}

private struct RuleRow: View {
    let icon: RuleIcon
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 8) {
            RuleIconView(icon: icon, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct RuleHeader<Detail: View>: View {
    let icon: RuleIcon
    let title: String?
    @ViewBuilder var detail: Detail

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            RuleIconView(icon: icon, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                if let title {
                    Text(title).font(.title3).fontWeight(.semibold)
                }
                detail
            }
        }
    }
}


/// Seven round swatches in a row, the chosen one ringed. The same seven as on the website.
private struct AccentPicker: View {
    @Binding var selection: Accent

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Accent.allCases) { accent in
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { selection = accent }
                } label: {
                    Circle()
                        .fill(accent.color)
                        .frame(width: 22, height: 22)
                        .padding(3)
                        .overlay(Circle().strokeBorder(selection == accent ? accent.color : .clear, lineWidth: 2))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(accent.name)
                .accessibilityLabel(accent.name)
                .accessibilityAddTraits(selection == accent ? .isSelected : [])
            }
            Spacer()
            Text(selection.name).foregroundStyle(.secondary)
        }
    }
}
