import SwiftUI

/// Lays out one band of the contents grid. The lens page supplies each tile so it
/// can attach that segment's read tracking and scroll anchor.
struct BriefingEditorialBandView<Tile: View>: View {
    let band: BriefingEditorialGridLayout.Band
    @ViewBuilder let tile: (Int, BriefingEditorialTile.Style) -> Tile

    /// Share of the row's width given to the wider item: 1.45 to 1.
    private static var widerShare: CGFloat { 1.45 / 2.45 }

    var body: some View {
        switch band {
        case .featuredWide(let index):
            tile(index, .wide)
        case .compactFeatureRow(let index):
            tile(index, .compactRow)
        case .splitPair(let leading, let trailing):
            BriefingPairLayout(leadingShare: 0.5) {
                tile(leading, .half)
                tile(trailing, .half)
            }
        case .asymmetricPair(let leading, let trailing, let wider):
            BriefingPairLayout(leadingShare: wider == .leading ? Self.widerShare : 1 - Self.widerShare) {
                tile(leading, wider == .leading ? .major : .minor)
                tile(trailing, wider == .trailing ? .major : .minor)
            }
        }
    }
}

/// Two top-aligned columns that split the row by share instead of by content.
private struct BriefingPairLayout: Layout {
    let leadingShare: CGFloat
    private let gutter = Spacing.md

