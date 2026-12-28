import Foundation

/// Finds the calendar day for a run of dates, asking the calendar only when the day changes.
struct CalendarDayCursor {
    private let calendar: Calendar
    private var day: Range<Date>?

    init(calendar: Calendar) {
        self.calendar = calendar
    }

    mutating func startOfDay(for date: Date) -> Date {
        if let day, day.contains(date) { return day.lowerBound }
        let interval = calendar.dateInterval(of: .day, for: date)
        day = interval.map { $0.start..<$0.end }
        return interval?.start ?? calendar.startOfDay(for: date)
    }
}
