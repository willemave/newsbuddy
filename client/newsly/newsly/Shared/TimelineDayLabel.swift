import Foundation

enum TimelineDayLabel {
    /// "Thursday 17 Dec", matching the masthead's day-first date.
    private static func dayFormatter(calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEEE d MMM"
        return formatter
    }

    static func text(
        for date: Date,
        now: Date = AppClock.now,
        calendar: Calendar = .current
    ) -> String {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)

        if day == today {
            return "Today"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), day == yesterday {
            return "Yesterday"
        }
        return dayFormatter(calendar: calendar).string(from: date)
    }
}
