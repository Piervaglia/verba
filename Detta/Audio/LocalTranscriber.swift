import AVFoundation
import Foundation
import Speech

/// On-device transcription, fed while the user is still speaking.
///
/// This exists because the network round trip was the whole latency budget. Groq's Whisper is
/// two serial requests away from the cursor, each with a measured floor of ~280 ms of server
/// wait, and nothing could start until the key was released. `SpeechAnalyzer` runs locally and
/// takes audio as it arrives, so by the time the key comes up the transcript is already there.
///
/// Measured on the same Italian clips, from the last audio buffer to the finished text:
///
///      8s of speech   Groq large-v3 1.06s   Groq turbo 0.28s   on device 0.13s
///     56s             Groq large-v3 13.5s   Groq turbo 1.40s   on device 0.39s
///
/// Content matches Whisper (85 words against 87 on a 24s clip, the difference being "e" turned
/// into a full stop). Punctuation is a little rougher, which the style pass normalises anyway.
final class LocalTranscriber: @unchecked Sendable {
    /// Auto-detect is a Whisper feature: this needs to be told a language up front.
    static func locale(for code: String) async -> Locale? {
        guard !code.isEmpty else { return nil }
        let supported = await SpeechTranscriber.supportedLocales
        return supported.first { $0.language.languageCode?.identifier == code }
    }

