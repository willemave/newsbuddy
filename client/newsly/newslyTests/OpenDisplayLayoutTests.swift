import SwiftUI
import XCTest
@testable import newsly

final class OpenDisplayLayoutTests: XCTestCase {
    // MARK: Root layout gate

    func testOnlyRegularInBothDirectionsUsesOpenDisplayLayout() {
        XCTAssertEqual(RootLayout.resolve(horizontal: .regular, vertical: .regular), .openDisplay)
        // Pro Max landscape.
        XCTAssertEqual(RootLayout.resolve(horizontal: .regular, vertical: .compact), .compact)
        // Every iPhone in portrait and the closed Duo.
        XCTAssertEqual(RootLayout.resolve(horizontal: .compact, vertical: .regular), .compact)
        XCTAssertEqual(RootLayout.resolve(horizontal: .compact, vertical: .compact), .compact)
        XCTAssertEqual(RootLayout.resolve(horizontal: nil, vertical: .regular), .compact)
    }

    // MARK: Briefing arrangement

    func testNewsWithNothingOpenFillsTheViewInOneColumn() {
        XCTAssertEqual(
            OpenBriefingArrangement.resolve(isNewsLike: true, hasStory: false, hasChat: false),
            .newsAlone
        )
    }

    func testNewsStoriesAlwaysOpenSideBySide() {
        XCTAssertEqual(
            OpenBriefingArrangement.resolve(isNewsLike: true, hasStory: true, hasChat: false),
            .newsBeside(.detail)
        )
    }

    func testAttachedChatTakesAPageNeverAnOverlay() {
        XCTAssertEqual(
            OpenBriefingArrangement.resolve(isNewsLike: true, hasStory: true, hasChat: true),
            .chatBesideStory
        )
        XCTAssertEqual(
            OpenBriefingArrangement.resolve(isNewsLike: true, hasStory: false, hasChat: true),
            .newsBeside(.chat)
        )
        XCTAssertEqual(
            OpenBriefingArrangement.resolve(isNewsLike: false, hasStory: true, hasChat: true),
            .listBeside(.chat)
        )
    }

    func testListTiersShowDetailOrInterstitialBesideTheSidebar() {
        XCTAssertEqual(
            OpenBriefingArrangement.resolve(isNewsLike: false, hasStory: false, hasChat: false),
            .listBeside(.interstitial)
        )
        XCTAssertEqual(
            OpenBriefingArrangement.resolve(isNewsLike: false, hasStory: true, hasChat: false),
            .listBeside(.detail)
        )
    }

    func testSideStatusGutterIsTheTopTrailingStatusColumn() {
        // Closed Duo (466 pt wide): camera inside a status column at the top
        // of the trailing edge.
        let closedDuo = [
            CGRect(x: 399.7, y: 29.3, width: 37, height: 37),
            CGRect(x: 382, y: 0, width: 84, height: 174),
        ]
        XCTAssertEqual(
            SideStatusGutter.resolve(occlusions: closedDuo, containerWidth: 466),
            SideStatusGutter(width: 84, statusBottom: 174)
        )
        // Open Duo wide (951 pt wide): vertical status column on trailing edge
        // plus camera punch-hole near the top.
        let openDuoWide = [
            CGRect(x: 677, y: 21, width: 58, height: 37),
            CGRect(x: 867, y: 0, width: 84, height: 124),
        ]
        XCTAssertEqual(
            SideStatusGutter.resolve(occlusions: openDuoWide, containerWidth: 951),
            SideStatusGutter(width: 84, statusBottom: 124)
        )
        // Open Duo upright (669 pt wide): horizontal top-right status bar is
        // wider than tall and is not a vertical side column.
        XCTAssertNil(SideStatusGutter.resolve(
            occlusions: [CGRect(x: 545, y: 0, width: 124, height: 84)], containerWidth: 669
        ))
        // A phone's island: top centre in portrait, a side away from the top
        // in landscape. Neither is a status column.
        XCTAssertNil(SideStatusGutter.resolve(
            occlusions: [CGRect(x: 141, y: 11, width: 120, height: 37)], containerWidth: 402
        ))
        XCTAssertNil(SideStatusGutter.resolve(
            occlusions: [CGRect(x: 837, y: 141, width: 37, height: 120)], containerWidth: 874
        ))
        XCTAssertNil(SideStatusGutter.resolve(occlusions: [], containerWidth: 402))
    }

    func testSideStatusGutterKeepsAColumnUntilTheWidthChanges() {
        let portrait: CGFloat = 466
        let landscape: CGFloat = 678
        let column = SideStatusGutter(width: 84, statusBottom: 174)
        let found = SideStatusGutterReading(width: portrait, gutter: column)

        // An empty pass at the same width keeps the column, whatever the
        // height (the keyboard changes only height).
        XCTAssertEqual(
            SideStatusGutterReading.next(after: found, reading: .init(width: portrait, gutter: nil)),
            found
        )
        // Rotating drops it, and an empty pass there does not bring it back.
        let rotated = SideStatusGutterReading.next(after: found, reading: .init(width: landscape, gutter: nil))
        XCTAssertNil(rotated.gutter)
        XCTAssertNil(
            SideStatusGutterReading.next(after: rotated, reading: .init(width: landscape, gutter: nil)).gutter
        )
        // Rotating back finds it again.
        XCTAssertEqual(
            SideStatusGutterReading.next(after: rotated, reading: found),
            found
        )
    }

