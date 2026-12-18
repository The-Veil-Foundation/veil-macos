import XCTest
@testable import XrayClient

final class BalancerStrategyTests: XCTestCase {

    private func entry() -> ProxyConfig {
        var main = ProxyConfig(name: "Europe | Auto", proto: .vless, address: "1.1.1.1", port: 443)
        main.uuid = "3F2504E0-4F89-11D3-9A0C-0305E82C3301"
        var second = main
        second.address = "2.2.2.2"
        main.alternates = [second]
        return main
    }

    private func balancer(_ config: [String: Any]) -> [String: Any]? {
        ((config["routing"] as? [String: Any])?["balancers"] as? [[String: Any]])?.first
    }

    func testStrategiesReachCore() {
        for strategy in BalancerStrategy.allCases {
            let config = VeilCoreProfileBuilder.singleProfileObject(for: entry(), balancerStrategy: strategy)
            let rendered = balancer(config)?["strategy"] as? [String: Any]
            XCTAssertEqual(rendered?["type"] as? String, strategy.rawValue)
        }
    }

    func testASingleServerHasNoBalancer() {
        var single = entry()
        single.alternates = nil
        XCTAssertNil(balancer(VeilCoreProfileBuilder.singleProfileObject(for: single)))
    }
}
