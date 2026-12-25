// macOS-only: runs latency probes through the bundled Rust `veil-core` binary.
#if os(macOS)
import Foundation
import os

/// Measures server latency through `veil-core ping -c`.
///
/// Supports all four `PingMode`s (`tcp`, `icmp`, `proxyHead`, `proxyGet`),
/// streams NDJSON results live as each node finishes, pins probes to the
/// physical interface when TUN is active, and terminates the child process
/// immediately on task cancellation.
enum ProxyProbe {

    private static let log = Logger(subsystem: "com.veil.client", category: "ping")

    struct Request: Sendable {
        var mode: PingMode = .proxyGet
        var url: URL
        var method: String
        var timeout: TimeInterval
        /// Interface the core's own traffic is pinned to — the physical one
        /// while the tunnel is up, so the probe does not loop through `utun`.
        var interface: String?
        /// Physical DNS servers to use while TUN overrides `/etc/resolv.conf`.
        var dns: [String]? = nil
        /// Active chain entry and/or Yggdrasil settings applied to probed profiles.
        var dial: VeilCoreProfileBuilder.DialContext = .init()

        init(mode: PingMode = .proxyGet,
             url: URL,
             method: String,
             timeout: TimeInterval,
             interface: String?,
             dns: [String]? = nil,
             dial: VeilCoreProfileBuilder.DialContext = .init()) {
            self.mode = mode
            self.url = url
            self.method = method
            self.timeout = timeout
            self.interface = interface
            self.dns = dns
            self.dial = dial
        }
    }

    private static func coreMode(for mode: PingMode) -> String {
        switch mode {
        case .tcp:       return "tcp"
        case .icmp:      return "icmp"
        case .proxyHead: return "proxy"
        case .proxyGet:  return "proxy"
        }
    }

    /// Measures every server via `veil-core ping -c` and streams results in
    /// short throttled batches so the UI updates live without redraw churn.
    static func measure(_ items: [(parentID: UUID, node: ProxyConfig)],
                        request: Request,
                        concurrency: Int = 16,
                        report: @escaping @Sendable ([UUID: Int?]) async -> Void) async {
        guard !items.isEmpty else { return }
        let counts = Dictionary(items.map { ($0.parentID, 1) }, uniquingKeysWith: +)
        var aggregator = BalancerProbeAggregator(counts: counts)

        let failures = Dictionary(uniqueKeysWithValues: counts.keys.map { ($0, Int?.none) })
        guard !Task.isCancelled else { return }
        guard let binary = CoreBinary.locate("veil-core") else {
            await report(failures)
            return
        }

        // Key each item by its index so duplicate parentIDs (balancer members)
        // stay distinct and aggregate cleanly back onto parentID.
        let keyed = items.enumerated().map { (id: String($0.offset), node: $0.element.node) }
        guard let payload = try? VeilCoreProfileBuilder.pingRequestData(
            items: keyed,
            url: request.url,
            timeout: request.timeout,
            concurrency: concurrency,
            mode: coreMode(for: request.mode),
            method: request.method,
            interface: request.interface,
            dns: request.dns,
            dial: request.dial)
        else { await report(failures); return }

        var seen = Set<Int>()
        var pending: [UUID: Int?] = [:]
        let clock = ContinuousClock()
        var lastFlush = clock.now.advanced(by: .milliseconds(-150))

        await stream("ping", binary: binary, payload: payload) { line in
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let idStr = obj["id"] as? String,
                  let idx = Int(idStr),
                  items.indices.contains(idx) else { return }
            guard seen.insert(idx).inserted else { return }
            let ms = obj["ms"] as? Int
            if let update = aggregator.record(parentID: items[idx].parentID, latency: ms) {
                pending[items[idx].parentID] = update
            }
            let now = clock.now
            if !pending.isEmpty && now - lastFlush >= .milliseconds(150) {
                let snapshot = pending
                pending.removeAll(keepingCapacity: true)
                lastFlush = now
                await report(snapshot)
            }
        }
        guard !Task.isCancelled else { return }

        for idx in items.indices where !seen.contains(idx) {
            if let update = aggregator.record(parentID: items[idx].parentID, latency: nil) {
                pending[items[idx].parentID] = update
            }
        }
        if !pending.isEmpty {
            await report(pending)
        }
    }

    struct Measurement: Decodable, Sendable {
        struct Speed: Decodable, Sendable {
            let ping: Double
            let jitter: Double?
            let download: Double
            let upload: Double
        }
        struct SpeedServer: Decodable, Sendable {
            let name: String?
            let country: String?
            let sponsor: String?
            let host: String?
        }
        let country: String?
        let phase: String?
        let value: Double?
        let fraction: Double?
        let server: SpeedServer?
        let report: Speed?
    }

