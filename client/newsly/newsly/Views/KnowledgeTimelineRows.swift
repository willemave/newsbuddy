import SwiftUI

struct KnowledgeEditorialRow<Accessory: View>: View {
    enum Kind: String {
        case saved = "Saved"
        case chat = "Chat"
        case deck = "Deck"
        case audio = "Audio"

        var color: Color {
            switch self {
            case .saved: .onSurface
            case .chat: .knowledgeChatAccent
            case .deck: .knowledgeDeckAccent
            case .audio: .brandPrimary
            }
        }
    }

    let kind: Kind
    let activityDate: Date
    let title: String
    let summary: String?
    let context: String?
    let busyIdentifier: String?
    var thumbnailURL: URL? = nil
    var thumbnailCacheIdentifier: String? = nil
    var shortcutCount = 0
    @ViewBuilder let accessory: () -> Accessory
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.listRowDensity) private var rowDensity

    private var isCompact: Bool { rowDensity == .compact }

    private var timeLabel: String {
        ContentTimestampFormatter.shortTimeOfDay(from: activityDate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 6 : 8) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(isCompact ? ListRowMetrics.compact.titleFont : .appHeadline)
                        .foregroundStyle(Color.onSurface)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : (isCompact ? 3 : 2))
                        .fixedSize(horizontal: false, vertical: true)
                    if let summary, !summary.isEmpty, summary != title {
                        Text(summary)
                            .font(.editorialCompactDeck)
                            .lineSpacing(isCompact ? 3 : 3.5)
                            .foregroundStyle(Color.onSurfaceSecondary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let thumbnailURL {
                    CachedAsyncImage(
                        url: thumbnailURL,
                        cacheIdentifier: thumbnailCacheIdentifier,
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
                    .clipShape(RoundedRectangle(cornerRadius: CornerRadius.nestedControl, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: CornerRadius.nestedControl, style: .continuous)
                            .strokeBorder(Color.outlineVariant.opacity(0.5), lineWidth: 0.5)
                    )
                    .accessibilityHidden(true)
                }
            }

            HStack(spacing: 5) {
                Text(kind.rawValue)
                    .fontWeight(.semibold)
                    .foregroundStyle(kind.color)
                    .fixedSize()
                if let busyIdentifier {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Processing")
                        .accessibilityIdentifier(busyIdentifier)
                }
                if let context, !context.isEmpty {
                    Text("· \(context)")
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text("· \(timeLabel)")
                    .foregroundStyle(Color.onSurfaceTertiary)
                    .fixedSize()
                if kind == .saved {
                    accessory()
                }
                Spacer(minLength: 0)
                if kind != .saved {
                    accessory()
                }
            }
            .font(isCompact ? .appCaption : .appFootnote)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .padding(.trailing, CGFloat(shortcutCount) * 44)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.vertical, isCompact ? 12 : 14)
        .contentShape(Rectangle())
    }
}

struct KnowledgeChatRow: View {
    let session: ChatSessionSummary
    let activityDate: Date
    let preview: String?

    var body: some View {
        let busy = session.isPreparingChat || session.isProcessing
        KnowledgeEditorialRow(
            kind: .chat,
            activityDate: activityDate,
            title: session.displayTitle,
            summary: preview,
            context: busy ? (session.isPreparingChat ? "Preparing" : "Answering") : nil,
            busyIdentifier: busy ? "knowledge.chat.\(session.id).preparing" : nil,
            thumbnailURL: ServerImageURL.resolve(session.articleThumbnailUrl ?? session.articleImageUrl)
        ) { EmptyView() }
        .readingWidth()
    }
}

struct KnowledgeDayDelimiter: View {
    let title: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .kicker(color: .sectionDelimiter)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            HairlineRule()
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.vertical, 10)
        .readingWidth()
    }
}

struct KnowledgeDeckTimelineRow: View {
    let deck: LearningDeck
    let activityDate: Date

    var body: some View {
        KnowledgeEditorialRow(
            kind: .deck,
            activityDate: activityDate,
            title: deck.displayTitle,
            summary: deck.timelineSubtitle,
            context: deck.statusLabel == "Ready" ? nil : deck.statusLabel,
            busyIdentifier: deck.hasActiveLatestRun ? "knowledge.deck.\(deck.id).preparing" : nil,
            thumbnailURL: ServerImageURL.resolve(deck.thumbnailURL),
            thumbnailCacheIdentifier: deck.thumbnailCacheIdentifier
        ) { EmptyView() }
        .readingWidth()
    }
}

struct KnowledgeNarrationRow: View {
    let episode: AudioEpisode
    let activityDate: Date
    let subtitle: String
    let isPlaying: Bool

