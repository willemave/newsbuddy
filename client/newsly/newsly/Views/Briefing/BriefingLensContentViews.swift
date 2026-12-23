import SwiftUI

final class BriefingSegmentRenderModel: Identifiable {
    let segment: APIBriefingSegment
    let sourcesByKey: [String: APIBriefingSource]
    /// Present for one-source article and podcast segments, which render as tiles or rows.
    let card: BriefingSourceCard?
    /// Present for News story-group segments, which render as clustered story rows.
    let storyRow: BriefingStoryRowModel?
    let passageBlockIndices: [Int]
    let discussionChipsByBlockIndex: [Int: [String: BriefingDiscussionChip]]
    let passageContentByBlockIndex: [Int: BriefingAttributedTextBuilder.Result]
    let allSourcesRead: Bool

    var id: Int { segment.id }

    init(segment: APIBriefingSegment, sourcesByKey: [String: APIBriefingSource]) {
        var allSegmentKeys = segment.sourceKeys
        if let related = segment.storyGroup?.relatedSourceKeys {
            allSegmentKeys.append(contentsOf: related)
        }
        let segmentSourcesByKey = Dictionary(
            allSegmentKeys.compactMap { sourceKey in
                sourcesByKey[sourceKey].map { (sourceKey, $0) }
            },
            uniquingKeysWith: { current, _ in current }
        )
        self.segment = segment
        self.sourcesByKey = segmentSourcesByKey
        let storyRow = BriefingStoryRowModel(segment: segment, sourcesByKey: segmentSourcesByKey)
        self.storyRow = storyRow
        let card = storyRow == nil
            ? BriefingSourceCard(segment: segment, sourcesByKey: segmentSourcesByKey)
            : nil
        self.card = card
        self.passageBlockIndices = storyRow == nil && card == nil
            ? segment.blocks.indices.filter { segment.blocks[$0].type == .passage }
            : []
        let discussionChipsByBlockIndex = Self.discussionChipsByBlockIndex(
            for: segment.blocks,
            sourcesByKey: segmentSourcesByKey
        )
        self.discussionChipsByBlockIndex = discussionChipsByBlockIndex
        let aggregatorMonograms = segmentSourcesByKey.compactMapValues { source in
            source.aggregator.flatMap(BriefingAggregatorBadge.monogram(for:))
        }
        let textBuilder = BriefingAttributedTextBuilder()
        self.passageContentByBlockIndex = Dictionary(
            uniqueKeysWithValues: passageBlockIndices.map { index in
                (
                    index,
                    textBuilder.build(
                        paragraphs: segment.blocks[index].paragraphs ?? [],
                        discussionChips: discussionChipsByBlockIndex[index] ?? [:],
                        aggregatorMonograms: aggregatorMonograms
                    )
                )
            }
        )
        let readKeys = storyRow?.allSourceKeys ?? segment.sourceKeys
        self.allSourcesRead = !readKeys.isEmpty
            && readKeys.allSatisfy { segmentSourcesByKey[$0]?.read ?? true }
    }

    /// Assigns each discussion-bearing source an inline chip on the first
    /// passage block that links to it, so the affordance appears exactly once.
    private static func discussionChipsByBlockIndex(
        for blocks: [APIBriefingBlock],
        sourcesByKey: [String: APIBriefingSource]
    ) -> [Int: [String: BriefingDiscussionChip]] {
        var assignedSourceKeys = Set<String>()
        var chipsByBlockIndex: [Int: [String: BriefingDiscussionChip]] = [:]
        for (index, block) in blocks.enumerated() where block.type == .passage {
            for sourceKey in block.briefingSourceLinkKeys {
                guard !assignedSourceKeys.contains(sourceKey),
                      let source = sourcesByKey[sourceKey],
                      source.kind == "news",
                      let discussion = source.discussion
                else { continue }
                assignedSourceKeys.insert(sourceKey)
                chipsByBlockIndex[index, default: [:]][sourceKey] = BriefingDiscussionChip(
                    sourceKey: sourceKey,
                    commentCount: discussion.commentCount
                )
            }
        }
        return chipsByBlockIndex
    }
}

final class BriefingLensRenderModel {
    let hasMore: Bool
    let segments: [BriefingSegmentRenderModel]
    let timelineSeparatorSegmentIDs: Set<Int>
    /// Articles and Podcasts present each work as a tile or row; News uses story rows or prose.
    let usesCards: Bool
    /// True when this News lens renders clustered story rows rather than composed prose.
    let usesStoryGroups: Bool

