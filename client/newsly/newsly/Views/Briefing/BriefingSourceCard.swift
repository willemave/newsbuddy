import Foundation

/// An article or podcast segment covers one full work, so the Articles and
/// Podcasts lenses present it as a tile in the contents grid, or as a row in the
/// open-display sidebar. News roundups are not cards.
struct BriefingSourceCard: Equatable {
    enum Kind: Equatable {
        case article
        case podcast

        var label: String {
            switch self {
            case .article: "Article"
            case .podcast: "Podcast"
            }
        }
    }

    let contentId: Int
    let sourceKey: String
    let kind: Kind
    let title: String
    let publisher: String?
    /// "12 min read" or "1 hr 6 min"; nil when the length is unknown.
    let length: String?
    /// Whole minutes behind `length`; nil when the length is unknown.
    let lengthMinutes: Int?
    let imageURL: URL?
    let thumbnailURL: URL?
    let briefedAt: Date
    let publishedAt: Date?

    init?(segment: APIBriefingSegment, sourcesByKey: [String: APIBriefingSource]) {
        guard segment.sourceKeys.count == 1,
              let source = sourcesByKey[segment.sourceKeys[0]],
              source.kind == "content"
        else { return nil }
        let title = source.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        switch source.contentType {
        case .article:
            kind = .article
            lengthMinutes = source.readingMinutes.flatMap { $0 > 0 ? $0 : nil }
            length = lengthMinutes.map { "\($0) min read" }
        case .podcast:
            kind = .podcast
            lengthMinutes = source.durationSeconds.flatMap(Self.wholeMinutes)
            length = source.durationSeconds.flatMap(Self.durationLabel)
        default:
            return nil
        }
        self.contentId = source.id
        self.sourceKey = source.sourceKey
        self.title = title
        self.publisher = source.publisher.flatMap(Self.publisherName)
        self.imageURL = ServerImageURL.resolve(source.imageUrl)
        self.thumbnailURL = ServerImageURL.resolve(source.thumbnailUrl)
        self.briefedAt = segment.createdAt
        self.publishedAt = source.publishedAt
    }

    var publicationDate: String? {
        publishedAt.map { Self.shortDate($0) }
    }

    /// "14m" or "1h 6m" for grid tiles.
    var compactLength: String? {
        guard let lengthMinutes else { return nil }
        guard lengthMinutes >= 60 else { return "\(lengthMinutes)m" }
        let remainder = lengthMinutes % 60
        return remainder == 0 ? "\(lengthMinutes / 60)h" : "\(lengthMinutes / 60)h \(remainder)m"
    }

    var briefedLabel: String {
        "Briefed \(briefedAt.formatted(.dateTime.month(.abbreviated).day().year().hour().minute()))"
    }

    /// Everything the card shows visually, plus the Briefed time, in one label.
    var accessibilityLabel: String {
        [
            title,
            publisher,
            [kind.label, length].compactMap { $0 }.joined(separator: ", "),
            publicationDate.map { "Published \($0)" },
            briefedLabel,
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }

    /// Feed titles often append a tagline ("Show — Interviews", "Blog | Network");
    /// tiles and rows keep only the name.
    static func publisherName(_ raw: String) -> String? {
        let name = [" | ", " — ", " – "].reduce(raw) { name, separator in
            name.components(separatedBy: separator).first ?? name
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// "Oct 16" within the current year, "Oct 16, 2023" otherwise.
    static func shortDate(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        guard calendar.isDate(date, equalTo: now, toGranularity: .year) else {
            return date.formatted(.dateTime.month(.abbreviated).day().year())
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func wholeMinutes(seconds: Int) -> Int? {
        guard seconds > 0 else { return nil }
        return max(Int((Double(seconds) / 60).rounded()), 1)
    }

    static func durationLabel(seconds: Int) -> String? {
        guard let minutes = wholeMinutes(seconds: seconds) else { return nil }
        guard minutes >= 60 else { return "\(minutes) min" }
        let remainder = minutes % 60
        return remainder == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(remainder) min"
    }
}
