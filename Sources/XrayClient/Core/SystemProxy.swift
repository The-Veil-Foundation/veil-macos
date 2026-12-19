// macOS-only: this file drives the system proxy / tun2socks / a bundled
// core subprocess, none of which exist on iOS. The iOS build runs Xray
// in-process inside the NetworkExtension instead (see ios/Tunnel).
#if os(macOS)
import Foundation

/// Controls the macOS system-wide proxy via `networksetup`.
///
/// Sets the SOCKS and HTTP/HTTPS proxies for the primary network service to
/// point at the local Xray inbounds. The settings it replaces are saved first
/// and put back on disconnect, so a proxy the user configured themselves — a
/// corporate PAC, an SSH SOCKS tunnel — is not silently switched off. The same
/// saved copy lets a later launch undo the leftovers of a crash.
enum SystemProxy {

    /// The last answer from `resolvePrimaryService`, with the time it was
    /// taken. Resolving costs three subprocesses, and connecting asks for it
    /// twice in a row (enable, then disable on the way out), so a short-lived
    /// cache takes that off the connect path.
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cachedService: (resolution: ServiceResolution, at: Date)?
    private static let cacheTTL: TimeInterval = 15

    /// Forgets the cached service. Called when the network path changes, since
    /// the default route may now run over a different interface.
    static func invalidateServiceCache() {
        cacheLock.lock(); defer { cacheLock.unlock() }
        cachedService = nil
    }

    /// How the active network service was chosen, kept for failure snapshots.
    struct ServiceResolution: Sendable, Equatable {
        let service: String
        let strategy: String
        let routeInterface: String?
    }

    /// Describes why enabling, disabling, or restoring the system proxy failed,
    /// including rollback outcome when a mutation had to be undone.
    struct ProxyError: Error, Equatable, Sendable {
        let stage: String
        let message: String
        let interface: String?
        let service: String?
        let strategy: String?
        let rolledBack: Bool?
        let rollbackError: String?

        init(
            stage: String = "system-proxy",
            message: String,
            interface: String? = nil,
            service: String? = nil,
            strategy: String? = nil,
            rolledBack: Bool? = nil,
            rollbackError: String? = nil
        ) {
            self.stage = stage
            self.message = message
            self.interface = interface
            self.service = service
            self.strategy = strategy
            self.rolledBack = rolledBack
            self.rollbackError = rollbackError
        }
    }

    /// POSIX group check for whether this user belongs to `admin`.
    /// Note: does not capture MDM locks or administrator-password requirements.
    static func accountRole() -> String {
        guard let adminGroup = getgrnam("admin") else { return "unknown" }
        let adminGID = adminGroup.pointee.gr_gid
        if getegid() == adminGID { return "admin-group" }
        let count = Int(getgroups(0, nil))
        guard count > 0 else { return "non-admin-group" }
        var groups = [gid_t](repeating: 0, count: count)
        let actual = Int(getgroups(Int32(count), &groups))
        guard actual >= 0 else { return "unknown" }
        return groups.prefix(actual).contains(adminGID) ? "admin-group" : "non-admin-group"
    }

    /// Returns the name of the network service that currently carries the
    /// default route (i.e. the interface actually used for internet access).
    static func primaryService() -> String? {
        guard case .success(let resolution) = resolvePrimaryServiceCached() else { return nil }
        return resolution.service
    }

    private static func resolvePrimaryServiceCached() -> Result<ServiceResolution, ProxyError> {
        cacheLock.lock()
        if let cached = cachedService, Date().timeIntervalSince(cached.at) < cacheTTL {
            cacheLock.unlock()
            return .success(cached.resolution)
        }
        cacheLock.unlock()

        let resolved = resolvePrimaryService()
        cacheLock.lock()
        if case .success(let resolution) = resolved {
            cachedService = (resolution, Date())
        } else {
            cachedService = nil
        }
        cacheLock.unlock()
        return resolved
    }

