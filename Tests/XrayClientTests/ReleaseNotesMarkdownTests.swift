import XCTest
@testable import XrayClient

final class ReleaseNotesMarkdownTests: XCTestCase {

    func testParsesHeadingsWrappedBulletsParagraphsAndCodeBlocks() {
        let source = """
        ### Added

        - Support SOCKS (`socks5://`)
          and HTTP proxies across cores.
        - Include core versions in diagnostics.

        ### Changed

        Short summary line
        wrapped across two lines.

        ```
        sing-box version
        ```
        """

        let blocks = ReleaseNotesMarkdown.parse(source)
        XCTAssertEqual(blocks, [
            .heading(level: 3, text: "Added"),
            .bullet("Support SOCKS (`socks5://`) and HTTP proxies across cores."),
            .bullet("Include core versions in diagnostics."),
            .heading(level: 3, text: "Changed"),
            .paragraph("Short summary line wrapped across two lines."),
            .codeBlock("sing-box version")
        ])
    }

    func testEmptyInputProducesNoBlocks() {
        XCTAssertEqual(ReleaseNotesMarkdown.parse("   \n\n  "), [])
    }
}
