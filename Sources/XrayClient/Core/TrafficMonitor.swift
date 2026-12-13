#if os(macOS)
import Foundation
import Observation

/// Tracks live RX/TX throughput on the primary physical interface.
///
/// Kept outside `DockStatusPill` so structural view changes — toggling the log
/// pane, switching tabs, entering selection mode, or resizing across the
/// compact threshold — can pause sampling without resetting the display to `0 KB/s`.
@MainActor
@Observable
final class TrafficMonitor {
    struct ByteSample: Equatable, Sendable {
        var rx: UInt32
        var tx: UInt32
        var interface: String = ""
    }

    private(set) var rxPerSec: Double = 0
    private(set) var txPerSec: Double = 0

    @ObservationIgnored private let sampleProvider: @Sendable () -> ByteSample?
    @ObservationIgnored private let interval: Duration

    init(
        interval: Duration = .seconds(1),
        sampleProvider: @escaping @Sendable () -> ByteSample? = TrafficMonitor.readInterfaceBytes
    ) {
        self.interval = interval
        self.sampleProvider = sampleProvider
    }

    /// Samples interface counters while `connected` is true; resets to zero
    /// when disconnected.
    func run(whileConnected connected: Bool) async {
        guard connected else {
            reset()
            return
        }
        var prev = sampleProvider()
        var prevTime = ContinuousClock.now
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: interval)
            } catch {
                break
            }
            guard !Task.isCancelled else { break }
            let now = sampleProvider()
            let nowTime = ContinuousClock.now
            let elapsed = prevTime.duration(to: nowTime)
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            record(previous: prev, current: now, elapsedSeconds: seconds)
            prev = now
            prevTime = nowTime
        }
    }

    func reset() {
        rxPerSec = 0
        txPerSec = 0
    }

    func record(previous: ByteSample?, current: ByteSample?, elapsedSeconds seconds: Double) {
        guard let previous, let current, seconds > 0.1 else { return }
        // The next sample becomes the baseline. A smaller counter on another
        // interface is not a UInt32 wrap on the old one.
        guard previous.interface == current.interface else { return }
        let drx = current.rx >= previous.rx
            ? UInt64(current.rx - previous.rx)
            : UInt64(UInt32.max - previous.rx) + UInt64(current.rx) + 1
        let dtx = current.tx >= previous.tx
            ? UInt64(current.tx - previous.tx)
            : UInt64(UInt32.max - previous.tx) + UInt64(current.tx) + 1
        rxPerSec = Double(drx) / seconds
        txPerSec = Double(dtx) / seconds
    }

    /// Reads cumulative RX/TX bytes on the primary physical interface via
    /// `getifaddrs` (zero subprocesses, works in both System Proxy and TUN).
    nonisolated static func readInterfaceBytes() -> ByteSample? {
        let targetName = PhysicalInterface.current()?.name
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
        defer { freeifaddrs(addresses) }

        var rx: UInt32 = 0
        var tx: UInt32 = 0
        var interfaces: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let addr = entry.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.pointee.ifa_data else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            if let targetName {
                guard name == targetName else { continue }
            } else {
                guard name.hasPrefix("en") else { continue }
            }
            let ifData = data.assumingMemoryBound(to: if_data.self).pointee
            rx &+= ifData.ifi_ibytes
            tx &+= ifData.ifi_obytes
            interfaces.append("\(name):\(if_nametoindex(name))")
            if targetName != nil { break }
        }
        guard !interfaces.isEmpty else { return nil }
        return ByteSample(rx: rx, tx: tx, interface: interfaces.sorted().joined(separator: ","))
    }
}
#endif