    private static func resolvePrimaryService() -> Result<ServiceResolution, ProxyError> {
        let listResult = runDetailed(["-listnetworkserviceorder"])
        guard listResult.launchError == nil, listResult.status == 0 else {
            return .failure(ProxyError(
                stage: "resolve-service",
                message: formatFailure(args: ["-listnetworkserviceorder"], result: listResult)
            ))
        }
        let serviceOrder = listResult.stdout

        // 1. Prefer the interface backing the default route, e.g. "en0".
        let routeIface = defaultRouteInterface()
        if let iface = routeIface, !PhysicalInterface.isTunnel(iface),
           let name = service(for: iface, in: serviceOrder) {
            return .success(ServiceResolution(service: name,
                                              strategy: "default-route",
                                              routeInterface: iface))
        }

        // 2. If the default route is missing or points at a tunnel, use the
        //    primary physical interface reported by SCDynamicStore.
        if let primary = PhysicalInterface.current()?.name,
           let name = service(for: primary, in: serviceOrder) {
            return .success(ServiceResolution(service: name,
                                              strategy: "dynamic-store",
                                              routeInterface: primary))
        }

        // 3. Last resort: first enabled service whose device holds a routable IPv4.
        if let fallback = firstActiveService(in: serviceOrder, hasIPv4: interfaceHasIPv4) {
            return .success(ServiceResolution(service: fallback,
                                              strategy: "first-active",
                                              routeInterface: routeIface))
        }

        if let iface = routeIface {
            return .failure(ProxyError(
                stage: "resolve-service",
                message: "no enabled network service found for interface \(iface)",
                interface: iface
            ))
        }
        return .failure(ProxyError(
            stage: "resolve-service",
            message: "no active network service found"
        ))
    }

    /// Maps a BSD interface name (e.g. `en0`) to its enabled service name in
    /// `networksetup -listnetworkserviceorder` output.
    static func service(for device: String, in serviceOrder: String) -> String? {
        let lines = serviceOrder.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (i, line) in lines.enumerated() {
            guard deviceName(from: line) == device, i > 0,
                  let name = serviceName(from: lines[i - 1]) else { continue }
            return name
        }
        return nil
    }

