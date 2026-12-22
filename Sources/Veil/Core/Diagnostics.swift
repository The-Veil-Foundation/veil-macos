import Foundation
#if os(macOS)
import VeilHelperKit
#endif

/// Builds the redacted "Copy diagnostics" report.
///
/// The point of the button is that a user can paste the result into a public
/// issue without having to read it first, so everything that could identify
/// them or let someone else use their subscription is stripped or aliased here:
/// URLs keep only their host (and subscription entries use report-local aliases
/// instead of provider-controlled names/hostnames), HWIDs become fingerprints,
/// custom network service names are masked, and all log text runs through
/// `Redaction.text` off the main actor.
@MainActor
enum Diagnostics {

    /// Maximum number of trailing log lines included per raw log section so an
    /// exported report stays pasteable into a GitHub issue.
    nonisolated static let maxLogLines = 200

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
        var defaultRouteInterface: String? = nil
        var primaryService: String? = nil
        var accountRole: String? = nil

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
                tunnelUp: coreStatus.running,
                nativeCoreRunning: coreStatus.running,
                nativeCoreLog: coreStatus.log,
                physicalInterface: PhysicalInterface.current()?.name,
                veilCoreVersion: CoreBinary.locate("veil-core").flatMap { CoreBinary.version(at: $0) },
                keychainAvailable: Keychain.isAvailable,
                defaultRouteInterface: SystemProxy.defaultRouteInterface(),
                primaryService: SystemProxy.primaryService(),
                accountRole: SystemProxy.accountRole()
            )
        }
    }

    private struct SubscriptionSummary: Sendable {
        var alias: String
        var serverCount: Int
        var format: String?
        var requestAs: String?
        var hwidStatus: String?
        var updateIntervalHours: Int?
        var lastUpdated: Date?
        var usageFraction: Double?
        var skippedSummary: String?
    }

    private struct ConnectionSummary: Sendable {
        var stateLabel: String
        var modeRaw: String
        var runningCores: [String]
        var activeNodeShape: String?
        var uptimeSeconds: Int?
        var degradedReason: String?
        var proxyRestoreError: String?
        var lastFailure: ConnectionManager.FailureSnapshot?
        var lifecycleEvents: [String]
        var droppedLifecycleEvents: Int
        var logClearGeneration: UInt64
        var logText: String
    }

    private struct RenderInput: Sendable {
        var generatedAt: Date
        var appVersion: String
        var arch: String
        var osName: String
        var osVersion: String
        var model: String
        var hwidFingerprint: String
        var settingsLines: [String]
        var subscriptions: [SubscriptionSummary]
        var protocolCounts: [(String, Int)]
        var connection: ConnectionSummary?
        var knownSecrets: [String]
        var nameAliases: [(String, String)]
        var host: HostSnapshot
    }

    struct CollectionOutcome: Sendable {
        let report: String
        let helperUnavailable: Bool
    }

    /// Collects host probes, renders Markdown, and runs redaction off `@MainActor`.
    /// Returns `nil` when `clearLogs()` ran while collecting so a stale report
    /// is never published to the clipboard.
    static func collectOutcome(store: ServerStore,
                               connection: ConnectionManager) async -> CollectionOutcome? {
        let startGeneration = connection.logClearGeneration
        let input = snapshotInput(store: store, connection: connection,
                                  logText: connection.logs, host: HostSnapshot(
                                      helperVeilCoreVersion: nil,
                                      helperInstalled: false,
                                      helperProtocol: nil,
                                      tunnelUp: false,
                                      nativeCoreRunning: false,
                                      nativeCoreLog: nil,
                                      physicalInterface: nil,
                                      veilCoreVersion: nil
                                  ))
        let outcome = await Task.detached(priority: .utility) { () -> CollectionOutcome in
            let host = HostSnapshot.live()
            var finalInput = input
            finalInput.host = host
            let text = render(finalInput)
            let helperUnavailable = host.helperInstalled && host.helperProtocol == nil
            return CollectionOutcome(report: text, helperUnavailable: helperUnavailable)
        }.value
        guard !Task.isCancelled, connection.logClearGeneration == startGeneration else { return nil }
        return outcome
    }

    static func collect(store: ServerStore, connection: ConnectionManager) async -> String {
        if let outcome = await collectOutcome(store: store, connection: connection) {
            return outcome.report
        }
        return report(store: store, connection: connection, logText: connection.logs,
                      host: await Task.detached(priority: .utility) { HostSnapshot.live() }.value)
    }

    static func report(store: ServerStore,
                       connection: ConnectionManager? = nil,
                       logText: String = "",
                       host: HostSnapshot) -> String {
        let input = snapshotInput(store: store, connection: connection, logText: logText, host: host)
        return render(input)
    }

    private static func snapshotInput(store: ServerStore,
                                      connection: ConnectionManager?,
                                      logText: String,
                                      host: HostSnapshot) -> RenderInput {
        var nameAliases: [(String, String)] = []
        var subscriptions: [SubscriptionSummary] = []
        for (idx, sub) in store.subscriptions.enumerated() {
            let alias = "Subscription \(idx + 1)"
            if !sub.name.isEmpty { nameAliases.append((sub.name, alias)) }
            if let rawURL = sub.url, let hostName = URLComponents(string: rawURL)?.host,
               !hostName.isEmpty {
                nameAliases.append((hostName, "sub-\(idx + 1)-host"))
            }
            let skipped = sub.lastSkipped.flatMap { list -> String? in
                guard !list.isEmpty else { return nil }
                return list.map { "\($0.label)×\($0.count)" }.joined(separator: ", ")
            }
            subscriptions.append(SubscriptionSummary(
                alias: alias,
                serverCount: sub.servers.count,
                format: sub.lastFormat?.rawValue,
                requestAs: sub.isManual ? nil : (sub.requestAs ?? .automatic).rawValue,
                hwidStatus: sub.hwidStatus?.rawValue,
                updateIntervalHours: sub.updateIntervalHours,
                lastUpdated: sub.lastUpdated,
                usageFraction: sub.usageFraction,
                skippedSummary: skipped
            ))
        }
        for (idx, server) in store.allServers.enumerated() {
            if !server.name.isEmpty {
                nameAliases.append((server.name, "Server \(idx + 1)"))
            }
        }

        let protocolCounts = Dictionary(grouping: store.allServers, by: \.proto)
            .mapValues(\.count)
            .sorted { $0.key.rawValue < $1.key.rawValue }
            .map { ($0.key.rawValue, $0.value) }

        var settingsLines: [String] = [
            "mode: \(store.settings.mode.rawValue)",
            "native tun: true",
            "ipv6: \(store.settings.ipv6Enabled)",
            "dns in tunnel: \(store.settings.dns.enabled) (fake-ip: \(store.settings.dns.fakeIPEnabled))",
            "socks port: \(store.settings.socksPort)",
            "http port: \(store.settings.httpPort)",
            "log level: \(store.settings.logLevel.rawValue)",
            "ping mode: \(store.settings.pingMode.rawValue)",
            "balancer strategy: \(store.settings.balancerStrategy.rawValue)",
            "groups: \(store.settings.serverGroups.count)",
            "community lists: \(store.settings.communityLists.count)",
        ]
        appendCommonSettings(store, into: &settingsLines)

        let connSummary: ConnectionSummary? = connection.map { conn in
            var activeShape: String?
            if let activeID = conn.activeServerID, let server = store.server(withID: activeID) {
                var shape = "\(server.proto.rawValue) / \(server.network.rawValue) / \(server.security.rawValue)"
                if server.isBalancer {
                    shape += " (balancer \((server.alternates?.count ?? 0) + 1))"
                }
                activeShape = shape
            }
            let uptime = conn.connectedSince.map { max(0, Int(Date().timeIntervalSince($0))) }
            return ConnectionSummary(
                stateLabel: conn.state.label,
                modeRaw: conn.mode.rawValue,
                runningCores: conn.runningCores.map(\.name),
                activeNodeShape: activeShape,
                uptimeSeconds: uptime,
                degradedReason: conn.degradedReason,
                proxyRestoreError: conn.proxyRestoreError,
                lastFailure: conn.lastFailure,
                lifecycleEvents: conn.lifecycleEvents,
                droppedLifecycleEvents: conn.droppedLifecycleEvents,
                logClearGeneration: conn.logClearGeneration,
                logText: logText
            )
        }

        return RenderInput(
            generatedAt: Date(),
            appVersion: AppVersion.current,
            arch: architecture,
            osName: DeviceInfo.osName,
            osVersion: DeviceInfo.osVersion,
            model: DeviceInfo.model,
            hwidFingerprint: Redaction.fingerprint(DeviceID.hwid),
            settingsLines: settingsLines,
            subscriptions: subscriptions,
            protocolCounts: protocolCounts,
            connection: connSummary,
            knownSecrets: knownSecrets(store),
            nameAliases: nameAliases,
            host: host
        )
    }

    nonisolated private static func render(_ input: RenderInput) -> String {
        var lines: [String] = []
        let host = input.host

        lines.append("# Veil diagnostics")
        lines.append("generated: \(AppLog.timestamp(input.generatedAt))")
        lines.append("retention: in-memory for this session; cleared by Clear logs & diagnostics or quitting Veil")
        lines.append("")

        // Place the captured failure immediately at the top for fast triage.
        if let failure = input.connection?.lastFailure {
            lines.append("## Last failure (redacted)")
            lines.append("time: \(AppLog.timestamp(failure.timestamp))")
            lines.append("attempt: \(failure.attemptID)")
            lines.append("mode: \(failure.mode.rawValue)")
            lines.append("stage: \(failure.stage)")
            lines.append("message: \(failure.message)")
            if let detail = failure.detail, !detail.isEmpty {
                lines.append("detail: \(detail)")
            }
            lines.append("interface: \(failure.interface ?? "unavailable")")
            lines.append("service: \(failure.service.map(Redaction.safeServiceLabel) ?? "unavailable")")
            if let strategy = failure.selectionStrategy {
                lines.append("selection strategy: \(strategy)")
            }
            if let rolledBack = failure.rolledBack {
                lines.append("rolled back: \(rolledBack)")
            }
            if let rollbackError = failure.rollbackError, !rollbackError.isEmpty {
                lines.append("rollback error: \(rollbackError)")
            }
            if !failure.recentLines.isEmpty {
                lines.append("recent lines:")
                lines.append(contentsOf: failure.recentLines.map { "  \($0)" })
            }
            lines.append("")
        }

        if let conn = input.connection {
            lines.append("## Connection")
            lines.append("state: \(conn.stateLabel)")
            lines.append("mode: \(conn.modeRaw)")
            if let degraded = conn.degradedReason {
                lines.append("degraded: \(degraded)")
            }
            if let restoreError = conn.proxyRestoreError {
                lines.append("proxy restore error: \(restoreError)")
            }
            lines.append("running cores: \(conn.runningCores.isEmpty ? "none" : conn.runningCores.joined(separator: ", "))")
            if let shape = conn.activeNodeShape {
                lines.append("active node: \(shape)")
            }
            if let uptime = conn.uptimeSeconds {
                lines.append("uptime: \(uptime)s")
            }
            lines.append("physical interface: \(host.physicalInterface ?? "none")")
            lines.append("default route: \(host.defaultRouteInterface ?? "none")")
            lines.append("primary service: \(host.primaryService.map(Redaction.safeServiceLabel) ?? "none")")
            lines.append("")
        }

        lines.append("## Build")
        lines.append("app: Veil \(input.appVersion) (\(input.arch))")
        lines.append("os: \(input.osName) \(input.osVersion)")
        lines.append("model: \(input.model)")
        lines.append("hwid: \(input.hwidFingerprint)")
        lines.append("account role (posix): \(host.accountRole ?? "unknown")")
        lines.append("keychain: \(host.keychainAvailable ? "available" : "unavailable")")
        lines.append("veil-core: \(host.veilCoreVersion ?? "unavailable")")
        if host.helperInstalled {
            lines.append("helper veil-core: \(host.helperVeilCoreVersion ?? "unavailable")")
        }
        lines.append("")

        lines.append("## Helper")
        lines.append("installed: \(host.helperInstalled)")
        lines.append("protocol: \(host.helperProtocol.map(String.init) ?? "unreachable") "
                     + "(app expects \(VeilHelperInfo.protocolVersion))")
        lines.append("tunnel up: \(host.tunnelUp)")
        lines.append("native core running: \(host.nativeCoreRunning)")
        lines.append("")

        lines.append("## Settings")
        lines.append(contentsOf: input.settingsLines)

        if let conn = input.connection, !conn.lifecycleEvents.isEmpty || conn.droppedLifecycleEvents > 0 {
            lines.append("## Lifecycle events (redacted)")
            if conn.droppedLifecycleEvents > 0 {
                lines.append("[... \(conn.droppedLifecycleEvents) earlier events omitted ...]")
            }
            lines.append(contentsOf: conn.lifecycleEvents)
            lines.append("")
        }

        lines.append("## Subscriptions (\(input.subscriptions.count))")
        for sub in input.subscriptions {
            lines.append("- \(sub.alias)")
            lines.append("  servers: \(sub.serverCount)")
            if let format = sub.format { lines.append("  format: \(format)") }
            if let requestAs = sub.requestAs { lines.append("  request as: \(requestAs)") }
            if let status = sub.hwidStatus { lines.append("  hwid: \(status)") }
            if let interval = sub.updateIntervalHours { lines.append("  panel interval: \(interval)h") }
            if let updated = sub.lastUpdated {
                lines.append("  last updated: \(AppLog.timestamp(updated))")
            }
            if let fraction = sub.usageFraction {
                lines.append("  traffic used: \(Int(fraction * 100))%")
            }
            if let skipped = sub.skippedSummary {
                lines.append("  skipped: \(skipped)")
            }
        }
        lines.append("")

        lines.append("## Protocols in use")
        for (proto, count) in input.protocolCounts {
            lines.append("\(proto): \(count)")
        }
        lines.append("")

        let logText = input.connection?.logText ?? ""
        let trimmedAppLog = tailLines(ConnectionManager.withoutANSI(logText), maxLines: maxLogLines)
        if !trimmedAppLog.isEmpty {
            lines.append("## Log (redacted)")
            lines.append(trimmedAppLog)
            lines.append("")
        }
        // The helper tail is independent of the UI buffer. Once cleared,
        // export only new lines collected through the window's cursor.
        if (input.connection?.logClearGeneration ?? 0) == 0, let rawCoreLog = host.nativeCoreLog {
            let cleanedCoreLog = tailLines(ConnectionManager.withoutANSI(rawCoreLog), maxLines: maxLogLines)
            if !cleanedCoreLog.isEmpty && !trimmedAppLog.contains(cleanedCoreLog) {
                lines.append("## Native core log (redacted)")
                lines.append(cleanedCoreLog)
            }
        }

        var output = lines.joined(separator: "\n")
        // Replace user-controlled names/hosts with consistent report-local aliases.
        for (raw, alias) in input.nameAliases.sorted(by: { $0.0.count > $1.0.count })
        where raw.count >= 4 {
            output = output.replacingOccurrences(of: raw, with: alias)
        }
        // Belt and braces: the whole report goes through redaction as well.
        return Redaction.text(output, knownSecrets: input.knownSecrets)
    }
    #else
    static func report(store: ServerStore, logText: String = "") -> String {
        render(store: store, logText: logText)
    }

    private static func render(store: ServerStore, logText: String) -> String {
        var lines: [String] = []

        lines.append("# Veil diagnostics")
        lines.append("generated: \(AppLog.timestamp())")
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

        lines.append("## Subscriptions (\(store.subscriptions.count))")
        for (idx, sub) in store.subscriptions.enumerated() {
            lines.append("- Subscription \(idx + 1)")
            lines.append("  servers: \(sub.servers.count)")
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

        let secrets = knownSecrets(store)
        let trimmed = tailLines(logText, maxLines: maxLogLines)
        if !trimmed.isEmpty {
            lines.append("## Log (redacted)")
            lines.append(Redaction.text(trimmed, knownSecrets: secrets))
        }

        return Redaction.text(lines.joined(separator: "\n"), knownSecrets: secrets)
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

    /// Keeps at most the last `maxLines` non-empty trailing lines of a log.
    nonisolated static func tailLines(_ text: String, maxLines: Int) -> String {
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
    static func knownSecrets(_ store: ServerStore) -> [String] {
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
        if !store.settings.yggdrasil.privateKey.isEmpty {
            secrets.append(store.settings.yggdrasil.privateKey)
        }
        if !store.settings.yggdrasil.password.isEmpty {
            secrets.append(store.settings.yggdrasil.password)
        }
        return secrets
    }
}