    private func widths(in total: CGFloat) -> (leading: CGFloat, trailing: CGFloat) {
        let available = max(total - gutter, 0)
        let leading = (available * leadingShare).rounded()
        return (leading, available - leading)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? LayoutMetrics.readingWidth
        let widths = widths(in: total)
        let heights = zip(subviews, [widths.leading, widths.trailing]).map { subview, width in
            subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        return CGSize(width: total, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = widths(in: bounds.width)
        let columns = [(bounds.minX, widths.leading), (bounds.minX + widths.leading + gutter, widths.trailing)]
        for (subview, column) in zip(subviews, columns) {
            subview.place(
                at: CGPoint(x: column.0, y: bounds.minY),
                proposal: ProposedViewSize(width: column.1, height: nil)
            )
        }
    }
}

/// One article or podcast in the contents grid. Tapping opens it; a long press, or
/// VoiceOver's actions, offers Mark as Read, Save, Chat, and Deck. Read tiles dim
/// in place and never change size.
struct BriefingEditorialTile: View {
    enum Style {
        case wide
        case half
        /// The wider and narrower items of an uneven pair. Their images share a height.
        case major
        case minor
        case compactRow
    }

    let model: BriefingSegmentRenderModel
    let card: BriefingSourceCard
    let style: Style
    var savedSources: BriefingSavedSources?
    var contentTransitionNamespace: Namespace.ID? = nil
    let onOpenSource: (String) -> Void
    var onSourceAction: ((String, BriefingSourceAction) -> Void)?
    let onMarkRead: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var markReadFeedbackTrigger = 0

    private var isRead: Bool { model.allSourcesRead }
    private var isSaved: Bool { savedSources?.isSaved(card.sourceKey) ?? false }
    private var isSaving: Bool { savedSources?.isPending(card.sourceKey) ?? false }

    var body: some View {
        Button {
            onOpenSource(card.sourceKey)
        } label: {
            content
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .matchedContentZoomSource(id: card.contentId, namespace: contentTransitionNamespace)
        .opacity(isRead ? ReadStateStyle.dimOpacity : 1)
        .animation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.readDim), value: isRead)
        .briefingSourceMenu(
            sourceKey: card.sourceKey,
            onAction: onSourceAction,
            onMarkRead: isRead ? nil : markRead
        )
        .sensoryFeedback(.impact(weight: .light), trigger: markReadFeedbackTrigger)
        .sensoryFeedback(.success, trigger: isSaved) { wasSaved, saved in !wasSaved && saved }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.accessibilityLabel)
        .accessibilityValue(
            [isRead ? "Read" : "Unread", isSaved ? "Saved to Knowledge" : nil]
                .compactMap { $0 }
                .joined(separator: ", ")
        )
        .accessibilityHint("Opens the full source")
        .accessibilityCustomContent("Summary", visibleDeck ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            if !isRead { Button("Mark as read", action: markRead) }
            if !isSaved { Button("Save to Knowledge", action: save) }
            Button(BriefingSourceAction.chat.title) { onSourceAction?(card.sourceKey, .chat) }
            Button(BriefingSourceAction.createDeck.title) { onSourceAction?(card.sourceKey, .createDeck) }
        }
        .accessibilityIdentifier("briefing.segment.\(model.segment.id)")
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch style {
        case .compactRow:
            HStack(alignment: .top, spacing: Spacing.lg) {
                text
                if hasArtwork {
                    artwork(aspectRatio: 1)
                        .frame(width: 76, height: 76)
                }
            }
        case .wide, .half, .major, .minor:
            VStack(alignment: .leading, spacing: style == .wide ? 10 : 8) {
                artwork(aspectRatio: artworkAspectRatio)
                text
            }
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(card.title)
                .font(titleFont)
                .foregroundStyle(Color.onSurface)
                .lineLimit(titleLineLimit)
                .fixedSize(horizontal: false, vertical: true)

            metadata

            if let visibleDeck {
                Text(visibleDeck)
                    .font(.editorialCompactDeck)
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .lineSpacing(2)
                    .lineLimit(deckLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metadata: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let length = card.compactLength {
                Text(length)
                    .font(.editorialTimeColumn.monospacedDigit())
                    .foregroundStyle(isRead ? Color.onSurfaceTertiary : Color.brandPrimary)
                    .layoutPriority(1)
            }
            Text(card.compactLength == nil ? attribution : "· \(attribution)")
                .font(.appCaption)
                .foregroundStyle(Color.onSurfaceSecondary)
                .truncationMode(.tail)
            if isSaved {
                Image(systemName: "bookmark.fill")
                    .font(.appCaption2)
                    .foregroundStyle(Color.brandPrimary)
                    .layoutPriority(1)
            }
        }
        .lineLimit(1)
    }

    private var attribution: String { card.publisher ?? card.kind.label }

    private var visibleDeck: String? {
        guard deckLineLimit > 0 else { return nil }
        let text = model.segment.narrationText.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private var titleFont: Font {
        switch style {
        case .wide: .editorialGridWideTitle
        case .major, .compactRow: .editorialStoryTitle
        case .half, .minor: .editorialGridTileTitle
        }
    }

    private var titleLineLimit: Int {
        switch style {
        case .wide, .major, .compactRow: 4
        case .half, .minor: 3
        }
    }

    private var deckLineLimit: Int {
        switch style {
        case .wide: 2
        case .compactRow: 1
        // One line in a column holds only a few words.
        case .half, .major, .minor: 0
        }
    }

    // MARK: Artwork

    private var artworkURL: URL? { card.imageURL ?? card.thumbnailURL }
    private var hasArtwork: Bool { artworkURL != nil }

    private var artworkAspectRatio: CGFloat {
        switch style {
        case .wide: 16 / 9
        case .half: card.kind == .podcast ? 1 : 4 / 3
        case .major: 1.45
        case .minor, .compactRow: 1
        }
    }

    /// The cache sizes by the longest side at a fixed 2x and sources are 16:9, so
    /// these cover each crop's height at 3x without decoding the full original.
    private var artworkTargetSize: CGSize {
        switch style {
        case .wide: CGSize(width: 960, height: 540)
        case .half, .major, .minor: CGSize(width: 480, height: 270)
        case .compactRow: CGSize(width: 240, height: 135)
        }
    }

    private func artwork(aspectRatio: CGFloat) -> some View {
        Color.surfaceContainer
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                CachedAsyncImage(
                    url: artworkURL,
                    thumbnailUrl: card.thumbnailURL,
                    targetSize: artworkTargetSize
                ) { image in
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } placeholder: {
                    Color.surfaceContainer
                }
            }
            // Pale artwork glares on the dark ground.
            .overlay { Color.black.opacity(colorScheme == .dark ? 0.14 : 0) }
            .saturation(isRead ? ReadStateStyle.thumbnailSaturation : 1)
            .clipShape(RoundedRectangle(cornerRadius: CornerRadius.badge, style: .continuous))
    }

    // MARK: Actions

    private func markRead() {
        // Read is one-way; the server owns retirement on the next refresh.
        guard !isRead else { return }
        markReadFeedbackTrigger += 1
        onMarkRead()
    }

    private func save() {
        guard !isSaving else { return }
        onSourceAction?(card.sourceKey, .addToKnowledge)
    }
}
