import UIKit
import XCTest
@testable import newsly

final class DigDeeperTextViewTests: XCTestCase {
    @MainActor
    func testMountedReaderDisablesTextDrag() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let textView = DigDeeperTextView()
        textView.isEditable = false
        textView.attributedText = NSAttributedString(string: "Selectable reader text")
        window.addSubview(textView)

        XCTAssertTrue(textView.window === window)
        let dragInteraction = try XCTUnwrap(textView.textDragInteraction)
        XCTAssertFalse(dragInteraction.isEnabled)
    }
}
