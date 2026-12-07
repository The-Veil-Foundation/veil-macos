import XCTest
import VeilHelperKit

/// The helper decides the tunnel is up by reading the route table, so this
/// parse is what stands between "connected" and a tunnel that carries nothing.
final class RouteOutputTests: XCTestCase {

    func testTheInterfaceIsReadFromRealOutput() {
        let output = """
           route to: 1.1.1.1
        destination: default
               mask: default
            gateway: 172.19.0.1
          interface: utun7
              flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
         recvpipe  sendpipe  ssthresh  rtt,msec    rttvar  hopcount      mtu     expire
               0         0         0         0         0         0      9000         0
        """
        XCTAssertEqual(RouteOutput.interface(in: output), "utun7")
    }

    func testPhysicalInterfaceIsReportedAsItself() {
        let output = """
           route to: 1.1.1.1
        destination: default
            gateway: 192.168.1.1
          interface: en0
        """
        XCTAssertEqual(RouteOutput.interface(in: output), "en0")
    }

    func testOutputWithoutAnInterfaceIsNil() {
        XCTAssertNil(RouteOutput.interface(in: ""))
        XCTAssertNil(RouteOutput.interface(in: "route: writing to routing socket: not in table"))
    }

    func testAColonInAValueDoesNotConfuseTheParse() {
        let output = """
           route to: 2001:4860:4860::8888
          interface: utun3
        """
        XCTAssertEqual(RouteOutput.interface(in: output), "utun3")
    }
}