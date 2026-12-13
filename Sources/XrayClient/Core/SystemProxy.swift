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
    nonisolated(unsafe) private static var cachedService: (name: String, at: Date)?
    private static let cacheTTL: TimeInterval = 15

    /// Forgets the cached service. Called when the network path changes, since
    /// the default route may now run over a different interface.
    static func invalidateServiceCache() {
        cacheLock.lock(); defer { cacheLock.unlock() }
        cachedService = nil
    }

    /// Returns the name of the network service that currently carries the
    /// default route (i.e. the interface actually used for internet access).
    static func primaryService() -> String? {
        cacheLock.lock()
        if let cached = cachedService, Date().timeIntervalSince(cached.at) < cacheTTL {
            cacheLock.unlock()
            return cached.name
        }
        cacheLock.unlock()

        let resolved = resolvePrimaryService()
        cacheLock.lock()
        cachedService = resolved.map { ($0, Date()) }
        cacheLock.unlock()
        return resolved
    }

    private static func resolvePrimaryService() -> String? {
        // 1. Find the interface backing the default route, e.g. "en0".
        guard let iface = defaultRouteInterface() else {
            return firstActiveService()
        }
        // 2. Map that BSD device to a network service name via the service order
        //    listing, whose blocks look like:
        //      (1) Wi-Fi
        //      (Hardware Port: Wi-Fi, Device: en0)
        guard let output = run(["-listnetworkserviceorder"]) else { return nil }
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (i, line) in lines.enumerated() {
            guard line.contains("Device: \(iface))") else { continue }
            // The service name is on the preceding "(N) Name" line.
            if i > 0, let name = serviceName(from: lines[i - 1]) {
                return name
            }
        }
        return firstActiveService()
    }

    /// Parses the BSD interface name (e.g. en0) for the default route.
    private static func defaultRouteInterface() -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/sbin/route")
        proc.arguments = ["-n", "get", "default"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        guard (try? proc.run()) != nil else { return nil }
        proc.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("interface:") {
                return t.replacingOccurrences(of: "interface:", with: "")
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// Extracts "Name" from a "(N) Name" line, skipping disabled (*) services.
    private static func serviceName(from line: String) -> String? {
        guard line.hasPrefix("("), let close = line.firstIndex(of: ")") else { return nil }
        let name = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name.hasPrefix("*") { return nil }
        return name
    }

    /// Fallback: first enabled service whose underlying device has an IPv4
    /// address (skips serial/USB gadgets and other dead services).
    private static func firstActiveService() -> String? {
        guard let output = run(["-listnetworkserviceorder"]) else { return nil }
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (i, line) in lines.enumerated() {
            guard let name = serviceName(from: line) else { continue }
            // The next line carries "(Hardware Port: ..., Device: enX)".
            guard i + 1 < lines.count,
                  let device = deviceName(from: lines[i + 1]) else { continue }
            if interfaceHasIPv4(device) { return name }
        }
        return nil
    }

    /// Extracts "enX" from a "(Hardware Port: ..., Device: enX)" line.
    private static func deviceName(from line: String) -> String? {
        guard let range = line.range(of: "Device: ") else { return nil }
        let rest = line[range.upperBound...]
        return rest.prefix { $0 != ")" && $0 != "," }.trimmingCharacters(in: .whitespaces)
    }

    /// True if the BSD interface currently has an IPv4 address assigned.
    private static func interfaceHasIPv4(_ device: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        proc.arguments = [device]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        guard (try? proc.run()) != nil else { return false }
        proc.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return text.contains("inet ")
    }

    @discardableResult
    static func enable(socksPort: Int, httpPort: Int, host: String = "127.0.0.1") -> Bool {
        guard let service = primaryService() else { return false }

        // Capture the service's own settings once. A second enable — after the
        // default route moved to another interface, say — must not record the
        // proxy this app installed last time as the user's.
        var saved = loadSaved() ?? SavedState(services: [:])
        let capturedFresh = saved.services[service] == nil
        if capturedFresh, let previous = capture(service) {
            saved.services[service] = previous
            store(saved)
        }

        let wanted = ServiceProxies(
            socks: ProxyState(enabled: true, server: host, port: socksPort),
            web: ProxyState(enabled: true, server: host, port: httpPort),
            secureWeb: ProxyState(enabled: true, server: host, port: httpPort))
        guard apply(wanted, service: service) else {
            // Half-applied settings are the worst outcome: some traffic still
            // points at a core that is about to be stopped. Undo this service.
            if let previous = saved.services[service] {
                _ = apply(previous, service: service)
            } else {
                _ = turnOff(service)
            }
            if capturedFresh {
                saved.services.removeValue(forKey: service)
                if saved.services.isEmpty { clearSaved() } else { store(saved) }
            }
            return false
        }
        return true
    }

    @discardableResult
    static func disable() -> Bool {
        guard let saved = loadSaved() else {
            // No record — an older build, or the file was lost. Turning the
            // proxies off is the only safe answer here: leaving them on points
            // the system at a port that is about to close.
            guard let service = primaryService() else { return false }
            return turnOff(service)
        }

        var ok = true
        for (service, proxies) in saved.services {
            ok = apply(proxies, service: service) && ok
        }
        // The default route may now run over a service Veil configured after
        // the snapshot was taken; it has no user state to put back, so it is
        // simply switched off.
        if let current = primaryService(), saved.services[current] == nil {
            ok = turnOff(current) && ok
        }
        if ok { clearSaved() }
        return ok
    }

    /// Puts back the settings a previous run replaced and never restored —
    /// after a crash or a force-quit. Runs before auto-connect, so a tunnel
    /// brought up immediately after launch captures the user's state again
    /// rather than its own leftovers.
    static func restoreAfterCrash() {
        guard let saved = loadSaved() else { return }
        var ok = true
        for (service, proxies) in saved.services {
            ok = apply(proxies, service: service) && ok
        }
        if let current = primaryService(), saved.services[current] == nil {
            ok = turnOff(current) && ok
        }
        if ok { clearSaved() }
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

    private static func capture(_ service: String) -> ServiceProxies? {
        guard let socks = run(["-getsocksfirewallproxy", service]).flatMap(parseState),
              let web = run(["-getwebproxy", service]).flatMap(parseState),
              let secure = run(["-getsecurewebproxy", service]).flatMap(parseState)
        else { return nil }
        return ServiceProxies(socks: socks, web: web, secureWeb: secure)
    }

    /// Each `setServer` argument pair is the command that points the proxy at
    /// a server; `setState` only turns it on or off.
    private static func apply(_ proxies: ServiceProxies, service: String) -> Bool {
        var ok = true
        ok = apply(proxies.socks, service: service,
                   setServer: "-setsocksfirewallproxy",
                   setState: "-setsocksfirewallproxystate") && ok
        ok = apply(proxies.web, service: service,
                   setServer: "-setwebproxy",
                   setState: "-setwebproxystate") && ok
        ok = apply(proxies.secureWeb, service: service,
                   setServer: "-setsecurewebproxy",
                   setState: "-setsecurewebproxystate") && ok
        return ok
    }

    private static func apply(_ proxy: ProxyState, service: String,
                              setServer: String, setState: String) -> Bool {
        guard proxy.enabled else {
            return run([setState, service, "off"]) != nil
        }
        var ok = true
        if let server = proxy.server, let port = proxy.port {
            ok = run([setServer, service, server, String(port)]) != nil && ok
        }
        ok = run([setState, service, "on"]) != nil && ok
        return ok
    }

    private static func turnOff(_ service: String) -> Bool {
        var ok = true
        ok = run(["-setsocksfirewallproxystate", service, "off"]) != nil && ok
        ok = run(["-setwebproxystate", service, "off"]) != nil && ok
        ok = run(["-setsecurewebproxystate", service, "off"]) != nil && ok
        return ok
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

    @discardableResult
    private static func run(_ args: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return nil
        }
        guard proc.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
#endif
