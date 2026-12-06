import AppKit
import SwiftUI

/// Draws a settings pane, or lists the control's menu, without running the app.
///
/// For looking at a screen before it ships. The window is real, because a `Form` and a scroll
/// view are AppKit's and an image renderer draws a placeholder where they should be, but it
/// is placed far off screen and the process quits as soon as the picture is written. Nothing
/// that listens is started: no key tap, no microphone, no menu bar item.
@MainActor
enum Snapshot {
    static func run(_ arguments: [String]) {
        guard let pane = SettingsPane(rawValue: arguments[0]) else {
            print("no such pane: \(arguments[0]). One of: \(SettingsPane.allCases.map(\.rawValue).joined(separator: ", "))")
            return
        }
        let dark = arguments.contains("--dark")
        let height = arguments.firstIndex(of: "--height").flatMap { arguments.indices.contains($0 + 1) ? Double(arguments[$0 + 1]) : nil } ?? 600
        let size = NSSize(width: 700, height: height)

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let page = SettingsPaneView(pane: pane, dictation: .shared)
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: page)
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            print("could not draw \(pane.rawValue)")
            return
        }
        host.cacheDisplay(in: host.bounds, to: image)
        do {
            try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arguments[1]))
            print("drew \(pane.rawValue) to \(arguments[1])")
        } catch {
            print("could not write \(arguments[1]): \(error.localizedDescription)")
        }
    }

    /// The control's menu as text, twice: as it is on an ordinary day, and with a dictation
    /// waiting to be fetched. Every line says whether its item has an icon.
    static func listMenu() {
        _ = NSApplication.shared
        let actions = ControlMenu.Actions(
            recover: #selector(NSObject.description), dismiss: #selector(NSObject.description),
            copyEntry: #selector(NSObject.description), history: #selector(NSObject.description),
            hide: #selector(NSObject.description), settings: #selector(NSObject.description),
            keyboardSettings: #selector(NSObject.description), quit: #selector(NSObject.description))
        var content = ControlMenu.Content(
            pending: nil, history: History.recent(limit: 40), holdKey: HoldKey.current,
            globeActsOnTap: GlobeKey.actsOnTap, flingSeconds: FloatingControl.flingSeconds)
        print("— an ordinary day —")
        ControlMenu.listing(ControlMenu.build(content, actions: actions, target: nil)).forEach { print($0) }
        content.pending = ControlModel.Pending(kind: .copy, detail: "“Cerca di capire un po' come…”")
        print("\n— with a dictation waiting —")
        ControlMenu.listing(ControlMenu.build(content, actions: actions, target: nil)).prefix(4).forEach { print($0) }
    }

    /// The new pieces of the ball, drawn the way `run` draws a pane: in a real window far off
    /// screen, so materials and symbols come out as they do on screen.
    static func ui(into directory: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 945)
        let items: [RadialMenu.Item] = [
            .init(id: "copyLast", glyph: .symbol("doc.on.doc"), label: "Copia l'ultima dettatura"),
            .init(id: "history", glyph: .symbol("clock.arrow.circlepath"), label: "Dettature precedenti"),
            .init(id: "hide", glyph: .symbol("eye.slash"), label: "Nascondi la pallina"),
            .init(id: "settings", glyph: .symbol("gearshape"), label: "Impostazioni"),
        ]
        let places: [(String, CGPoint)] = [("topright", CGPoint(x: 1481, y: 914)), ("bottomright", CGPoint(x: 1481, y: 31)),
                                           ("right", CGPoint(x: 1481, y: 470)), ("open", CGPoint(x: 700, y: 500))]
        for dark in [false, true] {
            for (name, ball) in places {
                let view = ZStack {
                    LinearGradient(colors: dark ? [Color(white: 0.1), Color(white: 0.22)] : [Color(white: 0.93), Color(white: 0.8)],
                                   startPoint: .top, endPoint: .bottom)
                    Circle().fill(Color(white: 0.15)).frame(width: 38, height: 38)
                        .overlay(Bars(level: 0, isLive: false, color: .white.opacity(0.8)))
                    RadialMenu.preview(items: items, ball: ball, screen: screen, hovered: 1)
                }
                .frame(width: RadialPanel.side, height: RadialPanel.side)
                draw(view, size: CGSize(width: RadialPanel.side, height: RadialPanel.side), dark: dark,
                     to: "\(directory)/radial-\(name)\(dark ? "-dark" : "").png")
            }
            let hideLevel = FloatingControl.hideItems + [.init(id: "back", glyph: .symbol("chevron.backward"), label: "Indietro", tint: .quiet)]
            let second = ZStack {
                Color(white: dark ? 0.15 : 0.88)
                RadialMenu.preview(items: hideLevel, ball: CGPoint(x: 1481, y: 914), screen: screen, hovered: 0)
            }
            draw(second, size: CGSize(width: RadialPanel.side, height: RadialPanel.side), dark: dark,
                 to: "\(directory)/radial-hide\(dark ? "-dark" : "").png")
            let hook = ZStack {
                Color(white: dark ? 0.15 : 0.88)
                RecallHook.preview(remaining: 42, total: 60, inward: CGVector(dx: -1, dy: 0))
            }
            draw(hook, size: CGSize(width: 380, height: 80), dark: dark, to: "\(directory)/hook\(dark ? "-dark" : "").png")
        }
        // The menu bar icon, eight times its size, in each look.
        let looks: [(String, StatusGlyph.Look)] = [("rest", .rest), ("listening", .listening(level: 0.35, time: 1.2)),
                                                    ("thinking", .thinking(time: 0.4)), ("away", .away(fraction: 0.7)), ("away-almost", .away(fraction: 0.15)),
                                                    ("away-until-called", .away(fraction: nil))]
        for (name, look) in looks {
            let icon = StatusGlyph.image(look)
            let big = NSImage(size: NSSize(width: 144, height: 144), flipped: false) { rect in
                NSColor.white.setFill()
                rect.fill()
                icon.draw(in: rect)
                return true
            }
            if let tiff = big.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "\(directory)/glyph-\(name).png"))
            }
        }
        print("drew the round menu, the hook and the icon into \(directory)")
    }

    /// Every page of the welcome guide, light and dark, into `directory`.
    static func onboarding(into directory: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        for dark in [false, true] {
            for step in OnboardingStep.allCases {
                draw(OnboardingWindowController.page(step, dictation: .shared), size: CGSize(width: 680, height: 560), dark: dark,
                     to: "\(directory)/onboarding-\(step.rawValue)-\(step)\(dark ? "-dark" : "").png")
            }
        }
        print("drew the welcome guide into \(directory)")
    }

    /// Transcribes a WAV on this Mac twice, without and with `words` to listen for, and
    /// prints both: the measurement behind passing the dictionary to Apple's recogniser.
    static func transcribe(path: String, language: String, words: [String]) async {
        guard let wav = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let locale = await LocalTranscriber.locale(for: language),
              let format = await LocalTranscriber.inputFormat(for: locale),
              let buffers = LocalTranscriber.buffers(wav: wav, in: format) else {
            print("could not read \(path) or no model for \(language)")
            return
        }
        await LocalTranscriber.prepare(for: locale)
        await LocalTranscriber.prepareInformed(for: locale)
        for (label, list) in [("without", [String]()), ("with", words)] {
            let run = LocalTranscriber()
            do {
                try await run.start(locale: locale, format: format, listenFor: list)
                // At the pace of a voice, so the time below is the wait after the key comes up.
                let realtime = ProcessInfo.processInfo.environment["DETTA_REALTIME"] != nil
                for buffer in buffers {
                    run.append(buffer)
                    if realtime { try? await Task.sleep(for: .seconds(Double(buffer.frameLength) / buffer.format.sampleRate)) }
                }
                let began = Date()
                let base = await run.finish() ?? "(nothing)"
                print(String(format: "\(label) [%.2fs after the last word]: ", Date().timeIntervalSince(began)) + base)
                if let informed = run.informedText {
                    print("  informed: \(informed)")
                    print("  merged:   \(TermRescue.merge(base: base, informed: informed, terms: list, isOrdinaryWord: { CorrectionLearner.isDictionaryWord($0) }).text)")
                }
            } catch {
                print("\(label): failed \(error.localizedDescription)")
            }
        }
    }

    private static func draw<Content: View>(_ view: Content, size: CGSize, dark: Bool, to path: String) {
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        window.orderOut(nil)
    }
}
