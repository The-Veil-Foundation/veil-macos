#if os(macOS)
import XCTest
@testable import XrayClient

@MainActor
final class TrafficMonitorTests: XCTestCase {

    func testRecordComputesBytesPerSecond() {
        let monitor = TrafficMonitor()
        monitor.record(
            previous: .init(rx: 1_000, tx: 500),
            current: .init(rx: 5_000, tx: 1_500),
            elapsedSeconds: 2.0
        )
        XCTAssertEqual(monitor.rxPerSec, 2_000, accuracy: 0.01)
        XCTAssertEqual(monitor.txPerSec, 500, accuracy: 0.01)
    }

    func testInterfaceChangeStartsAnotherSamplePair() {
        let monitor = TrafficMonitor()
        let wifi = TrafficMonitor.ByteSample(rx: 1_000_000, tx: 200_000, interface: "en0")
        let wired = TrafficMonitor.ByteSample(rx: 100, tx: 200, interface: "en1")
        monitor.record(previous: wifi, current: wired, elapsedSeconds: 1)
        XCTAssertEqual(monitor.rxPerSec, 0)
        XCTAssertEqual(monitor.txPerSec, 0)
        monitor.record(previous: wired, current: .init(rx: 150, tx: 275, interface: "en1"), elapsedSeconds: 1)
        XCTAssertEqual(monitor.rxPerSec, 50)
        XCTAssertEqual(monitor.txPerSec, 75)
    }

    func testRecordHandlesUInt32CounterWrapAround() {
        let monitor = TrafficMonitor()
        monitor.record(
            previous: .init(rx: UInt32.max - 99, tx: UInt32.max - 19),
            current: .init(rx: 900, tx: 80),
            elapsedSeconds: 1.0
        )
        XCTAssertEqual(monitor.rxPerSec, 1_000, accuracy: 0.01)
        XCTAssertEqual(monitor.txPerSec, 100, accuracy: 0.01)
    }

    func testRecordIgnoresTooShortIntervalAndKeepsPreviousRate() {
        let monitor = TrafficMonitor()
        monitor.record(
            previous: .init(rx: 0, tx: 0),
            current: .init(rx: 2_048, tx: 1_024),
            elapsedSeconds: 1.0
        )
        monitor.record(
            previous: .init(rx: 2_048, tx: 1_024),
            current: .init(rx: 2_048, tx: 1_024),
            elapsedSeconds: 0.05
        )
        XCTAssertEqual(monitor.rxPerSec, 2_048, accuracy: 0.01)
        XCTAssertEqual(monitor.txPerSec, 1_024, accuracy: 0.01)
    }

    func testRunDisconnectedResetsRatesToZero() async {
        let monitor = TrafficMonitor()
        monitor.record(
            previous: .init(rx: 0, tx: 0),
            current: .init(rx: 10_000, tx: 5_000),
            elapsedSeconds: 1.0
        )
        await monitor.run(whileConnected: false)
        XCTAssertEqual(monitor.rxPerSec, 0)
        XCTAssertEqual(monitor.txPerSec, 0)
    }

    func testRunSamplesWhileConnectedAndKeepsRateAcrossCancellation() async {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var step: UInt32 = 0

            func next() -> TrafficMonitor.ByteSample {
                lock.lock()
                defer { lock.unlock() }
                step += 1
                return .init(rx: step * 100_000, tx: step * 25_000)
            }
        }

        let counter = Counter()
        let monitor = TrafficMonitor(interval: .milliseconds(150)) {
            counter.next()
        }

        let task = Task {
            await monitor.run(whileConnected: true)
        }
        try? await Task.sleep(for: .milliseconds(350))
        task.cancel()
        await task.value

        XCTAssertGreaterThan(monitor.rxPerSec, 0)
        XCTAssertGreaterThan(monitor.txPerSec, 0)
    }
}
#endif
