//
//  ContentDetailTests.swift
//  newslyTests
//

import CoreGraphics
import SwiftUI
import XCTest
@testable import newsly

final class ContentDetailTests: XCTestCase {
    @MainActor
    func testEditorialAgeOmitsMissingDatesAndKeepsShortUnits() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(EditorialAgeFormatter.age(nil, now: now), "")
        XCTAssertEqual(EditorialAgeFormatter.age(.distantPast, now: now), "")
        XCTAssertEqual(EditorialAgeFormatter.age(now, now: now), "now")
        XCTAssertEqual(EditorialAgeFormatter.age(now.addingTimeInterval(-300), now: now), "5m")
        XCTAssertEqual(EditorialAgeFormatter.age(now.addingTimeInterval(-21600), now: now), "6h")
        XCTAssertEqual(EditorialAgeFormatter.age(now.addingTimeInterval(-86_400), now: now), "1d")
        XCTAssertEqual(EditorialAgeFormatter.age(now.addingTimeInterval(-14 * 86_400), now: now), "2w")
        XCTAssertEqual(EditorialAgeFormatter.age(now.addingTimeInterval(-730 * 86_400), now: now), "2y")
    }

    func testDetailSwipeUsesLeftEdgeForDismissAndRightEdgeForForward() {
        // Left-to-right swipe from leading edge always returns to previous screen,
        // even when viewing an item in the middle of a list.
        XCTAssertEqual(
            DetailSwipePolicy.endAction(
                origin: .leadingEdge,
                translationX: 120,
                currentIndex: 1,
                itemCount: 3
            ),
            .dismiss
        )

        // Fast flick from the left edge commits dismiss without needing full travel.
        XCTAssertEqual(
            DetailSwipePolicy.endAction(
                origin: .leadingEdge,
                translationX: 36,
                velocityX: 600,
                currentIndex: 2,
                itemCount: 5
            ),
            .dismiss
        )

        // Short slow drag or reverse flick cancels dismiss.
        XCTAssertEqual(
            DetailSwipePolicy.endAction(
                origin: .leadingEdge,
                translationX: 40,
                velocityX: 50,
                currentIndex: 1,
                itemCount: 3
            ),
            .ignore
        )
        XCTAssertEqual(
            DetailSwipePolicy.endAction(
                origin: .leadingEdge,
                translationX: 120,
                velocityX: -600,
                currentIndex: 1,
                itemCount: 3
            ),
            .ignore
        )
        XCTAssertEqual(
            DetailSwipePolicy.endAction(
                origin: .leadingEdge,
                translationX: 140,
                currentIndex: 1,
                itemCount: 3,
                cancelled: true
            ),
            .ignore
        )

        // Trailing edge still advances to the next item.
        XCTAssertEqual(
            DetailSwipePolicy.endAction(
                origin: .trailingEdge,
                translationX: -120,
                currentIndex: 1,
                itemCount: 3
            ),
            .next
        )

        XCTAssertEqual(
            DetailSwipePolicy.endAction(
                origin: .trailingEdge,
                translationX: 120,
                currentIndex: 1,
                itemCount: 3
            ),
            .ignore
        )

        XCTAssertEqual(
            DetailSwipePolicy.endAction(
                origin: .leadingEdge,
                translationX: 120,
                currentIndex: 0,
                itemCount: 1
            ),
            .dismiss
        )
    }

    func testDetailSwipeOriginAndDirectionGateInteriorAndVerticalGestures() {
        XCTAssertNil(
            DetailSwipePolicy.origin(
                startX: -12,
                viewportWidth: 390,
                edgeWidth: 32,
                canDismiss: true,
                canGoNext: true
            )
        )
        XCTAssertEqual(
            DetailSwipePolicy.origin(
                startX: 18,
                viewportWidth: 390,
                edgeWidth: 32,
                canDismiss: true,
                canGoNext: true
            ),
            .leadingEdge
        )
        XCTAssertEqual(
            DetailSwipePolicy.origin(
                startX: 180,
                viewportWidth: 390,
                edgeWidth: 32,
                canDismiss: true,
                canGoNext: true
            ),
            .leadingEdge
        )
        XCTAssertNil(
            DetailSwipePolicy.origin(
                startX: 180,
                viewportWidth: 390,
                edgeWidth: 32,
                canDismiss: false,
                canGoNext: true
            )
        )
        XCTAssertEqual(
            DetailSwipePolicy.origin(
                startX: 370,
                viewportWidth: 390,
                edgeWidth: 32,
                canDismiss: true,
                canGoNext: true
            ),
            .trailingEdge
        )
        XCTAssertNil(
            DetailSwipePolicy.origin(
                startX: 180,
                viewportWidth: 390,
                edgeWidth: 32,
                canDismiss: false,
                canGoNext: false
            )
        )

        XCTAssertTrue(
            DetailSwipePolicy.shouldBeginPan(
                origin: .leadingEdge,
                velocity: CGPoint(x: 320, y: 40),
                canDismiss: true,
                canGoNext: false
            )
        )
        XCTAssertFalse(
            DetailSwipePolicy.shouldBeginPan(
                origin: .leadingEdge,
                velocity: CGPoint(x: 120, y: 300),
                canDismiss: true,
                canGoNext: false
            )
        )
        XCTAssertFalse(
            DetailSwipePolicy.shouldBeginPan(
                origin: .leadingEdge,
                velocity: CGPoint(x: -320, y: 10),
                canDismiss: true,
                canGoNext: false
            )
        )
    }

    func testPaneRootDetailIgnoresLeadingEdgeDismiss() {
        XCTAssertNil(
            DetailSwipePolicy.origin(
                startX: 12,
                viewportWidth: 390,
                edgeWidth: 44,
                canDismiss: false,
                canGoNext: false
            )
        )
        XCTAssertEqual(
            DetailSwipePolicy.endAction(
                origin: .leadingEdge,
                translationX: 120,
                currentIndex: 0,
                itemCount: 1,
                canDismiss: false
            ),
            .ignore
        )
        XCTAssertNil(
            DetailSwipePolicy.dragOffset(
                origin: .leadingEdge,
                translationX: 120,
                currentIndex: 0,
                itemCount: 1,
                canDismiss: false
            )
        )
    }

    @MainActor
    func testNavigationInteractivePopCoordinatorManagesPoliciesAndRestoresOriginalDelegates() throws {
        let rootVC = UIViewController()
        let firstDetailVC = UIViewController()
        let secondDetailVC = UIViewController()
        let nav = UINavigationController(rootViewController: rootVC)
        nav.loadViewIfNeeded()

        let edgeRecognizer = try XCTUnwrap(nav.interactivePopGestureRecognizer)
        let contentRecognizer = try XCTUnwrap(nav.interactiveContentPopGestureRecognizer)
        let originalEdgeDelegate = edgeRecognizer.delegate
        let originalContentDelegate = contentRecognizer.delegate

        let coordinator = NavigationInteractivePopCoordinator.attach(to: nav)
        XCTAssertIdentical(NavigationInteractivePopCoordinator.attach(to: nav), coordinator)
        XCTAssertIdentical(edgeRecognizer.delegate, coordinator)
        XCTAssertIdentical(contentRecognizer.delegate, coordinator)

        let scrollView = UIScrollView()

        // Single-controller stack cannot pop even if policy is true.
        let rootToken = UUID()
        coordinator.setPolicy(true, for: rootVC, token: rootToken)
        XCTAssertFalse(coordinator.gestureRecognizerShouldBegin(contentRecognizer))
        coordinator.clearPolicy(for: rootVC, token: rootToken)

        // Restoring original delegates when no detail policies remain.
        XCTAssertTrue(edgeRecognizer.delegate === originalEdgeDelegate)
        XCTAssertTrue(contentRecognizer.delegate === originalContentDelegate)

        // Push a detail controller with native pop allowed (News/Article/Podcast detail).
        nav.setViewControllers([rootVC, firstDetailVC], animated: false)
        let firstToken = UUID()
        coordinator.setPolicy(true, for: firstDetailVC, token: firstToken)
        XCTAssertIdentical(contentRecognizer.delegate, coordinator)
        XCTAssertTrue(coordinator.gestureRecognizerShouldBegin(contentRecognizer))
        XCTAssertTrue(
            coordinator.gestureRecognizer(
                contentRecognizer,
                shouldBeRequiredToFailBy: scrollView.panGestureRecognizer
            )
        )

        // Open Duo wide pane root (`allowsNativePop: false`) blocks pop even when count > 1.
        let blockedToken = UUID()
        coordinator.setPolicy(false, for: firstDetailVC, token: blockedToken)
        XCTAssertFalse(coordinator.gestureRecognizerShouldBegin(contentRecognizer))
        XCTAssertFalse(
            coordinator.gestureRecognizer(
                contentRecognizer,
                shouldBeRequiredToFailBy: scrollView.panGestureRecognizer
            )
        )

        // Clearing with an obsolete token does not remove the newer policy.
        coordinator.clearPolicy(for: firstDetailVC, token: firstToken)
        XCTAssertFalse(coordinator.gestureRecognizerShouldBegin(contentRecognizer))

        // Stacked detail push ("More coverage") uses the top controller's policy independently.
        nav.setViewControllers([rootVC, firstDetailVC, secondDetailVC], animated: false)
        let secondToken = UUID()
        coordinator.setPolicy(true, for: secondDetailVC, token: secondToken)
        XCTAssertTrue(coordinator.gestureRecognizerShouldBegin(contentRecognizer))

        // Popping both details restores UIKit's original delegates verbatim.
        nav.setViewControllers([rootVC], animated: false)
        coordinator.clearPolicy(for: secondDetailVC, token: secondToken)
        XCTAssertIdentical(contentRecognizer.delegate, coordinator)
        coordinator.clearPolicy(for: firstDetailVC, token: blockedToken)
        XCTAssertTrue(edgeRecognizer.delegate === originalEdgeDelegate)
        XCTAssertTrue(contentRecognizer.delegate === originalContentDelegate)

        // Re-asserting delegates restores coordinator if UIKit disables or resets them.
        nav.setViewControllers([rootVC, firstDetailVC], animated: false)
        let reassertToken = UUID()
        coordinator.setPolicy(true, for: firstDetailVC, token: reassertToken)
        contentRecognizer.isEnabled = false
        contentRecognizer.delegate = originalContentDelegate
        coordinator.ensureDelegatesInstalled()
        XCTAssertTrue(contentRecognizer.isEnabled)
        XCTAssertIdentical(contentRecognizer.delegate, coordinator)

        // Non-detail top controller forwards to UIKit's original delegate rather than
        // applying an underlying detail controller's policy.
        let nonDetailTop = UIViewController()
        nav.setViewControllers([rootVC, firstDetailVC, nonDetailTop], animated: false)
        XCTAssertFalse(
            coordinator.gestureRecognizer(
                contentRecognizer,
                shouldBeRequiredToFailBy: scrollView.panGestureRecognizer
            )
        )

        // Scrolled horizontal scroll view yields back to its own horizontal pan.
        nav.setViewControllers([rootVC, firstDetailVC], animated: false)
        scrollView.contentOffset = CGPoint(x: 40, y: 0)
        XCTAssertFalse(
            coordinator.gestureRecognizer(
                contentRecognizer,
                shouldBeRequiredToFailBy: scrollView.panGestureRecognizer
            )
        )

        coordinator.clearPolicy(for: firstDetailVC, token: reassertToken)
        XCTAssertTrue(contentRecognizer.delegate === originalContentDelegate)

        // If a popped host deallocates before dismantle, restoreDelegatesIfEmpty still
        // restores UIKit's original delegates.
        autoreleasepool {
            let ephemeralDetail = UIViewController()
            nav.setViewControllers([rootVC, ephemeralDetail], animated: false)
            coordinator.setPolicy(true, for: ephemeralDetail, token: UUID())
            XCTAssertIdentical(contentRecognizer.delegate, coordinator)
            nav.setViewControllers([rootVC], animated: false)
        }
        coordinator.restoreDelegatesIfEmpty()
        XCTAssertTrue(edgeRecognizer.delegate === originalEdgeDelegate)
        XCTAssertTrue(contentRecognizer.delegate === originalContentDelegate)
    }

    func testFullImageGesturePolicyClampsZoomPanAndVerticalDismiss() {
        // Zoom bounds allow slight rubber-band shrink during pinch and settle cleanly into [1, 4].
        XCTAssertEqual(FullImageGesturePolicy.clampedScale(0.5), 0.8)
        XCTAssertEqual(FullImageGesturePolicy.clampedScale(6.0), 4.0)
        XCTAssertEqual(FullImageGesturePolicy.settledScale(0.85), 1.0)
        XCTAssertEqual(FullImageGesturePolicy.settledScale(5.0), 4.0)

        // Pan stays locked at zero when unzoomed, clamps to half overflow when zoomed,
        // and respects fitted aspect ratio so portrait letterboxed images don't pan into black space.
        let container = CGSize(width: 400, height: 800)
        XCTAssertEqual(
            FullImageGesturePolicy.clampedPanOffset(CGSize(width: 50, height: -80), scale: 1.0, containerSize: container),
            .zero
        )
        XCTAssertEqual(
            FullImageGesturePolicy.clampedPanOffset(CGSize(width: 350, height: -600), scale: 2.0, containerSize: container),
            CGSize(width: 200, height: -400)
        )
        let wideFitted = CGSize(width: 400, height: 225)
        XCTAssertEqual(
            FullImageGesturePolicy.clampedPanOffset(
                CGSize(width: 350, height: -200),
                scale: 2.0,
                contentSize: wideFitted,
                containerSize: container
            ),
            CGSize(width: 200, height: 0)
        )

        // Backdrop dims proportionally while dragging down and floors at 0.35.
        XCTAssertEqual(FullImageGesturePolicy.backdropOpacity(forVerticalDismissOffset: 0), 1.0, accuracy: 0.001)
        XCTAssertLessThan(FullImageGesturePolicy.backdropOpacity(forVerticalDismissOffset: 160), 0.8)
        XCTAssertEqual(FullImageGesturePolicy.backdropOpacity(forVerticalDismissOffset: 500), 0.35, accuracy: 0.001)

        // Vertical swipe-down dismiss rejects upward, horizontal, and short drags; accepts distance or flick.
        XCTAssertFalse(
            FullImageGesturePolicy.shouldDismissVerticalDrag(
                translation: CGSize(width: 0, height: -140),
                predictedEndTranslation: CGSize(width: 0, height: -260)
            )
        )
        XCTAssertFalse(
            FullImageGesturePolicy.shouldDismissVerticalDrag(
                translation: CGSize(width: 150, height: 120),
                predictedEndTranslation: CGSize(width: 200, height: 220)
            )
        )
        XCTAssertFalse(
            FullImageGesturePolicy.shouldDismissVerticalDrag(
                translation: CGSize(width: 10, height: 60),
                predictedEndTranslation: CGSize(width: 10, height: 120)
            )
        )
        XCTAssertTrue(
            FullImageGesturePolicy.shouldDismissVerticalDrag(
                translation: CGSize(width: 12, height: 115),
                predictedEndTranslation: CGSize(width: 12, height: 130)
            )
        )
        XCTAssertTrue(
            FullImageGesturePolicy.shouldDismissVerticalDrag(
                translation: CGSize(width: 8, height: 55),
                predictedEndTranslation: CGSize(width: 8, height: 200)
            )
        )
    }

    func testChatSessionSwipeBackPolicyAcrossAllHosts() {
        // Standard pushed chat on phone/Closed Duo uses native interactive pop.
        XCTAssertEqual(
            ChatSessionSwipeBackPolicy.resolve(
                presentation: .pushed,
                isDetailPaneRoot: false,
                hasUprightPaneActions: false
            ),
            ChatSessionSwipeBackPolicy(allowsNativeInteractivePop: true, usesFallbackDismiss: true)
        )

        // Wide Open Duo Knowledge pane root cannot swipe back into empty interstitial.
        XCTAssertEqual(
            ChatSessionSwipeBackPolicy.resolve(
                presentation: .pushed,
                isDetailPaneRoot: true,
                hasUprightPaneActions: false
            ),
            ChatSessionSwipeBackPolicy(allowsNativeInteractivePop: false, usesFallbackDismiss: false)
        )

        // Upright Open Duo pushed pane root uses fallback dismiss back to list.
        XCTAssertEqual(
            ChatSessionSwipeBackPolicy.resolve(
                presentation: .pushed,
                isDetailPaneRoot: true,
                hasUprightPaneActions: true
            ),
            ChatSessionSwipeBackPolicy(allowsNativeInteractivePop: false, usesFallbackDismiss: true)
        )

        // Attached modal sheet never enables horizontal swipe-back, even if hosted
        // from an Open Duo reader with ambient uprightPaneActions.
        XCTAssertEqual(
            ChatSessionSwipeBackPolicy.resolve(
                presentation: .attached(.sheet),
                isDetailPaneRoot: true,
                hasUprightPaneActions: true
            ),
            ChatSessionSwipeBackPolicy(allowsNativeInteractivePop: false, usesFallbackDismiss: false)
        )

        // Attached Open Duo full-page chat supports fallback dismiss upright, not wide.
        XCTAssertEqual(
            ChatSessionSwipeBackPolicy.resolve(
                presentation: .attached(.openDisplayPane),
                isDetailPaneRoot: false,
                hasUprightPaneActions: true
            ),
            ChatSessionSwipeBackPolicy(allowsNativeInteractivePop: false, usesFallbackDismiss: true)
        )
        XCTAssertEqual(
            ChatSessionSwipeBackPolicy.resolve(
                presentation: .attached(.openDisplayPane),
                isDetailPaneRoot: false,
                hasUprightPaneActions: false
            ),
            ChatSessionSwipeBackPolicy(allowsNativeInteractivePop: false, usesFallbackDismiss: false)
        )
    }

    func testOpenDisplayRailMarkAllReadEligibilityRequiresFixedLensAndUnreadBadge() {
        let handler: (String) -> Void = { _ in }
        let podcastsUnread = OpenDisplayRail.Item(
            destination: .lens("podcasts"),
            title: "Podcasts",
            systemImage: "waveform",
            badge: 4,
            accessibilityIdentifier: "open.rail.lens.podcasts"
        )
        let podcastsRead = OpenDisplayRail.Item(
            destination: .lens("podcasts"),
            title: "Podcasts",
            systemImage: "waveform",
            badge: 0,
            accessibilityIdentifier: "open.rail.lens.podcasts"
        )
        let newsUnread = OpenDisplayRail.Item(
            destination: .news,
            title: "News",
            systemImage: "newspaper",
            badge: 12,
            accessibilityIdentifier: "open.rail.news"
        )

        XCTAssertEqual(podcastsUnread.markAllReadLensKey(using: handler), "podcasts")
        XCTAssertNil(podcastsUnread.markAllReadLensKey(using: nil))
        XCTAssertNil(podcastsRead.markAllReadLensKey(using: handler))
        XCTAssertNil(newsUnread.markAllReadLensKey(using: handler))
        XCTAssertNil(OpenDisplayRail.Item.knowledge.markAllReadLensKey(using: handler))
    }

    @MainActor
    func testDetailSwipeTouchFilterExcludesActiveTextSelectionAndScrubberViews() {
        let textView = UITextView()
        textView.text = "Selectable summary paragraph"
        textView.selectedRange = NSRange(location: 0, length: 0)
        let childView = UIView()
        textView.addSubview(childView)

        XCTAssertFalse(DetailSwipeTouchFilter.isTouchingActiveTextSelection(textView))
        XCTAssertFalse(DetailSwipeTouchFilter.isTouchingActiveTextSelection(childView))

        textView.selectedRange = NSRange(location: 0, length: 10)
        XCTAssertTrue(DetailSwipeTouchFilter.isTouchingActiveTextSelection(textView))
        XCTAssertTrue(DetailSwipeTouchFilter.isTouchingActiveTextSelection(childView))

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let scrubberTrack = UIView(frame: CGRect(x: 20, y: 200, width: 300, height: 24))
        window.addSubview(scrubberTrack)
        DetailSwipeTouchFilter.registerExcludedView(scrubberTrack)
        defer { DetailSwipeTouchFilter.unregisterExcludedView(scrubberTrack) }

        XCTAssertTrue(
            DetailSwipeTouchFilter.isPointInsideExcludedView(CGPoint(x: 100, y: 212), in: window)
        )
        XCTAssertFalse(
            DetailSwipeTouchFilter.isPointInsideExcludedView(CGPoint(x: 100, y: 300), in: window)
        )

        scrubberTrack.isHidden = true
        XCTAssertFalse(
            DetailSwipeTouchFilter.isPointInsideExcludedView(CGPoint(x: 100, y: 212), in: window)
        )
    }

    func testDetailHeroMetadataShowsPublishedDateForNewsArticleAndPodcast() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_US_POSIX")
        let now = ServerDate.parse("2026-12-27T18:00:00Z")!

        let article = try decodeDetail(
            from: """
            {
              "id": 201,
              "content_type": "article",
              "url": "https://stratechery.com/2026/example",
              "title": "Article title",
              "display_title": "Article title",
              "source": "Stratechery",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {},
              "created_at": "2026-12-27T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-12-27T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": "2026-12-24T14:00:00Z",
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": null,
              "short_summary": null,
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": null,
              "news_discussion_url": null,
              "news_key_points": [],
              "news_summary": null,
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )
        XCTAssertEqual(
            DetailHeroHeader<EmptyView, EmptyView>.metadataParts(
                for: article,
                now: now,
                calendar: calendar,
                locale: locale
            ),
            ["Stratechery", "Pub. Dec 24, 2026"]
        )

        let podcast = try decodeDetail(
            from: """
            {
              "id": 202,
              "content_type": "podcast",
              "url": "https://acquired.fm/episodes/example",
              "title": "Podcast title",
              "display_title": "Podcast title",
              "source": "Acquired",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {},
              "created_at": "2026-12-27T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-12-27T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": "2026-12-18T08:00:00Z",
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": null,
              "short_summary": null,
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": null,
              "news_discussion_url": null,
              "news_key_points": [],
              "news_summary": null,
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )
        XCTAssertEqual(
            DetailHeroHeader<EmptyView, EmptyView>.metadataParts(
                for: podcast,
                now: now,
                calendar: calendar,
                locale: locale
            ),
            ["Acquired", "Pub. Dec 18, 2026"]
        )

        let newsJSON = """
        {
          "id": 203,
          "content_type": "news",
          "url": "https://www.theverge.com/2026/12/27/example",
          "source_url": "https://www.theverge.com/2026/12/27/example",
          "discussion_url": null,
          "title": "News title",
          "display_title": "News title",
          "source": "The Verge",
          "status": "completed",
          "retry_count": 0,
          "metadata": {},
          "created_at": "2026-12-27T16:00:00Z",
          "updated_at": null,
          "processed_at": "2026-12-27T16:05:00Z",
          "publication_date": "2026-12-27T12:00:00Z",
          "is_read": false,
          "is_saved_to_knowledge": false,
          "summary": "News summary",
          "short_summary": "News summary",
          "body_available": false,
          "body_kind": null,
          "body_format": null,
          "news_article_url": "https://www.theverge.com/2026/12/27/example",
          "news_discussion_url": null,
          "news_key_points": [],
          "news_summary": "News summary",
          "related_coverage": [],
          "related_coverage_total": 0,
          "can_subscribe": false
        }
        """
        let newsWire = try JSONDecoder().decode(
            APINewsItemDetailResponse.self,
            from: Data(newsJSON.utf8)
        )
        let news = ContentDetail(api: newsWire)
        XCTAssertEqual(
            DetailHeroHeader<EmptyView, EmptyView>.metadataParts(
                for: news,
                now: now,
                calendar: calendar,
                locale: locale
            ),
            ["The Verge", "Pub. Dec 27, 2026"]
        )

        // Unknown publication date stays absent rather than showing processed/created time.
        let undated = try decodeDetail(
            from: """
            {
              "id": 204,
              "content_type": "article",
              "url": "https://example.com/undated",
              "title": "Undated essay",
              "display_title": "Undated essay",
              "source": "Example Press",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {},
              "created_at": "2026-12-27T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-12-27T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": null,
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": null,
              "short_summary": null,
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": null,
              "news_discussion_url": null,
              "news_key_points": [],
              "news_summary": null,
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )
        XCTAssertEqual(
            DetailHeroHeader<EmptyView, EmptyView>.metadataParts(
                for: undated,
                now: now,
                calendar: calendar,
                locale: locale
            ),
            ["Example Press"]
        )

        // Legacy rows where SQL publication_date copied created_at do not fabricate a published date.
        let importFallback = try decodeDetail(
            from: """
            {
              "id": 205,
              "content_type": "article",
              "url": "https://example.com/legacy-import",
              "title": "Legacy import",
              "display_title": "Legacy import",
              "source": "Example Press",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {},
              "created_at": "2026-12-27T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-12-27T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": "2026-12-27T10:00:00Z",
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": null,
              "short_summary": null,
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": null,
              "news_discussion_url": null,
              "news_key_points": [],
              "news_summary": null,
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )
        XCTAssertEqual(
            DetailHeroHeader<EmptyView, EmptyView>.metadataParts(
                for: importFallback,
                now: now,
                calendar: calendar,
                locale: locale
            ),
            ["Example Press"]
        )

        // X status URLs ignore SQL import-time publication_date and use tweet_created_at.
        let xPost = try decodeDetail(
            from: """
            {
              "id": 206,
              "content_type": "article",
              "url": "https://x.com/example/status/1234567890",
              "title": "X thread",
              "display_title": "X thread",
              "source": "Example (@example)",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {
                "tweet_created_at": "2026-12-20T09:15:00Z"
              },
              "created_at": "2026-12-27T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-12-27T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": "2026-12-27T09:00:00Z",
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": null,
              "short_summary": null,
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": null,
              "news_discussion_url": null,
              "news_key_points": [],
              "news_summary": null,
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )
        XCTAssertEqual(
            DetailHeroHeader<EmptyView, EmptyView>.metadataParts(
                for: xPost,
                now: now,
                calendar: calendar,
                locale: locale
            ),
            ["Example (@example)", "Pub. Dec 20, 2026"]
        )
    }

    func testResolvedNewsFieldsFallbackToTopLevelPayload() throws {
        let detail = try decodeDetail(
            from: """
            {
              "id": 7,
              "content_type": "news",
              "url": "https://example.com/story",
              "source_url": "https://example.com/story",
              "discussion_url": "https://news.ycombinator.com/item?id=7",
              "title": "Story title",
              "display_title": "Display title",
              "source": "Hacker News",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {},
              "created_at": "2026-04-02T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-04-02T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": "2026-04-02T09:00:00Z",
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": "Top level summary",
              "short_summary": "Top level summary",
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": "https://example.com/story",
              "news_discussion_url": "https://news.ycombinator.com/item?id=7",
              "news_key_points": ["Point one", "Point two"],
              "news_summary": "Top level summary",
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )

        XCTAssertEqual(detail.resolvedNewsSummaryText, "Top level summary")
        XCTAssertEqual(detail.resolvedNewsArticleURL, "https://example.com/story")
        XCTAssertEqual(detail.resolvedNewsKeyPoints, ["Point one", "Point two"])
    }

    func testResolvedNewsFieldsPreferMetadataSummaryWhenPresent() throws {
        let detail = try decodeDetail(
            from: """
            {
              "id": 8,
              "content_type": "news",
              "url": "https://example.com/story-2",
              "source_url": "https://example.com/story-2",
              "discussion_url": "https://news.ycombinator.com/item?id=8",
              "title": "Story title",
              "display_title": "Display title",
              "source": "Hacker News",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {
                "summary": {
                  "article_url": "https://example.com/story-2/metadata",
                  "summary": "Metadata summary",
                  "key_points": ["Metadata point"]
                }
              },
              "created_at": "2026-04-02T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-04-02T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": "2026-04-02T09:00:00Z",
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": "Top level summary",
              "short_summary": "Top level summary",
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": "https://example.com/story-2",
              "news_discussion_url": "https://news.ycombinator.com/item?id=8",
              "news_key_points": ["Top level point"],
              "news_summary": "Top level summary",
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )

        XCTAssertEqual(detail.resolvedNewsSummaryText, "Metadata summary")
        XCTAssertEqual(detail.resolvedNewsArticleURL, "https://example.com/story-2/metadata")
        XCTAssertEqual(detail.resolvedNewsKeyPoints, ["Metadata point"])
    }

    func testNewsDetailDecodesSourceMetadata() throws {
        let detail = try decodeDetail(
            from: """
            {
              "id": 10,
              "content_type": "news",
              "url": "https://arxiv.org/abs/2509.15194v2",
              "source_url": "https://news.ycombinator.com/item?id=10",
              "discussion_url": "https://news.ycombinator.com/item?id=10",
              "title": "Paper title",
              "display_title": "Paper title",
              "source": "Hacker News",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {
                "source_metadata": {
                  "schema_version": 1,
                  "kind": "research_paper",
                  "provider": "arxiv",
                  "source_id": "2509.15194v2",
                  "canonical_abs_url": "https://arxiv.org/abs/2509.15194v2",
                  "brief_synopsis": "A compact synopsis.",
                  "authors": [
                    {
                      "name": "Ada Lovelace",
                      "affiliation": "Analytical Engines Lab",
                      "affiliation_source": "arxiv_api",
                      "confidence": "direct"
                    }
                  ],
                  "categories": [{"term": "cs.AI", "primary": true}],
                  "published_at": "2026-01-01T00:00:00Z"
                }
              },
              "created_at": "2026-04-02T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-04-02T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": "2026-04-02T09:00:00Z",
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": "Top level summary",
              "short_summary": "Top level summary",
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": "https://arxiv.org/abs/2509.15194v2",
              "news_discussion_url": "https://news.ycombinator.com/item?id=10",
              "news_key_points": ["Point one"],
              "news_summary": "Top level summary",
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )

        let metadata = try XCTUnwrap(detail.sourceMetadata)
        XCTAssertEqual(metadata.sourceID, "2509.15194v2")
        XCTAssertEqual(metadata.displaySynopsis, "A compact synopsis.")
        XCTAssertEqual(metadata.displayAuthors.first?.displayAffiliation, "Analytical Engines Lab")
        XCTAssertEqual(metadata.categoryLine, "cs.AI")
        XCTAssertEqual(metadata.arxivURL, "https://arxiv.org/abs/2509.15194v2")
    }

    func testArticleDetailDecodesSourceMetadata() throws {
        let detail = try decodeDetail(
            from: """
            {
              "id": 11,
              "content_type": "article",
              "url": "https://arxiv.org/abs/2509.15194v2",
              "source_url": "https://arxiv.org/abs/2509.15194v2",
              "discussion_url": null,
              "title": "Paper title",
              "display_title": "Paper title",
              "source": "arxiv.org",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {
                "source_metadata": {
                  "schema_version": 1,
                  "kind": "research_paper",
                  "provider": "arxiv",
                  "source_id": "2509.15194v2",
                  "canonical_abs_url": "https://arxiv.org/abs/2509.15194v2",
                  "brief_synopsis": "A compact article synopsis.",
                  "authors": [{"name": "Grace Hopper"}],
                  "categories": [{"term": "cs.CL", "primary": true}]
                }
              },
              "created_at": "2026-04-02T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-04-02T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": "2026-04-02T09:00:00Z",
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": "Top level summary",
              "short_summary": "Top level summary",
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": null,
              "news_discussion_url": null,
              "news_key_points": null,
              "news_summary": null,
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )

        let metadata = try XCTUnwrap(detail.sourceMetadata)
        XCTAssertEqual(metadata.sourceID, "2509.15194v2")
        XCTAssertEqual(metadata.displaySynopsis, "A compact article synopsis.")
        XCTAssertEqual(metadata.displayAuthors.first?.displayName, "Grace Hopper")
        XCTAssertEqual(metadata.categoryLine, "cs.CL")
    }

    func testPrimaryTimestampPrefersPublicationDate() throws {
        let detail = try decodeDetail(
            from: """
            {
              "id": 9,
              "content_type": "news",
              "url": "https://example.com/story-3",
              "title": "Story title",
              "display_title": "Display title",
              "source": "Techmeme",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {},
              "created_at": "2026-04-02T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-04-02T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": "2026-04-02T09:00:00Z",
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": null,
              "short_summary": null,
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": null,
              "news_discussion_url": null,
              "news_key_points": [],
              "news_summary": null,
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )

        XCTAssertEqual(
            ServerDate.parse(detail.primaryTimestamp),
            ServerDate.parse("2026-04-02T09:00:00Z")
        )
    }

    func testInterestingExternalLinksDecodeFromMetadata() throws {
        let detail = try decodeDetail(
            from: """
            {
              "id": 10,
              "content_type": "article",
              "url": "https://example.com/story-4",
              "title": "Story title",
              "display_title": "Display title",
              "source": "Example",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {
                "interesting_external_links": [
                  {
                    "url": "https://papers.example.org/model",
                    "title": "Original model paper",
                    "reason": "Primary source for the methodology.",
                    "category": "primary_source",
                    "confidence": 0.95
                  }
                ]
              },
              "created_at": "2026-04-02T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-04-02T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": null,
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": null,
              "short_summary": null,
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": null,
              "news_discussion_url": null,
              "news_key_points": [],
              "news_summary": null,
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )

        XCTAssertEqual(detail.interestingExternalLinks.count, 1)
        XCTAssertEqual(detail.interestingExternalLinks[0].url, "https://papers.example.org/model")
        XCTAssertEqual(detail.interestingExternalLinks[0].title, "Original model paper")
        XCTAssertEqual(
            detail.interestingExternalLinks[0].reason,
            "Primary source for the methodology."
        )
        XCTAssertEqual(detail.relevantLinks.map(\.url), ["https://papers.example.org/model"])
    }

    func testNewsRelevantLinksDecodeAndExcludePrimaryURLs() throws {
        let detail = try decodeDetail(
            from: """
            {
              "id": 11,
              "content_type": "news",
              "url": "https://example.com/story-5",
              "source_url": "https://news.ycombinator.com/item?id=11",
              "discussion_url": "https://news.ycombinator.com/item?id=11",
              "title": "Story title",
              "display_title": "Display title",
              "source": "Hacker News",
              "status": "completed",
              "error_message": null,
              "retry_count": 0,
              "metadata": {
                "article": {
                  "url": "https://example.com/story-5",
                  "title": "Article title"
                },
                "discussion_url": "https://news.ycombinator.com/item?id=11",
                "relevant_links": [
                  {
                    "url": "https://example.com/story-5",
                    "title": "Primary article",
                    "reason": "Should be excluded.",
                    "source": "article"
                  },
                  {
                    "url": "https://docs.example.com/api",
                    "title": "API docs",
                    "reason": "Explains the API surface.",
                    "source": "article"
                  },
                  {
                    "url": "https://github.com/example/project",
                    "title": "Project repo",
                    "reason": "Commenters pointed to the implementation.",
                    "source": "community"
                  }
                ]
              },
              "created_at": "2026-04-02T10:00:00Z",
              "updated_at": null,
              "processed_at": "2026-04-02T10:05:00Z",
              "checked_out_by": null,
              "checked_out_at": null,
              "publication_date": null,
              "is_read": false,
              "is_saved_to_knowledge": false,
              "summary": null,
              "short_summary": null,
              "summary_kind": null,
              "summary_version": null,
              "structured_summary": null,
              "bullet_points": [],
              "quotes": [],
              "topics": [],
              "full_markdown": null,
              "body_available": false,
              "body_kind": null,
              "body_format": null,
              "news_article_url": "https://example.com/story-5",
              "news_discussion_url": "https://news.ycombinator.com/item?id=11",
              "news_key_points": [],
              "news_summary": null,
              "image_url": null,
              "thumbnail_url": null,
              "detected_feed": null,
              "can_subscribe": false
            }
            """
        )

        XCTAssertEqual(
            detail.relevantLinks.map(\.url),
            [
                "https://docs.example.com/api",
                "https://github.com/example/project"
            ]
        )
        XCTAssertEqual(detail.relevantLinks[0].source, "article")
        XCTAssertEqual(detail.relevantLinks[1].source, "community")
    }

    func testLongformArtifactDetailSectionsUseReaderOrderAndPreferredExtras() throws {
        let artifact = try decodeArtifact(
            from: """
            {
              "title": "Artifact title",
              "one_line": "A concise description of why the argument matters now.",
              "ask": "judge",
              "artifact": {
                "type": "argument",
                "payload": {
                  "quotes": [
                    {
                      "text": "The first source quote gives the reader concrete evidence.",
                      "attribution": "Source A"
                    }
                  ],
                  "extras": {
                    "thesis": "The source argues that reliable workflows matter more than isolated demos.",
                    "evidence": ["The article cites adoption data from a named workflow."],
                    "mental_model": ["Judge the system by repeated workflow reliability."],
                    "counterpoint": "A fair objection is that demos can still expose important capabilities.",
                    "arguments": ["The argument is supported by operational examples."]
                  },
                  "key_points": [
                    {
                      "heading": "Workflow Reliability",
                      "content": "The piece says repeated reliability matters more than isolated performance."
                    }
                  ],
                  "takeaway": "Judge the claim by its evidence and tradeoffs."
                }
              }
            }
            """
        )

        XCTAssertNil(artifact.artifact.payload.overview)
        XCTAssertEqual(
            artifact.detailSections.map(\.kind),
            [.takeaway, .keyPoints, .sourceQuotes, .extra]
        )

        guard case .extra(let extraSections) = artifact.detailSections.last else {
            return XCTFail("Expected final long-form artifact detail section to be Extra")
        }

        XCTAssertEqual(
            extraSections.map(\.title),
            ["Evidence", "Mental model", "Counter arguments", "Supporting arguments", "Thesis"]
        )
        XCTAssertEqual(
            extraSections[0].items,
            ["The article cites adoption data from a named workflow."]
        )
        XCTAssertEqual(
            extraSections[1].items,
            ["Judge the system by repeated workflow reliability."]
        )
        XCTAssertEqual(
            extraSections[2].items,
            ["Counterpoint: A fair objection is that demos can still expose important capabilities."]
        )
        XCTAssertEqual(
            extraSections[3].items,
            ["Arguments: The argument is supported by operational examples."]
        )
    }

    func testNewsDetailMapsFromCanonicalNewsWireContract() throws {
        let json = """
        {
          "id": 91,
          "content_type": "news",
          "url": "https://example.com/news/91",
          "source_url": null,
          "discussion_url": "https://example.com/discuss/91",
          "title": "Canonical News title",
          "display_title": "Canonical News title",
          "source": "Example News",
          "status": "completed",
          "retry_count": 0,
          "metadata": {},
          "created_at": "2026-08-31T12:00:00Z",
          "updated_at": null,
          "processed_at": "2026-08-31T12:01:00Z",
          "publication_date": "2026-08-31T11:55:00Z",
          "is_read": true,
          "is_saved_to_knowledge": false,
          "summary": "Canonical summary",
          "short_summary": "Short summary",
          "body_available": false,
          "body_kind": null,
          "body_format": null,
          "news_article_url": "https://example.com/news/91",
          "news_discussion_url": "https://example.com/discuss/91",
          "news_key_points": ["One key point"],
          "news_summary": "News summary",
          "can_subscribe": false,
          "related_coverage": [
            {
              "id": 92,
              "title": "Follow-up coverage",
              "publisher": "The Verge",
              "aggregator": "Techmeme",
              "url": "https://theverge.com/follow-up",
              "published_at": "2026-08-31T12:15:00Z"
            }
          ],
          "related_coverage_total": 3
        }
        """

        let wire = try JSONDecoder().decode(
            APINewsItemDetailResponse.self,
            from: Data(json.utf8)
        )
        let detail = ContentDetail(api: wire)

        XCTAssertEqual(detail.id, 91)
        XCTAssertEqual(detail.contentType, .news)
        XCTAssertEqual(detail.displayTitle, "Canonical News title")
        XCTAssertEqual(detail.newsDiscussionURL, "https://example.com/discuss/91")
        XCTAssertEqual(detail.newsKeyPoints, ["One key point"])
        XCTAssertEqual(detail.relatedCoverage.count, 1)
        XCTAssertEqual(detail.relatedCoverage.first?.id, 92)
        XCTAssertEqual(detail.relatedCoverage.first?.publisher, "The Verge")
        XCTAssertEqual(detail.relatedCoverageTotal, 3)
        XCTAssertEqual(
            ServerDate.parse(detail.primaryTimestamp),
            ServerDate.parse("2026-08-31T11:55:00Z")
        )
        XCTAssertTrue(detail.isRead)
        XCTAssertFalse(detail.isSavedToKnowledge)

        XCTAssertNil(detail.errorMessage)
        XCTAssertNil(detail.checkedOutBy)
        XCTAssertNil(detail.checkedOutAt)
        XCTAssertNil(detail.summaryKind)
        XCTAssertNil(detail.structuredSummaryRaw)
        XCTAssertNil(detail.longformArtifactRaw)
        XCTAssertNil(detail.imageUrl)
        XCTAssertNil(detail.detectedFeed)
        XCTAssertTrue(detail.bulletPoints.isEmpty)
        XCTAssertTrue(detail.quotes.isEmpty)
        XCTAssertTrue(detail.topics.isEmpty)
    }

    func testNewsListMapsCanonicalNewsSummariesWithoutContentOnlyFields() throws {
        let json = """
        {
          "contents": [
            {
              "id": 92,
              "content_type": "news",
              "url": "https://example.com/news/92",
              "source_url": null,
              "discussion_url": null,
              "title": "News list title",
              "source": "Example News",
              "platform": "example",
              "status": "completed",
              "short_summary": "List summary",
              "created_at": "2026-08-31T12:00:00Z",
              "processed_at": null,
              "classification": "to_read",
              "publication_date": null,
              "is_read": false,
              "is_saved_to_knowledge": true,
              "news_article_url": "https://example.com/news/92",
              "news_discussion_url": null,
              "news_key_points": ["List key point"],
              "news_summary": "List news summary",
              "top_comment": {"author": "reader", "text": "Useful context"},
              "comment_count": 7
            }
          ],
          "available_dates": ["2026-08-31"],
          "content_types": ["news"],
          "meta": {
            "next_cursor": null,
            "has_more": false,
            "page_size": 1,
            "total": null
          }
        }
        """

        let wire = try JSONDecoder().decode(
            APINewsItemListResponse.self,
            from: Data(json.utf8)
        )
        let response = ContentListResponse(api: wire)
        let summary = try XCTUnwrap(response.contents.first)

        XCTAssertEqual(response.contentTypes, [APIContentType.news.rawValue])
        XCTAssertEqual(response.availableDates, ["2026-08-31"])
        XCTAssertNil(response.total)
        XCTAssertFalse(response.hasMore)
        XCTAssertEqual(summary.id, 92)
        XCTAssertEqual(summary.contentType, .news)
        XCTAssertTrue(summary.isSavedToKnowledge)

        XCTAssertNil(summary.knowledgeSavedAt)
        XCTAssertNil(summary.imageUrl)
        XCTAssertNil(summary.thumbnailUrl)
        XCTAssertNil(summary.savedSource)
    }

    func testCommunityDiscussionHeadingPrefersTitleAndFallsBackToStance() {
        let titled = DiscussionSummaryTopic(
            title: "  Value and alternatives  ",
            summary: "Commenters compared pricing.",
            stance: "Positive about model quality, but price shapes adoption."
        )
        XCTAssertEqual(
            CommunityDiscussionSummarySection.headingText(for: titled),
            "Value and alternatives"
        )

        let stanceFallback = DiscussionSummaryTopic(
            title: "   \n ",
            summary: "Commenters pushed back.",
            stance: "  Strong pushback  "
        )
        XCTAssertEqual(
            CommunityDiscussionSummarySection.headingText(for: stanceFallback),
            "Strong pushback"
        )

        let untitled = DiscussionSummaryTopic(
            title: "   ",
            summary: "A standalone observation.",
            stance: nil
        )
        XCTAssertNil(CommunityDiscussionSummarySection.headingText(for: untitled))
    }

    private func decodeDetail(from json: String) throws -> ContentDetail {
        let data = Data(json.utf8)
        return ContentDetail(api: try decodeAPIContentDetailFixture(from: data))
    }

    private func decodeArtifact(from json: String) throws -> LongformArtifactEnvelope {
        let data = Data(json.utf8)
        return try JSONDecoder().decode(LongformArtifactEnvelope.self, from: data)
    }
}
