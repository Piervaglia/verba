import AVFoundation
import AppKit
import ApplicationServices
import Speech
import SwiftUI

/// The first launch: a short walk from "what is this" to a first dictation that works.
///
/// Everything a new user must do outside the app (two permissions, one keyboard setting) is
/// asked here, one thing per page, each explained before macOS raises its own prompt. Without
/// it the app used to fire both system prompts in its first second and open Settings on top,
/// which is three windows nobody asked for and no word on what any of them is for.
///
/// It runs once. Someone who already used Detta before this existed never sees it: their run
/// log is the proof. It can be opened again from the menu bar icon (Welcome Guide).
enum Onboarding {
    private static let doneKey = "onboardingDone"

    private static let migratedKey = "onboardingMigrated"

    /// Asked once per launch, before anything is written to the log.
    static var isNeeded: Bool {
        let defaults = UserDefaults.standard
        // Once, on the first launch of a build that has the guide: someone who dictated
        // before it existed has a run log, and is not new. After that only the flag counts, so
        // a new user who quits halfway through still gets the guide next time.
        if !defaults.bool(forKey: migratedKey) {
            defaults.set(true, forKey: migratedKey)
            if FileManager.default.fileExists(atPath: RunLog.url.path) { markDone() }
        }
        return !defaults.bool(forKey: doneKey)
    }

    static func markDone() { UserDefaults.standard.set(true, forKey: doneKey) }
}

/// One page of the guide.
enum OnboardingStep: Int, CaseIterable {
    case welcome, microphone, accessibility, key, language, tryIt, personalise
}

@MainActor
final class OnboardingModel: ObservableObject {
    @Published var step: OnboardingStep = .welcome
    @Published var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var accessibility = AXIsProcessTrusted()
    @Published var holdKey = HoldKey.current
    @Published var globeActs = GlobeKey.actsOnTap
    @Published var languages: [SpokenLanguage] = SpokenLanguage.supported
    /// Codes of the languages this Mac can transcribe by itself. Filled in on the language page.
    @Published var onDevice: Set<String> = []
    @Published var languageState: LanguageState = .idle
    @Published var tried = ""

    enum LanguageState: Equatable { case idle, preparing, ready, unavailable, failed }

    let dictation: DictationController
    var onFinish: (() -> Void)?
    var openSettings: ((SettingsPane) -> Void)?
    private var poll: Timer?

    init(dictation: DictationController) {
        self.dictation = dictation
        poll = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        poll?.invalidate()
        poll = nil
    }

    func refresh() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic != microphone { microphone = mic }
        let trusted = AXIsProcessTrusted()
        if trusted != accessibility { accessibility = trusted }
        let globe = GlobeKey.actsOnTap
        if globe != globeActs { globeActs = globe }
    }

    var canGoOn: Bool {
        switch step {
        case .microphone: return microphone == .authorized
        case .accessibility: return accessibility
        // Only a language this Mac cannot do at all, with no key to fall back on, holds the
        // page. A download still going (or stuck offline) does not: it finishes later.
        case .language: return !(languageState == .unavailable && hasNoKeyFallback)
        default: return true
        }
    }

    /// Without an AI key the only way to transcribe is this Mac, so a language it cannot do
    /// would be a dead end.
    var hasNoKeyFallback: Bool { !(Keychain.groqAPIKey?.isEmpty == false) }

    func next() {
        guard let following = OnboardingStep(rawValue: step.rawValue + 1) else {
            finish()
            return
        }
        withAnimation(.smooth(duration: 0.35)) { step = following }
        if following == .language { loadLanguages() }
    }

    func back() {
        guard let previous = OnboardingStep(rawValue: step.rawValue - 1) else { return }
        withAnimation(.smooth(duration: 0.35)) { step = previous }
    }

    func finish() {
        Onboarding.markDone()
        stop()
        onFinish?()
    }

    // MARK: Permissions

    func askMicrophone() {
        if microphone == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { self.refresh() }
            }
        } else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        }
    }

    func askAccessibility() {
        // Asking is what puts Detta in the list; the pane opens on top of the system prompt.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    func pick(_ key: HoldKey) {
        holdKey = key
        HoldKey.current = key
    }

    // MARK: Language

    func loadLanguages() {
        Task {
            let supported = await SpeechTranscriber.supportedLocales
            let codes = Set(supported.compactMap { $0.language.languageCode?.identifier })
            onDevice = codes
            prepareLanguage(dictation.language)
        }
    }

    func prepareLanguage(_ code: String) {
        dictation.language = code
        guard onDevice.contains(code) else {
            languageState = .unavailable
            return
        }
        languageState = .preparing
        Task {
            guard let locale = await LocalTranscriber.locale(for: code) else {
                languageState = .unavailable
                return
            }
            await LocalTranscriber.prepare(for: locale)
            Task.detached { await LocalTranscriber.prepareInformed(for: locale) }
            // Picked another one meanwhile: that one is in charge of the state now.
            guard dictation.language == code else { return }
            languageState = await LocalTranscriber.isReady(for: locale) ? .ready : .failed
        }
    }
}

