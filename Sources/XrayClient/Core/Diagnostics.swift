import Foundation
#if os(macOS)
import VeilHelperKit
#endif

/// Builds the "Export diagnostics" report.
///
/// The point of the button is that a user can paste the result into an issue
/// without having to read it first, so everything that could identify them or
/// let someone else use their subscription is removed here rather than left to
/// the reader: URLs keep only their host, HWIDs become fingerprints, and the
/// log text goes through the same redaction as everything else.
@MainActor
enum Diagnostics {

    /// Maximum number of trailing log lines included per log section so an
    /// exported report stays pasteable into a GitHub issue.
    static let maxLogLines = 200

    #if os(macOS)
    /// Snapshot of host-level macOS probes so `Diagnostics.report` can be
    /// exercised deterministically in tests without touching XPC or binaries.
    struct HostSnapshot: Sendable {
        var helperVeilCoreVersion: String?
        var helperInstalled: Bool
        var helperProtocol: Int?
        var tunnelUp: Bool
        var nativeCoreRunning: Bool
        var nativeCoreLog: String?
        var physicalInterface: String?
        var veilCoreVersion: String?
        var keychainAvailable: Bool = false

        static func live() -> HostSnapshot {
            let coreStatus = PrivilegedHelper.isInstalled
                ? TunManager.nativeCoreStatus
                : (running: false, log: nil)
            let helperCoreURL = URL(fileURLWithPath: VeilHelperInfo.veilCorePath)
            let helperCoreVer = FileManager.default.isExecutableFile(atPath: helperCoreURL.path)
                ? CoreBinary.version(at: helperCoreURL)
                : nil
            return HostSnapshot(
                helperVeilCoreVersion: helperCoreVer,
                helperInstalled: PrivilegedHelper.isInstalled,
                helperProtocol: PrivilegedHelper.installedVersion,
                tunnelUp: PrivilegedHelper.tunnelIsUp,
                nativeCoreRunning: coreStatus.running,
                nativeCoreLog: coreStatus.log,
                physicalInterface: PhysicalInterface.current()?.name,
                veilCoreVersion: CoreBinary.locate("veil-core").flatMap { CoreBinary.version(at: $0) },
                keychainAvailable: Keychain.isAvailable
            )
        }
    }

    static func collect(store: ServerStore, connection: ConnectionManager) async -> String {
        let host = await Task.detached(priority: .utility) { HostSnapshot.live() }.value
        // Read the UI buffer only after collecting host data. A clear during
        // collection must invalidate both copies of the old log.
        return report(store: store, connection: connection, logText: connection.logs, host: host)
    }

    static func report(store: ServerStore,
                       connection: ConnectionManager? = nil,
                       logText: String = "",
                       host: HostSnapshot) -> String {
        render(store: store, connection: connection, logText: logText, host: host)
    }
    #else
    static func report(store: ServerStore, logText: String = "") -> String {
        render(store: store, logText: logText)
    }
    #endif

