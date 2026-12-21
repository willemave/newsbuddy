import SwiftUI

/// Immutable view model for one News story-group row (Option A — Deck):
/// top eyebrow (publisher mark, outlet + age left; source & comment counts right),
/// lead serif headline, optional two-line summary deck, and up to two compact
/// related coverage lines from distinct publishers.
struct BriefingStoryRowModel {
    let leadSource: APIBriefingSource
    let relatedSources: [APIBriefingSource]
    let sourceCount: Int
    let newestPublishedAt: Date
    let allSourceKeys: [String]
    let leadMark: String
    let leadFaviconURL: URL?
    let leadFaviconHasDarkGlyph: Bool
    let eyebrowText: String
    let compactEyebrowText: String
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
        self.eyebrowText = Self.formatEyebrow(
            leadSource: lead,
            newestPublishedAt: group.newestPublishedAt
        )
        self.compactEyebrowText = Self.formatEyebrow(
            leadSource: lead,
            newestPublishedAt: group.newestPublishedAt,
            compactAge: true
        )
        self.sourceCountLabel = resolvedSourceCount > 1 ? "\(resolvedSourceCount) SOURCES" : nil
        self.summaryText = Self.resolveSummary(for: lead)
        let rawComments = lead.discussion?.commentCount ?? 0
        self.commentCount = rawComments > 0 ? rawComments : nil
    }

    static func formatEyebrow(
        leadSource: APIBriefingSource,
        newestPublishedAt: Date,
        now: Date = AppClock.now,
        compactAge: Bool = false
    ) -> String {
        var parts: [String] = []
        if let attribution = attributionName(for: leadSource) {
            parts.append(attribution.uppercased())
        }
        var age = ContentTimestampFormatter.compactRelativeText(from: newestPublishedAt, now: now)
            .uppercased()
        if compactAge, age.hasSuffix(" AGO") {
            age = String(age.dropLast(4))
        }
        parts.append(age)
        return parts.joined(separator: " · ")
    }

    /// Publisher name when available; otherwise the aggregator display name
    /// so the eyebrow always carries one clean outlet label.
    static func attributionName(for source: APIBriefingSource) -> String? {
        if let publisher = source.publisher?.trimmingCharacters(in: .whitespacesAndNewlines),
           !publisher.isEmpty {
            return publisher
        }
        return aggregatorDisplayName(for: source.aggregator)
    }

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

    /// Server-cached per-host favicon URL resolved against the active API origin.
    static func faviconURL(for source: APIBriefingSource) -> URL? {
        ServerImageURL.resolve(source.faviconUrl)
    }

    /// Compact 1–2 character monogram for the publisher (or aggregator fallback),
    /// shown immediately while no server-cached favicon is ready.
    static func sourceMark(for source: APIBriefingSource) -> String {
        if let publisher = source.publisher?.trimmingCharacters(in: .whitespacesAndNewlines),
           !publisher.isEmpty {
            let lower = publisher.lowercased()
            if let known = knownPublisherMark(for: lower) {
                return known
            }
            var normalized = publisher
            if lower.hasPrefix("the ") {
                normalized = String(normalized.dropFirst(4))
            } else if lower.hasPrefix("www.") {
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
        case "hacker news", "hackernews": return "HN"
        case "techmeme": return "Tm"
        case "memeorandum": return "Mm"
        case "mediagazer": return "Mg"
        case "reddit": return "r/"
        case "x", "twitter": return "X"
        default: return nil
        }
    }

    /// Concise deck text from the lead source's summary, falling back to key points
    /// while skipping text that merely repeats the headline.
    static func resolveSummary(for source: APIBriefingSource) -> String? {
        let normalizedTitle = collapseWhitespace(source.title).lowercased()
        if let rawSummary = source.summary {
            let cleaned = collapseWhitespace(rawSummary)
            if !cleaned.isEmpty, cleaned.lowercased() != normalizedTitle {
                return cleaned
            }
        }
        if let points = source.keyPoints {
            let cleanedPoints = points
                .map(collapseWhitespace)
                .filter { !$0.isEmpty }
            if !cleanedPoints.isEmpty {
                let joined = cleanedPoints.prefix(2).joined(separator: " ")
                if joined.lowercased() != normalizedTitle {
                    return joined
                }
            }
        }
        return nil
    }

    private static func collapseWhitespace(_ value: String) -> String {
        value
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    var accessibilityLabel: String {
        var parts = [leadSource.title]
        if let attribution = Self.attributionName(for: leadSource) {
            parts.append(attribution)
        }
        if sourceCount > 1 {
            parts.append("\(sourceCount) sources")
        }
        if let commentCount {
            parts.append("\(commentCount) comments")
        }
        return parts.joined(separator: ", ")
    }
}

/// Outlet mark used on the eyebrow and related coverage lines: renders the server-cached
/// site favicon (or fallback emblem) at muted opacity with instant monogram fallback and
/// warm dark-mode backing for transparent dark-ink glyphs.
private struct BriefingSourceMark: View {
    let text: String
    var faviconURL: URL? = nil
    var hasDarkGlyph: Bool = false
    var compact: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .caption2) private var scaleFactor: CGFloat = 1

    private var clampedScale: CGFloat { min(max(scaleFactor, 1), 1.35) }
    private var dimension: CGFloat { ((compact ? 15 : 17) * clampedScale).rounded() }
    private var cornerRadius: CGFloat { CornerRadius.badge }
    private var iconOpacity: Double { compact ? 0.70 : 0.78 }
    private var iconSaturation: Double { compact ? 0.85 : 0.88 }
    private var needsDarkRescueBacking: Bool { colorScheme == .dark && hasDarkGlyph }
    private var fontSize: CGFloat {
        let base: CGFloat = text.count > 1
            ? (compact ? 7.5 : 8.5)
            : (compact ? 9 : 10)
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
                        .opacity(iconOpacity)
                        .saturation(iconSaturation)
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
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.outlineVariant, lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    private var monogramView: some View {
        Text(text)
            .font(.custom(AppFontFamily.sans, fixedSize: fontSize).weight(.bold))
            .foregroundStyle(Color.onSurfaceSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(width: dimension, height: dimension)
            .background(Color.surfaceContainer)
    }
}

/// Clustered News story row for News lenses in Stories layout (Option A — Deck).
/// Shares swipe, context menu, read dimming, and open-display selection with Briefing cards.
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.listRowDensity) private var rowDensity
    @State private var markReadFeedbackTrigger = 0

    private var metrics: ListRowMetrics { .forDensity(rowDensity) }
    private var isRead: Bool { model.allSourcesRead }
    private var leadKey: String { story.leadSource.sourceKey }
    private var isSaved: Bool { savedSources?.isSaved(leadKey) ?? false }
    private var isSaving: Bool { savedSources?.isPending(leadKey) ?? false }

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
        VStack(alignment: .leading, spacing: metrics.rowSpacing) {
            eyebrowRow
            leadSection

            if !story.relatedSources.isEmpty {
                relatedSection
            }
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.vertical, metrics.verticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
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

    @ViewBuilder
    private var eyebrowRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                eyebrowAttributionButton
                if story.sourceCountLabel != nil || story.commentCount != nil {
                    eyebrowCountsRow
                }
            }
        } else {
            HStack(alignment: .center, spacing: 8) {
                eyebrowAttributionButton
                Spacer(minLength: 6)
                if story.sourceCountLabel != nil || story.commentCount != nil {
                    eyebrowCountsRow
                        .layoutPriority(1)
                }
            }
        }
    }

    private var eyebrowAttributionButton: some View {
        Button {
            onOpenSource(leadKey)
        } label: {
            HStack(alignment: .center, spacing: metrics.eyebrowSpacing) {
                BriefingSourceMark(
                    text: story.leadMark,
                    faviconURL: story.leadFaviconURL,
                    hasDarkGlyph: story.leadFaviconHasDarkGlyph,
                    compact: metrics.usesCompactSourceMark
                )
                Text(metrics.usesCompactEyebrow ? story.compactEyebrowText : story.eyebrowText)
                    .kicker(color: metrics.eyebrowColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var eyebrowCountsRow: some View {
        HStack(alignment: .center, spacing: 8) {
            if let sourceCountLabel = story.sourceCountLabel {
                Button {
                    onOpenSource(leadKey)
                } label: {
                    Text(sourceCountLabel)
                        .monospacedDigit()
                        .kicker(color: .onSurfaceSecondary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }

            if let commentCount = story.commentCount {
                Button {
                    onOpenDiscussion(story.leadSource)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "bubble.left")
                            .font(.appSymbol(size: 10, weight: .semibold))
                        Text("\(commentCount)")
                            .monospacedDigit()
                            .kicker(color: .onSurfaceSecondary)
                    }
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(commentCount) comments")
            }
        }
    }

    private var leadSection: some View {
        Button {
            onOpenSource(leadKey)
        } label: {
            VStack(alignment: .leading, spacing: metrics.leadSpacing) {
                Text(story.leadSource.title)
                    .font(metrics.titleFont)
                    .foregroundStyle(Color.onSurface)
                    .lineSpacing(metrics.titleLineSpacing)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let summaryText = story.summaryText {
                    Text(summaryText)
                        .font(metrics.summaryFont)
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .lineSpacing(metrics.summaryLineSpacing)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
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

    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: 5) {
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
        return Button {
            onOpenSource(source.sourceKey)
        } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .center, spacing: 6) {
                            BriefingSourceMark(
                                text: BriefingStoryRowModel.sourceMark(for: source),
                                faviconURL: BriefingStoryRowModel.faviconURL(for: source),
                                hasDarkGlyph: source.faviconHasDarkGlyph,
                                compact: true
                            )
                            if let publisher {
                                Text(publisher)
                                    .font(.appCaption.weight(.medium))
                                    .foregroundStyle(Color.onSurfaceTertiary)
                                    .lineLimit(1)
                            }
                        }
                        Text(source.title)
                            .font(.appFootnote)
                            .foregroundStyle(Color.onSurfaceSecondary)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(alignment: .center, spacing: metrics.relatedRowSpacing) {
                        BriefingSourceMark(
                            text: BriefingStoryRowModel.sourceMark(for: source),
                            faviconURL: BriefingStoryRowModel.faviconURL(for: source),
                            hasDarkGlyph: source.faviconHasDarkGlyph,
                            compact: true
                        )
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(source.title)
                                .font(metrics.relatedTitleFont)
                                .foregroundStyle(Color.onSurfaceSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if let publisher {
                                Text("· \(publisher)")
                                    .font(metrics.relatedPublisherFont)
                                    .foregroundStyle(Color.onSurfaceTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .layoutPriority(1)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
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