    /// Parses the BSD interface name (e.g. en0) for the default route.
    static func defaultRouteInterface() -> String? {
        let result = runProcess("/sbin/route", args: ["-n", "get", "default"])
        guard result.launchError == nil, result.status == 0 else { return nil }
        for line in result.stdout.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("interface:") {
                let iface = t.replacingOccurrences(of: "interface:", with: "")
                    .trimmingCharacters(in: .whitespaces)
                return iface.isEmpty ? nil : iface
            }
        }
        return nil
    }

    /// Extracts "Name" from a "(N) Name" line, skipping disabled `(*)` services.
    static func serviceName(from line: String) -> String? {
        guard line.hasPrefix("("), let close = line.firstIndex(of: ")") else { return nil }
        let rank = line[line.index(after: line.startIndex)..<close]
        guard Int(rank) != nil else { return nil }
        let name = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// Fallback: first enabled service whose underlying device has a routable
    /// IPv4 address (skips serial/USB gadgets and link-local-only interfaces).
    static func firstActiveService(in serviceOrder: String,
                                   hasIPv4: (String) -> Bool) -> String? {
        let lines = serviceOrder.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (i, line) in lines.enumerated() {
            guard let name = serviceName(from: line) else { continue }
            // The next line carries "(Hardware Port: ..., Device: enX)".
            guard i + 1 < lines.count,
                  let device = deviceName(from: lines[i + 1]) else { continue }
            if hasIPv4(device) { return name }
        }
        return nil
    }

    /// Extracts "enX" from a "(Hardware Port: ..., Device: enX)" line.
    private static func deviceName(from line: String) -> String? {
        guard let range = line.range(of: "Device: ") else { return nil }
        let rest = line[range.upperBound...]
        let device = rest.prefix { $0 != ")" && $0 != "," }.trimmingCharacters(in: .whitespaces)
        return device.isEmpty ? nil : device
    }

    /// True if the BSD interface currently has a non-loopback, non-link-local IPv4 address.
    private static func interfaceHasIPv4(_ device: String) -> Bool {
        let result = runProcess("/sbin/ifconfig", args: [device])
        guard result.launchError == nil, result.status == 0 else { return false }
        return hasRoutableIPv4(in: result.stdout)
    }

    static func hasRoutableIPv4(in ifconfigOutput: String) -> Bool {
        for line in ifconfigOutput.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("inet ") else { continue }
            let parts = trimmed.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2 else { continue }
            let addr = parts[1]
            if !addr.hasPrefix("127.") && !addr.hasPrefix("169.254.") {
                return true
            }
        }
        return false
    }

    @discardableResult
    static func enable(socksPort: Int, httpPort: Int, host: String = "127.0.0.1") -> Result<Void, ProxyError> {
        let resolution: ServiceResolution
        switch resolvePrimaryServiceCached() {
        case .success(let resolved):
            resolution = resolved
        case .failure(let error):
            return .failure(error)
        }

        let wanted = ServiceProxies(
            socks: ProxyState(enabled: true, server: host, port: socksPort),
            web: ProxyState(enabled: true, server: host, port: httpPort),
            secureWeb: ProxyState(enabled: true, server: host, port: httpPort))
        return enable(
            resolution: resolution,
            wanted: wanted,
            loadSaved: loadSaved,
            storeSaved: store,
            clearSaved: clearSaved,
            capture: captureDetailed,
            apply: apply
        )
    }

    /// Testable core of `enable` that never mutates macOS proxy settings if
    /// capturing the previous state fails, and preserves the snapshot on disk
    /// whenever rollback fails.
    static func enable(
        resolution: ServiceResolution,
        wanted: ServiceProxies,
        loadSaved: () -> SavedState?,
        storeSaved: (SavedState) -> Void,
        clearSaved: () -> Void,
        capture: (String) -> Result<ServiceProxies, ProxyError>,
        apply: (ServiceProxies, String) -> ProxyError?
    ) -> Result<Void, ProxyError> {
        let service = resolution.service
        var saved = loadSaved() ?? SavedState(services: [:])
        let capturedFresh = saved.services[service] == nil
        if capturedFresh {
            switch capture(service) {
            case .success(let previous):
                saved.services[service] = previous
                storeSaved(saved)
            case .failure(let captureError):
                return .failure(ProxyError(
                    stage: "proxy-capture",
                    message: captureError.message,
                    interface: resolution.routeInterface,
                    service: service,
                    strategy: resolution.strategy,
                    rolledBack: true
                ))
            }
        }

        if let error = apply(wanted, service) {
            // Half-applied settings are the worst outcome: undo this service.
            // Only remove the snapshot if restoration actually succeeded.
            let rollbackError: ProxyError?
            if let previous = saved.services[service] {
                rollbackError = apply(previous, service)
            } else {
                rollbackError = ProxyError(message: "missing saved proxy snapshot for rollback")
            }
            let didRollback = (rollbackError == nil)
            if didRollback && capturedFresh {
                saved.services.removeValue(forKey: service)
                if saved.services.isEmpty { clearSaved() } else { storeSaved(saved) }
            }
            return .failure(ProxyError(
                stage: "system-proxy",
                message: error.message,
                interface: resolution.routeInterface,
                service: service,
                strategy: resolution.strategy,
                rolledBack: didRollback,
                rollbackError: rollbackError?.message
            ))
        }
        return .success(())
    }

    @discardableResult
    static func disable() -> Bool {
        disableDetailed().isEmpty
    }

    /// Restores saved proxies (or turns off the active service if none were
    /// saved) and returns every failure encountered instead of dropping them.
    static func disableDetailed() -> [ProxyError] {
        guard let saved = loadSaved() else {
            guard let resolution = try? resolvePrimaryServiceCached().get() else {
                return [ProxyError(stage: "proxy-disable", message: "no active network service found")]
            }
            return turnOffDetailed(resolution.service, stage: "proxy-disable",
                                   interface: resolution.routeInterface, strategy: resolution.strategy)
        }
        return restoreSaved(saved, stage: "proxy-disable")
    }

    /// Puts back the settings a previous run replaced and never restored —
    /// after a crash or a force-quit. Runs before auto-connect, so a tunnel
    /// brought up immediately after launch captures the user's state again
    /// rather than its own leftovers.
    static func restoreAfterCrash() {
        _ = restoreAfterCrashDetailed()
    }

    static func restoreAfterCrashDetailed() -> [ProxyError] {
        guard let saved = loadSaved() else { return [] }
        return restoreSaved(saved, stage: "crash-restore")
    }

    static func hasPendingRestore() -> Bool {
        loadSaved() != nil
    }

    private static func restoreSaved(_ saved: SavedState, stage: String) -> [ProxyError] {
        var errors: [ProxyError] = []
        var remaining = saved
        for (service, proxies) in saved.services {
            if let error = apply(proxies, service: service) {
                errors.append(ProxyError(stage: stage, message: error.message, service: service,
                                         rolledBack: false))
            } else {
                remaining.services.removeValue(forKey: service)
            }
        }
        if let current = try? resolvePrimaryServiceCached().get(),
           saved.services[current.service] == nil {
            let offErrors = turnOffDetailed(current.service, stage: stage,
                                            interface: current.routeInterface,
                                            strategy: current.strategy)
            errors.append(contentsOf: offErrors)
        }
        if remaining.services.isEmpty && errors.isEmpty {
            clearSaved()
        } else if remaining.services != saved.services {
            store(remaining)
        }
        return errors
    }

    // MARK: - Saved settings

    /// One proxy's on/off flag and, when on, where it pointed.
    struct ProxyState: Codable, Equatable {
        var enabled: Bool
        var server: String?
        var port: Int?

        static let off = ProxyState(enabled: false)
    }

    /// The three proxies of one network service.
    struct ServiceProxies: Codable, Equatable {
        var socks: ProxyState
        var web: ProxyState
        var secureWeb: ProxyState
    }

    /// Every service Veil has replaced settings on, keyed by service name. A
    /// session that moved from Wi-Fi to Ethernet replaces two of them, and both
    /// have to be put back.
    struct SavedState: Codable, Equatable {
        var services: [String: ServiceProxies]
    }

    /// Parses the `-get*proxy` output, which is four `Key: value` lines:
    /// `Enabled: Yes`, `Server: 127.0.0.1`, `Port: 10809`, …
    static func parseState(_ output: String) -> ProxyState? {
        var enabled: Bool?
        var server: String?
        var port: Int?
        for line in output.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: separator)...]
                .trimmingCharacters(in: .whitespaces)
            switch key {
            case "Enabled":
                enabled = value.caseInsensitiveCompare("Yes") == .orderedSame
            case "Server":
                server = value.isEmpty ? nil : value
            case "Port":
                // `-get*proxy` reports 0 when no port is set.
                port = Int(value).flatMap { $0 == 0 ? nil : $0 }
            default:
                break
            }
        }
        guard let enabled else { return nil }
        return ProxyState(enabled: enabled, server: server, port: port)
    }

    private static func captureDetailed(_ service: String) -> Result<ServiceProxies, ProxyError> {
        func read(_ flag: String) -> Result<ProxyState, ProxyError> {
            let result = runDetailed([flag, service])
            guard result.launchError == nil, result.status == 0 else {
                return .failure(ProxyError(
                    stage: "proxy-capture",
                    message: formatFailure(args: [flag, service], result: result),
                    service: service
                ))
            }
            guard let state = parseState(result.stdout) else {
                return .failure(ProxyError(
                    stage: "proxy-capture",
                    message: "could not parse output of networksetup \(flag) \(service)",
                    service: service
                ))
            }
            return .success(state)
        }

        switch (read("-getsocksfirewallproxy"), read("-getwebproxy"), read("-getsecurewebproxy")) {
        case (.success(let socks), .success(let web), .success(let secure)):
            return .success(ServiceProxies(socks: socks, web: web, secureWeb: secure))
        case (.failure(let err), _, _), (_, .failure(let err), _), (_, _, .failure(let err)):
            return .failure(err)
        }
    }

    /// Each `setServer` argument pair is the command that points the proxy at
    /// a server; `setState` only turns it on or off. Returns the first error,
    /// while still attempting all three proxies so rollback/disable stay thorough.
    private static func apply(_ proxies: ServiceProxies, service: String) -> ProxyError? {
        var firstError: ProxyError?
        for (proxy, setServer, setState) in [
            (proxies.socks, "-setsocksfirewallproxy", "-setsocksfirewallproxystate"),
            (proxies.web, "-setwebproxy", "-setwebproxystate"),
            (proxies.secureWeb, "-setsecurewebproxy", "-setsecurewebproxystate"),
        ] {
            if let error = apply(proxy, service: service, setServer: setServer, setState: setState),
               firstError == nil {
                firstError = error
            }
        }
        return firstError
    }

    private static func apply(_ proxy: ProxyState, service: String,
                              setServer: String, setState: String) -> ProxyError? {
        guard proxy.enabled else {
            return runChecked([setState, service, "off"])
        }
        var firstError: ProxyError?
        if let server = proxy.server, let port = proxy.port {
            firstError = runChecked([setServer, service, server, String(port)])
        }
        if let error = runChecked([setState, service, "on"]), firstError == nil {
            firstError = error
        }
        return firstError
    }

    private static func turnOffDetailed(_ service: String, stage: String,
                                        interface: String? = nil,
                                        strategy: String? = nil) -> [ProxyError] {
        var errors: [ProxyError] = []
        for flag in ["-setsocksfirewallproxystate", "-setwebproxystate", "-setsecurewebproxystate"] {
            if let error = runChecked([flag, service, "off"]) {
                errors.append(ProxyError(stage: stage, message: error.message,
                                         interface: interface, service: service,
                                         strategy: strategy, rolledBack: false))
            }
        }
        return errors
    }

    /// `~/Library/Application Support/XrayClient/system-proxy.json`, written
    /// atomically and readable only by this account.
    private static var savedStateURL: URL {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                appropriateFor: nil, create: true))
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("XrayClient/system-proxy.json")
    }

    private static func loadSaved() -> SavedState? {
        guard let data = try? Data(contentsOf: savedStateURL) else { return nil }
        return try? JSONDecoder().decode(SavedState.self, from: data)
    }

    private static func store(_ saved: SavedState) {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        SecureFile.write(data, to: savedStateURL)
    }

    private static func clearSaved() {
        try? FileManager.default.removeItem(at: savedStateURL)
    }

    // MARK: - Helpers

    struct CommandResult: Equatable {
        let stdout: String
        let stderr: String
        let status: Int32
        let launchError: String?
    }

    static func formatFailure(args: [String], result: CommandResult) -> String {
        let cmd = (["networksetup"] + args).joined(separator: " ")
        if let launchError = result.launchError {
            return "\(cmd) failed to launch: \(launchError)"
        }
        // `networksetup` prints `** Error: ...` to stdout on some failures and stderr on others.
        let detail = [result.stderr, result.stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
            .replacingOccurrences(of: "\n", with: " ")
        if detail.isEmpty {
            return "\(cmd) exited \(result.status)"
        }
        return "\(cmd) exited \(result.status): \(detail)"
    }

    @discardableResult
    private static func run(_ args: [String]) -> String? {
        let result = runDetailed(args)
        guard result.launchError == nil, result.status == 0 else { return nil }
        return result.stdout
    }

    private static func runChecked(_ args: [String]) -> ProxyError? {
        let result = runDetailed(args)
        guard result.launchError == nil, result.status == 0 else {
            return ProxyError(message: formatFailure(args: args, result: result))
        }
        return nil
    }

    private static func runDetailed(_ args: [String]) -> CommandResult {
        runProcess("/usr/sbin/networksetup", args: args)
    }

    private static func runProcess(_ path: String, args: [String]) -> CommandResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return CommandResult(stdout: "", stderr: "", status: -1,
                                 launchError: error.localizedDescription)
        }
        let group = DispatchGroup()
        let lock = NSLock()
        nonisolated(unsafe) var outData = Data()
        nonisolated(unsafe) var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); outData = data; lock.unlock()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); errData = data; lock.unlock()
            group.leave()
        }
        group.wait()
        proc.waitUntilExit()
        return CommandResult(
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? "",
            status: proc.terminationStatus,
            launchError: nil
        )
    }
}
#endif
