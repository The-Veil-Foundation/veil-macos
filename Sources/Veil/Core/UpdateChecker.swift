// macOS-only: the update flow replaces an .app bundle on disk.
#if os(macOS)
import Foundation
import AppKit
import Observation

/// Checks GitHub for a newer Veil release, downloads it and swaps the bundle.
///
/// Veil ships outside the App Store and is signed ad-hoc, so there is no
/// developer ID to hang Sparkle's EdDSA appcast off. The releases API is the
/// distribution channel that already exists — the tag, the notes and the app
/// archive are all published by `release.yml` — so this reads that directly
/// rather than adding a second one that could drift out of sync.
@MainActor
@Observable
final class UpdateChecker {

    /// `owner/repo` the releases are published from.
    nonisolated static let repository = "The-Veil-Foundation/veil-macos"

    /// Edge-cached update proxy (see `worker/`). Keeps users behind shared VPN
    /// exit IPs from hitting GitHub's 60 req/hr limit and records only
    /// anonymous `(version, macOS major, arch)` counts — no IP or device ID.
    /// Falls back directly to the GitHub Releases API if unreachable.
    nonisolated static let proxyLatestURL = URL(string: "https://veil-updates.faustyu.xyz/latest")!
    nonisolated static var githubLatestURL: URL {
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }

    /// Minimal, non-identifying User-Agent sent on update checks:
    /// `Veil/<version> (macOS <major>; <arch>)`.
    nonisolated static var updateUserAgent: String {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #if arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "arm64"
        #endif
        return "Veil/\(AppVersion.current) (macOS \(major); \(arch))"
    }

    /// The asset `release.yml` attaches to every tag. The Intel archive carries
    /// its architecture in the name, and the updater has to fetch the build it
    /// can actually run: installing the arm64 app on an Intel Mac produces
    /// "this application is not supported on this Mac" on the next launch.
    #if arch(x86_64)
    nonisolated static let assetName = "Veil-x86_64.app.zip"
    #else
    nonisolated static let assetName = "Veil.app.zip"
    #endif

    /// Every published release, newest first — the changelog as it is actually
    /// maintained, since `release.yml` fills each release body from CHANGELOG.md.
    nonisolated static var releasesURL: URL {
        URL(string: "https://github.com/\(repository)/releases")!
    }

    struct Release: Equatable, Sendable {
        var version: String          // "1.6.0" — the tag without its leading v
        var notes: String            // release body, Markdown as published
        var downloadURL: URL
        var downloadSize: Int64
        /// SHA-256 of the asset, as GitHub publishes it (`sha256:<hex>`),
        /// normalized to bare lowercase hex. Nil on releases that predate the
        /// field.
        var sha256: String?
        var pageURL: URL
        var publishedAt: Date?
    }

    /// How far the download has got. `total` is 0 while the server has not
    /// said how big the asset is, which is what the bar reads as indeterminate.
    struct DownloadProgress: Equatable, Sendable {
        var received: Int64
        var total: Int64
        /// Bytes per second, once there have been two readings to compare.
        var bytesPerSecond: Double?
        /// How long the rest should take at that rate.
        var secondsRemaining: TimeInterval?

