import XCTest
@testable import newsly

final class BriefingEditorialGridLayoutTests: XCTestCase {
    private typealias Layout = BriefingEditorialGridLayout

    func testEveryItemAppearsOnceInFeedOrder() {
        for count in 0...30 {
            let bands = Layout.bands(for: mixedItems(count), lensKey: "articles", singleColumn: false)
            XCTAssertEqual(bands.flatMap(\.indices), Array(0..<count))
        }
    }

    func testLoadingMoreItemsChangesOnlyTheFinalBand() {
        let items = mixedItems(40)
        for count in 2..<40 {
            let page = Layout.bands(for: Array(items.prefix(count)), lensKey: "articles", singleColumn: false)
            let longer = Layout.bands(for: items, lensKey: "articles", singleColumn: false)
            XCTAssertEqual(Array(page.dropLast()), Array(longer.prefix(page.count - 1)), "first \(count) items")
        }
    }

    func testReadingAnItemDoesNotRearrangeThePage() {
        let unread = gridItems(read: false)
        let read = gridItems(read: true)

        XCTAssertEqual(unread.count, 6)
        XCTAssertEqual(unread, read)
    }

    func testGridItemsForwardsOptionalEditorialInterestScore() {
        let scored = APIBriefingSource(
            sourceKey: "content:1", kind: "content", id: 1, title: "Deep piece",
            publisher: "Publisher", aggregator: nil, summary: nil, keyPoints: nil, url: nil,
            imageUrl: "https://cdn.example/1.png", thumbnailUrl: nil, publishedAt: nil,
            contentType: .article, durationSeconds: nil, readingMinutes: 10,
            read: false, discussion: nil
        )
        let unscored = APIBriefingSource(
            sourceKey: "content:2", kind: "content", id: 2, title: "Legacy piece",
            publisher: "Publisher", aggregator: nil, summary: nil, keyPoints: nil, url: nil,
            imageUrl: "https://cdn.example/2.png", thumbnailUrl: nil, publishedAt: nil,
            contentType: .article, durationSeconds: nil, readingMinutes: 10,
            read: false, discussion: nil
        )
        let segments = [
            APIBriefingSegment(
                id: 1, createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                status: "active", storyGroup: nil, interestScore: 5,
                narrationText: "Summary", sourceKeys: ["content:1"]
            ),
            APIBriefingSegment(
                id: 2, createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                status: "active", storyGroup: nil, narrationText: "Summary",
                sourceKeys: ["content:2"]
            )
        ]
        let items = BriefingLensRenderModel(
            lens: APIBriefingLensResponse(
                version: 1,
                lens: APIBriefingLensSummary(
                    key: "articles", tier: .longform, title: "Articles", deck: "", position: 0,
                    segmentCount: 2, unreadSourceCount: 2
                ),
                segments: segments, sources: [scored, unscored], nextCursor: nil, hasMore: false
            )
        ).gridItems
        XCTAssertEqual(items.map(\.editorialInterest), [5, nil])
    }

    func testWideItemsRecurEveryThreeToFiveItemsAndNeverTouch() {
        for lens in ["articles", "podcasts", "tech"] {
            let bands = Layout.bands(for: (0..<60).map { item($0) }, lensKey: lens, singleColumn: false)
            let wides = bands.compactMap { band -> Int? in
                if case .featuredWide(let index) = band { index } else { nil }
            }
            XCTAssertGreaterThan(wides.count, 10)
            for (previous, next) in zip(wides, wides.dropFirst()) {
                XCTAssertTrue((3...5).contains(next - previous), "\(lens): \(previous) to \(next)")
            }
        }
    }

    func testMoreInterestingItemGetsTheWiderColumnOnEitherSide() {
        var sides: [Layout.PairSide] = []
        let items = (0..<60).map { item($0, minutes: $0.isMultiple(of: 3) ? 20 : 2) }
        for band in Layout.bands(for: items, lensKey: "articles", singleColumn: false) {
            guard case .asymmetricPair(let leading, let trailing, let wider) = band else { continue }
            let leadingScore = Layout.interestScore(for: items[leading], lensKey: "articles")
            let trailingScore = Layout.interestScore(for: items[trailing], lensKey: "articles")
            XCTAssertEqual(wider, leadingScore > trailingScore ? .leading : .trailing)
            XCTAssertGreaterThanOrEqual(abs(leadingScore - trailingScore), Layout.asymmetryThreshold)
            sides.append(wider)
        }
        XCTAssertTrue(sides.contains(.leading))
        XCTAssertTrue(sides.contains(.trailing))
    }

