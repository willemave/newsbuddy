//
//  ContentTimestampFormatterTests.swift
//  newslyTests
//

import Foundation
import XCTest
@testable import newsly

final class ContentTimestampFormatterTests: XCTestCase {
    func testWireDatesPreserveLegacyMilliseconds() throws {
        let legacy = ISO8601DateFormatter()
        legacy.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for suffix in [".002999Z", ".123456Z", ".999999+00:00", ".013Z"] {
            let raw = "2026-04-02T21:47:46" + suffix
            let expected = try XCTUnwrap(legacy.date(from: raw))
            XCTAssertEqual(ServerDate.parse(" " + raw + " "), expected)
        }
        XCTAssertNil(ServerDate.parse("2026-02-30T12:00:00"))
    }

    func testServerDateSupportsUtcDesignatorAndLegacyNaiveUtc() {
        XCTAssertNotNil(ServerDate.parse("2026-04-02T21:47:46Z"))
        XCTAssertNotNil(ServerDate.parse("2026-04-02T21:47:46.871157"))
    }

    func testCachedFormattersKeepLocaleTimeZoneAndTemplateApart() {
        let date = makeDate("2026-04-02T21:47:00Z")
        func calendar(_ timeZone: String) -> Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: timeZone)!
            return calendar
        }
        let utc = calendar("UTC")
        let tokyo = calendar("Asia/Tokyo")
        let english = Locale(identifier: "en_US")
        let german = Locale(identifier: "de_DE")

        for _ in 0..<2 {
            XCTAssertEqual(ContentTimestampFormatter.shortTimeOfDay(from: date, calendar: utc, locale: english), "21:47")
            XCTAssertEqual(ContentTimestampFormatter.shortTimeOfDay(from: date, calendar: tokyo, locale: english), "6:47")
            XCTAssertEqual(ContentTimestampFormatter.dayDividerDate(from: date, calendar: utc, locale: english), "Thursday, Apr 2")
            XCTAssertEqual(ContentTimestampFormatter.dayDividerDate(from: date, calendar: utc, locale: german), "Donnerstag, 2. Apr.")
            XCTAssertEqual(ContentTimestampFormatter.mastheadDate(from: date, calendar: tokyo, locale: english), "Friday, April 3")
        }
    }

    func testFormatterIsReusedUntilRegionSettingsChange() {
        let center = NotificationCenter()
        let cache = DateFormatterCache(notificationCenter: center)
        func formatter() -> DateFormatter {
            cache.formatter(.fixed("H:mm"), locale: Locale(identifier: "en_US"), timeZone: .gmt)
        }
        let first = formatter()
        XCTAssertTrue(formatter() === first)

        center.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        XCTAssertFalse(formatter() === first)
    }

    func testParseSupportsMicrosecondTimestampWithoutTimezone() {
        XCTAssertNotNil(
            ContentTimestampFormatter.parse("2026-04-02T21:47:46.871157")
        )
    }

    func testDetailMetaTextDoesNotLeakRawServerTimestamp() {
        let now = makeDate("2026-04-02T22:00:00Z")
        let rawTimestamp = "2026-04-02T21:47:46.871157"

        let rendered = ContentTimestampFormatter.detailMetaText(
            from: rawTimestamp,
            now: now
        )

        XCTAssertNotNil(rendered)
        XCTAssertNotEqual(rendered, rawTimestamp)
    }

    func testDetailMetaTextHidesOutOfRangeDates() {
        let now = makeDate("2026-12-23T12:00:00Z")
        XCTAssertNil(ContentTimestampFormatter.detailMetaText(from: "9487-01-09T00:00:00Z", now: now))
        XCTAssertNil(ContentTimestampFormatter.detailMetaText(from: "1800-01-01T00:00:00Z", now: now))
        XCTAssertNotNil(ContentTimestampFormatter.detailMetaText(from: "2026-11-17T00:00:00Z", now: now))
    }

    func testPublishedDateLabelShowsCalendarDateEvenWithinSevenDays() {
        let now = makeDate("2026-12-27T18:00:00Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let usLocale = Locale(identifier: "en_US_POSIX")
        let gbLocale = Locale(identifier: "en_GB")

        let recentDate = makeDate("2026-12-27T15:00:00Z")
        XCTAssertEqual(
            ContentTimestampFormatter.publishedDateLabel(
                from: recentDate,
                now: now,
                calendar: calendar,
                locale: usLocale
            ),
            "Pub. Dec 27, 2026"
        )
        XCTAssertEqual(
            ContentTimestampFormatter.publishedDateLabel(
                from: recentDate,
                now: now,
                calendar: calendar,
                locale: gbLocale
            ),
            "Pub. 27 Dec 2026"
        )
        XCTAssertEqual(
            ContentTimestampFormatter.publishedDateAccessibilityLabel(
                from: recentDate,
                now: now,
                calendar: calendar,
                locale: usLocale
            ),
            "Published Dec 27, 2026"
        )

        XCTAssertNil(
            ContentTimestampFormatter.publishedDateLabel(
                from: makeDate("9487-01-09T00:00:00Z"),
                now: now,
                calendar: calendar,
                locale: usLocale
            )
        )
        XCTAssertNil(
            ContentTimestampFormatter.publishedDateLabel(
                from: makeDate("1800-01-01T00:00:00Z"),
                now: now,
                calendar: calendar,
                locale: usLocale
            )
        )

        var japaneseCalendar = Calendar(identifier: .japanese)
        japaneseCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertNotNil(
            ContentTimestampFormatter.publishedDateLabel(
                from: recentDate,
                now: now,
                calendar: japaneseCalendar,
                locale: usLocale
            )
        )
    }

    private func makeDate(_ rawValue: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: rawValue)!
    }
}
