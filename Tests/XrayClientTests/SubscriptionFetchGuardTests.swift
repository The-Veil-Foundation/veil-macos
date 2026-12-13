import XCTest
@testable import XrayClient

/// What the subscription loader accepts before it touches the network.
final class SubscriptionFetchGuardTests: XCTestCase {

    func testPanelURLsAreAccepted() {
        XCTAssertNotNil(SubscriptionFetcher.subscriptionURL("https://panel.example/sub/abc"))
        XCTAssertNotNil(SubscriptionFetcher.subscriptionURL("http://127.0.0.1:8080/sub/abc"))
        XCTAssertNotNil(SubscriptionFetcher.subscriptionURL("HTTPS://panel.example/sub/abc"))
    }

    func testOtherSchemesAreRefused() {
        XCTAssertNil(SubscriptionFetcher.subscriptionURL("file://localhost/etc/passwd"))
        XCTAssertNil(SubscriptionFetcher.subscriptionURL("ftp://panel.example/sub"))
        XCTAssertNil(SubscriptionFetcher.subscriptionURL("data:text/plain,hello"))
        XCTAssertNil(SubscriptionFetcher.subscriptionURL("javascript:alert(1)"))
    }

    func testAMissingHostIsRefused() {
        XCTAssertNil(SubscriptionFetcher.subscriptionURL("https:///sub/abc"))
        XCTAssertNil(SubscriptionFetcher.subscriptionURL("not a url"))
        XCTAssertNil(SubscriptionFetcher.subscriptionURL(""))
    }

    func testTheSizeLimitIsLargeEnoughForARealSubscription() {
        // A subscription of 10k nodes is a few megabytes; the cap only has to
        // catch a broken or hostile reply.
        XCTAssertGreaterThanOrEqual(SubscriptionFetcher.maxBodyBytes, 8 * 1024 * 1024)
        XCTAssertEqual(SubscriptionFetcher.FetchError.tooLarge(1).errorDescription?.isEmpty, false)
    }
}