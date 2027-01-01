#if os(macOS)
import XCTest
import Observation
import os
@testable import Veil

@MainActor
final class UpdateCheckerTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "veil.tests.updater.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    func testDefaultsOnFreshInstall() {
        let updater = UpdateChecker(defaults: defaults)
        XCTAssertTrue(updater.automaticallyChecks)
        XCTAssertFalse(updater.automaticallyInstalls)
    }

    func testAutomaticallyInstallsNotifiesObserversBothWays() {
        let updater = UpdateChecker(defaults: defaults)
        XCTAssertFalse(updater.automaticallyInstalls)

        let turnedOn = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = updater.automaticallyInstalls
        } onChange: {
            turnedOn.withLock { $0 = true }
        }

        updater.automaticallyInstalls = true
        XCTAssertTrue(turnedOn.withLock { $0 }, "Toggling automaticallyInstalls false -> true must notify @Observable observers")
        XCTAssertTrue(updater.automaticallyInstalls)

        let turnedOff = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = updater.automaticallyInstalls
        } onChange: {
            turnedOff.withLock { $0 = true }
        }

        updater.automaticallyInstalls = false
        XCTAssertTrue(turnedOff.withLock { $0 }, "Toggling automaticallyInstalls true -> false must notify @Observable observers")
        XCTAssertFalse(updater.automaticallyInstalls)
    }

    func testAutomaticallyChecksNotifiesObserversBothWays() {
        let updater = UpdateChecker(defaults: defaults)
        XCTAssertTrue(updater.automaticallyChecks)

        let turnedOff = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = updater.automaticallyChecks
        } onChange: {
            turnedOff.withLock { $0 = true }
        }

        updater.automaticallyChecks = false
        XCTAssertTrue(turnedOff.withLock { $0 }, "Toggling automaticallyChecks true -> false must notify @Observable observers")
        XCTAssertFalse(updater.automaticallyChecks)

        let turnedOn = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = updater.automaticallyChecks
        } onChange: {
            turnedOn.withLock { $0 = true }
        }

        updater.automaticallyChecks = true
        XCTAssertTrue(turnedOn.withLock { $0 }, "Toggling automaticallyChecks false -> true must notify @Observable observers")
        XCTAssertTrue(updater.automaticallyChecks)
    }

    func testPreferencesPersistAcrossInstances() {
        let first = UpdateChecker(defaults: defaults)
        first.automaticallyChecks = false
        first.automaticallyInstalls = true

        let second = UpdateChecker(defaults: defaults)
        XCTAssertFalse(second.automaticallyChecks)
        XCTAssertTrue(second.automaticallyInstalls)
    }
}
#endif
