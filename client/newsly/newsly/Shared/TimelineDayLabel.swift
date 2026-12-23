import Foundation

enum TimelineDayLabel {
    static func text(
        for date: Date,
        now: Date = AppClock.now,
        calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)

        if day == today {
            return "Today"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), day == yesterday {
            return "Yesterday"
        }
        return ContentTimestampFormatter.dayDividerDate(
            from: date,
            calendar: calendar,
            locale: locale
        )
    }
}