    init(
        lens: APIBriefingLensResponse,
        reusing previous: BriefingLensRenderModel? = nil,
        affectedSourceKeys: Set<String>? = nil
    ) {
        let sourcesByKey = Dictionary(
            lens.sources.map { ($0.sourceKey, $0) },
            uniquingKeysWith: { current, _ in current }
        )
        self.hasMore = lens.hasMore
        self.usesCards = lens.lens.tier != .news
        let usesStoryGroups = lens.lens.tier == .news
            && lens.segments.contains { $0.kind == .story_group }
        self.usesStoryGroups = usesStoryGroups
        let previousSegmentsByID = Dictionary(
            uniqueKeysWithValues: (previous?.segments ?? []).map { ($0.id, $0) }
        )
        self.segments = lens.segments.map { segment in
            let segmentKeys = segment.sourceKeys + (segment.storyGroup?.relatedSourceKeys ?? [])
            if let affectedSourceKeys,
               affectedSourceKeys.isDisjoint(with: segmentKeys),
               let reusable = previousSegmentsByID[segment.id] {
                return reusable
            }
            return BriefingSegmentRenderModel(segment: segment, sourcesByKey: sourcesByKey)
        }
        let separatorIndices: Set<Int>
        if lens.lens.tier != .news {
            separatorIndices = []
        } else if usesStoryGroups {
            separatorIndices = BriefingTimelineSeparatorPolicy.dayHeaderIndices(
                for: lens.segments.map { $0.storyGroup?.newestPublishedAt ?? $0.createdAt }
            )
        } else {
            separatorIndices = BriefingTimelineSeparatorPolicy.separatorIndices(
                for: lens.segments.map(\.createdAt)
            )
        }
        self.timelineSeparatorSegmentIDs = Set(
            separatorIndices.map { lens.segments[$0].id }
        )
    }

    /// What the contents grid needs to know about each segment, in feed order.
    /// Read state is deliberately absent, so reading never rearranges the page.
    var gridItems: [BriefingEditorialGridLayout.Item] {
        segments.map { model in
            BriefingEditorialGridLayout.Item(
                sourceKey: model.card?.sourceKey ?? "segment:\(model.id)",
                kind: model.card?.kind ?? .article,
                hasArtwork: (model.card?.imageURL ?? model.card?.thumbnailURL) != nil,
                lengthMinutes: model.card?.lengthMinutes,
                summaryLength: model.segment.narrationText.count,
                keyPointCount: model.card.flatMap { model.sourcesByKey[$0.sourceKey]?.keyPoints?.count } ?? 0,
                editorialInterest: model.segment.interestScore
            )
        }
    }
}

/// Named by its segments, not positions, so tiles keep their state when the feed
/// gains items above them.
private struct BriefingGridRow: Identifiable {
    let id: [Int]
    let band: BriefingEditorialGridLayout.Band
}

struct BriefingLensPageView: View, Equatable {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let lensKey: String
    let lensTitle: String
    let renderModel: BriefingLensRenderModel?
    var firstRunProgress: APIBriefingFirstRunTierProgress? = nil
    let isReadTrackingEnabled: Bool
    let readBoundaryY: CGFloat?
    let documentGeneration: Int
    let scrollToTopRequest: Int
    let shouldScrollToTop: Bool
    let error: String?
    let continuationError: String?
    let isLoadingContinuation: Bool
    var chromeCollapse: BriefingChromeCollapseModel
    let collapsibleChromeHeight: CGFloat
    /// Height of the fully expanded chrome; the scroll content is inset by
    /// this so its first line starts at the chrome's bottom edge and rides it
    /// 1:1 while the chrome collapses.
    let topContentInset: CGFloat
    /// Status-bar and home-indicator insets. The pager extends under both so
    /// text runs to the screen edges instead of being clipped by the page
    /// frame; pages add them back as content insets themselves.
    var screenEdgeInsets = EdgeInsets()
    let onOpenSource: (String) -> Void
    var onSourceAction: ((String, BriefingSourceAction) -> Void)? = nil
    var savedSources: BriefingSavedSources? = nil
    let onOpenDiscussion: (APIBriefingSource) -> Void
    let onDig: (String, String) -> Void
    let onRefresh: () async -> Void
    let onLoad: () -> Void
    let onRetry: () -> Void
    let onFirstPassageVisible: () -> Void
    let onScrolledDown: () -> Void
    let onMarkSegmentSeen: (APIBriefingSegment) -> Void
    let onSetHeaderPinned: (Bool) -> Void
    /// The open display's arrangement of this page. Nil is the phone pager.
    var columnLayout: BriefingColumnLayout? = nil
    /// Keeps a segment in view when News reflows (a story opens or closes).
    var anchorRequest: BriefingScrollAnchorRequest? = nil
    var contentTransitionNamespace: Namespace.ID? = nil

