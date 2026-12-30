import WebKit
import XCTest
@testable import newsly

final class LearningDeckWebViewTests: XCTestCase {
    private let deckURL = URL(string: "https://news.willemsavenue.com/learning/signed/abc123/")!

    func testAllowsSameDeckDocumentFragmentAndAssets() {
        let slideHash = URL(string: "https://news.willemsavenue.com/learning/signed/abc123/#/2/1")!
        let sourceNotes = URL(string: "https://news.willemsavenue.com/learning/signed/abc123/source-notes")!
        let asset = URL(string: "https://news.willemsavenue.com/learning/signed/abc123/assets/fig1.svg")!

        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: slideHash,
                allowedURL: deckURL,
                isMainFrame: true,
                navigationType: .other
            ),
            .allow
        )
        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: sourceNotes,
                allowedURL: deckURL,
                isMainFrame: true,
                navigationType: .linkActivated
            ),
            .allow
        )
        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: asset,
                allowedURL: deckURL,
                isMainFrame: false,
                navigationType: .other
            ),
            .allow
        )
    }

    func testBlocksSameOriginEscapeToAdminOrOtherDeck() {
        let adminURL = URL(string: "https://news.willemsavenue.com/admin/")!
        let otherDeckURL = URL(string: "https://news.willemsavenue.com/learning/signed/other999/")!
        let traversalURL = URL(string: "https://news.willemsavenue.com/learning/signed/abc123/../../../admin/")!

        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: adminURL,
                allowedURL: deckURL,
                isMainFrame: true,
                navigationType: .other
            ),
            .cancel
        )
        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: otherDeckURL,
                allowedURL: deckURL,
                isMainFrame: true,
                navigationType: .other
            ),
            .cancel
        )
        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: traversalURL,
                allowedURL: deckURL,
                isMainFrame: true,
                navigationType: .other
            ),
            .cancel
        )
    }

    func testExternalLinksOpenExternallyOnLinkActivationAndScriptRedirectsCancel() {
        let externalURL = URL(string: "https://example.com/paper")!
        let javascriptURL = URL(string: "javascript:alert(1)")!

        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: externalURL,
                allowedURL: deckURL,
                isMainFrame: true,
                navigationType: .linkActivated
            ),
            .openExternally(externalURL)
        )
        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: externalURL,
                allowedURL: deckURL,
                isMainFrame: true,
                navigationType: .other
            ),
            .cancel
        )
        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: externalURL,
                allowedURL: deckURL,
                isMainFrame: false,
                navigationType: .linkActivated
            ),
            .cancel
        )
        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: javascriptURL,
                allowedURL: deckURL,
                isMainFrame: true,
                navigationType: .linkActivated
            ),
            .cancel
        )
    }

    func testFileURLStaysWithinDeckDirectory() {
        let localDeck = URL(fileURLWithPath: "/tmp/decks/deck1/index.html")
        let localAsset = URL(fileURLWithPath: "/tmp/decks/deck1/assets/chart.svg")
        let parentFile = URL(fileURLWithPath: "/tmp/decks/secret.txt")

        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: localAsset,
                allowedURL: localDeck,
                isMainFrame: true,
                navigationType: .other
            ),
            .allow
        )
        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: parentFile,
                allowedURL: localDeck,
                isMainFrame: true,
                navigationType: .other
            ),
            .cancel
        )
    }
}
