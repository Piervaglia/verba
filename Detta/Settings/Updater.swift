import AppKit
import CryptoKit
import Foundation

/// Updates without a trip back to the website.
///
/// Detta is not notarized, so a copy downloaded through a browser is quarantined and macOS
/// refuses to open it until the user digs through Privacy & Security. A file fetched by the
/// app itself carries no quarantine, so the update is fetched here, checked, and swapped in by
/// a small script that waits for this process to quit and opens the new one.
///
/// Trust comes from a signature, not from the address: `scripts/release.sh` signs the zip with
/// a key that stays on the publisher's Mac, and this copy carries the public half
/// (`DettaUpdateKey`). Whoever holds only the website cannot push code that would inherit the
/// Microphone and Accessibility permissions. A build without the key or the address (the one
/// compiled on this Mac) never checks.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    struct Release: Decodable, Equatable {
        var version: String
        var build: String
        var notes: String?
        var signature: String?
    }

    @Published private(set) var available: Release?
    @Published private(set) var status: String?
    private var busy = false

    private var timer: Timer?
    static let changed = Notification.Name("DettaUpdaterChanged")

    static var feed: URL? {
        guard let base = Bundle.main.object(forInfoDictionaryKey: "DettaUpdateURL") as? String,
              base.hasPrefix("https://") || base.hasPrefix("http://127.0.0.1"),
              let url = URL(string: base) else { return nil }
        return url
    }

    static var publicKey: Curve25519.Signing.PublicKey? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "DettaUpdateKey") as? String,
              let raw = Data(base64Encoded: text) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    static var currentBuild: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }

    /// A look a minute after launch, then twice a day. Silent: the only trace is a line in
    /// the menu bar menu when there is something new.
    func start() {
        guard Self.feed != nil, Self.publicKey != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.check() }
        timer = Timer.scheduledTimer(withTimeInterval: 12 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func check() {
        guard let feed = Self.feed, !busy else { return }
        Task {
            var request = URLRequest(url: feed.appendingPathComponent("version.json"))
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let release = try? JSONDecoder().decode(Release.self, from: data) else { return }
            // Builds are stamped yyyyMMddHHmm, so a later one is a larger number.
            available = (Int(release.build) ?? 0) > Self.currentBuild && release.signature != nil ? release : nil
            // A failure from an earlier try is forgotten: the menu offers the update again.
            status = nil
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    /// Fetches the new copy, checks its signature and that it is this app and newer, and
    /// hands over to the swap script, which relaunches.
    func install() {
        guard let feed = Self.feed, let key = Self.publicKey, let release = available, !busy else { return }
        busy = true
        status = "Downloading the update…"
        NotificationCenter.default.post(name: Self.changed, object: nil)
        Task {
            do {
                // The build in the address, so a cache in between cannot hand back an old zip.
                var components = URLComponents(url: feed.appendingPathComponent("Verba.zip"), resolvingAgainstBaseURL: false)!
                components.queryItems = [URLQueryItem(name: "build", value: release.build)]
                let (zip, response) = try await URLSession.shared.download(from: components.url!)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Self.failure("the download failed") }
                let data = try Data(contentsOf: zip)
                guard let signature = release.signature.flatMap({ Data(base64Encoded: $0) }),
                      key.isValidSignature(signature, for: data) else {
                    throw Self.failure("it is not signed by whoever made this copy")
                }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("detta-update-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])
                // Whatever the app inside is called: the bundle id below decides if it is this one.
                guard let fresh = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                    .first(where: { $0.pathExtension == "app" }) else { throw Self.failure("the download holds no app") }
                let bundle = Bundle(url: fresh)
                guard bundle?.bundleIdentifier == Bundle.main.bundleIdentifier else { throw Self.failure("it is another app") }
                let build = Int(bundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
                guard build > Self.currentBuild else { throw Self.failure("it is not newer than this one") }
                try swapAndRelaunch(with: fresh)
            } catch {
                busy = false
                status = "Update failed: \(error.localizedDescription). Try again later."
                NotificationCenter.default.post(name: Self.changed, object: nil)
            }
        }
    }

    private static func failure(_ why: String) -> NSError {
        NSError(domain: "Verba", code: 1, userInfo: [NSLocalizedDescriptionKey: why])
    }

    /// The paths go to the script as arguments, never into its text, so no character in a
    /// folder name can change what it does.
    private func swapAndRelaunch(with fresh: URL) throws {
        let script = """
        pid="$1"; fresh="$2"; target="$3"
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        # The new copy goes next to the old one first, and only a complete copy replaces it:
        # a failure halfway leaves the old app where it was, still working.
        staged="$target.new"
        rm -rf "$staged"
        /usr/bin/ditto "$fresh" "$staged" || { /usr/bin/open "$target"; exit 1; }
        /usr/bin/xattr -dr com.apple.quarantine "$staged" 2>/dev/null
        rm -rf "$target.old"
        mv "$target" "$target.old" && mv "$staged" "$target" && rm -rf "$target.old"
        [ -d "$target" ] || mv "$target.old" "$target"
        /usr/bin/open "$target"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "detta-update",
                             String(ProcessInfo.processInfo.processIdentifier), fresh.path, Bundle.main.bundleURL.path]
        try process.run()
        NSApp.terminate(nil)
    }

    /// Off the main thread: unzipping takes a moment and the menu bar must not freeze.
    private nonisolated static func run(_ tool: String, _ arguments: [String]) async throws {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "Verba", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: "\(tool) failed"])
            }
        }.value
    }
}
