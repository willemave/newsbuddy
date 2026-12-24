import XCTest
@testable import newsly

final class BriefingStoryRowTests: XCTestCase {
    func testStoryRowCarriesPublisherSummaryRelatedLinesAndCounts() throws {
        let published = Date(timeIntervalSince1970: 1_800_000_000)
        let lead = makeNewsSource(
            id: 10,
            title: "Compact AI hardware turns homelab boards into test beds",
            publisher: "Jeff Geerling",
            aggregator: "hackernews",
            summary: "Hands-on benchmarks show sub-$300 boards running quantized models locally.",
            commentCount: 38
        )
        let related1 = makeNewsSource(
            id: 11,
            title: "Mini NASes marry NVMe to Intel's chip",
            publisher: "The Verge",
            aggregator: "techmeme",
            read: true
        )
        let related2 = makeNewsSource(
            id: 12,
            title: "Small-cluster power costs, measured",
            publisher: "Ars Technica",
            aggregator: "techmeme"
        )
        let related3 = makeNewsSource(
            id: 13,
            title: "Third headline should be truncated beyond two",
            publisher: "Wired",
            aggregator: "techmeme"
        )

        let segment = APIBriefingSegment(
            id: 501,
            createdAt: published,
            status: "active",
            kind: .story_group,
            storyGroup: APIBriefingStoryGroup(
                leadSourceKey: "news:10",
                relatedSourceKeys: ["news:11", "news:12", "news:13"],
                sourceCount: 4,
                newestPublishedAt: published
            ),
            narrationText: lead.title,
            blocks: [],
            sourceKeys: ["news:10"]
        )

        let sourcesByKey = Dictionary(
            uniqueKeysWithValues: [lead, related1, related2, related3].map { ($0.sourceKey, $0) }
        )
        let renderModel = BriefingSegmentRenderModel(segment: segment, sourcesByKey: sourcesByKey)
        let row = try XCTUnwrap(renderModel.storyRow)

        XCTAssertNil(renderModel.card)
        XCTAssertFalse(renderModel.allSourcesRead)
        XCTAssertEqual(row.leadSource.sourceKey, "news:10")
        XCTAssertEqual(row.relatedSources.map(\.sourceKey), ["news:11", "news:12"])
        XCTAssertEqual(row.sourceCount, 4)
        XCTAssertEqual(row.sourceCountLabel, "4 sources")
        XCTAssertEqual(row.commentCount, 38)
        XCTAssertEqual(row.publisher, "Jeff Geerling")
        XCTAssertEqual(
            row.summaryText,
            "Hands-on benchmarks show sub-$300 boards running quantized models locally."
        )
    }

    func testStoryRowFallsBackToAggregatorAndOmitsSingletonSourceCount() throws {
        let published = Date(timeIntervalSince1970: 1_800_000_000)
        let lead = makeNewsSource(
            id: 20,
            title: "Show HN: Minimal news reader",
            publisher: nil,
            aggregator: "hackernews"
        )
        let segment = APIBriefingSegment(
            id: 502,
            createdAt: published,
            status: "active",
            kind: .story_group,
            storyGroup: APIBriefingStoryGroup(
                leadSourceKey: "news:20",
                relatedSourceKeys: [],
                sourceCount: 1,
                newestPublishedAt: published
            ),
            narrationText: lead.title,
            blocks: [],
            sourceKeys: ["news:20"]
        )
        let renderModel = BriefingSegmentRenderModel(
            segment: segment,
            sourcesByKey: [lead.sourceKey: lead]
        )
        let row = try XCTUnwrap(renderModel.storyRow)

        XCTAssertEqual(row.publisher, "Hacker News")
        XCTAssertNil(row.sourceCountLabel)
        XCTAssertNil(row.summaryText)
    }

    func testColumnAgeUsesShortAgeOrClockTimeAndNeverRepeatsDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-12-18T12:00:00Z")! // a Friday
        func age(_ seconds: TimeInterval) -> String {
            BriefingStoryRowModel.columnAge(
                from: now.addingTimeInterval(-seconds), now: now, calendar: calendar
            )
        }
        let day: TimeInterval = 86_400

