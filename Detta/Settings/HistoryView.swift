import AppKit
import SwiftUI

/// The History pane: everything dictated lately, to copy again or to have another go at.
///
/// Laid out to be scanned, not read. Days are headings, each dictation is one card, and the
/// only colour on the page is yellow, kept for the cards that need something done: a text
/// that never arrived, a recording that came to nothing. So a glance down the page answers
/// "did I lose anything?" before a single line has been read, and the button that puts it
/// right is the one yellow thing on the yellow card.
struct HistorySettings: View {
    /// Not observed: the controller publishes the input level twenty times a second while
    /// recording, and this list has no business being rebuilt for that.
    let dictation: DictationController

    /// Filled when the pane appears, never in these initial values. See the Vocabulary pane.
    @State private var entries: [History.Entry] = []
    @State private var appNames: [String: String] = [:]
    @State private var onlyTrouble = false
    @State private var query = ""
    @State private var busy: String?
    @State private var justCopied: String?
    @State private var failed: String?
    @State private var playing: String?
    @State private var sound: NSSound?
    @State private var archive = ""

    var body: some View {
        HistoryPage(entries: entries, appNames: appNames, onlyTrouble: $onlyTrouble, query: $query, busy: busy,
                    justCopied: justCopied, failed: failed, playing: playing, archive: archive,
                    fetch: fetch, listen: { entry in entry.audio.map { toggle($0, of: entry.id) } })
            .onAppear(perform: load)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in load() }
            .onDisappear { sound?.stop() }
    }

    private func load() {
        entries = History.recent(limit: 200)
        var names = appNames
        for bundleID in Set(entries.map(\.app)) where names[bundleID] == nil {
            names[bundleID] = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? ""
        }
        appNames = names
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: AudioArchive.folder.path)) ?? []).filter { $0.hasSuffix(".wav") }
        archive = files.isEmpty
            ? "Kept on this Mac only."
            : "Kept on this Mac only, with \(files.count) recordings to transcribe again from."
    }

    /// Copy, after transcribing if there is only a recording.
    private func fetch(_ entry: History.Entry) {
        guard busy == nil else { return }
        if entry.text == nil { busy = entry.id }
        failed = nil
        Task { @MainActor in
            let text = await dictation.copy(entry)
            busy = nil
            if text == nil {
                failed = entry.id
            } else {
                justCopied = entry.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                    if justCopied == entry.id { justCopied = nil }
                }
            }
            load()
        }
    }

    private func toggle(_ audio: String, of id: String) {
        sound?.stop()
        if playing == id {
            playing = nil
            return
        }
        let player = NSSound(contentsOf: AudioArchive.url(for: audio), byReference: true)
        player?.play()
        sound = player
        playing = id
        // No delegate: the button goes back to "Listen" when the recording has had its length.
        let length = player?.duration ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + length + 0.2) {
            if playing == id, sound === player { playing = nil }
        }
    }
}

/// The page itself, which only draws what it is given: so it can be rendered on its own, with
/// made-up dictations, to be looked at before anyone has to open the window.
struct HistoryPage: View {
    var entries: [History.Entry]
    var appNames: [String: String]
    @Binding var onlyTrouble: Bool
    @Binding var query: String
    var busy: String?
    var justCopied: String?
    var failed: String?
    var playing: String?
    var archive: String
    var fetch: (History.Entry) -> Void
    var listen: (History.Entry) -> Void

    private static let accent = Color(nsColor: .systemYellow)

    private var shown: [History.Entry] {
        let asked = query.trimmingCharacters(in: .whitespaces)
        return entries.filter { $0.text != nil || $0.audio != nil }
            .filter { !onlyTrouble || needsAttention($0) }
            // Found the way it is remembered: without minding capitals or accents.
            .filter { asked.isEmpty || ($0.text ?? "").localizedStandardContains(asked) }
    }

    private var troubleCount: Int { entries.filter(needsAttention).count }

