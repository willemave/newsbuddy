import SwiftUI
import UIKit
import XCTest
@testable import newsly

final class RowSwipeTests: XCTestCase {
    func testTrayWidthsFollowRegularAndCompactButtonSpecs() {
        XCTAssertEqual(RowSwipeGeometry.trayWidth(actionCount: 0, isCompact: false), 0)
        // Regular: 12 + 60 + 8 + 60 + 12 = 152 pt; 1 pill: 12 + 60 + 12 = 84 pt.
        XCTAssertEqual(RowSwipeGeometry.trayWidth(actionCount: 2, isCompact: false), 152)
        XCTAssertEqual(RowSwipeGeometry.trayWidth(actionCount: 1, isCompact: false), 84)
        // Compact 300 pt sidebar: 12 + 44 + 8 + 44 + 12 = 120 pt; 1 circle: 12 + 44 + 12 = 68 pt.
        XCTAssertEqual(RowSwipeGeometry.trayWidth(actionCount: 2, isCompact: true), 120)
        XCTAssertEqual(RowSwipeGeometry.trayWidth(actionCount: 1, isCompact: true), 68)
        // Armed full-swipe pill holds the 12 pt inset on both ends.
        XCTAssertEqual(RowSwipeGeometry.armedPillWidth(revealedWidth: 220, isCompact: false), 196)
        XCTAssertEqual(RowSwipeGeometry.armedPillWidth(revealedWidth: 180, isCompact: true), 156)
    }

    func testDragOffsetBlocksDisabledEdgeAndRubberBandsNonFullSwipeEdge() {
        // Disabled trailing edge returns 0 instead of pulling the row open.
        XCTAssertEqual(
            RowSwipeGeometry.dragOffset(
                startOffset: 0,
                translationX: -80,
                leadingTrayWidth: 148,
                leadingAllowsFullSwipe: true,
                trailingTrayWidth: 0,
                trailingAllowsFullSwipe: false
            ),
            0
        )

        // Non-full-swipe trailing edge follows 1:1 up to trayWidth then rubber-bands.
        let oneToOne = RowSwipeGeometry.dragOffset(
            startOffset: 0,
            translationX: -60,
            leadingTrayWidth: 148,
            leadingAllowsFullSwipe: true,
            trailingTrayWidth: 74,
            trailingAllowsFullSwipe: false
        )
        XCTAssertEqual(oneToOne, -60, accuracy: 0.001)

        let resisted = RowSwipeGeometry.dragOffset(
            startOffset: 0,
            translationX: -154,
            leadingTrayWidth: 148,
            leadingAllowsFullSwipe: true,
            trailingTrayWidth: 74,
            trailingAllowsFullSwipe: false
        )
        // 74 + (80 * 0.25) = 94
        XCTAssertEqual(resisted, -94, accuracy: 0.001)
    }

    func testReleaseResolvesCommitOpenAndClosedAcrossEdges() {
        let rowWidth: CGFloat = 390
        let tray: CGFloat = 152
        let fullSwipe = RowSwipeGeometry.fullSwipeThreshold(rowWidth: rowWidth, trayWidth: tray)
        XCTAssertEqual(fullSwipe, 196, accuracy: 0.001)

        // Full swipe on trailing commits Read when allowed.
        XCTAssertEqual(
            RowSwipeGeometry.resolveRelease(
                offset: -fullSwipe,
                velocityX: -100,
                rowWidth: rowWidth,
                leadingTrayWidth: tray,
                leadingAllowsFullSwipe: true,
                trailingTrayWidth: tray,
                trailingAllowsFullSwipe: true
            ),
            .commit(.trailing)
        )

        // Long trailing drag NEVER commits when full swipe is disabled (already-read row).
        XCTAssertEqual(
            RowSwipeGeometry.resolveRelease(
                offset: -fullSwipe - 40,
                velocityX: -100,
                rowWidth: rowWidth,
                leadingTrayWidth: tray,
                leadingAllowsFullSwipe: true,
                trailingTrayWidth: 74,
                trailingAllowsFullSwipe: false
            ),
            .open(.trailing)
        )

        // Partial drag past open threshold snaps open.
        XCTAssertEqual(
            RowSwipeGeometry.resolveRelease(
                offset: 80,
                velocityX: 0,
                rowWidth: rowWidth,
                leadingTrayWidth: tray,
                leadingAllowsFullSwipe: true,
                trailingTrayWidth: tray,
                trailingAllowsFullSwipe: true
            ),
            .open(.leading)
        )

        // Fast opposite flick closes an open tray.
        XCTAssertEqual(
            RowSwipeGeometry.resolveRelease(
                offset: 100,
                velocityX: -450,
                rowWidth: rowWidth,
                leadingTrayWidth: tray,
                leadingAllowsFullSwipe: true,
                trailingTrayWidth: tray,
                trailingAllowsFullSwipe: true
            ),
            .closed
        )
    }

