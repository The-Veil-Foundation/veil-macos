import XCTest
@testable import XrayClient

final class UpdateIntegrityTests: XCTestCase {

    func testGitHubDigestIsNormalized() {
        XCTAssertEqual(
            UpdateIntegrity.expectedDigest(
                from: "sha256:BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testUnknownOrMissingDigestsAreNotClaimed() {
        XCTAssertNil(UpdateIntegrity.expectedDigest(from: nil))
        XCTAssertNil(UpdateIntegrity.expectedDigest(from: ""))
        XCTAssertNil(UpdateIntegrity.expectedDigest(from: "sha512:abcd"))
        XCTAssertNil(UpdateIntegrity.expectedDigest(from: "sha256:not-hex"))
        XCTAssertNil(UpdateIntegrity.expectedDigest(from: "sha256:abcd"))
    }

    func testAFileHashesToItsKnownDigest() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-digest-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let digest = try UpdateIntegrity.sha256(ofFileAt: url)
        XCTAssertEqual(digest,
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertNoThrow(try UpdateIntegrity.verify(file: url, expected: digest))
    }

    func testAModifiedFileIsRejected() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-digest-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(
            try UpdateIntegrity.verify(
                file: url,
                expected: "0000000000000000000000000000000000000000000000000000000000000000")
        ) { error in
            XCTAssertEqual(error as? UpdateIntegrity.Failure, .checksumMismatch)
        }
    }
}
