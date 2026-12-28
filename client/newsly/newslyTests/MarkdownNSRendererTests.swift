import UIKit
import XCTest
@testable import newsly

final class MarkdownNSRendererTests: XCTestCase {
    private let renderer = MarkdownNSRenderer(
        baseFont: .appReaderBody,
        textColor: .black,
        traitCollection: UITraitCollection(userInterfaceStyle: .light)
    )

    func testTrailingTrimKeepsTextAfterEmojiAndCombinedCharacters() {
        XCTAssertEqual(renderer.render("🎉👩‍👩‍👧 Cafe\u{301} is open\n\n").string, "🎉👩‍👩‍👧 Cafe\u{301} is open")
        XCTAssertEqual(renderer.render("Ends with 👍🏽\n").string, "Ends with 👍🏽")
    }

    func testBlocksStartOnTheirOwnLines() {
        let text = renderer.render("Intro\nmore\n- one\n- two\nAfter\n1. first\n> quote").string
        XCTAssertEqual(text, "Intro more\n• one\n• two\nAfter\n1. first\n|   quote")
    }

    /// Setting text on an unsized view must not lay it out, and must still show all of it later.
    @MainActor
    func testTextSetBeforeTheViewIsSizedIsLaidOutOnlyOnceSized() throws {
        let text = renderer.render(String(repeating: "A transcript sentence. ", count: 400))
        let early = DigDeeperTextView()
        let sized = DigDeeperTextView(frame: CGRect(x: 0, y: 0, width: 350, height: 100))
        for view in [early, sized] {
            view.isScrollEnabled = false
            view.attributedText = text
        }
        let layout = try XCTUnwrap(early.textLayoutManager)
        XCTAssertEqual(layout.usageBoundsForTextContainer.height, 0)

        let target = CGSize(width: 350, height: CGFloat.greatestFiniteMagnitude)
        XCTAssertEqual(early.attributedText, sized.attributedText)
        XCTAssertGreaterThan(early.sizeThatFits(target).height, 1_000)
        XCTAssertEqual(early.sizeThatFits(target), sized.sizeThatFits(target))
    }
}
