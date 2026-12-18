import XCTest
@testable import newsly

final class BriefingStoryRowTests: XCTestCase {
    func testStoryRowFormatsPublisherCountRelatedLinesAndComments() throws {
        let now = Date(timeIntervalSince1970: 1_800_007_200)
        let published = now.addingTimeInterval(-2 * 3_600)
        let lead = makeNewsSource(
            id: 10,
            title: "Compact AI hardware turns homelab boards into test beds",
            publisher: "Jeff Geerling",
            aggregator: "hackernews",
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
        XCTAssertEqual(row.commentCount, 38)

        let kicker = BriefingStoryRowModel.formatKicker(
            leadSource: lead,
            newestPublishedAt: published,
            sourceCount: 4,
            now: now
        )
        XCTAssertTrue(kicker.hasPrefix("JEFF GEERLING · "))
        XCTAssertTrue(kicker.hasSuffix(" · 4 SOURCES"))
    }

    func testStoryRowFallsBackToAggregatorAndOmitsSingletonSourceCount() {
        let now = Date(timeIntervalSince1970: 1_800_007_200)
        let published = now.addingTimeInterval(-3_600)
        let lead = makeNewsSource(
            id: 20,
            title: "Show HN: Minimal news reader",
            publisher: nil,
            aggregator: "hackernews"
        )

        let kicker = BriefingStoryRowModel.formatKicker(
            leadSource: lead,
            newestPublishedAt: published,
            sourceCount: 1,
            now: now
        )
        XCTAssertTrue(kicker.hasPrefix("HACKER NEWS · "))
        XCTAssertFalse(kicker.contains("SOURCES"))
    }

    func testStoryGroupLensOnlyAddsSeparatorsWhenSpanningMultipleDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day1Late = ISO8601DateFormatter().date(from: "2026-06-06T18:00:00Z")!
        let day1Early = ISO8601DateFormatter().date(from: "2026-06-06T08:00:00Z")!
        let day2 = ISO8601DateFormatter().date(from: "2026-06-05T20:00:00Z")!

        XCTAssertEqual(
            BriefingTimelineSeparatorPolicy.dayChangeIndices(
                for: [day1Late, day1Early],
                calendar: calendar
            ),
            []
        )
        XCTAssertEqual(
            BriefingTimelineSeparatorPolicy.dayChangeIndices(
                for: [day1Late, day1Early, day2],
                calendar: calendar
            ),
            [2]
        )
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

    private func makeNewsSource(
        id: Int,
        title: String,
        publisher: String?,
        aggregator: String?,
        read: Bool = false,
        commentCount: Int? = nil
    ) -> APIBriefingSource {
        APIBriefingSource(
            sourceKey: "news:\(id)",
            kind: "news",
            id: id,
            title: title,
            publisher: publisher,
            aggregator: aggregator,
            summary: nil,
            keyPoints: nil,
            url: "https://example.com/\(id)",
            imageUrl: nil,
            thumbnailUrl: nil,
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
