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
        let encodedTraversalURL = URL(
            string: "https://news.willemsavenue.com/learning/signed/abc123/%2e%2e/%2e%2e/%2e%2e/admin/"
        )!
        let encodedSlashTraversalURL = URL(
            string: "https://news.willemsavenue.com/learning/signed/abc123/..%2f..%2f..%2fadmin/"
        )!
        let doubleEncodedTraversalURL = URL(
            string: "https://news.willemsavenue.com/learning/signed/abc123/%252e%252e/%252e%252e/admin/"
        )!

        for blockedURL in [
            adminURL,
            otherDeckURL,
            traversalURL,
            encodedTraversalURL,
            encodedSlashTraversalURL,
            doubleEncodedTraversalURL,
        ] {
            XCTAssertEqual(
                LearningDeckNavigationPolicy.decide(
                    targetURL: blockedURL,
                    allowedURL: deckURL,
                    isMainFrame: true,
                    navigationType: .other
                ),
                .cancel,
                "Expected script navigation to \(blockedURL.absoluteString) to cancel"
            )
            XCTAssertEqual(
                LearningDeckNavigationPolicy.decide(
                    targetURL: blockedURL,
                    allowedURL: deckURL,
                    isMainFrame: true,
                    navigationType: .linkActivated
                ),
                .cancel,
                "Expected link-activated same-origin escape \(blockedURL.absoluteString) to cancel"
            )
        }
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
        let encodedParentFile = URL(string: "file:///tmp/decks/deck1/%2e%2e/secret.txt")!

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
        XCTAssertEqual(
            LearningDeckNavigationPolicy.decide(
                targetURL: encodedParentFile,
                allowedURL: localDeck,
                isMainFrame: true,
                navigationType: .other
            ),
            .cancel
        )
    }
}
