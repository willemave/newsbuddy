//
//  ContentTimestampText.swift
//  newsly
//

import Foundation
import SwiftUI

enum ContentTimestampFormatter {
    /// 1990-01-01T00:00:00Z — fixed epoch bound so calendar choice (e.g. Japanese,
    /// Hijri, ROC) never rejects valid modern publication dates.
    private static let minimumSaneDate = Date(timeIntervalSince1970: 631_152_000)
    private static let maximumFutureLeadSeconds: TimeInterval = 2 * 365 * 24 * 60 * 60

    private static let relativeShortFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    static func parse(_ rawValue: String?) -> Date? {
        ServerDate.parse(rawValue)
    }

    /// Rejects corrupted source timestamps (e.g. year 9487 or pre-web dates)
    /// so bad metadata never reaches the reading surface.
    static func isSaneDate(
        _ date: Date,
        now: Date = AppClock.now
    ) -> Bool {
        guard date >= minimumSaneDate else { return false }
        return date.timeIntervalSince(now) <= maximumFutureLeadSeconds
    }

    /// Locale-aware masthead date: weekday, day, full month.
    static func mastheadDate(
        from date: Date,
        calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        localizedDate(from: date, template: "EEEEdMMMM", calendar: calendar, locale: locale)
    }

    /// Locale-aware day divider: weekday, day, short month.
    static func dayDividerDate(
        from date: Date,
        calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        localizedDate(from: date, template: "EEEEdMMM", calendar: calendar, locale: locale)
    }

    /// Locale-aware compact date: day + short month (plus year when not in `now`'s year).
    static func compactDate(
        from date: Date,
        now: Date = AppClock.now,
        calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let template = calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? "dMMM"
            : "dMMMyyyy"
        return localizedDate(from: date, template: template, calendar: calendar, locale: locale)
    }

    /// Compact publication label for detail headers ("Pub. Dec 27, 2026").
    static func publishedDateLabel(
        from date: Date,
        now: Date = AppClock.now,
        calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String? {
        guard let formatted = publishedDate(
            from: date,
            now: now,
            calendar: calendar,
            locale: locale
        ) else {
            return nil
        }
        return "Pub. \(formatted)"
    }

    /// Spoken publication label for assistive technologies ("Published Dec 27, 2026").
    static func publishedDateAccessibilityLabel(
        from date: Date,
        now: Date = AppClock.now,
        calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String? {
        guard let formatted = publishedDate(
            from: date,
            now: now,
            calendar: calendar,
            locale: locale
        ) else {
            return nil
        }
        return "Published \(formatted)"
    }

    private static func publishedDate(
        from date: Date,
        now: Date,
        calendar: Calendar,
        locale: Locale
    ) -> String? {
        guard isSaneDate(date, now: now) else { return nil }
        return localizedDate(
            from: date,
            template: "dMMMyyyy",
            calendar: calendar,
            locale: locale
        )
    }

    /// Compact 24-hour clock time ("9:40", "19:05") for the 38 pt column under day dividers.
    static func shortTimeOfDay(
        from date: Date,
        calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "H:mm"
        return formatter.string(from: date)
    }

    private static func localizedDate(
        from date: Date,
        template: String,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }

    static func detailMetaText(from rawValue: String?, now: Date = AppClock.now) -> String? {
        guard let date = parse(rawValue) else { return nil }
        return detailMetaText(from: date, now: now)
    }

    static func detailMetaText(from date: Date, now: Date = AppClock.now) -> String? {
        guard isSaneDate(date, now: now) else { return nil }
        let interval = now.timeIntervalSince(date)
        if interval >= 0, interval < 7 * 24 * 60 * 60 {
            return relativeShortFormatter.localizedString(for: date, relativeTo: now)
        }
        return compactDate(from: date, now: now)
    }

    static func compactRelativeText(from rawValue: String?, now: Date = AppClock.now) -> String? {
        guard let date = parse(rawValue) else { return nil }
        return compactRelativeText(from: date, now: now)
    }

    static func compactRelativeText(from date: Date, now: Date = AppClock.now) -> String {
        let interval = now.timeIntervalSince(date)

        if interval >= 0, interval < 60 {
            return "now"
        }

        if interval >= 60, interval < 3600 {
            return "\(Int(interval / 60))m ago"
        }

        if interval >= 3600, interval < 86_400 {
            return "\(Int(interval / 3600))h ago"
        }

        if interval >= 86_400, interval < 604_800 {
            return "\(Int(interval / 86_400))d ago"
        }

        return compactDate(from: date, now: now)
    }

}

struct ContentTimestampText: View {
    let rawValue: String?
    var fallback: String? = nil

    private var resolvedText: String? {
        ContentTimestampFormatter.detailMetaText(from: rawValue) ?? fallback
    }

    var body: some View {
        if let resolvedText {
            Text(resolvedText)
        }
    }
}