    /// Reading column width for News and prose segments. Phone pager pages
    /// (`columnLayout == nil`) cap at the canonical 640 pt column so landscape
    /// phones never run full-bleed; open-display sidebars pass `nil` to fill 300 pt.
    private var readingWidth: CGFloat? {
        if let columnLayout {
            return columnLayout.readingWidth
        }
        return LayoutMetrics.readingWidth
    }
    private var presentsCardsAsRows: Bool { columnLayout?.presentsCardsAsRows ?? false }
    private var rowDensity: ListRowDensity {
        columnLayout?.rowDensity ?? .regular
    }
    private var selectedSourceKey: String? { columnLayout?.selectedSourceKey }

    @Environment(RootTabBarMinimizer.self) private var tabBarMinimizer: RootTabBarMinimizer?
    @State private var isPinned = false
    @State private var containerHeight: CGFloat = 0
    @State private var hasReportedFirstPassage = false
    @State private var readTracker = BriefingScrollReadTracker()
    @State private var rowSwipeCoordinator = RowSwipeCoordinator()

    private static let topAnchor = "briefing.lens.top"

    // Steps only gate the discrete signals (retiring a tap-opened category
    // strip); the chrome collapse itself follows the clamped offset below.
    private static let scrollStep: CGFloat = 64
    /// Hysteresis so the pinned flag doesn't flicker while the finger rests
    /// exactly on the collapse boundary.
    private static let unpinSlack: CGFloat = 12

    static func == (lhs: BriefingLensPageView, rhs: BriefingLensPageView) -> Bool {
        lhs.lensKey == rhs.lensKey
            && lhs.lensTitle == rhs.lensTitle
            && lhs.renderModel === rhs.renderModel
            && lhs.firstRunProgress == rhs.firstRunProgress
            && lhs.isReadTrackingEnabled == rhs.isReadTrackingEnabled
            && lhs.readBoundaryY == rhs.readBoundaryY
            && lhs.documentGeneration == rhs.documentGeneration
            && lhs.scrollToTopRequest == rhs.scrollToTopRequest
            && lhs.shouldScrollToTop == rhs.shouldScrollToTop
            && lhs.error == rhs.error
            && lhs.continuationError == rhs.continuationError
            && lhs.isLoadingContinuation == rhs.isLoadingContinuation
            && lhs.chromeCollapse === rhs.chromeCollapse
            && lhs.collapsibleChromeHeight == rhs.collapsibleChromeHeight
            && lhs.topContentInset == rhs.topContentInset
            && lhs.screenEdgeInsets == rhs.screenEdgeInsets
            && lhs.savedSources === rhs.savedSources
            && lhs.columnLayout == rhs.columnLayout
            && lhs.anchorRequest == rhs.anchorRequest
            && lhs.contentTransitionNamespace == rhs.contentTransitionNamespace
    }

    /// One scroll observer owns both chrome movement and read passage. The
    /// exact offset feeds a non-observable tracker, so steady scrolling does
    /// not invalidate the page unless a segment actually becomes read.
    private struct ScrollProbe: Equatable {
        var collapse: CGFloat = 0
        var step = 0
        var containerHeight: CGFloat = 0
        var readOffset: CGFloat = 0
        /// Distance from the top of content, clamped to the scrollable range.
        var scrolledDistance: CGFloat = 0
    }

    private var contentIdentity: BriefingLensContentIdentity {
        BriefingLensContentIdentity(
            lensKey: lensKey,
            generation: documentGeneration
        )
    }

    private var readTrackingConfiguration: BriefingReadTrackingConfiguration {
        BriefingReadTrackingConfiguration(
            documentGeneration: documentGeneration,
            segmentIDs: renderModel?.segments.map(\.id) ?? [],
            isEnabled: isReadTrackingEnabled,
            readBoundaryY: readBoundaryY
        )
    }

    private var pageInsets: BriefingPageInsets {
        briefingPageInsets(
            topContentInset: topContentInset,
            screenEdgeTop: screenEdgeInsets.top
        )
    }

    /// Guarantees every page can scroll far enough to fully collapse the
    /// chrome, so short pages never rest half-collapsed.
    private var minContentHeight: CGFloat? {
        guard containerHeight > 0 else { return nil }
        return max(containerHeight - topContentInset + collapsibleChromeHeight, 0)
    }