    #if os(macOS)
    private static func render(store: ServerStore,
                               connection: ConnectionManager?,
                               logText: String,
                               host: HostSnapshot) -> String {
        var lines: [String] = []

        lines.append("# Veil diagnostics")
        lines.append("generated: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("")

        lines.append("## Build")
        lines.append("app: Veil \(AppVersion.current) (\(architecture))")
        lines.append("os: \(DeviceInfo.osName) \(DeviceInfo.osVersion)")
        lines.append("model: \(DeviceInfo.model)")
        lines.append("hwid: \(Redaction.fingerprint(DeviceID.hwid))")
        lines.append("keychain: \(host.keychainAvailable ? "available" : "unavailable")")
        lines.append("veil-core: \(host.veilCoreVersion ?? "unavailable")")
        if host.helperInstalled {
            lines.append("helper veil-core: \(host.helperVeilCoreVersion ?? "unavailable")")
        }
        lines.append("")

        if let connection {
            lines.append("## Connection")
            lines.append("state: \(connection.state.label)")
            lines.append("mode: \(connection.mode.rawValue)")
            let cores = connection.runningCores.map(\.name)
            lines.append("running cores: \(cores.isEmpty ? "none" : cores.joined(separator: ", "))")
            if let activeID = connection.activeServerID,
               let server = store.server(withID: activeID) {
                var shape = "\(server.proto.rawValue) / \(server.network.rawValue) / \(server.security.rawValue)"
                if server.isBalancer {
                    shape += " (balancer \((server.alternates?.count ?? 0) + 1))"
                }
                lines.append("active node: \(shape)")
            }
            if let since = connection.connectedSince {
                let seconds = max(0, Int(Date().timeIntervalSince(since)))
                lines.append("uptime: \(seconds)s")
            }
            lines.append("physical interface: \(host.physicalInterface ?? "none")")
            lines.append("")
        }

        lines.append("## Settings")
        lines.append("mode: \(store.settings.mode.rawValue)")
        lines.append("native tun: \(store.settings.useNativeTun)")
        lines.append("tun stack: \(store.settings.tunStack.isEmpty ? "auto (gvisor)" : store.settings.tunStack)")
        lines.append("strict route: \(store.settings.tunStrictRoute)")
        lines.append("ipv6: \(store.settings.ipv6Enabled)")
        lines.append("dns in tunnel: \(store.settings.dns.enabled) (fake-ip: \(store.settings.dns.fakeIPEnabled))")
        lines.append("socks port: \(store.settings.socksPort)")
        lines.append("http port: \(store.settings.httpPort)")
        lines.append("log level: \(store.settings.logLevel.rawValue)")
        lines.append("ping mode: \(store.settings.pingMode.rawValue)")
        lines.append("balancer strategy: \(store.settings.balancerStrategy.rawValue)")
        lines.append("groups: \(store.settings.serverGroups.count)")
        lines.append("community lists: \(store.settings.communityLists.count)")
        appendCommonSettings(store, into: &lines)

        lines.append("## Helper")
        lines.append("installed: \(host.helperInstalled)")
        lines.append("protocol: \(host.helperProtocol.map(String.init) ?? "unreachable") "
                     + "(app expects \(VeilHelperInfo.protocolVersion))")
        lines.append("tunnel up: \(host.tunnelUp)")
        lines.append("native core running: \(host.nativeCoreRunning)")
        lines.append("")

        appendSubscriptionsAndProtocols(store, into: &lines)

        let secrets = knownSecrets(store)
        let trimmedAppLog = tailLines(ConnectionManager.withoutANSI(logText), maxLines: maxLogLines)
        if !trimmedAppLog.isEmpty {
            lines.append("## Log (redacted)")
            lines.append(Redaction.text(trimmedAppLog, knownSecrets: secrets))
            lines.append("")
        }
        // The helper tail is independent of the UI buffer. Once cleared,
        // export only new lines collected through the window's cursor.
        if (connection?.logClearGeneration ?? 0) == 0, let rawCoreLog = host.nativeCoreLog {
            let cleanedCoreLog = tailLines(ConnectionManager.withoutANSI(rawCoreLog), maxLines: maxLogLines)
            if !cleanedCoreLog.isEmpty && !trimmedAppLog.contains(cleanedCoreLog) {
                lines.append("## Native core log (redacted)")
                lines.append(Redaction.text(cleanedCoreLog, knownSecrets: secrets))
            }
        }

        // Belt and braces: the whole report goes through redaction as well, so
        // a field added later cannot leak by being forgotten here.
        return Redaction.text(lines.joined(separator: "\n"),
                              knownSecrets: secrets)
    }
    #else
    private static func render(store: ServerStore, logText: String) -> String {
        var lines: [String] = []

        lines.append("# Veil diagnostics")
        lines.append("generated: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("")

        lines.append("## Build")
        lines.append("app: Veil \(AppVersion.current) (\(architecture))")
        lines.append("os: \(DeviceInfo.osName) \(DeviceInfo.osVersion)")
        lines.append("model: \(DeviceInfo.model)")
        lines.append("hwid: \(Redaction.fingerprint(DeviceID.hwid))")
        lines.append("keychain: \(Keychain.isAvailable ? "available" : "unavailable")")
        lines.append("")

        lines.append("## Settings")
        lines.append("mode: network extension")
        lines.append("mtu: \(store.settings.tunnelMTU)")
        lines.append("ipv6: \(store.settings.ipv6Enabled)")
        lines.append("dns in tunnel: \(store.settings.dns.enabled) (fake-ip: \(store.settings.dns.fakeIPEnabled))")
        lines.append("groups: \(store.settings.serverGroups.count)")
        lines.append("community lists: \(store.settings.communityLists.count)")
        appendCommonSettings(store, into: &lines)

        appendSubscriptionsAndProtocols(store, into: &lines)

        let secrets = knownSecrets(store)
        let trimmed = tailLines(logText, maxLines: maxLogLines)
        if !trimmed.isEmpty {
            lines.append("## Log (redacted)")
            lines.append(Redaction.text(trimmed, knownSecrets: secrets))
        }

        return Redaction.text(lines.joined(separator: "\n"),
                              knownSecrets: secrets)
    }
    #endif

    private static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    private static func appendCommonSettings(_ store: ServerStore, into lines: inout [String]) {
        lines.append("routing preset: \(store.settings.routingPreset.rawValue)")
        lines.append("custom rules: \(store.settings.customRules.count)")
        lines.append("block ads: \(store.settings.blockAds)")
        lines.append("geo source: \(store.settings.geoSource.rawValue)")
        lines.append("auto-update: \(store.settings.autoUpdateSubscriptions) "
                     + "every \(store.settings.autoUpdateIntervalHours)h")
        lines.append("send hwid: \(store.settings.sendHwid)")
        lines.append("user-agent override: \(store.settings.userAgentOverride.isEmpty ? "no" : "yes")")
        lines.append("")
    }

    private static func appendSubscriptionsAndProtocols(_ store: ServerStore, into lines: inout [String]) {
        lines.append("## Subscriptions (\(store.subscriptions.count))")
        for sub in store.subscriptions {
            lines.append("- \(sub.name)")
            lines.append("  host: \(sub.url.map(Redaction.url) ?? "local")")
            lines.append("  servers: \(sub.servers.count)")
            if let format = sub.lastFormat { lines.append("  format: \(format.rawValue)") }
            if !sub.isManual { lines.append("  request as: \((sub.requestAs ?? .automatic).rawValue)") }
            if let status = sub.hwidStatus { lines.append("  hwid: \(status.rawValue)") }
            if let interval = sub.updateIntervalHours { lines.append("  panel interval: \(interval)h") }
            if let updated = sub.lastUpdated {
                lines.append("  last updated: \(ISO8601DateFormatter().string(from: updated))")
            }
            if let fraction = sub.usageFraction {
                lines.append("  traffic used: \(Int(fraction * 100))%")
            }
            if let skipped = sub.lastSkipped, !skipped.isEmpty {
                let summary = skipped.map { "\($0.label)×\($0.count)" }.joined(separator: ", ")
                lines.append("  skipped: \(summary)")
            }
        }
        lines.append("")

        lines.append("## Protocols in use")
        let counts = Dictionary(grouping: store.allServers, by: \.proto)
            .mapValues(\.count)
            .sorted { $0.key.rawValue < $1.key.rawValue }
        for (proto, count) in counts {
            lines.append("\(proto.rawValue): \(count)")
        }
        lines.append("")
    }

    /// Keeps at most the last `maxLines` non-empty trailing lines of a log.
    static func tailLines(_ text: String, maxLines: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxLines > 0 else { return "" }
        let all = trimmed.split(separator: "\n", omittingEmptySubsequences: false)
        guard all.count > maxLines else { return trimmed }
        let omitted = all.count - maxLines
        return "[... \(omitted) earlier lines omitted ...]\n"
            + all.suffix(maxLines).joined(separator: "\n")
    }

    /// Literal values that must never appear in the output, whatever produced
    /// them: subscription URLs, HWIDs and per-server credentials.
    private static func knownSecrets(_ store: ServerStore) -> [String] {
        var secrets: [String] = [DeviceID.hwid]
        for sub in store.subscriptions {
            if let url = sub.url { secrets.append(url) }
            secrets.append(DeviceID.hwid(for: sub.id))
        }
        for server in store.allServers {
            secrets.append(contentsOf: [server.uuid, server.password,
                                        server.privateKey, server.presharedKey,
                                        server.publicKey, server.obfsPassword]
                .compactMap { $0 })
        }
        return secrets
    }
}
