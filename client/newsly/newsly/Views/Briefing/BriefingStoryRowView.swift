import SwiftUI

/// Immutable view model for one News story-group row (Variant A):
/// lead serif headline, single tracked-caps kicker, optional comment count,
/// and up to two related headlines from distinct publishers on a connector line.
struct BriefingStoryRowModel {
    let leadSource: APIBriefingSource
    let relatedSources: [APIBriefingSource]
    let sourceCount: Int
    let newestPublishedAt: Date
    let allSourceKeys: [String]
    let kickerText: String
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
        self.kickerText = Self.formatKicker(
            leadSource: lead,
            newestPublishedAt: group.newestPublishedAt,
            sourceCount: resolvedSourceCount
        )
        let rawComments = lead.discussion?.commentCount ?? 0
        self.commentCount = rawComments > 0 ? rawComments : nil
    }

    static func formatKicker(
        leadSource: APIBriefingSource,
        newestPublishedAt: Date,
        sourceCount: Int,
        now: Date = AppClock.now
    ) -> String {
        var parts: [String] = []
        if let attribution = attributionName(for: leadSource) {
            parts.append(attribution.uppercased())
        }
        parts.append(
            ContentTimestampFormatter.compactRelativeText(from: newestPublishedAt, now: now)
                .uppercased()
        )
        if sourceCount > 1 {
            parts.append("\(sourceCount) SOURCES")
        }
        return parts.joined(separator: " · ")
    }

    /// Publisher name when available; otherwise the aggregator display name
    /// so the kicker always carries one clean outlet label and never duplicates badges.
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

/// Clustered News story row for News lenses in Stories layout.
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
    @State private var swipe = BriefingCardSwipe()
    @State private var swipeAnchorY: CGFloat = 0
    @State private var markReadFeedbackTrigger = 0

    private var isRead: Bool { model.allSourcesRead }
    private var leadKey: String { story.leadSource.sourceKey }
    private var isSaved: Bool { savedSources?.isSaved(leadKey) ?? false }
    private var isSaving: Bool { savedSources?.isPending(leadKey) ?? false }

    var body: some View {
        rowBody
            .opacity(swipe.cardOpacity)
            .offset(x: swipe.cardOffset)
            .background { swipeBackdrop }
            .gesture(
                BriefingCardSwipeGesture(
                    onChanged: { translation, start in
                        swipe.translation = translation
                        swipeAnchorY = start.y
                    },
                    onEnded: endSwipe
                )
            )
            .sensoryFeedback(.impact(weight: .light), trigger: markReadFeedbackTrigger)
            .sensoryFeedback(.success, trigger: isSaved) { wasSaved, saved in !wasSaved && saved }
            .sensoryFeedback(.selection, trigger: swipe.selection) { _, selection in selection != nil }
            .sensoryFeedback(.impact(weight: .medium), trigger: swipe.release) { previous, release in
                previous == nil && release != nil
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("briefing.segment.\(model.segment.id)")
    }

    private var rowBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            leadSection

            if !story.relatedSources.isEmpty {
                relatedSection
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, isSelected ? 10 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                    .fill(Color.surfaceContainer)
            }
        }
        .opacity(isRead && !isSelected ? 0.58 : 1)
        .animation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.readDim), value: isRead)
    }

    private var leadSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                onOpenSource(leadKey)
            } label: {
                Text(story.leadSource.title)
                    .font(.appSerif(size: 19, relativeTo: .title3, weight: .semibold))
                    .foregroundStyle(Color.onSurface)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(!isRead && story.leadSource.read ? 0.58 : 1)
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

            kickerRow
        }
    }

    private var kickerRow: some View {
        HStack(spacing: 6) {
            Button {
                onOpenSource(leadKey)
            } label: {
                Text(story.kickerText)
                    .kicker(color: .onSurfaceSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .buttonStyle(.plain)

            if let commentCount = story.commentCount {
                Text("·")
                    .kicker(color: .onSurfaceTertiary)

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

    private var relatedSection: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(Color.outlineVariant)
                .frame(width: 1.5)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(story.relatedSources, id: \.sourceKey) { related in
                    relatedHeadlineRow(related)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 2)
        .padding(.leading, 2)
    }

    private func relatedHeadlineRow(_ source: APIBriefingSource) -> some View {
        let publisher = BriefingStoryRowModel.attributionName(for: source)
        let isIndividuallyRead = !isRead && source.read
        return Button {
            onOpenSource(source.sourceKey)
        } label: {
            relatedLineView(title: source.title, publisher: publisher)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isIndividuallyRead ? 0.52 : 1)
        .briefingSourceMenu(sourceKey: source.sourceKey, onAction: onSourceAction)
        .accessibilityLabel(
            publisher.map { "\(source.title), \($0)" } ?? source.title
        )
        .accessibilityValue(source.read ? "Read" : "Unread")
    }

    private func relatedLineView(title: String, publisher: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title)
                .font(.appSans(size: 14, relativeTo: .subheadline, weight: .regular))
                .foregroundStyle(Color.onSurfaceSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            if let publisher {
                Text("· \(publisher)")
                    .font(.appSans(size: 13, relativeTo: .footnote, weight: .medium))
                    .foregroundStyle(Color.onSurfaceTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var swipeBackdrop: some View {
        if swipe.phase != .idle {
            BriefingCardSwipeBackdrop(
                phase: swipe.phase,
                progress: swipe.progress,
                isRead: isRead,
                anchorY: swipeAnchorY
            )
        }
    }

    private func endSwipe(_ translation: CGSize, cancelled: Bool) {
        let release = cancelled ? nil : BriefingCardSwipe(translation: translation).release
        withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.emphasized)) {
            swipe = BriefingCardSwipe()
        }
        switch release {
        case .markRead:
            markRead()
        case .chat:
            onSourceAction?(leadKey, .chat)
        case .deck:
            onSourceAction?(leadKey, .createDeck)
        case nil:
            break
        }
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