    func testHingeXResolvesOnlyForVerticalFolds() {
        let hinge = OpenDisplayMetrics.hingeX(
            foldFrame: CGRect(x: 402, y: 0, width: 40, height: 669),
            contentHeight: 669
        )
        XCTAssertEqual(hinge, 422)
        // A horizontal fold (upright hold) has no vertical hinge line.
        XCTAssertNil(OpenDisplayMetrics.hingeX(
            foldFrame: CGRect(x: 0, y: 430, width: 617, height: 40),
            contentHeight: 899
        ))
        // News beside a story, Podcasts, Articles, and Knowledge share the 300 pt sidebar width.
        XCTAssertEqual(OpenDisplayMetrics.sidebarWidth, 300)
    }

    // MARK: Rail selection

    func testRailReflectsBriefingSelection() {
        XCTAssertEqual(
            OpenRailDestination.current(
                selectedTab: .briefing,
                isStartHereSelected: true,
                isNewsTierSelected: false,
                selectedLensKey: nil
            ),
            .startHere
        )
        XCTAssertEqual(
            OpenRailDestination.current(
                selectedTab: .briefing,
                isStartHereSelected: false,
                isNewsTierSelected: true,
                selectedLensKey: "news-markets"
            ),
            .news
        )
        XCTAssertEqual(
            OpenRailDestination.current(
                selectedTab: .briefing,
                isStartHereSelected: false,
                isNewsTierSelected: false,
                selectedLensKey: "podcasts"
            ),
            .lens("podcasts")
        )
    }

    func testRailShowsOneKnowledgeDestination() {
        XCTAssertEqual(
            OpenRailDestination.current(
                selectedTab: .knowledge,
                isStartHereSelected: false,
                isNewsTierSelected: true,
                selectedLensKey: "news-markets"
            ),
            .knowledge
        )
    }

    // MARK: Selection across layouts

    private func route(_ contentId: Int, ids: [Int] = [10, 11, 12]) -> ContentDetailRoute {
        ContentDetailRoute(
            contentId: contentId,
            contentType: .article,
            allContentIds: ids,
            navigationSurface: .briefing,
            initialScrollTarget: .comments
        )
    }

    func testRetargetFollowsThePagedItem() {
        let retargeted = retargetedBriefingSelection(route(10), visibleContentId: 12)

        XCTAssertEqual(retargeted.contentId, 12)
        XCTAssertEqual(retargeted.allContentIds, [10, 11, 12])
        XCTAssertEqual(retargeted.navigationSurface, .briefing)
        // The opened item's scroll target does not carry to another item.
        XCTAssertNil(retargeted.initialScrollTarget)
    }

    func testRetargetKeepsRouteWhenNothingPagedOrIdIsForeign() {
        let original = route(10)

        XCTAssertEqual(retargetedBriefingSelection(original, visibleContentId: nil), original)
        XCTAssertEqual(retargetedBriefingSelection(original, visibleContentId: 10), original)
        XCTAssertEqual(retargetedBriefingSelection(original, visibleContentId: 99), original)
    }

    // MARK: Learning Deck reader layout

    func testDeckReaderLandscapeOnPhonesFollowsCompactHeight() {
        XCTAssertTrue(learningDeckUsesLandscapeLayout(
            horizontal: .compact,
            vertical: .compact,
            keyboardIndependentSize: CGSize(width: 874, height: 402)
        ))
        // Keyboard-shrunk portrait phone stays portrait.
        XCTAssertFalse(learningDeckUsesLandscapeLayout(
            horizontal: .compact,
            vertical: .regular,
            keyboardIndependentSize: CGSize(width: 402, height: 300)
        ))
    }

    func testDeckReaderOnOpenDisplayFollowsItsShape() {
        XCTAssertTrue(learningDeckUsesLandscapeLayout(
            horizontal: .regular,
            vertical: .regular,
            keyboardIndependentSize: CGSize(width: 890, height: 626)
        ))
        XCTAssertFalse(learningDeckUsesLandscapeLayout(
            horizontal: .regular,
            vertical: .regular,
            keyboardIndependentSize: CGSize(width: 626, height: 890)
        ))
        XCTAssertFalse(learningDeckUsesLandscapeLayout(
            horizontal: .regular,
            vertical: .regular,
            keyboardIndependentSize: .zero
        ))
    }

    func testDeckReaderViewportLayoutOnClosedDuoUsesTrailingGutterAndClearsPeekBar() {
        let gutter = SideStatusGutter(width: 84, statusBottom: 174)
        let layout = LearningDeckReaderViewportLayout.resolve(
            containerSize: CGSize(width: 466, height: 678),
            safeAreaInsets: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0),
            statusGutter: gutter,
            isLandscape: false,
            isOpenDisplay: false
        )

