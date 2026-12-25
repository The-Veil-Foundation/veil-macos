import XCTest
import VeilHelperKit

final class CoreLogSnapshotTests: XCTestCase {
    func testRepeatedMessagesAndBytePositions() throws {
        let history = "π\nA\n"
        let old = CoreLogSnapshot(file: "one", start: 0, bytes: Data(history.utf8))
        let next = CoreLogSnapshot(file: "one", start: 0, bytes: Data((history + "B\nA\n").utf8))
        let wire = try JSONEncoder().encode(next)
        let received = try JSONDecoder().decode(CoreLogSnapshot.self, from: wire)
        XCTAssertEqual(received.lines(after: old.cursor), ["B", "A"])
        XCTAssertTrue(received.lines(after: next.cursor).isEmpty)
        XCTAssertTrue(old.lines(after: next.cursor).isEmpty)
    }

    func testRotationAndClippedWindow() {
        let old = CoreLogSnapshot(file: "one", start: 0, bytes: Data("old\n".utf8))
        let clipped = CoreLogSnapshot(file: "one", start: 100, bytes: Data("partial\nvalid\n".utf8))
        XCTAssertEqual(clipped.lines(after: old.cursor), ["valid"])
        let rotated = CoreLogSnapshot(file: "two", start: 0, bytes: Data("A\n".utf8))
        XCTAssertEqual(rotated.lines(after: clipped.cursor), ["A"])
    }
}