        XCTAssertEqual(age(20), "now")
        XCTAssertEqual(age(12 * 60), "12m")
        XCTAssertEqual(age(8 * 3_600), "8h")
        XCTAssertEqual(age(day), "1d")
        XCTAssertEqual(age(5 * day), "5d")
        // Seven days back falls back to clock time so it never repeats the day divider.
        XCTAssertEqual(age(7 * day), "12:00")
    }

    func testDisplayPublisherNormalizesDomainsAndDoubleHyphens() {
        XCTAssertEqual(BriefingStoryRowModel.displayPublisher("arxiv.org"), "arXiv")
        XCTAssertEqual(BriefingStoryRowModel.displayPublisher("news.artnet.com"), "Artnet News")
        XCTAssertEqual(BriefingStoryRowModel.displayPublisher("How I AI -- Lenny"), "How I AI — Lenny")
    }

    func testSummaryThatCompletesATruncatedHeadlineIsNotRepeated() {
        let truncated = makeNewsSource(
            id: 1,
            title: "The council voted to close the bridge for six…",
            publisher: "Example",
            aggregator: nil,
            summary: "The council voted to close the bridge for six months while engineers inspect it."
        )
        let complete = makeNewsSource(
            id: 2,
            title: "The council voted to close the bridge",
            publisher: "Example",
            aggregator: nil,
            summary: "The council voted to close the bridge after inspectors found cracks."
        )

        XCTAssertNil(BriefingStoryRowModel.resolveSummary(for: truncated))
        XCTAssertNotNil(BriefingStoryRowModel.resolveSummary(for: complete))
    }

    func testSummaryResolutionPrefersSummaryFallsBackToKeyPointsAndSkipsDuplicateTitle() {
        let withSummary = makeNewsSource(
            id: 1,
            title: "Headline",
            publisher: "Example",
            aggregator: nil,
            summary: "  First line.\n  Second line.  ",
            keyPoints: ["Ignored point"]
        )
        let duplicateSummary = makeNewsSource(
            id: 2,
            title: "Headline",
            publisher: "Example",
            aggregator: nil,
            summary: "headline",
            keyPoints: ["Point one.", "Point two.", "Point three."]
        )
        let duplicateKeyPoint = makeNewsSource(
            id: 3,
            title: "Same text",
            publisher: "Example",
            aggregator: nil,
            summary: nil,
            keyPoints: ["  Same   text  "]
        )

        XCTAssertEqual(
            BriefingStoryRowModel.resolveSummary(for: withSummary),
            "First line. Second line."
        )
        XCTAssertEqual(
            BriefingStoryRowModel.resolveSummary(for: duplicateSummary),
            "Point one. Point two."
        )
        XCTAssertNil(BriefingStoryRowModel.resolveSummary(for: duplicateKeyPoint))
    }

    func testStoryGroupLensOpensWithDayHeaderAndMarksDayTransitions() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day1Late = ISO8601DateFormatter().date(from: "2026-06-06T18:00:00Z")!
        let day1Early = ISO8601DateFormatter().date(from: "2026-06-06T08:00:00Z")!
        let day2 = ISO8601DateFormatter().date(from: "2026-06-05T20:00:00Z")!

        XCTAssertEqual(
            BriefingTimelineSeparatorPolicy.dayHeaderIndices(
                for: [],
                calendar: calendar
            ),
            []
        )
        XCTAssertEqual(
            BriefingTimelineSeparatorPolicy.dayHeaderIndices(
                for: [day1Late, day1Early],
                calendar: calendar
            ),
            [0]
        )
        XCTAssertEqual(
            BriefingTimelineSeparatorPolicy.dayHeaderIndices(
                for: [day1Late, day1Early, day2],
                calendar: calendar
            ),
            [0, 2]
        )
    }

    func testStoryGroupDayHeadersAndRowAgeFollowBriefedTimeNotBackdatedPublishDate() throws {
        let dec22Late = ISO8601DateFormatter().date(from: "2026-12-22T13:00:00Z")!
        let dec22Mid = ISO8601DateFormatter().date(from: "2026-12-22T12:30:00Z")!
        let dec22Early = ISO8601DateFormatter().date(from: "2026-12-22T12:00:00Z")!
        let dec17Published = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!

        let s1 = makeNewsSource(id: 101, title: "Fresh post", publisher: "oneusefulthing.org", aggregator: "hackernews")
        let s2 = makeNewsSource(id: 102, title: "Older arXiv paper surfaced today", publisher: "arxiv.org", aggregator: "hfpapers")
        let s3 = makeNewsSource(id: 103, title: "Another fresh post", publisher: "gradiated.com", aggregator: "hackernews")

        let seg1 = APIBriefingSegment(
            id: 1,
            createdAt: dec22Late,
            status: "active",
            kind: .story_group,
            storyGroup: APIBriefingStoryGroup(
                leadSourceKey: "news:101",
                relatedSourceKeys: [],
                sourceCount: 1,
                newestPublishedAt: dec22Late
            ),
            narrationText: s1.title,
            blocks: [],
            sourceKeys: ["news:101"]
        )
        let seg2 = APIBriefingSegment(
            id: 2,
            createdAt: dec22Mid,
            status: "active",
            kind: .story_group,
            storyGroup: APIBriefingStoryGroup(
                leadSourceKey: "news:102",
                relatedSourceKeys: [],
                sourceCount: 1,
                newestPublishedAt: dec17Published
            ),
            narrationText: s2.title,
            blocks: [],
            sourceKeys: ["news:102"]
        )
        let seg3 = APIBriefingSegment(
            id: 3,
            createdAt: dec22Early,
            status: "active",
            kind: .story_group,
            storyGroup: APIBriefingStoryGroup(
                leadSourceKey: "news:103",
                relatedSourceKeys: [],
                sourceCount: 1,
                newestPublishedAt: dec22Early
            ),
            narrationText: s3.title,
            blocks: [],
            sourceKeys: ["news:103"]
        )

        let summary = APIBriefingLensSummary(
            key: "ai", tier: .news, title: "AI in Practice", deck: "", position: 0,
            segmentCount: 3, unreadSourceCount: 3
        )
        let renderModel = BriefingLensRenderModel(
            lens: APIBriefingLensResponse(
                version: 1,
                lens: summary,
                segments: [seg1, seg2, seg3],
                sources: [s1, s2, s3],
                nextCursor: nil,
                hasMore: false,
                readingExperience: .stories
            )
        )

        // All three segments entered the Briefing on Dec 22, so the backdated Dec 17 paper
        // must not split the day into Dec 22 -> Dec 17 -> Dec 22.
        XCTAssertEqual(renderModel.timelineSeparatorSegmentIDs, [1])
        let middleRow = try XCTUnwrap(renderModel.segments[1].storyRow)
        XCTAssertEqual(middleRow.briefedAt, dec22Mid)
    }

    func testLensRenderModelRebuildsStoryGroupWhenRelatedL1SourceIsRead() {
        let published = Date(timeIntervalSince1970: 1_800_000_000)
        let lead = makeNewsSource(id: 10, title: "Lead", publisher: "The Verge", aggregator: "techmeme")
        let relatedUnread = makeNewsSource(id: 11, title: "Related", publisher: "Wired", aggregator: "techmeme", read: false)
        let relatedRead = makeNewsSource(id: 11, title: "Related", publisher: "Wired", aggregator: "techmeme", read: true)
        let segment = APIBriefingSegment(
            id: 1,
            createdAt: published,
            status: "active",
            kind: .story_group,
            storyGroup: APIBriefingStoryGroup(
                leadSourceKey: "news:10",
                relatedSourceKeys: ["news:11"],
                sourceCount: 2,
                newestPublishedAt: published
            ),
            narrationText: "Lead",
            blocks: [],
            sourceKeys: ["news:10"]
        )
        let summary = APIBriefingLensSummary(
            key: "ai", tier: .news, title: "AI", deck: "", position: 0,
            segmentCount: 1, unreadSourceCount: 1
        )
        let initial = BriefingLensRenderModel(
            lens: APIBriefingLensResponse(
                version: 1,
                lens: summary,
                segments: [segment],
                sources: [lead, relatedUnread],
                nextCursor: nil,
                hasMore: false,
                readingExperience: .stories
            )
        )
        XCTAssertTrue(initial.usesStoryGroups)
        XCTAssertEqual(initial.timelineSeparatorSegmentIDs, [1])
        XCTAssertEqual(initial.segments.first?.storyRow?.relatedSources.first?.read, false)

        let updated = BriefingLensRenderModel(
            lens: APIBriefingLensResponse(
                version: 1,
                lens: summary,
                segments: [segment],
                sources: [lead, relatedRead],
                nextCursor: nil,
                hasMore: false,
                readingExperience: .stories
            ),
            reusing: initial,
            affectedSourceKeys: ["news:11"]
        )
        XCTAssertEqual(updated.segments.first?.storyRow?.relatedSources.first?.read, true)
    }

    func testLayoutTokensUnifyReadingWidthRowDensityAndReadState() {
        XCTAssertEqual(LayoutMetrics.readingWidth, 640)
        XCTAssertEqual(OpenDisplayMetrics.newsReadingWidth, LayoutMetrics.readingWidth)

        let regular = ListRowMetrics.forDensity(.regular)
        let compact = ListRowMetrics.forDensity(.compact)
        XCTAssertEqual(regular.titleFontSize, 16.5)
        XCTAssertEqual(compact.titleFontSize, 15)
        XCTAssertGreaterThan(regular.verticalPadding, compact.verticalPadding)

        XCTAssertEqual(ReadStateStyle.dimOpacity, 0.58, accuracy: 0.001)
        XCTAssertEqual(ReadStateStyle.thumbnailSaturation, 0.2, accuracy: 0.001)
        XCTAssertNotEqual(ReadStateStyle.dimOpacity, ReadStateStyle.thumbnailSaturation)
    }

    func testSourceKeepsFaviconWhenMarkedReadAndDecodesLegacyPayload() throws {
        let source = makeNewsSource(
            id: 42,
            title: "NYT Story",
            publisher: "The New York Times",
            aggregator: "memeorandum",
            faviconUrl: "/static/images/favicons/abc123-def456.png",
            faviconHasDarkGlyph: true
        )
        let readCopy = source.markedRead()
        XCTAssertTrue(readCopy.read)
        XCTAssertEqual(readCopy.faviconUrl, source.faviconUrl)
        XCTAssertTrue(readCopy.faviconHasDarkGlyph)

        // Legacy cached snapshot JSON omitting favicon_url and favicon_has_dark_glyph must decode cleanly.
        let legacyJSON = """
        {
          "source_key": "news:99",
          "kind": "news",
          "id": 99,
          "title": "Legacy cached row",
          "publisher": "Reuters",
          "aggregator": "techmeme",
          "summary": null,
          "key_points": null,
          "url": "https://reuters.com/story",
          "image_url": null,
          "thumbnail_url": null,
          "published_at": "2026-12-21T12:00:00Z",
          "content_type": "news",
          "duration_seconds": null,
          "reading_minutes": null,
          "read": false,
          "discussion": null
        }
        """
        let decoded = try JSONDecoder().decode(APIBriefingSource.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.faviconUrl)
        XCTAssertFalse(decoded.faviconHasDarkGlyph)
    }

    private func makeNewsSource(
        id: Int,
        title: String,
        publisher: String?,
        aggregator: String?,
        summary: String? = nil,
        keyPoints: [String]? = nil,
        read: Bool = false,
        commentCount: Int? = nil,
        faviconUrl: String? = nil,
        faviconHasDarkGlyph: Bool = false
    ) -> APIBriefingSource {
        APIBriefingSource(
            sourceKey: "news:\(id)",
            kind: "news",
            id: id,
            title: title,
            publisher: publisher,
            aggregator: aggregator,
            summary: summary,
            keyPoints: keyPoints,
            url: "https://example.com/\(id)",
            imageUrl: nil,
            thumbnailUrl: nil,
            faviconUrl: faviconUrl,
            faviconHasDarkGlyph: faviconHasDarkGlyph,
            publishedAt: Date(timeIntervalSince1970: 1_800_000_000),
            contentType: .news,
            durationSeconds: nil,
            readingMinutes: nil,
            read: read,
            discussion: commentCount.map {
                APIBriefingDiscussion(
                    platform: "hackernews",
                    commentCount: $0,
                    summaryStatus: "not_ready",
                    overview: nil,
                    topCommentAuthor: nil,
                    topCommentText: nil,
                    externalUrl: nil,
                    updatedAt: nil
                )
            }
        )
    }
}