        XCTAssertEqual(layout.deckInsets, EdgeInsets(top: 0, leading: 0, bottom: 104, trailing: 84))
        XCTAssertEqual(layout.chromePlacement, .sideStatusGutter(gutter))
        XCTAssertEqual(layout.maxPortraitChatHeight, 492)
    }

    func testDeckReaderViewportLayoutOnOpenDuoWideUsesTrailingGutterWithoutLeftBar() {
        let gutter = SideStatusGutter(width: 84, statusBottom: 124)
        let layout = LearningDeckReaderViewportLayout.resolve(
            containerSize: CGSize(width: 951, height: 669),
            safeAreaInsets: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0),
            statusGutter: gutter,
            isLandscape: true,
            isOpenDisplay: true
        )

        XCTAssertEqual(layout.deckInsets, EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 84))
        XCTAssertEqual(layout.chromePlacement, .sideStatusGutter(gutter))
        XCTAssertNil(layout.maxPortraitChatHeight)
    }

    func testDeckReaderViewportLayoutOnOpenDuoUprightSplitsTopChromeAndClearsPeekBar() {
        let layout = LearningDeckReaderViewportLayout.resolve(
            containerSize: CGSize(width: 669, height: 951),
            safeAreaInsets: EdgeInsets(top: 82, leading: 0, bottom: 20, trailing: 0),
            statusGutter: SideStatusGutter(width: 84, statusBottom: 124),
            isLandscape: false,
            isOpenDisplay: true
        )

        XCTAssertEqual(layout.deckInsets, EdgeInsets(top: 0, leading: 0, bottom: 104, trailing: 0))
        XCTAssertEqual(
            layout.chromePlacement,
            .topOverlay(leadingAndCenterTopPadding: 16, trailingTopPadding: 88)
        )
        XCTAssertNil(layout.maxPortraitChatHeight)
    }

    func testDeckReaderViewportLayoutOnStandardPhonesPreservesFullBleedPortraitAndLandscapeReserve() {
        let portrait = LearningDeckReaderViewportLayout.resolve(
            containerSize: CGSize(width: 390, height: 844),
            safeAreaInsets: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0),
            statusGutter: nil,
            isLandscape: false,
            isOpenDisplay: false
        )
        XCTAssertEqual(portrait.deckInsets, EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        XCTAssertEqual(
            portrait.chromePlacement,
            .topOverlay(leadingAndCenterTopPadding: 65, trailingTopPadding: 65)
        )

        let landscape = LearningDeckReaderViewportLayout.resolve(
            containerSize: CGSize(width: 844, height: 390),
            safeAreaInsets: EdgeInsets(top: 0, leading: 59, bottom: 21, trailing: 59),
            statusGutter: nil,
            isLandscape: true,
            isOpenDisplay: false
        )
        XCTAssertEqual(landscape.deckInsets, EdgeInsets(top: 0, leading: 76, bottom: 21, trailing: 76))
        XCTAssertEqual(
            landscape.chromePlacement,
            .topOverlay(leadingAndCenterTopPadding: 12, trailingTopPadding: 12)
        )
    }

    // MARK: Rows and interstitials

    func testRowSummaryLinePreservesFullSummaryForTwoLineClamping() {
        XCTAssertEqual(
            BriefingSourceListRow.summaryLine("Cornelis is moving beyond networking. Spellman says more."),
            "Cornelis is moving beyond networking. Spellman says more."
        )
        XCTAssertEqual(BriefingSourceListRow.summaryLine("  no ending  "), "no ending")
        XCTAssertNil(BriefingSourceListRow.summaryLine("   "))
    }

    func testInterstitialMetaCountsAndDuration() {
        XCTAssertEqual(
            openDisplayInterstitialMeta(isPodcasts: true, unreadCount: 73, totalSeconds: 61 * 3600),
            "73 episodes waiting · about 61 hours"
        )
        XCTAssertEqual(
            openDisplayInterstitialMeta(isPodcasts: false, unreadCount: 9, totalSeconds: 100 * 60),
            "9 unread · about 1 hr 40 min of reading"
        )
        XCTAssertEqual(openDisplayInterstitialMeta(isPodcasts: true, unreadCount: 1, totalSeconds: 0), "1 episode waiting")
        XCTAssertNil(openDisplayInterstitialMeta(isPodcasts: false, unreadCount: 0, totalSeconds: 600))
    }

    func testChatHistoryGroupsByDayNewestFirst() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func session(_ id: Int, _ date: Date) -> ChatSessionSummary {
            ChatSessionSummary.fixture(id: id, lastMessageAt: date)
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000) // 08:00 UTC, away from midnight
        let groups = ChatHistoryDayGroup.group(
            [session(1, now.addingTimeInterval(-3600 * 72)), session(2, now), session(3, now.addingTimeInterval(-60))],
            calendar: calendar
        )
        XCTAssertEqual(groups.first?.sessions.map(\.id), [2, 3])
        XCTAssertEqual(groups.last?.sessions.map(\.id), [1])
    }
}