    static func diagnose(
        _ server: ProxyConfig,
        speed: Bool,
        tunActive: Bool,
        dial: VeilCoreProfileBuilder.DialContext = .init(),
        onUpdate: (@Sendable (Measurement) async -> Void)? = nil
    ) async -> Measurement? {
        let interface = tunActive ? PhysicalInterface.current()?.name : nil
        guard !tunActive || interface != nil, let binary = CoreBinary.locate("veil-core"),
              let url = URL(string: PingMode.defaultURL),
              let payload = try? VeilCoreProfileBuilder.pingRequestData(
                items: [("0", server)], url: url, timeout: dial.yggdrasil.isConfigured ? 12 : 8, concurrency: 1,
                interface: interface, dns: tunActive ? PhysicalInterface.physicalDNS().resolvers : nil,
                dial: dial)
        else { return nil }
        var result: Measurement?
        await stream(speed ? "speedtest" : "countries", binary: binary, payload: payload) { line in
            guard let decoded = try? JSONDecoder().decode(Measurement.self, from: Data(line.utf8))
            else { return }
            if let onUpdate {
                await onUpdate(decoded)
            }
            if decoded.report != nil || decoded.country != nil {
                result = decoded
            }
        }
        return result
    }

    /// Detects exit countries for a batch of servers via `veil-core countries -c`.
    /// Runs in bounded chunks so large lists stream updates into the UI and onto
    /// disk progressively and respond quickly to cancellation.
    static func detectCountries(
        _ items: [(parentID: UUID, node: ProxyConfig)],
        timeout: TimeInterval = 8,
        concurrency: Int = 8,
        chunkSize: Int = 16,
        tunActive: Bool,
        dial: VeilCoreProfileBuilder.DialContext = .init(),
        report: @escaping @Sendable ([UUID: String], Set<UUID>) async -> Void
    ) async {
        guard !items.isEmpty, !Task.isCancelled else { return }
        let interface = tunActive ? PhysicalInterface.current()?.name : nil
        guard !tunActive || interface != nil,
              let binary = CoreBinary.locate("veil-core"),
              let url = URL(string: PingMode.defaultURL) else { return }
        let dns = tunActive ? PhysicalInterface.physicalDNS().resolvers : nil
        let effectiveDNS = dns?.isEmpty == false ? dns : nil
        let step = max(1, chunkSize)

        var start = 0
        while start < items.count {
            guard !Task.isCancelled else { return }
            let end = min(start + step, items.count)
            let chunk = Array(items[start..<end])
            start = end

            let keyed = chunk.enumerated().map { (id: String($0.offset), node: $0.element.node) }
            guard let payload = try? VeilCoreProfileBuilder.pingRequestData(
                items: keyed,
                url: url,
                timeout: timeout,
                concurrency: min(concurrency, chunk.count),
                interface: interface,
                dns: effectiveDNS,
                dial: dial
            ) else { continue }

            var found: [UUID: String] = [:]
            await stream("countries", binary: binary, payload: payload) { line in
                guard let lineData = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                      let idStr = obj["id"] as? String,
                      let idx = Int(idStr),
                      chunk.indices.contains(idx),
                      let raw = obj["country"] as? String,
                      let code = NodeFacets.normalizedCountryCode(raw) else { return }
                found[chunk[idx].parentID] = code
            }
            guard !Task.isCancelled else { return }
            await report(found, Set(chunk.map(\.parentID)))
        }
    }

    private static func stream(_ command: String, binary: URL, payload: Data,
                               receive: (String) async -> Void) async {
        let cfgURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-ping-\(UUID().uuidString).json")
        guard FileManager.default.createFile(atPath: cfgURL.path, contents: payload,
                                             attributes: [.posixPermissions: 0o600]) else { return }
        defer { try? FileManager.default.removeItem(at: cfgURL) }

        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = binary
        proc.arguments = [command, "-c", cfgURL.path]
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        let runningProcess = OSAllocatedUnfairLock<Process?>(initialState: nil)
        do {
            guard !Task.isCancelled else { return }
            try proc.run()
            runningProcess.withLock { $0 = proc }
        } catch {
            log.error("failed to launch veil-core probe: \(error.localizedDescription, privacy: .public)")
            return
        }

        let terminate: @Sendable () -> Void = {
            let child = runningProcess.withLock { current -> Process? in
                defer { current = nil }
                return current
            }
            if let child, child.isRunning {
                child.terminate()
            }
        }

        await withTaskCancellationHandler {
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    try Task.checkCancellation()
                    await receive(line)
                }
            } catch {
                terminate()
            }
            runningProcess.withLock { $0 = nil }
        } onCancel: {
            terminate()
        }
    }
}
#endif
