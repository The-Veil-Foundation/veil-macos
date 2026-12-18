#if os(macOS)
import XCTest
@testable import XrayClient

@MainActor
final class TrafficMonitorTests: XCTestCase {

    func test64BitTotalsAndReset() {
        let monitor = TrafficMonitor()
        let total = UInt64(UInt32.max) + 10
        monitor.apply(.init(up: 10, down: 20, upTotal: total, downTotal: total, directUp: 100))
        XCTAssertEqual(monitor.upTotal, total)
        XCTAssertEqual(monitor.directUpTotal, 100)
        monitor.reset()
        XCTAssertEqual(monitor.downTotal, 0)
        XCTAssertEqual(monitor.rxPerSec, 0)
        XCTAssertEqual(monitor.directUpTotal, 0)
    }

    func testApplyControlAPITrafficTickUpdatesRatesAndTotals() throws {
        let json = #"{"up":1200,"down":4800,"upTotal":50000,"downTotal":250000,"vpnUp":40000,"vpnDown":200000,"directUp":10000,"directDown":50000,"tcpActive":7,"udpActive":2}"#
        let tick = try XCTUnwrap(ControlAPIClient.parseTrafficTick(Data(json.utf8)))
        let monitor = TrafficMonitor()
        monitor.apply(tick)
        XCTAssertEqual(monitor.txPerSec, 1200)
        XCTAssertEqual(monitor.rxPerSec, 4800)
        XCTAssertEqual(monitor.upTotal, 50000)
        XCTAssertEqual(monitor.downTotal, 250000)
        XCTAssertEqual(monitor.vpnUpTotal, 40000)
        XCTAssertEqual(monitor.vpnDownTotal, 200000)
        XCTAssertEqual(monitor.tcpActive, 7)
        XCTAssertEqual(monitor.udpActive, 2)
    }
}
#endif
