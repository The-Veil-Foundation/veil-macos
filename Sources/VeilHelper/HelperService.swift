import Foundation
import VeilHelperKit
import os

/// The privileged side of Veil. Runs as root under launchd and answers a fixed
/// set of typed requests — it never receives a command, a path or a script.
///
/// Every method validates its input, does the work synchronously and replies
/// before returning: XPC gives each call its own queue, so there is no thread
/// hop to get wrong and the lock below is the only shared-state discipline
/// needed.
final class HelperService: NSObject, VeilHelperProtocol, @unchecked Sendable {

    private let log = Logger(subsystem: "org.veil.app.helper", category: "tunnel")
    private let lock = NSLock()

    private var core: Process?

    /// Largest a log may grow to before it is emptied in place.
    private static let logCap: UInt64 = 4 * 1024 * 1024
    /// Checks the log sizes while a tunnel runs. The cap used to be applied only
    /// when a process started, so a core left up for a week at debug level
    /// wrote until the disk said no.
    private var logGeneration = 0
    private var logTrimmer: DispatchSourceTimer?

    override init() {
        super.init()
        recoverOrphanedTunnel()
        startLogTrimmer()
    }

    private func startLogTrimmer() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        // Generous leeway: nothing depends on when exactly this runs, and it
        // should never be the reason the machine wakes up.
        timer.schedule(deadline: .now() + 300, repeating: 300, leeway: .seconds(60))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            self.trimLog(VeilHelperInfo.coreLogPath)
        }
        timer.resume()
        logTrimmer = timer
    }

    /// Empties `path` once it passes the cap. Safe while a process is writing
    /// to it: logs are opened with `O_APPEND`, so the writer's next line lands
    /// at the new end instead of leaving a hole the size of the old file.
    private func trimLog(_ path: String) {
        var info = stat()
        guard stat(path, &info) == 0, UInt64(info.st_size) > Self.logCap else { return }
        if truncate(path, 0) == 0, path == VeilHelperInfo.coreLogPath {
            logGeneration &+= 1
        }
    }

    // MARK: - VeilHelperProtocol

    func helperVersion(reply: @escaping (Int) -> Void) {
        reply(VeilHelperInfo.protocolVersion)
    }

    func startCore(config: Data, reply: @escaping (String?) -> Void) {
        lock.lock(); defer { lock.unlock() }
        if isCoreRunning() {
            return reply(restartCore(with: config))
        }
        reply(launchCore(with: config))
    }

    func reloadCore(config: Data, reply: @escaping (String?) -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard isCoreRunning() else { return reply(launchCore(with: config)) }
        reply(restartCore(with: config))
    }

    func stopCore(reply: @escaping (String?) -> Void) {
        lock.lock(); defer { lock.unlock() }
        stopCoreProcess()
        reply(nil)
    }

    func coreLogSnapshot(reply: @escaping (Data?) -> Void) {
        lock.lock(); defer { lock.unlock() }
        reply(coreLog().flatMap { try? JSONEncoder().encode($0) })
    }

    private func coreLog() -> CoreLogSnapshot? {
        let path = VeilHelperInfo.coreLogPath
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return nil }
        let size = UInt64(info.st_size)
        let length = min(size, 32 * 1024)
        let start = size - length
        do {
            try handle.seek(toOffset: start)
            let data = try handle.read(upToCount: Int(length)) ?? Data()
            return CoreLogSnapshot(file: "\(info.st_ino):\(logGeneration)", start: start, bytes: data)
        } catch { return nil }
    }

    func coreStatus(reply: @escaping (Bool, String?) -> Void) {
        lock.lock(); defer { lock.unlock() }
        reply(isCoreRunning(), lastLogLines(VeilHelperInfo.coreLogPath, count: 20))
    }

    // MARK: - Core internals

    /// Validates, writes and starts the core. Returns nil on success.
    ///
    /// The configuration arrives as bytes and is written by the helper, into a
    /// filename the helper chose: root never opens a path the app named.
    private func launchCore(with config: Data) -> String? {
        let sanitized: Data
        do {
            sanitized = try CoreConfigGuard.sanitize(config)
        } catch {
            log.error("refused core config: \(error.localizedDescription, privacy: .public)")
            return error.localizedDescription
        }
        return launchSanitizedCore(sanitized)
    }

    /// Writes a configuration that has already passed `CoreConfigGuard` and
    /// starts the core from it.
    ///
    /// Split out of `launchCore` so a restart validates the configuration
    /// once: the check walks the whole document, and a large profile made that
    /// walk a visible part of every server switch.
    private func launchSanitizedCore(_ sanitized: Data) -> String? {
        let binary = VeilHelperInfo.veilCorePath
        guard recoverNetwork() else { return "Could not restore the previous tunnel's network settings" }
        guard FileManager.default.isExecutableFile(atPath: binary) else {
            return "The routing core is not installed alongside the helper. Reinstall it in Settings."
        }

        guard writeRootOwned(sanitized, to: VeilHelperInfo.coreConfigPath) else {
            return "Could not write the core configuration"
        }
        guard ensureWorkingDirectory() else {
            return "Could not create the core working directory"
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["run", "-c", VeilHelperInfo.coreConfigPath]
        process.environment = ["VEIL_TUN_RECOVERY": VeilHelperInfo.recoveryPath]
        process.terminationHandler = { [weak self] child in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.core === child else { return }
            self.core = nil
            TunnelState.clear()
            _ = self.recoverNetwork()
        }
        attachLog(VeilHelperInfo.coreLogPath, to: process)
        let beforeStart = coreLog()?.cursor
        let devicesBefore = NetworkOps.tunnelDevices()
        do {
            try process.run()
        } catch {
            log.error("core failed to start: \(error.localizedDescription, privacy: .public)")
            return "The routing core could not be started: \(error.localizedDescription)"
        }

        TunnelState(corePID: process.processIdentifier).save()
        // A configuration the core rejects is fatal within milliseconds, so a
        // short wait turns "it is not working" into the core's own message.
        if !survivesStartup(process, newDeviceSince: devicesBefore) {
            TunnelState.clear()
            _ = recoverNetwork()
            let lines = beforeStart.flatMap { coreLog()?.lines(after: $0, limit: 3) } ?? []
            let detail = lines.isEmpty ? "" : ": " + lines.joined(separator: "\n")
            return "The routing core exited on startup\(detail)"
        }

        core = process
        log.info("routing core up (pid \(process.processIdentifier, privacy: .public))")
        return nil
    }

    /// Validate the replacement before stopping the running core.
    private func restartCore(with config: Data) -> String? {
        let sanitized: Data
        do {
            sanitized = try CoreConfigGuard.sanitize(config)
        } catch {
            return error.localizedDescription
        }
        stopCoreProcess()
        return launchSanitizedCore(sanitized)
    }

    private func stopCoreProcess() {
        if let process = core, process.isRunning {
            process.terminate()
            _ = waitForExit(process, timeout: 5)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        core = nil
        TunnelState.clear()
        _ = recoverNetwork()
        try? FileManager.default.removeItem(atPath: VeilHelperInfo.coreConfigPath)
        log.info("routing core down")
    }

    private func isCoreRunning() -> Bool { core?.isRunning == true }

    /// True when the core is up.
    ///
    /// The tunnel device the core creates is the first signal: it appears
    /// within a few hundred milliseconds of a good start, so watching for it
    /// beats sitting out a fixed delay. It is not the last signal, though —
    /// the interface is created *before* the routes that make it useful are
    /// installed, and a core that fails on `auto_route` is still alive and
    /// still holding a `utunN` at that instant. So the answer is the routing
    /// table, and the device only starts a short grace period as the backstop
    /// for a configuration that does not take the default route.
    ///
    /// The table is what makes a server switch quick: sitting out the whole
    /// grace period regardless is a second of nothing on every reconnect.
    private func survivesStartup(_ process: Process, newDeviceSince before: Set<String>) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        var device: String?
        var confirmBy: Date?
        var lastRouteCheck = Date.distantPast
        while Date() < deadline {
            if !process.isRunning { return false }
            if device == nil, let new = NetworkOps.tunnelDevices().subtracting(before).first {
                device = new
                confirmBy = min(Date().addingTimeInterval(1), deadline)
            }
            if let device, Date().timeIntervalSince(lastRouteCheck) >= 0.15 {
                // Reading the route table forks `route`, so it runs a few
                // times a second rather than on every 50 ms tick.
                lastRouteCheck = Date()
                if NetworkOps.routesTrafficThrough(device) { return true }
            }
            if let confirmBy, Date() >= confirmBy { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if device == nil {
            // Still running but no device of its own: unusual, and not worth
            // calling a failure — the core is alive and says why in its log.
            log.info("core is up but no new tunnel device appeared")
        }
        return process.isRunning
    }

    private func waitForExit(_ process: Process, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !process.isRunning { return true }
            // 20 ms: a switch restarts the core, and every tick of this loop
            // is time the user spends waiting for the new one.
            Thread.sleep(forTimeInterval: 0.02)
        }
        return !process.isRunning
    }

    private func ensureWorkingDirectory() -> Bool {
        let fm = FileManager.default
        let path = VeilHelperInfo.coreWorkingDirectory
        if !fm.fileExists(atPath: path) {
            guard (try? fm.createDirectory(atPath: path, withIntermediateDirectories: true,
                                           attributes: [.posixPermissions: 0o700])) != nil else {
                return false
            }
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        return true
    }

    /// Writes root-owned, 0600, replacing whatever was there.
    private func writeRootOwned(_ data: Data, to path: String) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) {
            guard (try? data.write(to: URL(fileURLWithPath: path), options: [.atomic])) != nil else {
                return false
            }
        } else {
            guard fm.createFile(atPath: path, contents: data,
                                attributes: [.posixPermissions: 0o600]) else { return false }
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        return true
    }

    /// Sends a process's output to a root-owned 0600 log beside the helper.
    private func attachLog(_ path: String, to process: Process) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            fm.createFile(atPath: path, contents: nil,
                          attributes: [.posixPermissions: 0o600])
        }
        // A log that grows without bound is its own outage. Start fresh when it
        // gets large rather than rotating: nothing here is worth keeping.
        trimLog(path)
        // Append mode, so the log can be emptied in place while the process
        // keeps writing to it.
        let descriptor = open(path, O_WRONLY | O_APPEND | O_CLOEXEC)
        if descriptor >= 0 {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            process.standardOutput = handle
            process.standardError = handle
        }
    }

    /// Last `count` non-empty lines of a log, for reporting a failure the app
    /// cannot read itself.
    private func lastLogLines(_ path: String, count: Int) -> String? {
        guard let text = HelperService.logTail(path) else { return nil }
        let lines = text.split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .suffix(count)
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n")
    }

    /// The last 32 KB of a log, decoded leniently.
    ///
    /// The app asks for the core's tail every couple of seconds while its log
    /// pane is open. Reading the whole file for that — up to the cap, megabytes
    /// at debug level — and splitting all of it into lines was the single most
    /// expensive thing the helper did.
    private static func logTail(_ path: String, bytes: UInt64 = 32 * 1024) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > bytes ? size - bytes : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        // A cut into the middle of the file starts on half a line.
        if start > 0, let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        }
        return text
    }

    /// The core knows which physical routes and DNS settings it changed.
    /// A clean shutdown removes the snapshot and needs no recovery process.
    private func recoverNetwork() -> Bool {
        guard FileManager.default.fileExists(atPath: VeilHelperInfo.recoveryPath) else { return true }
        let recover = Process()
        recover.executableURL = URL(fileURLWithPath: VeilHelperInfo.veilCorePath)
        recover.arguments = ["recover"]
        recover.environment = ["VEIL_TUN_RECOVERY": VeilHelperInfo.recoveryPath]
        do {
            try recover.run()
            recover.waitUntilExit()
            return recover.terminationStatus == 0
        } catch {
            log.error("network recovery failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func recoverOrphanedTunnel() {
        // The PID may have been reused since the helper last ran.
        if let pid = TunnelState.load()?.corePID, pid > 0 {
            var path = [CChar](repeating: 0, count: 4096)
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            if length > 0, String(decoding: path.prefix(Int(length)).map(UInt8.init(bitPattern:)), as: UTF8.self) == VeilHelperInfo.veilCorePath {
                kill(pid, SIGTERM)
                for _ in 0..<100 where kill(pid, 0) == 0 { Thread.sleep(forTimeInterval: 0.05) }
                if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            }
        }
        TunnelState.clear()
        _ = recoverNetwork()
    }
}