    var body: some View {
        KnowledgeEditorialRow(
            kind: .audio,
            activityDate: activityDate,
            title: episode.title,
            summary: subtitle,
            context: episode.isFailed ? "Failed" : (episode.isGenerating ? "Preparing" : nil),
            busyIdentifier: episode.isGenerating ? "knowledge.narration.\(episode.id).preparing" : nil
        ) {
            if !episode.isGenerating {
                Image(systemName: episode.isFailed ? "arrow.clockwise" : (isPlaying ? "pause.fill" : "play.fill"))
                    .font(.appSymbol(size: 15, weight: .semibold))
                    .foregroundStyle(Color.brandPrimary)
                    .accessibilityLabel(episode.isFailed ? "Retry" : (isPlaying ? "Pause" : "Play"))
            }
        }
        .readingWidth()
    }
}

struct KnowledgeTimelineInlineError: View {
    let message: String
    let actionTitle: String
    let accessibilityIdentifier: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(Color.onSurfaceSecondary)
                .accessibilityHidden(true)
            Text(message)
                .font(.appBodyCompact)
                .foregroundStyle(Color.onSurfaceSecondary)
            Spacer(minLength: 8)
            Button(actionTitle, action: action)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("\(accessibilityIdentifier).action")
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.vertical, 10)
        .readingWidth()
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

struct KnowledgeTimelineRow<Accessory: View>: View {
    let icon: String
    var imageURL: URL? = nil
    var imageCacheIdentifier: String? = nil
    var isBusy = false
    var busyAccessibilityIdentifier: String?
    let title: String
    let subtitle: String?
    let kicker: String
    /// Long titles wrap instead of truncating (open-display Briefing rows).
    /// Knowledge rows stay single-line for density.
    var wrapsLongTitle = false
    @ViewBuilder var accessory: () -> Accessory

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                titleText

                if let subtitle, !subtitle.isEmpty, subtitle != title {
                    Text(subtitle)
                        .font(.editorialCompactDeck)
                        .lineSpacing(3)
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }

                Text(kicker)
                    .font(.appCaption)
                    .foregroundStyle(Color.onSurfaceTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if imageURL != nil || isBusy {
                KnowledgeTimelineArtwork(
                    icon: icon,
                    imageURL: imageURL,
                    imageCacheIdentifier: imageCacheIdentifier,
                    isBusy: isBusy,
                    busyAccessibilityIdentifier: busyAccessibilityIdentifier,
                    dimInDark: colorScheme == .dark
                )
            }

            accessory()
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var titleText: some View {
        if wrapsLongTitle {
            // A title that fits keeps the full size on one line. A longer one
            // steps down a size and wraps to up to three lines, shrinking a
            // little more only before it would truncate.
            ViewThatFits(in: .horizontal) {
                Text(title)
                    .font(.appHeadline)
                    .lineLimit(1)
                Text(title)
                    .font(ListRowMetrics.compact.titleFont)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                    .minimumScaleFactor(0.9)
                    .allowsTightening(true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Color.onSurface)
        } else {
            Text(title)
                .font(.appHeadline)
                .foregroundStyle(Color.onSurface)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

/// Hairline between rows of the same day group, aligned with the text margin.
struct KnowledgeTimelineRowDivider: View {
    var readingWidth: CGFloat? = LayoutMetrics.readingWidth

    var body: some View {
        HairlineRule(
            leadingInset: Spacing.appHorizontalMargin,
            trailingInset: Spacing.appHorizontalMargin
        )
        .readingWidth(readingWidth)
    }
}

struct KnowledgeTimelineArtwork: View {
    let icon: String
    var imageURL: URL? = nil
    var imageCacheIdentifier: String? = nil
    var isBusy = false
    var busyAccessibilityIdentifier: String?
    var dimInDark = false

    static let size: CGFloat = 64
    private var size: CGFloat { Self.size }

    var body: some View {
        ZStack {
            Color.surfaceSecondary
            if isBusy {
                ProgressView()
                    .controlSize(.regular)
                    .tint(Color.onSurfaceSecondary)
                    .accessibilityLabel("Processing")
                    .accessibilityIdentifier(ifPresent: busyAccessibilityIdentifier)
            } else if let imageURL {
                CachedAsyncImage(
                    url: imageURL,
                    cacheIdentifier: imageCacheIdentifier,
                    targetSize: CGSize(width: size * 2, height: size * 2)
                ) { image in
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .overlay(Color.black.opacity(dimInDark ? 0.12 : 0))
                } placeholder: {
                    fallbackArtwork
                }
                .transaction { $0.animation = nil }
            } else {
                fallbackArtwork
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.nestedControl, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: CornerRadius.nestedControl, style: .continuous)
                .stroke(Color.outlineVariant.opacity(0.45), lineWidth: 0.5)
        }
    }

    private var fallbackArtwork: some View {
        Image(systemName: icon)
            .font(.appSymbol(size: 16))
            .foregroundStyle(Color.onSurfaceSecondary)
            .accessibilityHidden(true)
    }
}