    /// Downloads the language model if it is not there yet. Safe to call on every launch.
    static func prepare(for locale: Locale) async {
        let module = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                       reportingOptions: [], attributeOptions: [])
        if await AssetInventory.status(forModules: [module]) != .installed {
            let request = try? await AssetInventory.assetInstallationRequest(supporting: [module])
            try? await request?.downloadAndInstall()
        }
        _ = try? await AssetInventory.reserve(locale: locale)
    }

    /// Whether this Mac has the language model and can transcribe offline right now.
    static func isReady(for locale: Locale) async -> Bool {
        let module = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                       reportingOptions: [], attributeOptions: [])
        return await AssetInventory.status(forModules: [module]) == .installed
    }

    /// The second recogniser, the one that takes the dictionary (see `TermRescue`). Separate
    /// from `prepare`, and never waited for: dictation works without it, and a first launch
    /// must not sit on a spinner for a model it does not need yet.
    static func prepareInformed(for locale: Locale) async {
        let informed = DictationTranscriber(locale: locale, preset: .longDictation)
        if await AssetInventory.status(forModules: [informed]) != .installed {
            let request = try? await AssetInventory.assetInstallationRequest(supporting: [informed])
            try? await request?.downloadAndInstall()
        }
    }

    /// The format the analyzer wants, which happens to be exactly what `AudioCapture` already
    /// produces for the WAV: 16 kHz mono Int16. So the recording path needs no second conversion.
    ///
    /// Asked of the locale that will actually run. It used to ask English as a stand-in, and
    /// with the English model absent from the Mac the answer was nil, which quietly sent every
    /// dictation to Groq.
    static func inputFormat(for locale: Locale) async -> AVAudioFormat? {
        let module = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                       reportingOptions: [], attributeOptions: [])
        return await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
    }

    private var analyzer: SpeechAnalyzer?
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    /// What has been heard so far, settled text plus the running guess, for the badge. Only
    /// called when the run was started with `live`. Called off the main thread.
    var onPartial: (@Sendable (String) -> Void)?
    /// The first word of every piece of the last transcript after the first one. The analyzer
    /// cuts a long dictation at its pauses and starts each piece with a capital, sentence or
    /// not ("o Robe simili"), and this is the evidence of where it cut, for the run log.
    private(set) var segmentOpeners: [String] = []
    /// The last transcript as the pieces it arrived in, for `SegmentCapitals`.
    private(set) var pieces: [String] = []
    /// The format this run was started in, to make the closing silence in.
    private var format: AVAudioFormat?
    /// Whether the last run was given that silence, for the run log.
    private(set) var paddedTail = false
    /// The analyzer writes the last full stop only once it has heard the sentence end, and a
    /// push-to-talk key comes up on the last syllable. Measured through this class: the same
    /// clip came back without its stop as recorded, and with it once 0.7 s of silence followed.
    private static let tailSeconds = 0.7
    private var collector: Task<String, Error>?
    /// The dictation recogniser's hearing of the same audio, told the user's words. Only run
    /// when there are words to tell it, and only its listed words are ever used.
    private var informedCollector: Task<String, Error>?
    /// What it heard on the last run, for `TermRescue`. Nil when it did not run.
    private(set) var informedText: String?
    /// Audio that arrived before the analyzer finished starting. Setting it up is async and the
    /// microphone is already live, so without this the first word of every dictation is lost.
    private var pending: [AVAudioPCMBuffer] = []
    private var pendingFrames: AVAudioFrameCount = 0
    /// How much audio may wait for a slow start, in seconds. Capped by duration, not by
    /// buffer count: a count of 200 meant 17 s with the old audio engine's buffers and 2 s
    /// with the capture session's 512-frame ones, and everything said past that, while the
    /// model was still loading, silently fell out of the middle of the transcript.
    private static let maxPendingSeconds: Double = 60
    private let lock = NSLock()

    /// Throws if the model is missing or the locale is unsupported, so the caller can fall back
    /// to Groq rather than lose the utterance.
    ///
    /// `live` asks the analyzer for its running guess as well as its final text, so the badge
    /// can show the words while they are spoken. Measured on this Mac: the final text is the
    /// same either way.
    func start(locale: Locale, format: AVAudioFormat, live: Bool = false, listenFor words: [String] = []) async throws {
        do {
            try await run(locale: locale, format: format, live: live, listenFor: words)
        } catch where !words.isEmpty {
            // The second recogniser must never cost the first: if the pair will not start,
            // the main one starts alone, as it did before the dictionary was passed in.
            collector?.cancel()
            informedCollector?.cancel()
            collector = nil
            informedCollector = nil
            try await run(locale: locale, format: format, live: live, listenFor: [])
        }
    }

    private func run(locale: Locale, format: AVAudioFormat, live: Bool, listenFor words: [String]) async throws {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: live ? [.volatileResults] : [],
                                            attributeOptions: [])
        let report = live ? onPartial : nil
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        var informed: DictationTranscriber?
        if !words.isEmpty {
            let module = DictationTranscriber(locale: locale, preset: .longDictation)
            // Never waited for: missing, it is simply left out and dictation is as before.
            if await AssetInventory.status(forModules: [module]) == .installed { informed = module }
        }
        let analyzer = SpeechAnalyzer(modules: informed.map { [transcriber, $0] } ?? [transcriber])
        informedText = nil

        // The user's own words, as words to listen for. Without them the only place the
        // dictionary reached this engine was after the fact, a spelling fix on text already
        // heard: one product name came out five different ways and needed a learned fix for each.
        // Told up front, the recogniser can pick the name instead of the nearest common word.
        if !words.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = words
            try? await analyzer.setContext(context)
        }

        // Loads the model before the first word instead of during it.
        try await analyzer.prepareToAnalyze(in: format)

        collector = Task { [weak self] in
            var text = ""
            var openers: [String] = []
            var pieces: [String] = []
            for try await result in transcriber.results {
                let piece = String(result.text.characters)
                guard result.isFinal else {
                    // A guess at what comes after the text already settled, replaced by the
                    // next guess until it settles too.
                    report?(text + piece)
                    continue
                }
                if !text.isEmpty, let first = piece.split(whereSeparator: { $0.isWhitespace }).first {
                    openers.append(String(first))
                }
                text += piece
                pieces.append(piece)
                report?(text)
            }
            self?.lock.withLock {
                self?.segmentOpeners = openers
                self?.pieces = pieces
            }
            return text
        }
        if let informed {
            informedCollector = Task {
                var text = ""
                for try await result in informed.results where result.isFinal {
                    text += String(result.text.characters)
                }
                return text
            }
        }
        try await analyzer.start(inputSequence: stream)

        lock.lock()
        self.analyzer = analyzer
        self.feed = continuation
        self.format = format
        let backlog = pending
        pending.removeAll()
        pendingFrames = 0
        lock.unlock()
        for buffer in backlog { continuation.yield(AnalyzerInput(buffer: buffer)) }
    }

    /// Called from the audio thread. `AsyncStream` buffers without bound, so this never blocks
    /// the render callback.
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if let feed {
            lock.unlock()
            feed.yield(AnalyzerInput(buffer: buffer))
            return
        }
        // Capped: if the analyzer never starts, this must not grow for the whole dictation.
        if Double(pendingFrames) < Self.maxPendingSeconds * buffer.format.sampleRate {
            pending.append(buffer)
            pendingFrames += buffer.frameLength
        } else {
            overflowed = true
        }
        lock.unlock()
    }

    /// Set when audio had to be dropped before the analyzer started. Its transcript then has
    /// a hole in it, so `finish()` hands back nil and Groq, which has the whole recording,
    /// transcribes instead.
    private var overflowed = false

    /// Nil when nothing usable came out, which is the signal to fall back to Groq.
    func finish() async -> String? {
        guard let analyzer, let collector else { return nil }
        let dropped = lock.withLock { overflowed }
        paddedTail = false
        if let format, let silence = Self.silence(seconds: Self.tailSeconds, in: format) {
            feed?.yield(AnalyzerInput(buffer: silence))
            paddedTail = true
        }
        feed?.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        let text = (try? await collector.value)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let informedCollector {
            // On the path between the key coming up and the text: a short wait at most, and
            // without it the main hearing simply goes in as it is.
            informedText = await withTaskGroup(of: String?.self) { group in
                group.addTask { (try? await informedCollector.value)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(250))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
        }
        reset()
        return dropped || (text?.isEmpty ?? true) ? nil : text
    }

    func cancel() {
        feed?.finish()
        collector?.cancel()
        informedCollector?.cancel()
        let running = analyzer
        Task { await running?.cancelAndFinishNow() }
        reset()
    }

    /// A recording from the archive, cut into buffers in the analyzer's format, for
    /// transcribing it again. The archive holds 16 kHz mono Int16, which is what the analyzer
    /// has asked for on every Mac tried; converted when it asks for something else.
    static func buffers(wav: Data, in format: AVAudioFormat) -> [AVAudioPCMBuffer]? {
        guard wav.count > 44,
              let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(WAV.sampleRate),
                                         channels: AVAudioChannelCount(WAV.channels), interleaved: true) else { return nil }
        let pcm = wav.dropFirst(44)
        let frames = AVAudioFrameCount(pcm.count / 2)
        guard frames > 0, let whole = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames),
              let samples = whole.int16ChannelData else { return nil }
        whole.frameLength = frames
        pcm.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            memcpy(samples[0], base, Int(frames) * 2)
        }

        var converted = whole
        if format != source {
            guard let converter = AVAudioConverter(from: source, to: format),
                  let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity:
                    AVAudioFrameCount(Double(frames) * format.sampleRate / source.sampleRate) + 1024) else { return nil }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed {
                    status.pointee = .endOfStream
                    return nil
                }
                fed = true
                status.pointee = .haveData
                return whole
            }
            guard error == nil else { return nil }
            converted = out
        }

        // Half-second slices: the analyzer takes them as fast as they come.
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0, let all = converted.audioBufferList.pointee.mBuffers.mData else { return nil }
        let step = AVAudioFrameCount(format.sampleRate / 2)
        var slices: [AVAudioPCMBuffer] = []
        var offset: AVAudioFrameCount = 0
        while offset < converted.frameLength {
            let count = min(step, converted.frameLength - offset)
            guard let slice = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                  let into = slice.audioBufferList.pointee.mBuffers.mData else { return nil }
            slice.frameLength = count
            memcpy(into, all.advanced(by: Int(offset) * bytesPerFrame), Int(count) * bytesPerFrame)
            slices.append(slice)
            offset += count
        }
        return slices
    }

    /// A buffer of digital silence. Zeroed by hand: a fresh buffer's memory is not.
    private static func silence(seconds: Double, in format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        for part in list {
            guard let data = part.mData else { return nil }
            memset(data, 0, Int(part.mDataByteSize))
        }
        return buffer
    }

    private func reset() {
        lock.lock()
        analyzer = nil
        feed = nil
        format = nil
        collector = nil
        informedCollector = nil
        pending.removeAll()
        pendingFrames = 0
        overflowed = false
        lock.unlock()
    }
}

/// Which engine turns speech into text.
enum TranscriptionEngine: String, CaseIterable, Identifiable {
    case onDevice
    case groq
    /// Parakeet ultra on this Mac, for dictation and Scribe. Verbatim stays on Groq.
    case parakeet
    /// ElevenLabs Scribe live, streamed while the key is held. Every mode, verbatim included.
    case elevenLabs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onDevice: return "Apple, on this Mac"
        case .groq: return "Groq Whisper"
        case .parakeet: return "Parakeet, on this Mac"
        case .elevenLabs: return "ElevenLabs Scribe, live"
        }
    }

    private static let key = "transcriptionEngine"
    private static let liveWordsKey = "showWordsWhileSpeaking"

    /// Whether the badge shows the words as they are spoken, and says "Listening" until there
    /// are some. Off by default: the badge is then a single dot that moves with the voice. The
    /// words are coming out of the speaker's own mouth, who does not need them read back, and
    /// a rolling line of text is something to look at while trying to think.
    static var showsWordsWhileSpeaking: Bool {
        get { UserDefaults.standard.object(forKey: liveWordsKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: liveWordsKey) }
    }

    static var current: TranscriptionEngine {
        get { TranscriptionEngine(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .onDevice }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}