// MARK: - Window

@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private let model: OnboardingModel

    init(dictation: DictationController, openSettings: @escaping (SettingsPane) -> Void, onFinish: @escaping () -> Void) {
        model = OnboardingModel(dictation: dictation)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 560),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.title = "Welcome to Verba"
        super.init(window: window)
        window.delegate = self
        model.openSettings = openSettings
        model.onFinish = { [weak self] in
            self?.window?.close()
            onFinish()
        }
        window.contentView = NSHostingView(rootView: OnboardingView(model: model))
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Closing the window halfway is a choice too: the guide is not forced on anyone twice.
    func windowWillClose(_ notification: Notification) {
        Onboarding.markDone()
        model.stop()
        // Closed before the permissions were given: Settings takes over, so the app is not
        // left silently doing nothing.
        if model.dictation.needsSetup { model.openSettings?(.general) }
    }

    /// For `--snapshot-ui`: the guide's content on a given page, with no window of its own.
    static func page(_ step: OnboardingStep, dictation: DictationController) -> some View {
        let model = OnboardingModel(dictation: dictation)
        model.stop()
        model.step = step
        if step == .language { model.onDevice = Set(SpokenLanguage.supported.map(\.code)); model.languageState = .ready }
        return OnboardingView(model: model)
    }
}

// MARK: - Pages

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                page
                    .id(model.step)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                            removal: .move(edge: .leading).combined(with: .opacity)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            footer
        }
        .frame(width: 680, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var page: some View {
        switch model.step {
        case .welcome: WelcomePage()
        case .microphone: MicrophonePage(model: model)
        case .accessibility: AccessibilityPage(model: model)
        case .key: KeyPage(model: model)
        case .language: LanguagePage(model: model)
        case .tryIt: TryPage(model: model)
        case .personalise: PersonalisePage(model: model)
        }
    }

    private var footer: some View {
        HStack {
            if model.step != .welcome {
                Button("Back") { model.back() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 7) {
                ForEach(OnboardingStep.allCases, id: \.self) { step in
                    Capsule()
                        .fill(step == model.step ? Color.primary.opacity(0.75) : Color.primary.opacity(0.15))
                        .frame(width: step == model.step ? 18 : 6, height: 6)
                }
            }
            .animation(.smooth, value: model.step)
            Spacer()
            Button(primaryTitle) { model.next() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(!model.canGoOn)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(height: 76)
    }

    private var primaryTitle: String {
        switch model.step {
        case .welcome: return "Get Started"
        case .tryIt: return model.tried.isEmpty ? "Skip for Now" : "Continue"
        case .personalise: return "Start Dictating"
        default: return "Continue"
        }
    }
}

/// Icon, title and a few words: the shape every page shares.
private struct PageFrame<Content: View>: View {
    var symbol: String? = nil
    let title: String
    let text: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 24)
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 68, height: 68)
                    .background(Circle().fill(Color.yellow.opacity(0.28)))
            }
            Text(title)
                .font(.system(size: 26, weight: .semibold))
                .multilineTextAlignment(.center)
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 440)
                .fixedSize(horizontal: false, vertical: true)
            content
                .padding(.top, 6)
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 40)
    }
}

private extension PageFrame where Content == EmptyView {
    init(symbol: String? = nil, title: String, text: String) {
        self.init(symbol: symbol, title: title, text: text) { EmptyView() }
    }
}

/// The ball, talking: the same five bars as on screen, moving on their own.
private struct BallIllustration: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let heights = StatusGlyph.barHeights(.listening(level: Float(0.18 + 0.14 * sin(time * 1.7)), time: time))
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(Circle().fill(Color.yellow.opacity(0.85)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                HStack(spacing: 5) {
                    ForEach(0..<5, id: \.self) { index in
                        Capsule()
                            .fill(Color.black.opacity(0.82))
                            .frame(width: 6, height: max(6, heights[index] * 46))
                    }
                }
            }
            .frame(width: 104, height: 104)
        }
    }
}

