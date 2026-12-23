import XCTest
@testable import newsly

final class BriefingTimelineStampTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testTodayStampIncludesLocalizedExactTime() {
        let stamp = BriefingTimelineStamp.make(
            for: date("2026-06-06T17:30:00Z"),
            now: date("2026-06-06T20:00:00Z"),
            calendar: calendar,
            locale: Locale(identifier: "en_US"),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        XCTAssertEqual(stamp, BriefingTimelineStamp(day: "Today", time: "5:30\u{202F}PM"))
    }

    func testOlderStampUsesLocalizedDayLabelAndExactTime() {
        let usStamp = BriefingTimelineStamp.make(
            for: date("2026-06-04T18:45:00Z"),
            now: date("2026-06-06T20:00:00Z"),
            calendar: calendar,
            locale: Locale(identifier: "en_US"),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        XCTAssertEqual(usStamp, BriefingTimelineStamp(day: "Thursday, Jun 4", time: "6:45\u{202F}PM"))

        let gbStamp = BriefingTimelineStamp.make(
            for: date("2026-06-04T18:45:00Z"),
            now: date("2026-06-06T20:00:00Z"),
            calendar: calendar,
            locale: Locale(identifier: "en_GB"),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        XCTAssertEqual(gbStamp, BriefingTimelineStamp(day: "Thursday 4 Jun", time: "18:45"))
    }

    func testSeparatorPolicyOmitsSegmentsLessThanFourHoursFromAnchor() {
        let indices = BriefingTimelineSeparatorPolicy.separatorIndices(
            for: [
                date("2026-06-06T12:00:00Z"),
                date("2026-06-06T08:00:01Z"),
            ]
        )

        XCTAssertEqual(indices, [])
    }

    func testSeparatorPolicyIncludesSegmentExactlyFourHoursFromAnchor() {
        let indices = BriefingTimelineSeparatorPolicy.separatorIndices(
            for: [
                date("2026-06-06T12:00:00Z"),
                date("2026-06-06T08:00:00Z"),
            ]
        )

        XCTAssertEqual(indices, [1])
    }

    func testSeparatorPolicyUsesCumulativeDistanceFromAnchor() {
        let indices = BriefingTimelineSeparatorPolicy.separatorIndices(
            for: [
                date("2026-06-06T12:00:00Z"),
                date("2026-06-06T11:00:00Z"),
                date("2026-06-06T10:00:00Z"),
                date("2026-06-06T09:00:00Z"),
                date("2026-06-06T08:00:00Z"),
            ]
        )

        XCTAssertEqual(indices, [4])
    }

    func testSeparatorPolicyAdvancesGreedyAnchor() {
        let indices = BriefingTimelineSeparatorPolicy.separatorIndices(
            for: [
                date("2026-06-06T12:00:00Z"),
                date("2026-06-06T08:00:00Z"),
                date("2026-06-06T07:00:00Z"),
                date("2026-06-06T04:00:00Z"),
            ]
        )

        XCTAssertEqual(indices, [1, 3])
    }

    func testSeparatorPolicyDoesNotSpecialCaseMidnight() {
        let indices = BriefingTimelineSeparatorPolicy.separatorIndices(
            for: [
                date("2026-06-07T01:00:00Z"),
                date("2026-06-06T23:00:00Z"),
                date("2026-06-06T21:00:00Z"),
            ]
        )

        XCTAssertEqual(indices, [2])
    }

    func testSeparatorPolicyHandlesEmptyAndSingleSegmentInputs() {
        XCTAssertEqual(BriefingTimelineSeparatorPolicy.separatorIndices(for: []), [])
        XCTAssertEqual(
            BriefingTimelineSeparatorPolicy.separatorIndices(
                for: [date("2026-06-06T12:00:00Z")]
            ),
            []
        )
    }

    func testOnlyNewsLensRetainsTimelineDividers() {
        let segments = [
            APIBriefingSegment(
                id: 1, createdAt: date("2026-06-06T12:00:00Z"),
                status: "active", kind: .prose_roundup, storyGroup: nil, narrationText: ""
            ),
            APIBriefingSegment(
                id: 2, createdAt: date("2026-06-06T08:00:00Z"),
                status: "active", kind: .prose_roundup, storyGroup: nil, narrationText: ""
            ),
        ]
        for tier in APIBriefingTier.allCases {
            let lens = APIBriefingLensResponse(
                version: 1,
                lens: APIBriefingLensSummary(
                    key: tier.rawValue, tier: tier, title: tier.rawValue,
                    deck: "", position: 0, segmentCount: 2, unreadSourceCount: 0
                ),
                segments: segments, nextCursor: nil
            )
            XCTAssertEqual(
                BriefingLensRenderModel(lens: lens).timelineSeparatorSegmentIDs,
                tier == .news ? [2] : [],
                tier.rawValue
            )
        }
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
}
