import AppKit

/// Exporting and importing, as the app does it: the files and preferences behind `Portable`.
@MainActor
enum PortableActions {
    /// The file for another Mac, as it would be written now.
    static func export() -> Data? {
        let defaults = UserDefaults.standard
        var preferences: [String: Any] = [:]
        for key in Portable.settings {
            if let value = defaults.object(forKey: key) { preferences[key] = value }
        }
        let rules = (try? Data(contentsOf: StyleRules.configurationURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return Portable.data(Portable.pack(
            vocabulary: Vocabulary.terms, fixes: Replacements.pairs, rules: rules,
            preferences: preferences, build: build, at: Date()))
    }

    /// Takes a file in. Returns what it added, in words. The running app still has the old
    /// key and the old place for the ball in its hands, so whoever calls this relaunches.
    static func importFile(_ data: Data) throws -> String {
        let contents = try Portable.read(data)
        let defaults = UserDefaults.standard
        let news = Portable.news(vocabulary: Vocabulary.terms, fixes: Replacements.pairs, from: contents)

        Vocabulary.terms = Portable.merged(vocabulary: Vocabulary.terms, with: contents.vocabulary)
        Replacements.pairs = Portable.merged(fixes: Replacements.pairs, with: contents.fixes)

        var here: [String: Any] = [:]
        for key in Portable.settings { here[key] = defaults.object(forKey: key) }
        for (key, value) in Portable.merged(settings: here, with: contents.settings) {
            defaults.set(value, forKey: key)
        }
        // Rules written for the apps on one Mac are not laid over rules written on another.
        if let rules = contents.rules, !FileManager.default.fileExists(atPath: StyleRules.configurationURL.path),
           let data = try? JSONSerialization.data(withJSONObject: rules, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: StyleRules.configurationURL, options: .atomic)
        }
        defaults.synchronize()
        RunLog.append(["event": "imported from another Mac", "at": ISO8601DateFormatter().string(from: Date()),
                       "words": news.words, "fixes": news.fixes, "settings": contents.settings.keys.sorted()])

        func count(_ number: Int, _ one: String, _ many: String) -> String { "\(number) \(number == 1 ? one : many)" }
        let learned = news.words == 0 && news.fixes == 0
            ? "Nothing new to learn: this Mac already knew every word and fix in the file."
            : "Added \(count(news.words, "word", "words")) and \(count(news.fixes, "fix", "fixes"))."
        return "\(learned) \(count(contents.settings.count, "setting", "settings")) applied."
    }

    // MARK: - From the settings window

    static func exportWithPanel() -> String? {
        guard let data = export() else { return "Could not put the file together." }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Portable.fileName
        panel.message = "One small file with your vocabulary, the fixes Verba learned, and your settings. No recordings, no history, no keys."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return "Saved. Copy it to the other Mac together with Verba, and import it there."
        } catch {
            return "Could not save the file: \(error.localizedDescription)"
        }
    }

    /// Returns what happened, and whether the app has to start again to pick it up.
    static func importWithPanel() -> (message: String, relaunch: Bool)? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose the file exported from Verba on your other Mac."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            return (try importFile(Data(contentsOf: url)), true)
        } catch {
            return (error.localizedDescription, false)
        }
    }

    /// A second copy of the app is started, and this one quits once that one is up. Only
    /// then: if the second copy could not be started, quitting would leave no Detta running
    /// and nothing on screen to say so, right after an import that seemed to go well. In that
    /// case this copy stays, and `onFailure` is told so that it can ask to be reopened by hand.
    static func relaunch(onFailure: @escaping @MainActor () -> Void = {}) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { started, error in
            let isUp = started != nil && error == nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    RunLog.append(["event": "relaunch after import", "at": ISO8601DateFormatter().string(from: Date()),
                                   "started": isUp, "error": error?.localizedDescription as Any])
                    if isUp { NSApp.terminate(nil) } else { onFailure() }
                }
            }
        }
    }
}
