import XCTest
@testable import newsly

final class CalendarDayCursorTests: XCTestCase {
    /// Hourly steps over a year cross midnight, both clock changes, and Cairo's
    /// clock change at midnight, where the day starts at 01:00.
    func testMatchesCalendarAcrossClockChangesInBothDirections() throws {
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        for identifier in ["UTC", "America/Los_Angeles", "Africa/Cairo", "Asia/Kolkata"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: identifier))
            let hours = (0..<(366 * 24)).map { start.addingTimeInterval(Double($0) * 3_600) }
            for dates in [hours, hours.reversed()] {
                var cursor = CalendarDayCursor(calendar: calendar)
                let mismatch = dates.first { cursor.startOfDay(for: $0) != calendar.startOfDay(for: $0) }
                XCTAssertNil(mismatch, identifier)
            }
        }
    }
}
