//
//  ServerDate.swift
//  newsly
//

import Foundation

enum ServerDate {
    private static let iso8601WithFractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let internetDate = Date.ISO8601FormatStyle()

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let utcMicrosecondsFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS"
        return formatter
    }()

    private static let utcSecondsFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()

    static func parse(_ rawValue: String?) -> Date? {
        guard let rawValue = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawValue.isEmpty else {
            return nil
        }

        // The wire and snapshot codecs historically truncate fractions to milliseconds.
        // ISO8601FormatStyle parses finer precision and accepts timestamps with or without fractions.
        if let date = parseInternetDate(rawValue) {
            return date
        }

        if let date = iso8601WithFractionalFormatter.date(from: rawValue) {
            return date
        }

        if let date = iso8601Formatter.date(from: rawValue) {
            return date
        }

        if let date = utcMicrosecondsFormatter.date(from: rawValue) {
            return date
        }

        return utcSecondsFormatter.date(from: rawValue)
    }

    private static func parseInternetDate(_ value: String) -> Date? {
        guard value.hasSuffix("Z") || value.hasSuffix("+00:00") else { return nil }
        var timestamp = value
        if let dot = value.firstIndex(of: ".") {
            let fraction = value[value.index(after: dot)...].prefix { $0.isNumber }
            guard fraction.count <= 9 else { return nil }
            if fraction.count > 3 {
                timestamp.removeSubrange(fraction.dropFirst(3).startIndex..<fraction.endIndex)
            }
        }
        guard let date = try? internetDate.parse(timestamp) else { return nil }
        // Match the legacy formatter’s Unix millisecond conversion exactly for cursor equality.
        let milliseconds = (date.timeIntervalSince1970 * 1_000).rounded()
        return Date(timeIntervalSince1970: milliseconds / 1_000)
    }

    /// Canonical encoder: ISO8601 UTC with fractional seconds and a `Z` suffix.
    /// Matches the backend's `serialize_utc_datetime` (isoformat + `Z`).
    static func format(_ date: Date) -> String {
        iso8601WithFractionalFormatter.string(from: date)
    }
}