    var body: some View {
        Group {
            if let error, renderModel?.segments.isEmpty != false {
                ErrorView(message: error) { onRetry() }
                    .padding(.top, pageInsets.layoutTop)
                    .padding(.bottom, screenEdgeInsets.bottom)
                    .accessibilityIdentifier("briefing.lens_error.\(lensKey)")
            } else if let firstRunProgress, renderModel?.segments.isEmpty != false {
                ScrollView {
                    BriefingTierProgressView(progress: firstRunProgress, title: lensTitle)
                        .padding(.top, topContentInset + Spacing.xl)
                        .padding(.horizontal, Spacing.appHorizontalMargin)
                        .readingWidth(readingWidth)
                }
                .contentMargins(.bottom, 40 + screenEdgeInsets.bottom)
                // The bar supplies the status-bar part of the top inset.
                .topScrollInsetBar(height: screenEdgeInsets.top)
                .refreshable { await onRefresh() }
            } else if let renderModel, renderModel.segments.isEmpty, !renderModel.hasMore {
                BriefingLensEmptyView(
                    lensTitle: lensTitle,
                    topContentInset: topContentInset,
                    screenEdgeInsets: screenEdgeInsets,
                    scrollToTopRequest: scrollToTopRequest,
                    shouldScrollToTop: shouldScrollToTop,
                    onRefresh: onRefresh
                )
            } else if let renderModel {
                let firstSegmentID = renderModel.segments.first?.id
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: segmentSpacing(for: renderModel)) {
                            if presentsCardsAsRows && renderModel.usesCards {
                                // Lens order, like the cards: no date dividers (B5).
                                ForEach(renderModel.segments) { segmentModel in
                                    VStack(alignment: .leading, spacing: 0) {
                                        if segmentModel.segment.id != firstSegmentID {
                                            KnowledgeTimelineRowDivider(readingWidth: readingWidth)
                                        }
                                        segmentRow(segmentModel, in: renderModel, firstSegmentID: firstSegmentID)
                                    }
                                }
                            } else if renderModel.usesCards {
                                editorialGrid(renderModel, firstSegmentID: firstSegmentID)
                            } else if renderModel.usesStoryGroups {
                                ForEach(Array(renderModel.segments.enumerated()), id: \.element.id) { index, segmentModel in
                                    let previousSelected = index > 0 && isSelected(renderModel.segments[index - 1])
                                    let currentSelected = isSelected(segmentModel)
                                    let startsDayGroup = renderModel.timelineSeparatorSegmentIDs.contains(segmentModel.segment.id)
                                    let showsTimeLabel = Self.shouldShowStoryTime(
                                        at: index,
                                        in: renderModel.segments,
                                        startsDayGroup: startsDayGroup
                                    )
                                    VStack(alignment: .leading, spacing: 0) {
                                        if segmentModel.segment.id != firstSegmentID,
                                           !startsDayGroup,
                                           !previousSelected,
                                           !currentSelected {
                                            HairlineRule(
                                                leadingInset: Self.headlineInset,
                                                trailingInset: Spacing.appHorizontalMargin
                                            )
                                        }
                                        segmentRow(
                                            segmentModel,
                                            in: renderModel,
                                            firstSegmentID: firstSegmentID,
                                            showsStoryTimeLabel: showsTimeLabel
                                        )
                                    }
                                    .readingWidth(readingWidth)
                                }
                            } else {
                                ForEach(renderModel.segments) { segmentModel in
                                    segmentRow(segmentModel, in: renderModel, firstSegmentID: firstSegmentID)
                                        .padding(.horizontal, Spacing.appHorizontalMargin)
                                        // Leading within the (centred) reading column.
                                        .readingWidth(readingWidth)
                                }
                            }

                            if let firstRunProgress, firstRunProgress.processing > 0 || firstRunProgress.pendingSources > 0 || firstRunProgress.failed > 0 {
                                BriefingTierProgressView(progress: firstRunProgress, title: lensTitle)
                                    .padding(.horizontal, Spacing.appHorizontalMargin)
                                    .readingWidth(readingWidth)
                            }

                            Color.clear
                                .frame(
                                    height: briefingTrailingReadClearance(
                                        containerHeight: containerHeight,
                                        topContentInset: topContentInset,
                                        readBoundaryY: readBoundaryY
                                    )
                                )
                                .accessibilityHidden(true)

                            if renderModel.hasMore || continuationError != nil {
                                continuationStatus
                                    .padding(.horizontal, Spacing.appHorizontalMargin)
                                    .padding(.bottom, 8)
                            }
                        }
                        .padding(.top, 4 + segmentSpacing(for: renderModel))
                        .frame(minHeight: minContentHeight, alignment: .top)
                        .coordinateSpace(name: contentIdentity)
                        // On the whole content, not a marker inside it: scrolling to a
                        // marker stopped one row gap short of the top.
                        .id(Self.topAnchor)
                    }
                    .scrollsToTopOnRequest(
                        scrollToTopRequest,
                        anchor: Self.topAnchor,
                        using: proxy,
                        isEnabled: shouldScrollToTop
                    )
                    .onChange(of: anchorRequest) { _, request in
                        guard let request else { return }
                        proxy.scrollTo(request.segmentID, anchor: .top)
                    }
                    .id(contentIdentity)
                    .contentMargins(.top, pageInsets.contentMarginTop)
                    .contentMargins(.bottom, 40 + screenEdgeInsets.bottom)
                    // The bar spans the status bar. The content margin
                    // gives that height back, so the total top inset is
                    // exactly `pageInsets.layoutTop`.
                    .topScrollInsetBar(height: pageInsets.scrollEdgeBar)
                    .refreshable {
                        await onRefresh()
                    }
                    .onScrollGeometryChange(for: ScrollProbe.self) { geometry in
                        let offset = geometry.contentOffset.y + geometry.contentInsets.top
                        // Pixel-align the chrome to prevent text shimmer. Read
                        // passage uses the raw content offset so it stays in
                        // the same coordinate system as the stored row frames.
                        let scale = max(displayScale, 1)
                        let pixelAligned = (offset * scale).rounded() / scale
                        return ScrollProbe(
                            collapse: min(max(pixelAligned, 0), collapsibleChromeHeight),
                            step: Int((offset / Self.scrollStep).rounded(.down)),
                            containerHeight: geometry.containerSize.height,
                            // Measured from below the status bar, as when the
                            // page frame stopped there, so read passage and the
                            // read boundary stay in the same coordinates.
                            readOffset: geometry.contentOffset.y + pageInsets.readOffsetShift,
                            scrolledDistance: RootTabBarMinimizer.scrolledDistance(in: geometry)
                        )
                    } action: { oldProbe, probe in
                        updateReadViewport(probe)
                        if abs(probe.scrolledDistance - oldProbe.scrolledDistance) > 4 {
                            rowSwipeCoordinator.closeAll()
                        }
                        if isReadTrackingEnabled {
                            tabBarMinimizer?.record(offset: probe.scrolledDistance, source: lensKey)
                        }
                        // Before the guard below: once the masthead has fully
                        // collapsed, `collapse` stops changing, but the scroll
                        // still drives the pills.
                        chromeCollapse.trackPinnedChrome(
                            forLens: lensKey,
                            scrolled: probe.scrolledDistance,
                            mastheadHeight: collapsibleChromeHeight
                        )
                        guard oldProbe.collapse != probe.collapse
                                || oldProbe.step != probe.step
                                || oldProbe.containerHeight != probe.containerHeight else {
                            return
                        }
                        if probe.step > oldProbe.step, probe.step >= 1 {
                            onScrolledDown()
                        }
                        chromeCollapse.setCollapse(probe.collapse, forLens: lensKey)
                        if probe.containerHeight != containerHeight {
                            containerHeight = probe.containerHeight
                        }
                        let pinned = if probe.collapse >= collapsibleChromeHeight {
                            true
                        } else if probe.collapse <= collapsibleChromeHeight - Self.unpinSlack {
                            false
                        } else {
                            isPinned
                        }
                        if pinned != isPinned {
                            isPinned = pinned
                        }
                        // Unconditional so a recreated pager resyncs stale
                        // view-model pinned state on its initial callback.
                        onSetHeaderPinned(pinned)
                    }
                }
                .accessibilityIdentifier("briefing.lens_page.\(lensKey)")
            } else {
                BuddyLoadingView()
                    .padding(.top, pageInsets.layoutTop)
                    .padding(.bottom, screenEdgeInsets.bottom)
                    .onAppear {
                        onLoad()
                    }
            }
        }
        .environment(\.listRowDensity, rowDensity)
        .environment(\.rowSwipeCoordinator, rowSwipeCoordinator)
        .onChange(of: selectedSourceKey) { _, _ in
            rowSwipeCoordinator.closeAll()
        }
        .onChange(of: documentGeneration) { _, _ in
            resetPresentationForDocumentReplacement()
        }
        .onChange(of: readTrackingConfiguration, initial: true) { _, configuration in
            updateReadConfiguration(configuration)
        }
    }

    private func segmentSpacing(for renderModel: BriefingLensRenderModel) -> CGFloat {
        if renderModel.usesStoryGroups { return 0 }
        guard renderModel.usesCards else { return 24 }
        return presentsCardsAsRows ? 0 : 26
    }

    /// Where headlines start: past the page margin and the age column.
    private static let headlineInset =
        Spacing.appHorizontalMargin + LayoutMetrics.timeColumnWidth + LayoutMetrics.timeColumnGap

    /// The first story leads, except in the compact sidebar. It is chosen by
    /// position, not read state: a lead that moved on when read would shrink the
    /// row just scrolled past and pull the page up.
    private func leadStoryID(_ firstSegmentID: Int?) -> Int? {
        rowDensity == .regular ? firstSegmentID : nil
    }

    private func editorialGrid(
        _ renderModel: BriefingLensRenderModel,
        firstSegmentID: Int?
    ) -> some View {
        let segments = renderModel.segments
        let bands = BriefingEditorialGridLayout.bands(
            for: renderModel.gridItems,
            lensKey: lensKey,
            singleColumn: dynamicTypeSize.isAccessibilitySize
        )
        let rows = bands.map { band in
            BriefingGridRow(id: band.indices.map { segments[$0].id }, band: band)
        }
        return ForEach(rows) { row in
            BriefingEditorialBandView(band: row.band) { index, style in
                trackedSegment(segments[index], firstSegmentID: firstSegmentID) {
                    if let card = segments[index].card {
                        BriefingEditorialTile(
                            model: segments[index],
                            card: card,
                            style: style,
                            savedSources: savedSources,
                            contentTransitionNamespace: contentTransitionNamespace,
                            onOpenSource: onOpenSource,
                            onSourceAction: onSourceAction,
                            onMarkRead: { onMarkSegmentSeen(segments[index].segment) }
                        )
                    } else {
                        segmentView(segments[index], firstSegmentID: firstSegmentID)
                    }
                }
            }
            .padding(.horizontal, Spacing.appHorizontalMargin)
            .readingWidth(readingWidth)
        }
    }

    /// Scroll anchor, first-passage report, and the frame that read tracking measures.
    private func trackedSegment(
        _ segmentModel: BriefingSegmentRenderModel,
        firstSegmentID: Int?,
        @ViewBuilder content: () -> some View
    ) -> some View {
        content()
            .onAppear {
                guard segmentModel.id == firstSegmentID,
                      !hasReportedFirstPassage else { return }
                hasReportedFirstPassage = true
                onFirstPassageVisible()
            }
            .id(segmentModel.id)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(contentIdentity))
            } action: { _, frame in
                recordSegmentFrame(frame, segmentID: segmentModel.id)
            }
    }

    private static func shouldShowStoryTime(
        at index: Int,
        in segments: [BriefingSegmentRenderModel],
        startsDayGroup: Bool
    ) -> Bool {
        guard index > 0, !startsDayGroup,
              let currentDate = segments[index].storyRow?.newestPublishedAt,
              let previousDate = segments[index - 1].storyRow?.newestPublishedAt else {
            return true
        }
        return BriefingStoryRowModel.columnAge(from: currentDate)
            != BriefingStoryRowModel.columnAge(from: previousDate)
    }

    private func segmentRow(
        _ segmentModel: BriefingSegmentRenderModel,
        in renderModel: BriefingLensRenderModel,
        firstSegmentID: Int?,
        showsStoryTimeLabel: Bool = true
    ) -> some View {
        let segment = segmentModel.segment
        return VStack(alignment: .leading, spacing: renderModel.usesStoryGroups ? 0 : 16) {
            if renderModel.timelineSeparatorSegmentIDs.contains(segment.id) {
                let separatorDate = segment.storyGroup?.newestPublishedAt ?? segment.createdAt
                BriefingTimelineSeparator(
                    date: separatorDate,
                    showsTime: !renderModel.usesStoryGroups
                )
                .padding(.leading, renderModel.usesStoryGroups ? Self.headlineInset : 0)
                .padding(.trailing, renderModel.usesStoryGroups ? Spacing.appHorizontalMargin : 0)
                .padding(.top, renderModel.usesStoryGroups ? (segment.id == firstSegmentID ? 4 : 18) : 0)
                .padding(.bottom, renderModel.usesStoryGroups ? 2 : 0)
            }

            trackedSegment(segmentModel, firstSegmentID: firstSegmentID) {
                segmentView(
                    segmentModel,
                    firstSegmentID: firstSegmentID,
                    showsStoryTimeLabel: showsStoryTimeLabel
                )
            }
        }
    }

    private func isSelected(_ segmentModel: BriefingSegmentRenderModel) -> Bool {
        guard let selectedSourceKey else { return false }
        if segmentModel.segment.sourceKeys.contains(selectedSourceKey) {
            return true
        }
        return segmentModel.segment.storyGroup?.relatedSourceKeys.contains(selectedSourceKey) ?? false
    }

    @ViewBuilder
    private func segmentView(
        _ segmentModel: BriefingSegmentRenderModel,
        firstSegmentID: Int?,
        showsStoryTimeLabel: Bool = true
    ) -> some View {
        if let storyRow = segmentModel.storyRow {
            BriefingStoryRowView(
                model: segmentModel,
                story: storyRow,
                prominence: segmentModel.id == leadStoryID(firstSegmentID) ? .lead : .index,
                isSelected: isSelected(segmentModel),
                showsTimeLabel: showsStoryTimeLabel,
                savedSources: savedSources,
                onOpenSource: onOpenSource,
                onSourceAction: onSourceAction,
                onOpenDiscussion: onOpenDiscussion,
                onMarkRead: { onMarkSegmentSeen(segmentModel.segment) }
            )
        } else if let card = segmentModel.card {
            BriefingSourceListRow(
                model: segmentModel,
                card: card,
                isSelected: isSelected(segmentModel),
                savedSources: savedSources,
                contentTransitionNamespace: contentTransitionNamespace,
                onOpenSource: onOpenSource,
                onSourceAction: onSourceAction,
                onMarkRead: { onMarkSegmentSeen(segmentModel.segment) }
            )
        } else {
            BriefingSegmentView(
                model: segmentModel,
                onOpenSource: onOpenSource,
                onSourceAction: onSourceAction,
                onOpenDiscussion: onOpenDiscussion,
                onDig: onDig
            )
        }
    }

    @ViewBuilder
    private var continuationStatus: some View {
        if let continuationError {
            VStack(spacing: 8) {
                Text(continuationError)
                    .font(.appCaption)
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .multilineTextAlignment(.center)
                Button("Retry loading more") {
                    onRetry()
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("briefing.lens_continuation_error.\(lensKey)")
        } else if isLoadingContinuation {
            ProgressView()
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Loading more briefing stories")
                .accessibilityIdentifier("briefing.lens_continuation_loading.\(lensKey)")
        }
    }

    private func recordSegmentFrame(_ frame: CGRect, segmentID: Int) {
        markSegmentsSeen(
            readTracker.updateFrame(
                frame,
                for: segmentID,
                documentGeneration: documentGeneration
            )
        )
    }

    private func updateReadViewport(_ probe: ScrollProbe) {
        markSegmentsSeen(
            readTracker.updateViewport(
                scrollOffset: probe.readOffset,
                containerHeight: probe.containerHeight,
                documentGeneration: documentGeneration
            )
        )
    }

    private func updateReadConfiguration(
        _ configuration: BriefingReadTrackingConfiguration
    ) {
        markSegmentsSeen(readTracker.updateConfiguration(configuration))
    }

    private func resetPresentationForDocumentReplacement() {
        hasReportedFirstPassage = false
        rowSwipeCoordinator.closeAll()
        chromeCollapse.resetCollapse(forLens: lensKey)
        isPinned = false
        onSetHeaderPinned(false)
    }

    private func markSegmentsSeen(_ segmentIDs: [Int]) {
        guard !segmentIDs.isEmpty, let renderModel else { return }
        let segmentsByID = Dictionary(
            uniqueKeysWithValues: renderModel.segments.map { ($0.id, $0.segment) }
        )
        for segmentID in segmentIDs {
            if let segment = segmentsByID[segmentID] {
                onMarkSegmentSeen(segment)
            }
        }
    }
}

struct BriefingTimelineStamp: Equatable {
    let day: String
    let time: String

    static func make(
        for date: Date,
        now: Date = AppClock.now,
        calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> BriefingTimelineStamp {
        BriefingTimelineStamp(
            day: TimelineDayLabel.text(for: date, now: now, calendar: calendar, locale: locale),
            time: timeLabel(for: date, locale: locale, timeZone: timeZone)
        )
    }

    private static let defaultTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    private static func timeLabel(
        for date: Date,
        locale: Locale,
        timeZone: TimeZone
    ) -> String {
        if locale == .autoupdatingCurrent && timeZone == .autoupdatingCurrent {
            return defaultTimeFormatter.string(from: date)
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }
}

enum BriefingTimelineSeparatorPolicy {
    static let minimumInterval: TimeInterval = 4 * 60 * 60

    static func separatorIndices(for dates: [Date]) -> Set<Int> {
        guard let firstDate = dates.first else { return [] }

        var anchorDate = firstDate
        var result = Set<Int>()
        for (index, date) in dates.enumerated().dropFirst() {
            guard anchorDate.timeIntervalSince(date) >= minimumInterval else { continue }
            result.insert(index)
            anchorDate = date
        }
        return result
    }

    /// Story-list lenses always open with a day header (Today, Yesterday, or the date)
    /// and add a new delimiter whenever the calendar day changes.
    static func dayHeaderIndices(
        for dates: [Date],
        calendar: Calendar = .current
    ) -> Set<Int> {
        guard let firstDate = dates.first else { return [] }
        var previousDay = calendar.startOfDay(for: firstDate)
        var result: Set<Int> = [0]
        for (index, date) in dates.enumerated().dropFirst() {
            let day = calendar.startOfDay(for: date)
            if day != previousDay {
                result.insert(index)
                previousDay = day
            }
        }
        return result
    }
}

private struct BriefingTimelineSeparator: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    private let stamp: BriefingTimelineStamp
    private let showsTime: Bool

    init(date: Date, showsTime: Bool = true) {
        self.stamp = .make(for: date)
        self.showsTime = showsTime
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(stamp.day)
                .kicker(color: .sectionDelimiter)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .layoutPriority(1)

            HairlineRule()

            if showsTime {
                Text(stamp.time)
                    .font(.editorialTimeColumn)
                    .foregroundStyle(Color.sectionDelimiter)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showsTime ? "\(stamp.day), \(stamp.time)" : stamp.day)
    }
}

/// News segments: compact roundup prose with inline source and discussion links.
private struct BriefingSegmentView: View {
    let model: BriefingSegmentRenderModel
    let onOpenSource: (String) -> Void
    var onSourceAction: ((String, BriefingSourceAction) -> Void)? = nil
    let onOpenDiscussion: (APIBriefingSource) -> Void
    let onDig: (String, String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let readAnimation = AppMotion.respectingReduceMotion(reduceMotion, AppMotion.readDim)
        VStack(alignment: .leading, spacing: 16) {
            ForEach(model.passageBlockIndices, id: \.self) { index in
                if let content = model.passageContentByBlockIndex[index] {
                    let opacity = readOpacity(for: model.segment.blocks[index].briefingFallbackReadSourceKeys)
                    BriefingPassageView(
                        content: content,
                        onOpenSource: onOpenSource,
                        onOpenDiscussion: openDiscussion(forSourceKey:),
                        onSourceAction: onSourceAction,
                        onDig: onDig
                    )
                    .opacity(opacity)
                    .animation(readAnimation, value: opacity)
                }
            }
        }
        .padding(.vertical, 2)
        // Read segments recede without losing legibility.
        .opacity(model.allSourcesRead ? ReadStateStyle.dimOpacity : 1)
        .animation(readAnimation, value: model.allSourcesRead)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("briefing.segment.\(model.segment.id)")
    }

    private func openDiscussion(forSourceKey sourceKey: String) {
        guard let source = model.sourcesByKey[sourceKey] else { return }
        onOpenDiscussion(source)
    }

    private func readOpacity(for sourceKeys: [String]) -> Double {
        guard !model.allSourcesRead, !sourceKeys.isEmpty else { return 1 }
        return sourceKeys.allSatisfy { model.sourcesByKey[$0]?.read ?? true } ? ReadStateStyle.dimOpacity : 1
    }
}


struct BriefingTierProgressView: View {
    let progress: APIBriefingFirstRunTierProgress
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.appTitle3).foregroundStyle(Color.onSurface)
            if !progress.sourceNames.isEmpty {
                Text(progress.sourceNames.joined(separator: " · "))
                    .font(.appSubheadline)
                    .foregroundStyle(Color.onSurfaceSecondary)
            }
            if progress.sourceCount == 0 {
                Text("Add a source to start reading here.")
                NavigationLink("Manage sources") { SettingsView() }
            } else if progress.pendingSources > 0 && progress.discovered == 0 {
                Text("Checking your sources for recent \(title.lowercased()).")
            } else if progress.discovered == 0 && progress.pendingSources == 0 && progress.unavailableSources == 0 {
                Text("Your sources have no recent items yet.")
            } else {
                Text("\(progress.ready) ready. Preparing \(progress.processing) more.")
                if progress.pendingSources > 0 {
                    Text("Still checking \(progress.pendingSources) \(progress.pendingSources == 1 ? "source" : "sources").")
                }
            }
            if progress.failed > 0 || progress.unavailableSources > 0 {
                Text("Some items could not be prepared. Pull to refresh for updates.")
            }
            if progress.skipped > 0 {
                Text("\(progress.skipped) items were skipped.")
            }
        }
        .font(.appBody)
        .foregroundStyle(Color.onSurfaceSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("briefing.tier_progress.\(progress.tier)")
    }
}

/// Asks a lens page to bring a segment to the top, for example the passage a
/// reader opened when News reflows beside the story. The generation makes a
/// repeat request for the same segment fire again.
struct BriefingScrollAnchorRequest: Equatable {
    let segmentID: Int
    let generation: Int
}