private struct WelcomePage: View {
    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 20)
            BallIllustration()
            Text("Talk instead of typing")
                .font(.system(size: 30, weight: .semibold))
            VStack(alignment: .leading, spacing: 14) {
                Point(symbol: "keyboard", text: "Hold one key, say what you want to write, let go.")
                Point(symbol: "text.cursor", text: "The words appear where your cursor is, in any app.")
                Point(symbol: "lock", text: "It works on this Mac. No account, nothing to pay.")
                Point(symbol: "sparkles", text: "Fix a word once and Verba remembers it.")
            }
            .frame(maxWidth: 420)
            Text("Setting it up takes about a minute.")
                .font(.callout)
                .foregroundStyle(.tertiary)
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 40)
    }

    private struct Point: View {
        let symbol: String
        let text: String
        var body: some View {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 24)
                    .foregroundStyle(.secondary)
                Text(text).font(.system(size: 14))
            }
        }
    }
}

private struct StatusLine: View {
    let done: Bool
    let doneText: String
    let waitingText: String

    var body: some View {
        HStack(spacing: 8) {
            if done {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(done ? doneText : waitingText)
                .foregroundStyle(done ? .primary : .secondary)
        }
        .font(.system(size: 13, weight: .medium))
        .animation(.smooth, value: done)
    }
}

private struct MicrophonePage: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        PageFrame(symbol: "mic", title: "Verba needs to hear you",
                  text: "Only while you hold the key, never in between. With the standard setup your voice is turned into text on this Mac and goes nowhere else.") {
            VStack(spacing: 16) {
                if model.microphone != .authorized {
                    Button(model.microphone == .notDetermined ? "Allow the Microphone" : "Open Microphone Settings") {
                        model.askMicrophone()
                    }
                    .controlSize(.large)
                    if model.microphone == .denied {
                        Text("It was turned down earlier. Switch Verba on in the list that opens.")
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
                StatusLine(done: model.microphone == .authorized, doneText: "Microphone allowed",
                           waitingText: "Waiting for your OK")
            }
        }
    }
}

private struct AccessibilityPage: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        PageFrame(symbol: "hand.raised", title: "Let Verba type for you",
                  text: "macOS calls this Accessibility. It lets Verba notice the key you hold and put the words where your cursor is. Verba does not read anything else.") {
            VStack(spacing: 16) {
                if !model.accessibility {
                    Button("Open Accessibility Settings") { model.askAccessibility() }
                        .controlSize(.large)
                    HStack(alignment: .top, spacing: 18) {
                        Hint(number: 1, text: "Find Verba in the list")
                        Hint(number: 2, text: "Switch it on")
                        Hint(number: 3, text: "Come back here")
                    }
                    .padding(.top, 4)
                }
                StatusLine(done: model.accessibility, doneText: "Verba can type for you",
                           waitingText: "Waiting for the switch")
            }
        }
    }

    private struct Hint: View {
        let number: Int
        let text: String
        var body: some View {
            VStack(spacing: 6) {
                Text("\(number)")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
            .frame(width: 120)
        }
    }
}

private struct KeyPage: View {
    @ObservedObject var model: OnboardingModel

    private let choices: [(key: HoldKey, cap: String, name: String, note: String)] = [
        (.control, "⌃", "Control", "Bottom left. The simplest choice."),
        (.fn, "fn", "fn  🌐", "The one other dictation apps use."),
        (.rightOption, "⌥", "Right Option", "Right of the space bar."),
        (.rightCommand, "⌘", "Right Command", "Next to the space bar."),
    ]

    var body: some View {
        PageFrame(title: "Pick your key",
                  text: "Hold it on its own while you speak. Used together with other keys it keeps working as usual, so nothing you know stops working.") {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    ForEach(choices, id: \.key) { choice in
                        Button { model.pick(choice.key) } label: {
                            VStack(spacing: 10) {
                                Text(choice.cap)
                                    .font(.system(size: 22, weight: .medium, design: .rounded))
                                    .frame(width: 58, height: 50)
                                    .background(RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor)))
                                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.15)))
                                    .shadow(color: .black.opacity(0.08), radius: 0, y: 2)
                                Text(choice.name).font(.system(size: 13, weight: .semibold))
                                Text(choice.note)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(12)
                            .frame(width: 134, height: 168)
                            .background(RoundedRectangle(cornerRadius: 14)
                                .fill(model.holdKey == choice.key ? Color.yellow.opacity(0.22) : Color.primary.opacity(0.04)))
                            .overlay(RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(model.holdKey == choice.key ? Color.yellow : Color.clear, lineWidth: 2))
                            .contentShape(RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if model.holdKey == .fn, model.globeActs {
                    HStack(spacing: 10) {
                        Text("macOS also uses fn for emoji. Set “Press 🌐 key to” to “Do Nothing”.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Open Keyboard Settings") { GlobeKey.openKeyboardSettings() }
                            .controlSize(.small)
                    }
                }
                Text("For long dictations: tap the key next to yours while holding it, and let go. Verba keeps listening until you do it again.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }
        }
    }
}

