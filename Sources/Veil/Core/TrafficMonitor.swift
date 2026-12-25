#if os(macOS)
import Foundation
import Observation

/// Rates and session totals from the active core.
@MainActor
@Observable
final class TrafficMonitor {
    private(set) var rxPerSec: Double = 0
    private(set) var txPerSec: Double = 0
    private(set) var upTotal: UInt64 = 0
    private(set) var downTotal: UInt64 = 0
    private(set) var vpnUpTotal: UInt64 = 0
    private(set) var vpnDownTotal: UInt64 = 0
    private(set) var tcpActive: UInt64 = 0
    private(set) var udpActive: UInt64 = 0

    private(set) var directUpTotal: UInt64 = 0
    private(set) var directDownTotal: UInt64 = 0

    func run(control: ControlAPIClient?) async {
        guard let control else { return }
        while !Task.isCancelled {
            do {
                for try await tick in control.trafficStream() {
                    guard !Task.isCancelled else { return }
                    apply(tick)
                }
            } catch {
                if Task.isCancelled { return }
            }
            rxPerSec = 0
            txPerSec = 0
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    func apply(_ tick: ControlAPIClient.TrafficTick) {
        rxPerSec = Double(tick.down)
        txPerSec = Double(tick.up)
        upTotal = tick.upTotal
        downTotal = tick.downTotal
        directUpTotal = tick.directUp
        directDownTotal = tick.directDown
        vpnUpTotal = tick.vpnUp
        vpnDownTotal = tick.vpnDown
        tcpActive = tick.tcpActive
        udpActive = tick.udpActive
    }

    func reset() {
        apply(.init(up: 0, down: 0))
    }
}
#endif
