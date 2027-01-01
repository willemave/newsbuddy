import XCTest

final class DetailReaderUITests: XCTestCase {
    func testDetailOpensOneReadingSurfaceThatFlipsToWebAndCreatesDecks() {
        let app = launchDetailActionBars()

        let more = app.buttons.matching(identifier: "content.action.more").firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["content.action.open_external"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "content.action.reader").count, 2)
        XCTAssertEqual(app.buttons.matching(identifier: "content.action.deck").count, 3)
        attachScreenshot(app, named: "detail-action-bars")

        more.tap()
        let reader = app.buttons.matching(identifier: "content.action.reader")
            .matching(NSPredicate(format: "label == %@", "Read transcript")).firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 3))
        reader.tap()
        XCTAssertTrue(app.staticTexts["article.reader.title"].waitForExistence(timeout: 5))
        let toggle = app.buttons["article.reader.toggle_mode"]
        let deck = app.buttons["article.reader.create_deck"]
        let increase = app.buttons["article.reader.text_size.increase"]
        XCTAssertEqual(toggle.label, "Show original page")
        XCTAssertTrue(deck.exists)
        // The mode toggle owns the toolbar's trailing corner.
        XCTAssertGreaterThan(toggle.frame.minX, deck.frame.maxX)
        XCTAssertGreaterThan(deck.frame.minX, increase.frame.maxX)
        attachScreenshot(app, named: "reader-text")

        toggle.tap()
        XCTAssertTrue(app.descendants(matching: .any)["article.reader.web"].waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.label, "Show reader")
        XCTAssertFalse(increase.exists)
        XCTAssertTrue(deck.exists)
        _ = app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 10)
        attachScreenshot(app, named: "reader-web")

        deck.tap()
        XCTAssertTrue(app.descendants(matching: .any)["learning_deck.create.sheet"].waitForExistence(timeout: 5))
        attachScreenshot(app, named: "reader-deck-sheet")
        app.buttons["learning_deck.create.cancel"].tap()

        toggle.tap()
        XCTAssertTrue(app.staticTexts["article.reader.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(increase.exists)
    }

    func testDownloadMoreIsAvailableOnlyForPodcastAndArticle() {
        let app = launchDetailActionBars()
        let menus = app.buttons.matching(identifier: "content.action.more")
        XCTAssertTrue(menus.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(menus.count, 3)
        menus.element(boundBy: 2).tap()
        let share = app.buttons["content.action.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["content.action.download_more"].exists)
        share.tap()
        XCTAssertTrue(share.waitForNonExistence(timeout: 3))
        menus.firstMatch.tap()
        let download = app.buttons["content.action.download_more"]
        XCTAssertTrue(download.waitForExistence(timeout: 3))
        XCTAssertEqual(download.label, "Download more from this series")
        download.tap()
        XCTAssertTrue(download.waitForNonExistence(timeout: 3))
    }

    func testDetailDeckButtonOpensDeckCreation() {
        let app = launchDetailActionBars()

        let deck = app.buttons.matching(identifier: "content.action.deck").element(boundBy: 1)
        XCTAssertTrue(deck.waitForExistence(timeout: 5))
        XCTAssertEqual(deck.label, "Learning Deck")
        deck.tap()
        XCTAssertTrue(app.descendants(matching: .any)["learning_deck.create.sheet"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["New learning deck"].exists)
    }

    func testConsistentActionOrderAndNewsDeckCreation() {
        let app = launchDetailActionBars()

        let deck = app.buttons.matching(identifier: "content.action.deck").element(boundBy: 2)
        XCTAssertTrue(deck.waitForExistence(timeout: 5))
        XCTAssertEqual(deck.label, "Create Learning Deck")
        for index in 0..<3 {
            let save = index == 2 ? app.buttons["content.action.convert"] :
                app.buttons.matching(identifier: "content.action.knowledge").element(boundBy: index)
            let consume = index == 0 ? app.buttons["content.action.podcast_audio"] :
                app.buttons.matching(identifier: "content.action.reader").element(boundBy: index - 1)
            let ask = app.buttons.matching(identifier: "content.action.knowledge_actions").element(boundBy: index)
            let create = app.buttons.matching(identifier: "content.action.deck").element(boundBy: index)
            let more = app.buttons.matching(identifier: "content.action.more").element(boundBy: index)
            XCTAssertEqual(more.label, "More")
            let row = [save, consume, ask, create, more].map(\.frame)
            for (left, right) in zip(row, row.dropFirst()) {
                XCTAssertEqual(left.midY, right.midY, accuracy: 1)
                XCTAssertGreaterThan(right.minX, left.maxX)
            }
        }

        deck.tap()
        let sheet = app.descendants(matching: .any)["learning_deck.create.sheet"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["New learning deck"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["learning_deck.create.focus"].exists)
        XCTAssertTrue(app.buttons["learning_deck.focus_mic"].exists)
        XCTAssertTrue(app.buttons["learning_deck.create.submit"].isEnabled)
        attachScreenshot(app, named: "news-deck-sheet")
        app.buttons["learning_deck.create.cancel"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(deck.isHittable)
    }

    func testDetailHeadersShowPublishedDateAndLeftEdgeSwipeReturnsToPreviousScreen() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-newslyE2EEnabled", "YES",
            "-newslyE2EVisualState", "detail-header-swipe"
        ]
        app.launch()

        let openButton = app.buttons["e2e.detail_swipe.open"]
        XCTAssertTrue(openButton.waitForExistence(timeout: 5))
        openButton.tap()

        let articleTitle = app.staticTexts["content.detail.title.102"]
        XCTAssertTrue(articleTitle.waitForExistence(timeout: 5))

        let metadataTexts = app.staticTexts.matching(identifier: "content.detail.screen")
            .allElementsBoundByIndex
            .map(\.label)
        XCTAssertTrue(metadataTexts.contains { $0.contains("The Verge") && $0.contains("Published") })
        XCTAssertTrue(metadataTexts.contains { $0.contains("Stratechery") && $0.contains("Published") })
        XCTAssertTrue(metadataTexts.contains { $0.contains("Acquired") && $0.contains("Published") })
        XCTAssertTrue(metadataTexts.contains { $0.contains("Example Press") && !$0.contains("Published") })
        attachScreenshot(app, named: "detail-headers-published-dates")

        // Vertical scroll must scroll without popping the detail screen.
        let scrollStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.72))
        let scrollEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.28))
        scrollStart.press(forDuration: 0.02, thenDragTo: scrollEnd, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.buttons["navigation.back"].exists)

        // Trailing-edge right-to-left swipe still advances to the next item.
        let stateLabel = app.staticTexts["e2e.detail_swipe.state"]
        XCTAssertEqual(stateLabel.label, "depth-1-index-1")
        let trailingStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.50))
        let trailingEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.50))
        trailingStart.press(forDuration: 0.02, thenDragTo: trailingEnd, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.staticTexts["depth-1-index-2"].waitForExistence(timeout: 3))

        let swipeVelocity = XCUIGestureVelocity(2000)

        // Short slow drag that cancels mid-pop must keep detail on screen and
        // leave subsequent swipe-back working.
        let cancelStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.50))
        let cancelEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.50))
        cancelStart.press(forDuration: 0.02, thenDragTo: cancelEnd, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["navigation.back"].exists)

        // Left-to-right swipe from the leading screen edge pops back natively.
        let edgeStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.50))
        let edgeEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.50))
        edgeStart.press(forDuration: 0.02, thenDragTo: edgeEnd, withVelocity: swipeVelocity, thenHoldForDuration: 0)
        XCTAssertTrue(openButton.waitForExistence(timeout: 5))
        attachScreenshot(app, named: "detail-after-left-edge-swipe-back")

        // Full-width left-to-right swipe across the article body also pops back natively
        // (matching iOS 26 interactiveContentPopGestureRecognizer) even after scrolling,
        // and works across stacked pushes ("More coverage").
        openButton.tap()
        XCTAssertTrue(articleTitle.waitForExistence(timeout: 5))
        let openNested = app.buttons["e2e.detail_swipe.open_nested"]
        XCTAssertTrue(openNested.waitForExistence(timeout: 3))
        openNested.tap()
        XCTAssertTrue(app.staticTexts["depth-2-index-1"].waitForExistence(timeout: 5))

        let bodyStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.50))
        let bodyEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.50))
        bodyStart.press(forDuration: 0.02, thenDragTo: bodyEnd, withVelocity: swipeVelocity, thenHoldForDuration: 0)
        XCTAssertTrue(app.staticTexts["depth-1-index-1"].waitForExistence(timeout: 5))

        bodyStart.press(forDuration: 0.02, thenDragTo: bodyEnd, withVelocity: swipeVelocity, thenHoldForDuration: 0)
        XCTAssertTrue(openButton.waitForExistence(timeout: 5))

        // Matched zoom destination (Articles/Podcasts) also supports both edge and body swipe back.
        let openZoomButton = app.buttons["e2e.detail_swipe.open_zoom"]
        XCTAssertTrue(openZoomButton.waitForExistence(timeout: 5))
        openZoomButton.tap()
        XCTAssertTrue(articleTitle.waitForExistence(timeout: 5))
        edgeStart.press(forDuration: 0.02, thenDragTo: edgeEnd, withVelocity: swipeVelocity, thenHoldForDuration: 0)
        XCTAssertTrue(openZoomButton.waitForExistence(timeout: 5))

        openZoomButton.tap()
        XCTAssertTrue(articleTitle.waitForExistence(timeout: 5))
        bodyStart.press(forDuration: 0.02, thenDragTo: bodyEnd, withVelocity: swipeVelocity, thenHoldForDuration: 0)
        XCTAssertTrue(openZoomButton.waitForExistence(timeout: 5))

        // Open Duo wide pane root (`onDismiss == nil`) must NOT pop on swipe back.
        let openPaneRootButton = app.buttons["e2e.detail_swipe.open_pane_root"]
        XCTAssertTrue(openPaneRootButton.waitForExistence(timeout: 5))
        openPaneRootButton.tap()
        XCTAssertTrue(articleTitle.waitForExistence(timeout: 5))
        edgeStart.press(forDuration: 0.02, thenDragTo: edgeEnd, withVelocity: swipeVelocity, thenHoldForDuration: 0)
        XCTAssertTrue(articleTitle.exists)
        bodyStart.press(forDuration: 0.02, thenDragTo: bodyEnd, withVelocity: swipeVelocity, thenHoldForDuration: 0)
        XCTAssertTrue(articleTitle.exists)
        app.buttons["navigation.back"].tap()
        XCTAssertTrue(openPaneRootButton.waitForExistence(timeout: 5))

        // Open Duo upright simulation (no NavigationStack, detail offset beside the 52 pt rail):
        // both rail-edge and body left-to-right swipes return to the list.
        let openRailButton = app.buttons["e2e.detail_swipe.open_rail"]
        XCTAssertTrue(openRailButton.waitForExistence(timeout: 5))
        openRailButton.tap()
        XCTAssertTrue(articleTitle.waitForExistence(timeout: 5))

        let railEdgeStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.50))
        let railEdgeEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.50))
        railEdgeStart.press(forDuration: 0.02, thenDragTo: railEdgeEnd, withVelocity: swipeVelocity, thenHoldForDuration: 0)
        XCTAssertTrue(openRailButton.waitForExistence(timeout: 5))

        openRailButton.tap()
        XCTAssertTrue(articleTitle.waitForExistence(timeout: 5))
        let railBodyStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.50))
        railBodyStart.press(forDuration: 0.02, thenDragTo: bodyEnd, withVelocity: swipeVelocity, thenHoldForDuration: 0)
        XCTAssertTrue(openRailButton.waitForExistence(timeout: 5))
    }

    private func launchDetailActionBars() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-newslyE2EEnabled", "YES",
            "-newslyE2EVisualState", "detail-action-bar"
        ]
        app.launch()
        return app
    }

    private func attachScreenshot(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
