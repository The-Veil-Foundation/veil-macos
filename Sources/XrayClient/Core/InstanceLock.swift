// macOS-only: single-machine resource ownership for the desktop app.
#if os(macOS)
import AppKit
import Foundation

/// Claims ownership of the machine-wide resources Veil touches — system proxy,
/// TUN helper, and the local MCP socket — so a second instance launched beside
/// a running Veil (e.g. a dev build or `swift run XrayClient`) does not treat
/// the live connection as crash leftovers and tear it down.
///
/// Uses an advisory `flock` lock file so the kernel releases it immediately on
/// crash or `SIGKILL`, leaving crash recovery intact. Also checks for an
/// already-running `Veil.app` bundle so older builds that predate the lock
/// file are still respected.
final class InstanceLock: @unchecked Sendable {
    static let knownBundleIdentifiers: [String] = ["dev.local.veil", "org.veil.app"]

    private var fd: Int32 = -1

    /// True when this process acquired the primary-instance lock.
    var isPrimary: Bool { fd >= 0 }

    /// Attempts to become the primary Veil instance.
    @discardableResult
    func acquire(
        at lockURL: URL = InstanceLock.defaultURL,
        hasRunningApp: () -> Bool = InstanceLock.otherBundledInstanceRunning
    ) -> Bool {
        guard fd < 0 else { return true }
        if hasRunningApp() { return false }

        let dir = lockURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let opened = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard opened >= 0 else { return false }

        if flock(opened, LOCK_EX | LOCK_NB) != 0 {
            close(opened)
            return false
        }

        // Re-check after acquiring the flock to close the race window where
        // an older bundled build finished launching just before us.
        if hasRunningApp() {
            flock(opened, LOCK_UN)
            close(opened)
            return false
        }

        fd = opened
        return true
    }

    func release() {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    deinit {
        release()
    }

    static var defaultURL: URL {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                appropriateFor: nil, create: true))
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("XrayClient/instance.lock")
    }

    static func otherBundledInstanceRunning() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        var ids = Set(knownBundleIdentifiers)
        if let own = Bundle.main.bundleIdentifier, !own.isEmpty {
            ids.insert(own)
        }
        return ids.contains { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .contains { $0.processIdentifier != me }
        }
    }
}
#endif
