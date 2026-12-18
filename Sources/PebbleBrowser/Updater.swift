import AppKit

/// Checks GitHub Releases for a newer Pebble Browser, asks, then installs it and relaunches.
///
/// A release must be tagged vX.Y.Z and carry a "Pebble-Browser.zip" asset holding
/// "Pebble Browser.app" (scripts/release.sh makes both).
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    static let repo = "kstrlx/pebble-browser"
    static let assetName = "Pebble-Browser.zip"

    @Published private(set) var status = ""
    @Published private(set) var busy = false
    private var timer: Timer?
    private var lastCheck: Date? {
        get { UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lastUpdateCheck") }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Checks at launch (at most once a day) and then every day while running.
    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated { Updater.shared.checkIfDue() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.checkIfDue() }
    }

    private func checkIfDue() {
        guard SettingsStore.shared.settings.autoUpdate else { return }
        if let lastCheck, Date().timeIntervalSince(lastCheck) < 24 * 3600 { return }
        check(userInitiated: false)
    }

    /// Looks for a newer release. `userInitiated` also reports "up to date" and errors.
    func check(userInitiated: Bool) {
        guard !busy else { return }
        busy = true
        status = "Checking…"
        Task {
            defer { busy = false }
            do {
                let release = try await latestRelease()
                lastCheck = Date()
                guard Self.isNewer(release.version, than: Self.currentVersion) else {
                    status = "Pebble \(Self.currentVersion) is up to date."
                    if userInitiated { alert("You're up to date", "Pebble \(Self.currentVersion) is the newest version.") }
                    return
                }
                status = "Pebble \(release.version) is available."
                if SettingsStore.shared.settings.skippedVersion == release.version && !userInitiated { return }
                prompt(release)
            } catch {
                status = "Couldn't check for updates: \(error.localizedDescription)"
                if userInitiated { alert("Couldn't check for updates", error.localizedDescription) }
            }
        }
    }

    // MARK: Release info

    private struct Release {
        let version: String
        let notes: String
        let asset: URL
        let page: URL?
    }

    private func latestRelease() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("PebbleBrowser/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { throw UpdateError("No releases found.") }
        let assets = json["assets"] as? [[String: Any]] ?? []
        guard let link = assets.first(where: { $0["name"] as? String == Self.assetName })?["browser_download_url"] as? String,
              let asset = URL(string: link) else { throw UpdateError("The latest release has no \(Self.assetName).") }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, notes: json["body"] as? String ?? "", asset: asset,
                       page: (json["html_url"] as? String).flatMap(URL.init(string:)))
    }

    /// Compares dotted versions number by number: 1.10.0 is newer than 1.9.2.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // MARK: Install

    private func prompt(_ release: Release) {
        let alert = NSAlert()
        alert.messageText = "Pebble \(release.version) is available"
        let notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        alert.informativeText = "You have \(Self.currentVersion). Pebble will restart to finish; your tabs reopen."
            + (notes.isEmpty ? "" : "\n\n" + String(notes.prefix(600)))
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        switch alert.runModal() {
        case .alertFirstButtonReturn: install(release)
        case .alertThirdButtonReturn: SettingsStore.shared.settings.skippedVersion = release.version
        default: break
        }
    }

    private func install(_ release: Release) {
        busy = true
        status = "Downloading Pebble \(release.version)…"
        Task {
            defer { busy = false }
            do {
                let (zip, _) = try await URLSession.shared.download(from: release.asset)
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pebble-update-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, tmp.path])
                let newApp = tmp.appendingPathComponent("Pebble Browser.app")
                // Only accept a bundle that is Pebble Browser, is the advertised version, and has a valid signature.
                guard let info = Bundle(url: newApp)?.infoDictionary,
                      info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
                      info["CFBundleShortVersionString"] as? String == release.version
                else { throw UpdateError("The download isn't a Pebble \(release.version) app.") }
                try Self.run("/usr/bin/codesign", ["--verify", "--deep", newApp.path])
                try replaceAndRelaunch(with: newApp)
            } catch {
                status = "Update failed: \(error.localizedDescription)"
                alert("Update failed", error.localizedDescription)
            }
        }
    }

    /// Swaps the new app into place (the old one goes to the Trash), then relaunches once this process quits.
    private func replaceAndRelaunch(with newApp: URL) throws {
        let current = Bundle.main.bundleURL
        let fm = FileManager.default
        var trashed: NSURL?
        try fm.trashItem(at: current, resultingItemURL: &trashed)
        do {
            try fm.moveItem(at: newApp, to: current)
        } catch {
            if let trashed = trashed as URL? { try? fm.moveItem(at: trashed, to: current) }
            throw error
        }
        let script = "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\""
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", script, current.path]
        try relaunch.run()
        NSApp.terminate(nil)
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw UpdateError("\(URL(fileURLWithPath: tool).lastPathComponent) failed (\(p.terminationStatus)).") }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    private struct UpdateError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
}