    func testItemsWithoutArtworkAreCompactRows() {
        let bands = Layout.bands(
            for: (0..<5).map { item($0, hasArtwork: false) }, lensKey: "articles", singleColumn: false
        )
        XCTAssertEqual(bands, (0..<5).map { .compactFeatureRow($0) })
    }

    func testAccessibilityTypeUsesOneColumn() {
        let items = [item(0), item(1, hasArtwork: false), item(2)]
        XCTAssertEqual(
            Layout.bands(for: items, lensKey: "articles", singleColumn: true),
            [.featuredWide(0), .compactFeatureRow(1), .featuredWide(2)]
        )
    }

    func testInterestFollowsArtworkDepthSubstanceAndRating() {
        func score(_ item: Layout.Item) -> Double { Layout.interestScore(for: item, lensKey: "articles") }
        let base = item(1, minutes: 2)

        XCTAssertGreaterThan(score(base), score(item(1, hasArtwork: false, minutes: 2)))
        XCTAssertGreaterThan(score(item(1, minutes: 14)), score(item(1, minutes: 9)))
        XCTAssertGreaterThan(score(item(1, minutes: 9)), score(base))
        XCTAssertGreaterThan(score(item(1, minutes: 2, summaryLength: 200)), score(base))
        XCTAssertGreaterThan(score(item(1, kind: .podcast, minutes: 75)), score(item(1, kind: .podcast, minutes: 20)))
        XCTAssertEqual(score(item(1, minutes: 2, editorialInterest: 3)), score(base), accuracy: 0.0001)
        XCTAssertGreaterThan(score(item(1, minutes: 2, editorialInterest: 5)), score(base))
        XCTAssertLessThan(score(item(1, minutes: 2, editorialInterest: 1)), score(base))
    }

    /// A pinned value: a per-launch hash seed would pass every in-process check
    /// and still reshuffle the page each time the app opens.
    func testArrangementIsStableAcrossLaunches() {
        let bands = Layout.bands(for: (0..<8).map { item($0) }, lensKey: "articles", singleColumn: false)
        XCTAssertEqual(bands, [
            .splitPair(leading: 0, trailing: 1),
            .featuredWide(2),
            .splitPair(leading: 3, trailing: 4),
            .splitPair(leading: 5, trailing: 6),
            .compactFeatureRow(7),
        ])
    }

    // MARK: Fixtures

    private func item(
        _ id: Int,
        kind: BriefingSourceCard.Kind = .article,
        hasArtwork: Bool = true,
        minutes: Int? = 6,
        summaryLength: Int = 0,
        editorialInterest: Int? = nil
    ) -> Layout.Item {
        Layout.Item(
            sourceKey: "content:\(1_000 + id)",
            kind: kind,
            hasArtwork: hasArtwork,
            lengthMinutes: minutes,
            summaryLength: summaryLength,
            keyPointCount: 0,
            editorialInterest: editorialInterest
        )
    }

    private func mixedItems(_ count: Int) -> [Layout.Item] {
        (0..<count).map { item($0, hasArtwork: !$0.isMultiple(of: 7), minutes: ($0 * 5) % 17) }
    }

    private func gridItems(read: Bool) -> [Layout.Item] {
        let sources = (1...6).map { id in
            APIBriefingSource(
                sourceKey: "content:\(id)", kind: "content", id: id, title: "Title \(id)",
                publisher: "Publisher", aggregator: nil, summary: nil, keyPoints: nil, url: nil,
                imageUrl: "https://cdn.example/\(id).png", thumbnailUrl: nil, publishedAt: nil,
                contentType: .article, durationSeconds: nil, readingMinutes: id * 3,
                read: read, discussion: nil
            )
        }
        let segments = sources.map { source in
            APIBriefingSegment(
                id: source.id, createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                status: "active", storyGroup: nil, narrationText: "Summary", sourceKeys: [source.sourceKey]
            )
        }
        return BriefingLensRenderModel(
            lens: APIBriefingLensResponse(
                version: 1,
                lens: APIBriefingLensSummary(
                    key: "articles", tier: .longform, title: "Articles", deck: "", position: 0,
                    segmentCount: 6, unreadSourceCount: read ? 0 : 6
                ),
                segments: segments, sources: sources, nextCursor: nil, hasMore: false
            )
        ).gridItems
    }
}
