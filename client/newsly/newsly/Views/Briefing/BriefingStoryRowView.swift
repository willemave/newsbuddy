import SwiftUI

/// Immutable view model for one News story-group row: uniform full-width headline,
/// two-line Newsreader description, optional right thumbnail when present,
/// subtle metadata footer (favicon, publisher, age/time, cluster & comment counts),
/// and up to two related headlines from distinct publishers.
struct BriefingStoryRowModel {
    let leadSource: APIBriefingSource
    let relatedSources: [APIBriefingSource]
    let sourceCount: Int
    let newestPublishedAt: Date
    let allSourceKeys: [String]
    let leadMark: String
    let leadFaviconURL: URL?
    let leadFaviconHasDarkGlyph: Bool
    let leadThumbnailURL: URL?
    let publisher: String?
    let sourceCountLabel: String?
    let summaryText: String?
    let commentCount: Int?

    init?(segment: APIBriefingSegment, sourcesByKey: [String: APIBriefingSource]) {
        guard segment.kind == .story_group,
              let group = segment.storyGroup,
              let lead = sourcesByKey[group.leadSourceKey] else {
            return nil
        }

        let related = Array(
            group.relatedSourceKeys
                .prefix(2)
                .compactMap { sourcesByKey[$0] }
        )
        let resolvedSourceCount = max(group.sourceCount, 1)

        var combinedKeys = segment.sourceKeys
        combinedKeys.append(contentsOf: group.relatedSourceKeys)

        self.leadSource = lead
        self.relatedSources = related
        self.sourceCount = resolvedSourceCount
        self.newestPublishedAt = group.newestPublishedAt
        self.allSourceKeys = uniqueBriefingSourceKeys(combinedKeys)
        self.leadMark = Self.sourceMark(for: lead)
        self.leadFaviconURL = Self.faviconURL(for: lead)
        self.leadFaviconHasDarkGlyph = lead.faviconHasDarkGlyph
        self.leadThumbnailURL = ServerImageURL.resolve(lead.thumbnailUrl ?? lead.imageUrl)
        self.publisher = Self.attributionName(for: lead)
        self.sourceCountLabel = resolvedSourceCount > 1 ? "\(resolvedSourceCount) sources" : nil
        self.summaryText = Self.resolveSummary(for: lead)
        let rawComments = lead.discussion?.commentCount ?? 0
        self.commentCount = rawComments > 0 ? rawComments : nil
    }

    static func faviconURL(for source: APIBriefingSource) -> URL? {
        ServerImageURL.resolve(source.faviconUrl)
    }

    /// Compact 1–2 character monogram for the publisher (or aggregator fallback),
    /// shown when no server-cached favicon is available.
    static func sourceMark(for source: APIBriefingSource) -> String {
        if let publisher = source.publisher?.trimmingCharacters(in: .whitespacesAndNewlines),
           !publisher.isEmpty {
            let lower = publisher.lowercased()
            if let known = knownPublisherMark(for: lower) {
                return known
            }
            var normalized = displayPublisher(publisher)
            if normalized.lowercased().hasPrefix("the ") {
                normalized = String(normalized.dropFirst(4))
            }
            if let scalar = normalized.first(where: { $0.isLetter || $0.isNumber }) {
                return String(scalar).uppercased()
            }
        }
        if let aggregator = source.aggregator,
           let monogram = BriefingAggregatorBadge.monogram(for: aggregator) {
            return monogram
        }
        return "N"
    }

    private static func knownPublisherMark(for lowercasedName: String) -> String? {
        switch lowercasedName {
        case let s where s.contains("arxiv"): return "aX"
        case let s where s.contains("hacker news") || s == "hackernews": return "HN"
        case let s where s.contains("techmeme"): return "Tm"
        case let s where s.contains("verge"): return "V"
        case let s where s.contains("reuters"): return "R"
        case let s where s.contains("bloomberg"): return "B"
        case let s where s.contains("financial times") || s == "ft.com": return "FT"
        case let s where s.contains("new york times") || s.contains("nytimes"): return "NY"
        case let s where s.contains("wall street journal") || s == "wsj.com": return "W"
        case let s where s.contains("github"): return "GH"
        case let s where s.contains("ars technica") || s.contains("arstechnica"): return "Ar"
        case let s where s.contains("techcrunch"): return "TC"
        case let s where s.contains("wired"): return "W"
        case let s where s.contains("hugging face") || s.contains("huggingface"): return "HF"
        default: return nil
        }
    }