private struct LanguagePage: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        PageFrame(symbol: "globe", title: "Which language do you speak?",
                  text: "Menus are in English, but Verba also writes in Español, Français, Deutsch and more. It listens for one language at a time, which keeps it accurate: switch any time in Settings › General.") {
            VStack(spacing: 16) {
                Picker("Language", selection: Binding(get: { model.dictation.language },
                                                      set: { model.prepareLanguage($0) })) {
                    ForEach(model.languages) { language in
                        Text(language.label).tag(language.code)
                    }
                }
                .labelsHidden()
                .frame(width: 240)
                .controlSize(.large)

                switch model.languageState {
                case .idle, .preparing:
                    VStack(spacing: 6) {
                        StatusLine(done: false, doneText: "", waitingText: "Getting the language ready on this Mac…")
                        Text("A one-time download. You can go on meanwhile.")
                            .font(.callout).foregroundStyle(.tertiary)
                    }
                case .ready:
                    StatusLine(done: true, doneText: "Ready, works offline", waitingText: "")
                case .failed:
                    VStack(spacing: 8) {
                        Text("The download did not finish. Check the internet connection and try again.")
                            .font(.callout).foregroundStyle(.orange)
                        Button("Try Again") { model.prepareLanguage(model.dictation.language) }
                    }
                case .unavailable:
                    Text(model.hasNoKeyFallback
                         ? "This Mac cannot transcribe this language by itself. Pick another one, or add an AI key later in Settings."
                         : "This Mac cannot do this language itself, so your AI key will transcribe it online.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
            }
        }
    }
}

private struct TryPage: View {
    @ObservedObject var model: OnboardingModel
    @FocusState private var focused: Bool

    var body: some View {
        PageFrame(title: "Try it now",
                  text: "Click in the box, hold \(keyName), say a sentence and let go.") {
            VStack(spacing: 14) {
                TextEditor(text: $model.tried)
                    .font(.system(size: 15))
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .frame(width: 460, height: 120)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(focused ? 0.35 : 0.12)))
                    .focused($focused)
                    .overlay(alignment: .topLeading) {
                        if model.tried.isEmpty {
                            Text("“Hello, this is my first dictation.”")
                                .font(.system(size: 15))
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 17)
                                .padding(.vertical, 12)
                                .allowsHitTesting(false)
                        }
                    }
                if !model.tried.isEmpty {
                    StatusLine(done: true, doneText: "That's it. It works the same in every app.", waitingText: "")
                } else if model.dictation.phase == .recording {
                    StatusLine(done: false, doneText: "", waitingText: "Listening…")
                } else {
                    Text("While you speak the edges of the screen glow softly.")
                        .font(.callout).foregroundStyle(.tertiary)
                }
            }
        }
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { focused = true } }
    }

    private var keyName: String {
        switch model.holdKey {
        case .control: return "Control ⌃"
        case .fn: return "fn"
        case .rightOption: return "right Option ⌥"
        case .rightCommand: return "right Command ⌘"
        case .off: return "⌃Space"
        }
    }
}

private struct PersonalisePage: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        PageFrame(title: "Make it yours",
                  text: "Everything below is optional. Verba already works.") {
            VStack(spacing: 10) {
                Row(symbol: "character.book.closed", title: "Teach it your words",
                    text: "Names, brands, jargon. Or fix a word once after dictating.") {
                    model.openSettings?(.vocabulary)
                }
                Row(symbol: "paintpalette", title: "Change how it looks",
                    text: "The little ball, the glow round the screen, the sounds.") {
                    model.openSettings?(.look)
                }
                Row(symbol: "sparkles", title: "Let AI tidy your text",
                    text: "With a free Groq key Verba rewrites in the tone of each app.") {
                    model.openSettings?(.ai)
                }
            }
            .frame(width: 470)
            Text("Verba lives in the menu bar and as a small ball on screen. Right-click the ball for its menu, or flick it away to hide it.")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 470)
                .padding(.top, 6)
        }
    }

    private struct Row: View {
        let symbol: String
        let title: String
        let text: String
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                HStack(spacing: 14) {
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.yellow.opacity(0.25)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 13, weight: .semibold))
                        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
                .contentShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
    }
}