    func testBriefingRowSwipeActionsEnforceEdgeAndOneWayStateRules() {
        var fired: [String] = []
        let leading = BriefingRowSwipeActions.leading(
            segmentID: 42,
            sourceKey: "news:42",
            onSourceAction: { _, action in fired.append(action.rawValue) }
        )
        XCTAssertEqual(leading.actions.map(\.title), ["Chat", "Deck"])
        XCTAssertTrue(leading.allowsFullSwipe)
        leading.primaryAction?.perform()
        XCTAssertEqual(fired, ["chat"])

        let unreadUnsaved = BriefingRowSwipeActions.trailing(
            segmentID: 42,
            isRead: false,
            isSaved: false,
            isSaving: false,
            onMarkRead: { fired.append("read") },
            onSave: { fired.append("save") }
        )
        XCTAssertEqual(unreadUnsaved.actions.map(\.title), ["Read", "Save"])
        XCTAssertTrue(unreadUnsaved.allowsFullSwipe)

        let readUnsaved = BriefingRowSwipeActions.trailing(
            segmentID: 42,
            isRead: true,
            isSaved: false,
            isSaving: false,
            onMarkRead: {},
            onSave: {}
        )
        XCTAssertEqual(readUnsaved.actions.map(\.title), ["Save"])
        XCTAssertFalse(readUnsaved.allowsFullSwipe)

        let readAndSaved = BriefingRowSwipeActions.trailing(
            segmentID: 42,
            isRead: true,
            isSaved: true,
            isSaving: false,
            onMarkRead: {},
            onSave: {}
        )
        XCTAssertTrue(readAndSaved.isEmpty)
        XCTAssertFalse(readAndSaved.allowsFullSwipe)
    }

    @MainActor
    func testRowSwipeCoordinatorKeepsSingleOpenRow() {
        let coordinator = RowSwipeCoordinator()
        XCTAssertNil(coordinator.openRowID)

        coordinator.markOpen(1)
        XCTAssertEqual(coordinator.openRowID, AnyHashable(1))

        coordinator.markOpen(2)
        XCTAssertEqual(coordinator.openRowID, AnyHashable(2))

        // Closing a stale row does not close the active row.
        coordinator.close(1)
        XCTAssertEqual(coordinator.openRowID, AnyHashable(2))

        coordinator.closeAll()
        XCTAssertNil(coordinator.openRowID)
    }

    func testSwipeActionPaletteFillsMeetWCAGAAUnderWhiteInLightAndDark() {
        let slots: [(String, KeyPath<ReaderPaletteColors, AdaptivePaletteColor>)] = [
            ("accent", \.swipeActionAccent),
            ("neutralPrimary", \.swipeActionNeutralPrimary),
            ("neutralSecondary", \.swipeActionNeutralSecondary),
            ("destructive", \.swipeActionDestructive),
        ]
        for (name, keyPath) in slots {
            let color = ReaderPalette.colors[keyPath: keyPath]
            let lightRatio = contrastAgainstWhite(color.light)
            let darkRatio = contrastAgainstWhite(color.dark)
            XCTAssertGreaterThanOrEqual(lightRatio, 4.5, "\(name) light contrast \(lightRatio)")
            XCTAssertGreaterThanOrEqual(darkRatio, 4.5, "\(name) dark contrast \(darkRatio)")
        }
    }

    func testEdgeZoneDetectionMatchesLeadingAndTrailing28PtBands() {
        let edgeWidth = RowSwipeGeometry.categoryEdgeSwipeZoneWidth
        XCTAssertEqual(edgeWidth, 28)

        // Standard iPhone width (402 pt)
        XCTAssertTrue(RowSwipeGeometry.isInEdgeZone(startX: 0, width: 402, edgeWidth: edgeWidth))
        XCTAssertTrue(RowSwipeGeometry.isInEdgeZone(startX: 28, width: 402, edgeWidth: edgeWidth))
        XCTAssertFalse(RowSwipeGeometry.isInEdgeZone(startX: 28.5, width: 402, edgeWidth: edgeWidth))
        XCTAssertFalse(RowSwipeGeometry.isInEdgeZone(startX: 201, width: 402, edgeWidth: edgeWidth))
        XCTAssertFalse(RowSwipeGeometry.isInEdgeZone(startX: 373.5, width: 402, edgeWidth: edgeWidth))
        XCTAssertTrue(RowSwipeGeometry.isInEdgeZone(startX: 374, width: 402, edgeWidth: edgeWidth))
        XCTAssertTrue(RowSwipeGeometry.isInEdgeZone(startX: 402, width: 402, edgeWidth: edgeWidth))

        // Closed Duo content width inside trailing gutter (~340 pt)
        XCTAssertTrue(RowSwipeGeometry.isInEdgeZone(startX: 312, width: 340, edgeWidth: edgeWidth))
        XCTAssertFalse(RowSwipeGeometry.isInEdgeZone(startX: 311, width: 340, edgeWidth: edgeWidth))

        // Disabled (0 pt) never matches
        XCTAssertFalse(RowSwipeGeometry.isInEdgeZone(startX: 10, width: 402, edgeWidth: 0))
        XCTAssertFalse(RowSwipeGeometry.isInEdgeZone(startX: 395, width: 402, edgeWidth: 0))
    }