    /// Short age or clock time for the row metadata line: "now", "12m", "8h",
    /// "2d".."6d", then time of day ("11:00") so it never repeats the day divider.
    static func columnAge(
        from date: Date,
        now: Date = AppClock.now,
        calendar: Calendar = .current
    ) -> String {
        let interval = now.timeIntervalSince(date)
        guard interval >= 0 else {
            return ContentTimestampFormatter.shortTimeOfDay(from: date, calendar: calendar)
        }
        if interval < 60 { return "now" }
        if interval < 3_600 { return "\(Int(interval / 60))m" }
        if interval < 86_400 { return "\(Int(interval / 3_600))h" }
        let days = Int(interval / 86_400)
        if days < 7 { return "\(days)d" }
        return ContentTimestampFormatter.shortTimeOfDay(from: date, calendar: calendar)
    }

    /// Publisher name when available; otherwise the aggregator display name
    /// so the row always carries one clean outlet label.
    static func attributionName(for source: APIBriefingSource) -> String? {
        if let publisher = source.publisher?.trimmingCharacters(in: .whitespacesAndNewlines),
           !publisher.isEmpty {
            return displayPublisher(publisher)
        }
        return aggregatorDisplayName(for: source.aggregator)
    }

    /// Cleans raw domains ("arxiv.org" -> "arXiv") and machine dashes (" -- " -> " — ")
    /// into calm editorial publisher names across lists and detail headers.
    static func displayPublisher(_ raw: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " -- ", with: " — ")
        let normalizedHost = cleaned
            .lowercased()
            .replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let known = knownPublisherNames[normalizedHost] {
            return known
        }
        if cleaned.contains("."), !cleaned.contains(" ") {
            return normalizedHost
        }
        return cleaned
    }

    private static let knownPublisherNames: [String: String] = [
        "arxiv.org": "arXiv",
        "news.artnet.com": "Artnet News",
        "artnet.com": "Artnet",
        "github.com": "GitHub",
        "youtube.com": "YouTube",
        "youtu.be": "YouTube",
        "nytimes.com": "The New York Times",
        "wsj.com": "The Wall Street Journal",
        "ft.com": "Financial Times",
        "techcrunch.com": "TechCrunch",
        "theverge.com": "The Verge",
        "wired.com": "WIRED",
        "reuters.com": "Reuters",
        "bloomberg.com": "Bloomberg",
        "arstechnica.com": "Ars Technica",
        "theinformation.com": "The Information",
        "semianalysis.com": "SemiAnalysis",
        "nature.com": "Nature",
        "science.org": "Science",
        "openai.com": "OpenAI",
        "anthropic.com": "Anthropic",
        "deepmind.google": "Google DeepMind",
        "huggingface.co": "Hugging Face",
    ]

    static func aggregatorDisplayName(for raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        switch trimmed.lowercased() {
        case "hackernews": return "Hacker News"
        case "techmeme": return "Techmeme"
        case "memeorandum": return "Memeorandum"
        case "mediagazer": return "Mediagazer"
        case "finurls": return "FinURLs"
        case "twitter", "x": return "X"
        case "reddit": return "Reddit"
        default: return trimmed
        }
    }

    /// Concise deck text from the lead source's summary, falling back to key points
    /// while skipping text that merely repeats the headline.
    static func resolveSummary(for source: APIBriefingSource) -> String? {
        if let summary = source.summary.map(collapseWhitespace),
           !summary.isEmpty,
           !repeatsHeadline(summary, title: source.title) {
            return summary
        }
        let points = (source.keyPoints ?? [])
            .map(collapseWhitespace)
            .filter { !$0.isEmpty && !repeatsHeadline($0, title: source.title) }
        return points.isEmpty ? nil : points.prefix(2).joined(separator: " ")
    }

    /// True when `text` adds nothing to the headline. Long titles arrive cut off
    /// with an ellipsis, so the summary can be the same sentence in full: a
    /// truncated title repeats any text that starts with it.
    private static func repeatsHeadline(_ text: String, title: String) -> Bool {
        let title = collapseWhitespace(title)
        let isTruncated = title.hasSuffix("…") || title.hasSuffix("...")
        let headline = comparable(title)
        let candidate = comparable(text)
        guard !headline.isEmpty else { return false }
        return candidate == headline
            || headline.hasPrefix(candidate)
            || (isTruncated && candidate.hasPrefix(headline))
    }

    private static func comparable(_ value: String) -> String {
        collapseWhitespace(value)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private static func collapseWhitespace(_ value: String) -> String {
        value
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    var accessibilityLabel: String {
        var parts = [leadSource.title]
        if let publisher {
            parts.append(publisher)
        }
        parts.append(ContentTimestampFormatter.compactRelativeText(from: newestPublishedAt))
        if let sourceCountLabel {
            parts.append(sourceCountLabel)
        }
        if let commentCount {
            parts.append("\(commentCount) comments")
        }
        return parts.joined(separator: ", ")
    }
}

/// Subtle metadata favicon with instant monogram fallback and neutral dark-mode
/// backing for transparent dark-ink glyphs. Stays quiet beside source text.
private struct BriefingSourceMark: View {
    let text: String
    var faviconURL: URL? = nil
    var hasDarkGlyph: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .caption2) private var scaleFactor: CGFloat = 1

    private var clampedScale: CGFloat { min(max(scaleFactor, 1), 1.3) }
    private var dimension: CGFloat { (14 * clampedScale).rounded() }
    private var needsDarkRescueBacking: Bool { colorScheme == .dark && hasDarkGlyph }
    private var fontSize: CGFloat {
        let base: CGFloat = text.count > 1 ? 7.5 : 8.5
        return (base * clampedScale).rounded(.down)
    }

    var body: some View {
        Group {
            if let faviconURL {
                CachedAsyncImage(
                    url: faviconURL,
                    targetSize: CGSize(width: dimension, height: dimension)
                ) { image in
                    image
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(needsDarkRescueBacking ? 1 : 0)
                        .opacity(0.82)
                        .saturation(0.85)
                        .frame(width: dimension, height: dimension)
                        .background(
                            needsDarkRescueBacking
                                ? Color.faviconDarkRescueSurface
                                : Color.surfaceSecondary
                        )
                } placeholder: {
                    monogramView
                }
            } else {
                monogramView
            }
        }
        .frame(width: dimension, height: dimension)
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.badge, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.badge, style: .continuous)
                .strokeBorder(Color.outlineVariant.opacity(0.8), lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    private var monogramView: some View {
        Text(text)
            .font(.custom(AppFontFamily.sans, fixedSize: fontSize).weight(.semibold))
            .foregroundStyle(Color.onSurfaceTertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(width: dimension, height: dimension)
            .background(Color.surfaceTertiary)
    }
}

/// Uniform News story row for News lenses in Stories layout: full-width headline,
/// two-line Newsreader description, optional right thumbnail when available, and
/// a quiet metadata footer with subtle favicon, publisher, and time/age.
struct BriefingStoryRowView: View {
    let model: BriefingSegmentRenderModel
    let story: BriefingStoryRowModel
    let isSelected: Bool
    var savedSources: BriefingSavedSources?
    let onOpenSource: (String) -> Void
    var onSourceAction: ((String, BriefingSourceAction) -> Void)?
    let onOpenDiscussion: (APIBriefingSource) -> Void
    let onMarkRead: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.listRowDensity) private var rowDensity
    @State private var markReadFeedbackTrigger = 0

    private var metrics: ListRowMetrics { .forDensity(rowDensity) }
    private var isRead: Bool { model.allSourcesRead }
    private var leadKey: String { story.leadSource.sourceKey }
    private var isSaved: Bool { savedSources?.isSaved(leadKey) ?? false }
    private var isSaving: Bool { savedSources?.isPending(leadKey) ?? false }
    private var age: String { BriefingStoryRowModel.columnAge(from: story.newestPublishedAt) }

    var body: some View {
        SwipeActionRow(
            rowID: model.segment.id,
            leading: BriefingRowSwipeActions.leading(
                segmentID: model.segment.id,
                sourceKey: leadKey,
                onSourceAction: onSourceAction
            ),
            trailing: BriefingRowSwipeActions.trailing(
                segmentID: model.segment.id,
                isRead: isRead,
                isSaved: isSaved,
                isSaving: isSaving,
                onMarkRead: markRead,
                onSave: onSourceAction == nil ? nil : save
            )
        ) { isSwipeActive in
            rowBody(isSwipeActive: isSwipeActive)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: markReadFeedbackTrigger)
        .sensoryFeedback(.success, trigger: isSaved) { wasSaved, saved in !wasSaved && saved }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("briefing.segment.\(model.segment.id)")
    }

    private func rowBody(isSwipeActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            storyButton
            sourcingLine

            if !story.relatedSources.isEmpty {
                relatedSection
            }
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The sourcing line opens the story too; the comment count and related
        // headlines are buttons, so they keep their own taps.
        .contentShape(Rectangle())
        .onTapGesture { onOpenSource(leadKey) }
        .background {
            if isSelected && !isSwipeActive {
                RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                    .fill(Color.surfaceContainer)
                    .padding(
                        .horizontal,
                        max(Spacing.appHorizontalMargin - metrics.selectionHorizontalOutset, 0)
                    )
            }
        }
        .opacity(isRead && !isSelected ? ReadStateStyle.dimOpacity : 1)
        .animation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.readDim), value: isRead)
    }

    // MARK: Headline & Description

    private var storyButton: some View {
        Button {
            onOpenSource(leadKey)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(story.leadSource.title)
                        .font(metrics.titleFont)
                        .foregroundStyle(Color.onSurface)
                        .lineSpacing(metrics.titleLineSpacing)
                        .fixedSize(horizontal: false, vertical: true)

                    if let summaryText = story.summaryText {
                        Text(summaryText)
                            .font(.editorialCompactDeck)
                            .foregroundStyle(Color.onSurfaceSecondary)
                            .lineSpacing(3.5)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

                if let thumbnailURL = story.leadThumbnailURL {
                    rowThumbnail(thumbnailURL)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(!isRead && story.leadSource.read ? ReadStateStyle.dimOpacity : 1)
        .briefingSourceMenu(
            sourceKey: leadKey,
            onAction: onSourceAction,
            onMarkRead: isRead ? nil : markRead
        )
        .accessibilityLabel(story.accessibilityLabel)
        .accessibilityValue(isRead ? "Read" : "Unread")
        .accessibilityHint("Opens story detail")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityActions {
            if !isRead { Button("Mark as read", action: markRead) }
            if !isSaved { Button("Save to Knowledge", action: save) }
            Button(BriefingSourceAction.chat.title) { onSourceAction?(leadKey, .chat) }
            Button(BriefingSourceAction.createDeck.title) { onSourceAction?(leadKey, .createDeck) }
        }
    }

    private func rowThumbnail(_ url: URL) -> some View {
        CachedAsyncImage(
            url: url,
            targetSize: CGSize(width: 128, height: 128)
        ) { image in
            image
                .resizable()
                .scaledToFill()
                .overlay(Color.black.opacity(colorScheme == .dark ? 0.12 : 0))
        } placeholder: {
            Color.surfaceSecondary
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.badge, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.badge, style: .continuous)
                .strokeBorder(Color.outlineVariant.opacity(0.5), lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    // MARK: Sourcing Footer

    private var sourcingLine: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 6))
        return layout {
            HStack(alignment: .center, spacing: 6) {
                BriefingSourceMark(
                    text: story.leadMark,
                    faviconURL: story.leadFaviconURL,
                    hasDarkGlyph: story.leadFaviconHasDarkGlyph
                )
                if let publisher = story.publisher {
                    Text(publisher)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityHidden(true)
                }
                Text(story.publisher == nil ? age : "· \(age)")
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityHidden(true)
            }
            if let sourceCountLabel = story.sourceCountLabel {
                Text(separated(sourceCountLabel, isFirst: false))
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityHidden(true)
            }
            if let commentCount = story.commentCount {
                Button {
                    onOpenDiscussion(story.leadSource)
                } label: {
                    Text(
                        separated(
                            commentCount == 1 ? "1 comment" : "\(commentCount) comments",
                            isFirst: false
                        )
                    )
                    .lineLimit(1)
                    // Extends the tap area past the line without moving it.
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                    .padding(.vertical, -12)
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
                .accessibilityLabel("\(commentCount) comments")
                .accessibilityHint("Opens the discussion")
            }
        }
        .font(.appFootnote)
        .foregroundStyle(Color.onSurfaceTertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Items after the first carry the dot; stacked accessibility lines need none.
    private func separated(_ text: String, isFirst: Bool) -> String {
        isFirst || dynamicTypeSize.isAccessibilitySize ? text : "· \(text)"
    }

    // MARK: Related

    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(story.relatedSources, id: \.sourceKey) { related in
                relatedHeadlineRow(related)
            }
        }
        .padding(.top, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func relatedHeadlineRow(_ source: APIBriefingSource) -> some View {
        let publisher = BriefingStoryRowModel.attributionName(for: source)
        let isIndividuallyRead = !isRead && source.read
        let title = Text(source.title)
            .font(.appFootnote)
            .foregroundStyle(Color.onSurfaceSecondary)
        let attribution = Text(publisher.map { "  \($0)" } ?? "")
            .font(.editorialRelatedPublisher)
            .foregroundStyle(Color.onSurfaceTertiary)
        return Button {
            onOpenSource(source.sourceKey)
        } label: {
            Text("\(title)\(attribution)")
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isIndividuallyRead ? ReadStateStyle.dimOpacity : 1)
        .briefingSourceMenu(sourceKey: source.sourceKey, onAction: onSourceAction)
        .accessibilityLabel(
            publisher.map { "\(source.title), \($0)" } ?? source.title
        )
        .accessibilityValue(source.read ? "Read" : "Unread")
    }

    private func markRead() {
        guard !isRead else { return }
        markReadFeedbackTrigger += 1
        onMarkRead()
    }

    private func save() {
        guard !isSaving else { return }
        onSourceAction?(leadKey, .addToKnowledge)
    }
}