        var fraction: Double? {
            guard total > 0 else { return nil }
            return min(1, Double(received) / Double(total))
        }
    }

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(DownloadProgress)
        case readyToInstall(Release)
        case failed(String)
        /// An install that ran after the app quit and did not land. Kept apart
        /// from `failed` because the two are answered differently: a failed
        /// check is retried, a failed install is read about.
        case installFailed(String)
    }

    private(set) var phase: Phase = .idle
    /// True when the user asked for the check, which is what decides whether a
    /// "you're up to date" answer is worth a window.
    private(set) var isUserInitiated = false

    /// Set by the settings toggle: check on launch and once a day after that.
    var automaticallyChecks: Bool {
        get {
            access(keyPath: \.automaticallyChecks)
            return defaults.bool(forKey: Keys.automatic)
        }
        set {
            withMutation(keyPath: \.automaticallyChecks) {
                defaults.set(newValue, forKey: Keys.automatic)
            }
        }
    }

    /// Set by the update window's checkbox: download and install without asking
    /// again. Only ever turned on deliberately.
    var automaticallyInstalls: Bool {
        get {
            access(keyPath: \.automaticallyInstalls)
            return defaults.bool(forKey: Keys.autoInstall)
        }
        set {
            withMutation(keyPath: \.automaticallyInstalls) {
                defaults.set(newValue, forKey: Keys.autoInstall)
            }
        }
    }

    private(set) var lastCheck: Date? {
        get {
            access(keyPath: \.lastCheck)
            return defaults.object(forKey: Keys.lastCheck) as? Date
        }
        set {
            withMutation(keyPath: \.lastCheck) {
                defaults.set(newValue, forKey: Keys.lastCheck)
            }
        }
    }

    /// Called when a background check finds an update that should be presented
    /// to the user (either ready to review or actively downloading).
    var onPresentUpdate: (() -> Void)?

    /// The release currently on offer, if any.
    var pendingRelease: Release? {
        switch phase {
        case .available(let release), .readyToInstall(let release): return release
        default: return nil
        }
    }

    var isChecking: Bool {
        if case .checking = phase { return true }
        return false
    }

    var isDownloading: Bool {
        if case .downloading = phase { return true }
        return false
    }

    private enum Keys {
        static let automatic = "update.automatic"
        static let autoInstall = "update.autoInstall"
        static let skipped = "update.skippedVersion"
        static let lastCheck = "update.lastCheck"
    }

    @ObservationIgnored private let defaults: UserDefaults
    private var downloadedArchive: URL?
    private var checkTask: Task<Void, Never>?
    private var downloadTask: Task<URL, Error>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Checking for updates is the expected default for an app distributed
        // as a zip; it is a HEAD-sized request once a day.
        if defaults.object(forKey: Keys.automatic) == nil {
            defaults.set(true, forKey: Keys.automatic)
        }
    }

    // MARK: - Checking

    /// Runs a silent check when the app starts, if automatic checks are on.
    /// Unlike `checkInBackgroundIfDue`, this is not throttled by the 24-hour
    /// interval because `startUp()` only runs once per process launch.
    func checkOnLaunch() {
        guard automaticallyChecks else { return }
        Task { await check(userInitiated: false) }
    }

    /// Runs a check at most once a day. Called by the periodic background
    /// refresh while the app stays open in the menu bar.
    func checkInBackgroundIfDue() {
        guard automaticallyChecks else { return }
        if let last = lastCheck, Date().timeIntervalSince(last) < 24 * 3600 { return }
        Task { await check(userInitiated: false) }
    }

    /// Asks GitHub what the newest release is.
    ///
    /// A background check that finds nothing stays silent; one the user asked
    /// for always reports, including "you already have the newest build",
    /// because silence there reads as a broken button.
    func check(userInitiated: Bool) async {
        // Never interrupt an active download or discard a staged archive.
        switch phase {
        case .downloading, .readyToInstall:
            return
        default:
            break
        }
        // Coalesce concurrent checks (e.g. user clicks Check Now while the
        // launch check is still in flight) instead of clobbering state.
        if let existing = checkTask {
            if userInitiated { isUserInitiated = true }
            await existing.value
            return
        }
        isUserInitiated = userInitiated
        let task = Task { await performCheck() }
        checkTask = task
        await task.value
        checkTask = nil
    }

    private func performCheck() async {
        phase = .checking
        do {
            let release = try await fetchLatest()
            guard let release else {
                phase = .upToDate
                lastCheck = Date()
                return
            }
            lastCheck = Date()
            if !isUserInitiated, skippedVersion == release.version {
                phase = .idle
                return
            }
            phase = .available(release)
            if automaticallyInstalls {
                // Start downloading asynchronously so callers (e.g. UpdateAlert)
                // can immediately open the update window and show progress,
                // instead of blocking silently until the archive finishes.
                startDownloadIfAvailable()
            }
            if !isUserInitiated {
                onPresentUpdate?()
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// The newest release, or nil when it is not newer than what is running.
    private func fetchLatest() async throws -> Release? {
        let data: Data
        let pingTracker = UpdatePingTracker(defaults: defaults)
        let pingPeriods = UpdatePingTracker.periods(for: Date())
        let pingHeader = pingTracker.pendingHeader(for: pingPeriods)
        if let proxied = try? await fetchLatestData(
            from: Self.proxyLatestURL,
            timeout: 10,
            pingHeader: pingHeader
        ) {
            if pingHeader != nil {
                pingTracker.markCounted(pingPeriods)
            }
            data = proxied
        } else {
            data = try await fetchLatestData(from: Self.githubLatestURL, timeout: 20)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UpdateError.network("Unreadable answer from GitHub")
        }

        let tag = (json["tag_name"] as? String) ?? ""
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard !version.isEmpty else { throw UpdateError.network("Release has no tag") }
        guard Self.isNewer(version, than: AppVersion.current) else { return nil }

        let assets = (json["assets"] as? [[String: Any]]) ?? []
        guard let asset = assets.first(where: { ($0["name"] as? String) == Self.assetName }),
              let urlString = asset["browser_download_url"] as? String,
              let url = URL(string: urlString) else {
            throw UpdateError.noAsset(version)
        }

        var published: Date?
        if let raw = json["published_at"] as? String {
            published = ISO8601DateFormatter().date(from: raw)
        }
        let page = (json["html_url"] as? String)
            .flatMap(URL.init(string:))
            ?? URL(string: "https://github.com/\(Self.repository)/releases")!

        return Release(version: version,
                       notes: (json["body"] as? String) ?? "",
                       downloadURL: url,
                       downloadSize: Int64((asset["size"] as? Int) ?? 0),
                       sha256: UpdateIntegrity.expectedDigest(from: asset["digest"] as? String),
                       pageURL: page,
                       publishedAt: published)
    }

    private func fetchLatestData(
        from url: URL,
        timeout: TimeInterval,
        pingHeader: String? = nil
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(Self.updateUserAgent, forHTTPHeaderField: "User-Agent")
        if let pingHeader {
            request.setValue(pingHeader, forHTTPHeaderField: UpdatePingTracker.headerName)
        }
        request.timeoutInterval = timeout

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.network("No response from update server")
        }
        guard http.statusCode == 200 else {
            throw UpdateError.network("Update server answered \(http.statusCode)")
        }
        return data
    }

    // MARK: - Downloading

    func download() async {
        guard case .available(let release) = phase else { return }
        await performDownload(release)
    }

    private func startDownloadIfAvailable() {
        guard case .available(let release) = phase, downloadTask == nil else { return }
        phase = .downloading(DownloadProgress(received: 0, total: release.downloadSize))
        Task { await performDownload(release) }
    }

    private func performDownload(_ release: Release) async {
        guard downloadTask == nil else { return }
        if case .downloading = phase {
            // Already transitioned synchronously by startDownloadIfAvailable().
        } else {
            phase = .downloading(DownloadProgress(received: 0, total: release.downloadSize))
        }

        let task = Task { try await downloadArchive(release) }
        downloadTask = task
        defer { downloadTask = nil }

        do {
            let archive = try await task.value
            downloadedArchive = archive
            phase = .readyToInstall(release)
            if automaticallyInstalls { install() }
        } catch {
            // A cancelled download is a choice, not a failure: go back to the
            // offer so the button reads "Install Update" again.
            if isCancellation(error) {
                phase = .available(release)
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Stops a download in progress. The partial file is dropped by URLSession.
    func cancelDownload() {
        downloadTask?.cancel()
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private func downloadArchive(_ release: UpdateChecker.Release) async throws -> URL {
        // The rate is kept here rather than in the view: the readings arrive
        // faster than any bar can be redrawn, and smoothing them is the
        // difference between a speed and a flicker.
        let meter = RateMeter()
        let temp = try await ProgressiveDownload.download(from: release.downloadURL) {
            [weak self] received, expected in
            let total = expected > 0 ? expected : release.downloadSize
            let reading = meter.read(received: received, total: total)
            Task { @MainActor in
                guard let self, case .downloading = self.phase else { return }
                self.phase = .downloading(
                    DownloadProgress(received: received,
                                     total: total,
                                     bytesPerSecond: reading.bytesPerSecond,
                                     secondsRemaining: reading.secondsRemaining))
            }
        }
        // The downloader hands back a file it does not clean up, so it is moved
        // somewhere we own before anything else touches it.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VeilUpdate-\(release.version)", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destination = dir.appendingPathComponent(Self.assetName)
        try FileManager.default.moveItem(at: temp, to: destination)
        // The archive is about to have its quarantine flag removed and be
        // copied over the running app. Check it against the digest GitHub
        // publishes before any of that happens.
        if let digest = release.sha256 {
            do {
                try UpdateIntegrity.verify(file: destination, expected: digest)
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw UpdateError.integrity(error.localizedDescription)
            }
        }
        return destination
    }

    // MARK: - Installing

    /// Unpacks the archive and hands the swap to a detached script.
    ///
    /// The bundle being replaced is the one running this code, so the move
    /// cannot happen in-process: the script waits for this process to exit,
    /// swaps the directories, and launches the new build.
    func install() {
        guard let archive = downloadedArchive, let release = pendingRelease else { return }
        let target = Bundle.main.bundleURL
        // Checked before anything is unpacked and long before the app quits:
        // once it has, a swap that cannot work has nobody left to report to,
        // which is how an update used to end in the app simply closing.
        if let blocker = UpdateInstaller.blocker(for: target) {
            phase = .failed(Self.explain(blocker, at: target))
            return
        }
        do {
            let staged = try unpack(archive)
            let script = try writeInstallScript(newBundle: staged, target: target,
                                                version: release.version)
            // The verdict of the previous attempt must not be mistaken for
            // this one's when the app comes back.
            UpdateInstaller.clearLog(at: UpdateInstaller.logPath)
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/bash")
            task.arguments = [script.path]
            try task.run()
            // The script blocks until this pid is gone, so quitting is the
            // signal that the bundle is free to replace.
            NSApplication.shared.terminate(nil)
        } catch {
            phase = .failed("\(release.version): \(error.localizedDescription)")
        }
    }

    /// What to tell the user about a bundle that cannot be replaced.
    private static func explain(_ blocker: UpdateInstaller.Blocker, at url: URL) -> String {
        switch blocker {
        case .translocated:
            return "macOS is running Veil from a read-only copy of itself, so an "
                + "update would replace nothing. Move Veil to your Applications "
                + "folder, open it from there, and try again."
        case .notWritable:
            return "Veil cannot replace itself at \(url.path) — that folder is not "
                + "writable. Move Veil to your Applications folder and try again."
        case .notABundle:
            return "Veil is not running from an application bundle, so it cannot "
                + "update itself. Download the new version from the releases page."
        }
    }

    /// Reports an install that ran after the app quit and failed.
    ///
    /// The swap happens with nothing of ours running, so the log it leaves is
    /// the only way the next launch learns that the update never landed.
    /// Reading the verdict clears it, so one failure is reported once.
    ///
    /// - Returns: true when there was a failure to show.
    @discardableResult
    func reportPreviousInstall() -> Bool {
        let path = UpdateInstaller.logPath
        let outcome = UpdateInstaller.lastOutcome(logPath: path)
        guard outcome != .none else { return false }
        UpdateInstaller.clearLog(at: path)
        guard case .failed(let reason) = outcome else { return false }
        phase = .installFailed(reason)
        return true
    }

    /// Unzips the asset and returns the `.app` inside it.
    private func unpack(_ archive: URL) throws -> URL {
        let unpacked = archive.deletingLastPathComponent()
            .appendingPathComponent("unpacked", isDirectory: true)
        try? FileManager.default.removeItem(at: unpacked)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, unpacked.path]
        unzip.standardOutput = Pipe()
        unzip.standardError = Pipe()
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationStatus == 0 else {
            throw UpdateError.install("Could not unpack the download")
        }

        let contents = try FileManager.default.contentsOfDirectory(
            at: unpacked, includingPropertiesForKeys: nil)
        guard let app = contents.first(where: { $0.pathExtension == "app" }) else {
            throw UpdateError.install("The download contained no application")
        }
        // A file fetched over the network carries a quarantine flag, and an
        // ad-hoc signature has no notarisation to clear it. Left in place it
        // makes the new build refuse to launch.
        let clear = Process()
        clear.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        clear.arguments = ["-dr", "com.apple.quarantine", app.path]
        clear.standardError = Pipe()
        try? clear.run()
        clear.waitUntilExit()
        return app
    }

    private func writeInstallScript(newBundle: URL, target: URL,
                                    version: String) throws -> URL {
        // The staging directory is named rather than derived from the bundle's
        // path: `rm -rf` on a computed parent is one wrong assumption away
        // from deleting something that was never ours.
        let staging = newBundle.deletingLastPathComponent()
            .deletingLastPathComponent()
        let script = UpdateInstaller.script(
            pid: ProcessInfo.processInfo.processIdentifier,
            newBundle: newBundle,
            target: target,
            logPath: UpdateInstaller.logPath,
            expectedVersion: version,
            staging: staging.lastPathComponent.hasPrefix("VeilUpdate-") ? staging : nil)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-install-\(UUID().uuidString).sh")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: url.path)
        return url
    }

    // MARK: - Dismissal

    /// Never offer this version again.
    func skipPending() {
        if let release = pendingRelease {
            defaults.set(release.version, forKey: Keys.skipped)
        }
        phase = .idle
    }

    /// Ask again on the next scheduled check.
    func remindLater() {
        phase = .idle
    }

    func dismiss() {
        phase = .idle
    }

    private var skippedVersion: String? {
        defaults.string(forKey: Keys.skipped)
    }

    // MARK: - Version comparison

    /// True when `candidate` sorts after `current`. Both are dotted numbers,
    /// with anything non-numeric (a `-dev` suffix on an unbundled build) read
    /// as zero, so a development build always sees a release as newer.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = numbers(candidate), b = numbers(current)
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    private static func numbers(_ version: String) -> [Int] {
        version.split(separator: ".").map { component in
            Int(component.prefix { $0.isNumber }) ?? 0
        }
    }

    enum UpdateError: LocalizedError {
        case network(String)
        case noAsset(String)
        case integrity(String)
        case install(String)

        var errorDescription: String? {
            switch self {
            case .network(let message): return message
            case .noAsset(let version): return "Release \(version) has no \(UpdateChecker.assetName)"
            case .integrity(let message): return message
            case .install(let message): return message
            }
        }
    }
}

/// Keeps the transfer rate across callbacks that arrive off the main actor.
private final class RateMeter: @unchecked Sendable {
    struct Reading {
        var bytesPerSecond: Double?
        var secondsRemaining: TimeInterval?
    }

    private let lock = NSLock()
    private var rate = TransferRate()

    func read(received: Int64, total: Int64) -> Reading {
        lock.lock(); defer { lock.unlock() }
        let speed = rate.record(received: received,
                                at: Date().timeIntervalSinceReferenceDate)
        return Reading(bytesPerSecond: speed,
                       secondsRemaining: rate.secondsRemaining(received: received,
                                                               total: total))
    }
}
#endif
