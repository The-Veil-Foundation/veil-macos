// macOS-only: network service discovery for the system proxy.
#if os(macOS)
import Foundation

extension SystemProxy {

    private enum ServiceCache {
        /// The last answer from `resolvePrimaryService`, with the time it was
        /// taken. Resolving costs three subprocesses, and connecting asks for it
        /// twice in a row (enable, then disable on the way out), so a short-lived
        /// cache takes that off the connect path.
        static let lock = NSLock()
        nonisolated(unsafe) static var entry: (resolution: ServiceResolution, at: Date)?
        static let ttl: TimeInterval = 15
    }

    /// Forgets the cached service. Called when the network path changes, since
    /// the default route may now run over a different interface.
    static func invalidateServiceCache() {
        ServiceCache.lock.lock(); defer { ServiceCache.lock.unlock() }
        ServiceCache.entry = nil
    }

    /// Returns the name of the network service that currently carries the
    /// default route (i.e. the interface actually used for internet access).
    static func primaryService() -> String? {
        guard case .success(let resolution) = resolvePrimaryServiceCached() else { return nil }
        return resolution.service
    }

    static func resolvePrimaryServiceCached() -> Result<ServiceResolution, ProxyError> {
        ServiceCache.lock.lock()
        if let cached = ServiceCache.entry, Date().timeIntervalSince(cached.at) < ServiceCache.ttl {
            ServiceCache.lock.unlock()
            return .success(cached.resolution)
        }
        ServiceCache.lock.unlock()

        let resolved = resolvePrimaryService()
        ServiceCache.lock.lock()
        if case .success(let resolution) = resolved {
            ServiceCache.entry = (resolution, Date())
        } else {
            ServiceCache.entry = nil
        }
        ServiceCache.lock.unlock()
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
}
#endif