    private func needsAttention(_ entry: History.Entry) -> Bool { entry.needsAttention }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if shown.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(days, id: \.title) { day in
                            Text(day.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)
                                .padding(.top, 14)
                                .padding(.leading, 4)
                            ForEach(day.entries) { entry in card(entry) }
                        }
                        footer
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    // MARK: - Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nothing you say is lost")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Every dictation stays here, on this Mac. Copy one again, or transcribe a recording that came to nothing.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Picker("", selection: $onlyTrouble) {
                    Text("All").tag(false)
                    Text(troubleCount > 0 ? "To recover · \(troubleCount)" : "To recover").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            // What this page is opened for is one thing said a while ago, and scrolling for
            // it means reading everything said since. A word from it finds it.
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search what you said", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear the search")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: !query.isEmpty ? "magnifyingglass" : onlyTrouble ? "checkmark.circle" : "waveform")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
            Text(!query.isEmpty ? "Nothing matches “\(query)”" : onlyTrouble ? "Nothing to recover" : "No dictations yet")
                .font(.headline)
            Text(!query.isEmpty
                 ? "The search looks through the last few hundred dictations."
                 : onlyTrouble
                 ? "Everything you dictated got to where it was going."
                 : "Hold the key, speak, let go. What you say will be listed here.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill").font(.system(size: 10))
            Text(archive)
            Button("Show in Finder") { NSWorkspace.shared.open(AudioArchive.folder) }
                .buttonStyle(.link)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.top, 18)
        .padding(.leading, 4)
    }

    private func card(_ entry: History.Entry) -> some View {
        let attention = needsAttention(entry)
        return HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(entry.at.map(Self.clock.string(from:)) ?? "")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                    Text(appNames[entry.app] ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    if let label = label(for: entry) {
                        Text(label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(attention ? Color.black.opacity(0.82) : Color.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(attention ? Self.accent : Color.primary.opacity(0.08)))
                    }
                }
                if let text = entry.text {
                    Text(text)
                        .font(.system(size: 13))
                        .lineSpacing(2)
                        .lineLimit(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(failed == entry.id
                         ? "Nothing recognisable in this recording."
                         : "\(History.length(entry.seconds)) of audio, not transcribed yet.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            VStack(alignment: .trailing, spacing: 8) {
                action(for: entry, prominent: attention)
                if entry.audio != nil {
                    Button {
                        listen(entry)
                    } label: {
                        Label(playing == entry.id ? "Stop" : "Listen", systemImage: playing == entry.id ? "stop.fill" : "play.fill")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(width: 118, alignment: .trailing)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(attention ? Self.accent.opacity(0.13) : Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(attention ? Self.accent.opacity(0.55) : Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func action(for entry: History.Entry, prominent: Bool) -> some View {
        if busy == entry.id {
            ProgressView().controlSize(.small).frame(height: 24)
        } else if justCopied == entry.id {
            Label("Copied", systemImage: "checkmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(nsColor: .systemGreen))
                .frame(height: 24)
        } else {
            Button {
                fetch(entry)
            } label: {
                Label(entry.text == nil ? "Transcribe" : "Copy",
                      systemImage: entry.text == nil ? "arrow.clockwise" : "doc.on.doc")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .foregroundStyle(prominent ? Color.black.opacity(0.85) : Color.primary)
                    .background(Capsule().fill(prominent ? Self.accent : Color.primary.opacity(0.09)))
            }
            .buttonStyle(.plain)
            .help(entry.text == nil ? "Transcribe this recording again and copy the text" : "Copy this text to the clipboard")
        }
    }

    private func label(for entry: History.Entry) -> String? {
        switch entry.state {
        case .inserted: return nil
        case .missed: return entry.isSettled ? "Recovered" : "Not inserted"
        case .untranscribed: return entry.text == nil ? "No text" : "Transcribed again"
        case .cancelled: return "Discarded"
        case .interrupted: return "Interrupted"
        }
    }

    // MARK: - Days

    private struct Day {
        var title: String
        var entries: [History.Entry]
    }

    private var days: [Day] {
        var result: [Day] = []
        let calendar = Calendar.current
        for entry in shown {
            let title: String
            if let at = entry.at {
                if calendar.isDateInToday(at) {
                    title = "Today"
                } else if calendar.isDateInYesterday(at) {
                    title = "Yesterday"
                } else {
                    title = Self.day.string(from: at)
                }
            } else {
                title = "Earlier"
            }
            if result.last?.title == title {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append(Day(title: title, entries: [entry]))
            }
        }
        return result
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE d MMMM"
        return formatter
    }()
}
