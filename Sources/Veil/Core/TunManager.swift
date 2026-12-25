// macOS-only: this file drives TUN mode through the privileged helper. The iOS
// build runs Xray in-process inside the NetworkExtension instead (see
// ios/Tunnel) and needs none of it.
#if os(macOS)
import Foundation
import VeilHelperKit

/// Drives TUN (full-traffic) mode.
///
enum TunManager {

    enum TunError: LocalizedError {
        case missingResource(String)
        case scriptFailed(String)
        case installFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingResource(let r): return "Missing bundled resource: \(r)"
            case .scriptFailed(let m):    return "TUN command failed: \(m)"
            case .installFailed(let m):   return "Helper install failed: \(m)"
            }
        }
    }

    // MARK: - Helper installation

    /// True when the helper is installed, reachable, and speaks this build's
    /// protocol version.
    static var isHelperInstalled: Bool { PrivilegedHelper.isReady }

    /// Installs (or upgrades) the helper. Shows ONE macOS admin prompt.
    ///
    /// The installer also pins this exact app binary as the only client the
    /// helper will talk to, so it has to run again after the app is rebuilt or
    /// updated — an ad-hoc signature has no stable identity to pin instead.
    static func installHelper() throws {
        guard let payload = PrivilegedHelper.bundledPayloadDirectory else {
            throw TunError.missingResource("Contents/Library/VeilHelper")
        }
        let installer = payload.appendingPathComponent("install-daemon.sh")
        guard FileManager.default.fileExists(atPath: installer.path) else {
            throw TunError.missingResource("install-daemon.sh")
        }
        do {
            try runAsAdmin(["/bin/bash", installer.path,
                            payload.path, Bundle.main.bundleURL.path])
        } catch {
            throw TunError.installFailed(error.localizedDescription)
        }
    }

    /// Removes the helper, its payload and any leftovers from the old
    /// sudoers-based install (one admin prompt).
    static func uninstallHelper() {
        guard let payload = PrivilegedHelper.bundledPayloadDirectory else { return }
        let uninstaller = payload.appendingPathComponent("uninstall-daemon.sh")
        guard FileManager.default.fileExists(atPath: uninstaller.path) else { return }
        try? runAsAdmin(["/bin/bash", uninstaller.path])
    }

    static func startNativeCore(config: Data) throws {
        if !isHelperInstalled {
            try installHelper()
        }
        try PrivilegedHelper.startCore(config: config)
    }

    /// Replaces the running core's configuration — a server switch, a rule
    /// change, anything that alters the profile.
    static func reloadNativeCore(config: Data) throws {
        guard isHelperInstalled else { return try startNativeCore(config: config) }
        try PrivilegedHelper.reloadCore(config: config)
    }

    static func stopNativeCore() {
        try? PrivilegedHelper.stopCore()
    }

    /// Whether the helper says the core is up, and the tail of its log.
    static var nativeCoreStatus: (running: Bool, log: String?) {
        PrivilegedHelper.coreStatus()
    }

    /// Cleans up a tunnel left behind by a crash or a force-quit.
    static func emergencyCleanup() {
        guard PrivilegedHelper.isInstalled else { return }
        if PrivilegedHelper.coreStatus().running { stopNativeCore() }
    }

    /// Runs the installer as root via AppleScript's admin prompt. This is the
    /// only place the app asks for a password, and the only thing it ever runs
    /// this way is one of its own two bundled installer scripts.
    private static func runAsAdmin(_ argv: [String]) throws {
        let command = argv
            .map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            .joined(separator: " ")
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"\(escaped)\" with administrator privileges"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", appleScript]
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            let msg = String(data: data, encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw TunError.scriptFailed(msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
#endif