    func testCategoryEdgeSwipePolicyBlocksBoundariesWithoutWrappingOrCrossingIntoPodcasts() {
        let topics = ["ai", "security", "science"]

        // First topic: right drag blocked (does not wrap); left drag allowed to next topic.
        XCTAssertNil(BriefingCategoryEdgeSwipePolicy.targetLensKey(currentKey: "ai", newsLensKeys: topics, direction: .previous))
        XCTAssertEqual(BriefingCategoryEdgeSwipePolicy.targetLensKey(currentKey: "ai", newsLensKeys: topics, direction: .next), "security")
        XCTAssertTrue(BriefingCategoryEdgeSwipePolicy.shouldBlockPagerEdgeDrag(
            startX: 14, width: 402, velocityX: 400, velocityY: 20, currentKey: "ai", newsLensKeys: topics
        ))
        XCTAssertFalse(BriefingCategoryEdgeSwipePolicy.shouldBlockPagerEdgeDrag(
            startX: 390, width: 402, velocityX: -400, velocityY: 20, currentKey: "ai", newsLensKeys: topics
        ))

        // Middle topic: both directions allowed into adjacent News topics.
        XCTAssertEqual(BriefingCategoryEdgeSwipePolicy.targetLensKey(currentKey: "security", newsLensKeys: topics, direction: .previous), "ai")
        XCTAssertEqual(BriefingCategoryEdgeSwipePolicy.targetLensKey(currentKey: "security", newsLensKeys: topics, direction: .next), "science")
        XCTAssertFalse(BriefingCategoryEdgeSwipePolicy.shouldBlockPagerEdgeDrag(
            startX: 14, width: 402, velocityX: 400, velocityY: 20, currentKey: "security", newsLensKeys: topics
        ))
        XCTAssertFalse(BriefingCategoryEdgeSwipePolicy.shouldBlockPagerEdgeDrag(
            startX: 390, width: 402, velocityX: -400, velocityY: 20, currentKey: "security", newsLensKeys: topics
        ))

        // Last topic: left drag blocked (does not wrap or slide into Podcasts); right drag allowed.
        XCTAssertEqual(BriefingCategoryEdgeSwipePolicy.targetLensKey(currentKey: "science", newsLensKeys: topics, direction: .previous), "security")
        XCTAssertNil(BriefingCategoryEdgeSwipePolicy.targetLensKey(currentKey: "science", newsLensKeys: topics, direction: .next))
        XCTAssertTrue(BriefingCategoryEdgeSwipePolicy.shouldBlockPagerEdgeDrag(
            startX: 390, width: 402, velocityX: -400, velocityY: 20, currentKey: "science", newsLensKeys: topics
        ))
        XCTAssertFalse(BriefingCategoryEdgeSwipePolicy.shouldBlockPagerEdgeDrag(
            startX: 14, width: 402, velocityX: 400, velocityY: 20, currentKey: "science", newsLensKeys: topics
        ))

        // Interior drags and vertical scrolls are never blocked by the edge boundary recognizer.
        XCTAssertFalse(BriefingCategoryEdgeSwipePolicy.shouldBlockPagerEdgeDrag(
            startX: 180, width: 402, velocityX: -400, velocityY: 20, currentKey: "science", newsLensKeys: topics
        ))
        XCTAssertFalse(BriefingCategoryEdgeSwipePolicy.shouldBlockPagerEdgeDrag(
            startX: 390, width: 402, velocityX: -120, velocityY: 300, currentKey: "science", newsLensKeys: topics
        ))

        // Direct-select threshold (Open Duo column layout) respects distance/velocity and boundaries.
        XCTAssertEqual(
            BriefingCategoryEdgeSwipePolicy.resolvedDirectSelectTarget(
                translationX: -64, velocityX: -80, currentKey: "ai", newsLensKeys: topics
            ),
            "security"
        )
        XCTAssertEqual(
            BriefingCategoryEdgeSwipePolicy.resolvedDirectSelectTarget(
                translationX: 20, velocityX: 360, currentKey: "science", newsLensKeys: topics
            ),
            "security"
        )
        XCTAssertNil(
            BriefingCategoryEdgeSwipePolicy.resolvedDirectSelectTarget(
                translationX: -80, velocityX: -500, currentKey: "science", newsLensKeys: topics
            )
        )
        XCTAssertNil(
            BriefingCategoryEdgeSwipePolicy.resolvedDirectSelectTarget(
                translationX: -20, velocityX: -100, currentKey: "ai", newsLensKeys: topics
            )
        )
    }

    private func contrastAgainstWhite(_ color: UIColor) -> Double {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linear(_ c: CGFloat) -> Double {
            let v = Double(c)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        return (1.0 + 0.05) / (luminance + 0.05)
    }
}
