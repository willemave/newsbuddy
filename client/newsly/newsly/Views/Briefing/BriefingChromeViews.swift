import SwiftUI
import os.log

private let briefingMarkAllReadLogger = Logger(subsystem: "com.newsly", category: "BriefingView")

struct BriefingMarkAllReadPrompt: Identifiable, Equatable {
    let lensKey: String
    let title: String
    let unreadCount: Int

    var id: String { lensKey }

    init(lens: APIBriefingLensSummary) {
        self.lensKey = lens.key
        self.title = lens.title
        self.unreadCount = lens.unreadSourceCount
    }

    @MainActor
    init?(lensKey: String, in viewModel: BriefingViewModel) {
        guard let lens = viewModel.fixedLenses.first(where: { $0.key == lensKey }),
              lens.unreadSourceCount > 0 else {
            return nil
        }
        self.init(lens: lens)
    }
}

private enum BriefingMarkAllReadAlert: Identifiable {
    case confirm(BriefingMarkAllReadPrompt)
    case failed(BriefingMarkAllReadPrompt)

    var id: String {
        switch self {
        case .confirm(let prompt): "mark-all-read:\(prompt.lensKey)"
        case .failed(let prompt): "mark-all-read-failed:\(prompt.lensKey)"
        }
    }

    var title: String {
        switch self {
        case .confirm(let prompt): "Mark all in “\(prompt.title)” as read?"
        case .failed(let prompt): "Couldn’t mark “\(prompt.title)” as read"
        }
    }
}

extension View {
    func briefingMarkAllReadAlert(
        prompt: Binding<BriefingMarkAllReadPrompt?>,
        viewModel: BriefingViewModel
    ) -> some View {
        modifier(BriefingMarkAllReadModifier(prompt: prompt, viewModel: viewModel))
    }
}

private struct BriefingMarkAllReadModifier: ViewModifier {
    @Binding var prompt: BriefingMarkAllReadPrompt?
    let viewModel: BriefingViewModel

    @State private var activeAlert: BriefingMarkAllReadAlert?
    @State private var markingCategoryTitle: String?
    @State private var feedbackTrigger = 0

    func body(content: Content) -> some View {
        content
            .onChange(of: prompt) { _, newPrompt in
                guard let newPrompt else { return }
                prompt = nil
                guard markingCategoryTitle == nil,
                      viewModel.markingAllReadLensKey == nil,
                      newPrompt.unreadCount > 0 else { return }
                activeAlert = .confirm(newPrompt)
            }
            .overlay {
                if let markingCategoryTitle {
                    Color.black.opacity(0.15)
                        .ignoresSafeArea()

                    ProgressView("Marking \(markingCategoryTitle) as read")
                        .padding(16)
                        .background(Color.surfacePrimary)
                        .clipShape(
                            RoundedRectangle(
                                cornerRadius: CornerRadius.control,
                                style: .continuous
                            )
                        )
                        .accessibilityIdentifier("briefing.category.mark_all.progress")
                }
            }
            .alert(
                activeAlert?.title ?? "",
                isPresented: Binding(
                    get: { activeAlert != nil },
                    set: { if !$0 { activeAlert = nil } }
                ),
                presenting: activeAlert
            ) { alert in
                switch alert {
                case .confirm(let pending):
                    Button("Mark all as read", role: .destructive) {
                        markAllSourcesRead(in: pending)
                    }
                    Button("Cancel", role: .cancel) {}
                case .failed(let pending):
                    Button("Cancel", role: .cancel) {}
                    Button("Try again") {
                        markAllSourcesRead(in: pending)
                    }
                }
            } message: { alert in
                switch alert {
                case .confirm(let pending):
                    let noun = pending.unreadCount == 1 ? "item" : "items"
                    Text("Marks all \(pending.unreadCount) unread \(noun) in this category.")
                case .failed:
                    Text("Check your connection and try again.")
                }
            }
            .sensoryFeedback(.success, trigger: feedbackTrigger)
    }

    private func markAllSourcesRead(in pending: BriefingMarkAllReadPrompt) {
        guard markingCategoryTitle == nil, viewModel.markingAllReadLensKey == nil else { return }
        markingCategoryTitle = pending.title
        Task {
            defer { markingCategoryTitle = nil }
            do {
                try await viewModel.markAllSourcesRead(in: pending.lensKey)
                feedbackTrigger += 1
            } catch where ClientFailure.classify(error) == .cancelled {
                return
            } catch {
                briefingMarkAllReadLogger.error(
                    "Mark all read failed lens=\(pending.lensKey, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
                )
                activeAlert = .failed(pending)
            }
        }
    }
}

/// Top-level tabs: one aggregate "News" tab plus every fixed (podcasts /
/// articles) lens. Lives above the pager so it stays put while pages swipe.
struct BriefingTierStrip: View {
    let viewModel: BriefingViewModel
    let onSelectNews: () -> Void
    let onSelectLens: (String) -> Void
    let onRequestMarkAllRead: (APIBriefingLensSummary) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 20) {
                if !viewModel.newsLenses.isEmpty {
                    BriefingStripTab(
                        title: "News",
                        unreadCount: viewModel.newsUnreadSourceCount,
                        isSelected: viewModel.isNewsTierSelected,
                        accessibilityId: "briefing.tier.news",
                        action: onSelectNews
                    )
                }

                ForEach(viewModel.fixedLenses, id: \.key) { lens in
                    BriefingStripTab(
                        title: lens.title,
                        unreadCount: lens.unreadSourceCount,
                        isSelected: lens.key == viewModel.selectedLensKey,
                        accessibilityId: "briefing.lens.\(lens.key)",
                        longPressAction: lens.unreadSourceCount > 0
                            ? { onRequestMarkAllRead(lens) }
                            : nil
                    ) {
                        onSelectLens(lens.key)
                    }
                }
            }
            .padding(.horizontal, Spacing.appHorizontalMargin)
        }
        .briefingTabStripStyle()
        .accessibilityIdentifier("briefing.lenses")
    }
}

/// News categories revealed by the News tab, on a single scrolling row; the
/// pager swipes through exactly these, so the selected category follows the swipe.
struct BriefingCategoryStrip: View {
    let viewModel: BriefingViewModel
    let onSelectLens: (String) -> Void
    let onRequestMarkAllRead: (APIBriefingLensSummary) -> Void
    var trailingScrollInset: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) {
                    ForEach(viewModel.newsLenses, id: \.key) { lens in
                        BriefingStripTab(
                            title: lens.title,
                            unreadCount: lens.unreadSourceCount,
                            isSelected: lens.key == viewModel.selectedLensKey,
                            accessibilityId: "briefing.lens.\(lens.key)",
                            level: .category,
                            longPressAction: lens.unreadSourceCount > 0
                                ? { onRequestMarkAllRead(lens) }
                                : nil
                        ) {
                            onSelectLens(lens.key)
                        }
                        .id(lens.key)
                    }
                }
                .padding(.leading, Spacing.appHorizontalMargin)
                .padding(.trailing, Spacing.appHorizontalMargin + trailingScrollInset)
            }
            .onAppear {
                guard let selectedKey = viewModel.selectedLensKey else { return }
                proxy.scrollTo(selectedKey, anchor: .center)
            }
            .onChange(of: viewModel.selectedLensKey) { _, selectedKey in
                guard let selectedKey else { return }
                withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.subtle)) {
                    proxy.scrollTo(selectedKey, anchor: .center)
                }
            }
        }
        .briefingTabStripStyle(trailingClearance: trailingScrollInset)
        .accessibilityIdentifier("briefing.categories")
    }
}

private extension View {
    /// Flat, ruled surface shared by both player shapes.
    func briefingPlayerSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
        return background { shape.fill(Color.surfaceSecondary) }
            .overlay { shape.strokeBorder(Color.outlineVariant, lineWidth: 1) }
    }

    /// Scrolled tabs fade at the edges; the rule beneath them does not. The
    /// leading fade is narrower than the row margin, so it only touches tabs
    /// scrolled past it. On Open Duo, `trailingClearance` fades categories
    /// before the floating clock so every category can scroll clear of it.
    func briefingTabStripStyle(trailingClearance: CGFloat = 0) -> some View {
        mask {
            HStack(spacing: 0) {
                LinearGradient(
                    colors: [.black.opacity(0), .black],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 12)
                Rectangle()
                LinearGradient(
                    colors: [.black, .black.opacity(0.65), .black.opacity(0)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 48)
                if trailingClearance > 0 {
                    Color.clear.frame(width: trailingClearance)
                }
            }
        }
        .background(alignment: .bottom) { HairlineRule() }
        // Reopening a page part-way down brings the tabs back over its text.
        .background(Color.surfacePrimary)
    }
}

private struct BriefingStripTab: View {
    enum Level {
        /// Sections of the Briefing; the current one is underlined.
        case tier
        /// Categories within News, a step quieter than the tiers above them.
        case category
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let title: String
    let unreadCount: Int
    let isSelected: Bool
    let accessibilityId: String
    var level: Level = .tier
    var longPressAction: (() -> Void)? = nil
    let action: () -> Void

    @State private var longPressFeedbackTrigger = 0

    var body: some View {
        Group {
            if let longPressAction {
                tabButton
                    .highPriorityGesture(
                        LongPressGesture(minimumDuration: 0.5, maximumDistance: 12)
                            .onEnded { _ in
                                performLongPressAction(longPressAction)
                            }
                    )
                    .accessibilityHint("Long press to mark this category as read")
                    .accessibilityAction(named: "Mark All as Read") {
                        performLongPressAction(longPressAction)
                    }
            } else {
                tabButton
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: longPressFeedbackTrigger)
    }

    private func performLongPressAction(_ action: () -> Void) {
        longPressFeedbackTrigger += 1
        action()
    }

    private var titleFont: Font {
        switch level {
        case .tier: isSelected ? .briefingTierTabSelected : .briefingTierTab
        case .category: isSelected ? .briefingCategoryTabSelected : .briefingCategoryTab
        }
    }

    private var countFont: Font {
        switch level {
        case .tier: .editorialTimeColumn
        case .category: .briefingCategoryTabCount
        }
    }

    private var underlineColor: Color {
        switch level {
        case .tier: .onSurface
        case .category: .brandPrimary
        }
    }

    private var underlineHeight: CGFloat {
        switch level {
        case .tier: 2
        case .category: 2.5
        }
    }

    private var tabButton: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(title)
                    .font(titleFont)
                    .foregroundStyle(isSelected ? Color.onSurface : Color.onSurfaceSecondary)
                    .lineLimit(1)

                if unreadCount > 0 {
                    Text("\(unreadCount)")
                        .font(countFont)
                        .foregroundStyle(Color.onSurfaceTertiary)
                        .contentTransition(.numericText(value: Double(unreadCount)))
                }
            }
            .animation(
                AppMotion.respectingReduceMotion(reduceMotion, .easeInOut(duration: 0.3)),
                value: unreadCount
            )
            .frame(minHeight: 44)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(underlineColor)
                    .frame(height: underlineHeight)
                    .opacity(isSelected ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(unreadCount) unread sources")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityId)
    }
}

/// Text playback control in the lens header; playback controls expand
/// below the header only while this lens is preparing or playing.
struct BriefingListenButton: View {
    let isPreparing: Bool
    let isPlaying: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                if isPreparing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.brandPrimary)
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.appSymbol(size: 11, weight: .semibold))
                        .accessibilityHidden(true)
                }
                Text(isPlaying ? "Pause" : "Listen")
                    .font(.editorialActionLabel)
            }
            .foregroundStyle(Color.brandPrimary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isPreparing)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("briefing.narration.play")
    }

    private var accessibilityLabel: String {
        if isPreparing {
            return "Preparing briefing audio"
        }
        return isPlaying ? "Pause briefing audio" : "Play briefing audio"
    }
}

/// The now-playing card beneath the pinned strips. It has two shapes: a
/// full card while the reader is at the top of the lens, and a one-line bar
/// once the masthead has collapsed so the page belongs to the text again.
/// Both shapes stay laid out so the swap is a crossfade, not a relayout.
struct BriefingNowPlayingPanel: View {
    let lensTitle: String
    let narration: BriefingNarration?
    let selectedIndex: Int
    let snapshot: NarrationPlaybackSnapshot
    let isMinimized: Bool
    let onTogglePlayback: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onShowChapters: () -> Void
    let onSeek: (Double) -> Void
    let onSetPlaybackRate: (Float) -> Void
    let onExpand: () -> Void
    let onDismiss: () -> Void
    /// Natural heights of both shapes, owned by the host so it can subtract
    /// the difference from the chrome measurement in the same render pass
    /// the shape changes. The height swap is deliberately not animated: an
    /// animated height with an instant compensation would make the page
    /// inset dip, which the scroll probe reads as a scroll.
    @Binding var fullHeight: CGFloat
    @Binding var minimizedHeight: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var chapterCount: Int { narration?.chapters.count ?? 0 }

    private var boundedIndex: Int {
        guard chapterCount > 0 else { return 0 }
        return min(max(selectedIndex, 0), chapterCount - 1)
    }

    private var selectedChapter: AudioEpisode? {
        guard let narration, narration.chapters.indices.contains(boundedIndex) else { return nil }
        return narration.chapters[boundedIndex]
    }

    private var hasPrevious: Bool { boundedIndex > 0 }
    private var hasNext: Bool { boundedIndex < chapterCount - 1 }

    private var visibleHeight: CGFloat? {
        let height = isMinimized ? minimizedHeight : fullHeight
        return height > 0 ? height : nil
    }

    var body: some View {
        ZStack(alignment: .top) {
            fullCard
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _, height in
                    guard height > 0, abs(height - fullHeight) > 0.5 else { return }
                    fullHeight = height
                }
                .opacity(isMinimized ? 0 : 1)
                .animation(
                    AppMotion.respectingReduceMotion(reduceMotion, AppMotion.subtle),
                    value: isMinimized
                )
                .allowsHitTesting(!isMinimized)
                .accessibilityHidden(isMinimized)

            minimizedBar
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _, height in
                    guard height > 0, abs(height - minimizedHeight) > 0.5 else { return }
                    minimizedHeight = height
                }
                .opacity(isMinimized ? 1 : 0)
                .animation(
                    AppMotion.respectingReduceMotion(reduceMotion, AppMotion.subtle),
                    value: isMinimized
                )
                .allowsHitTesting(isMinimized)
                .accessibilityHidden(!isMinimized)
        }
        .frame(height: visibleHeight, alignment: .top)
        .clipped()
        .transaction { $0.animation = nil }
    }

    // MARK: Full card

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                NarrationPlayButton(
                    snapshot: snapshot,
                    diameter: 44,
                    subject: "briefing audio",
                    action: onTogglePlayback
                )
                .accessibilityIdentifier("briefing.narration.play")

                chapterHeading

                HStack(spacing: 0) {
                    NarrationSpeedMenu(playbackRate: snapshot.playbackRate, onSelect: onSetPlaybackRate)
                        .accessibilityIdentifier("briefing.narration.speed")
                    dismissButton
                }
            }
            .padding(.trailing, -10)

            HStack(alignment: .top, spacing: 2) {
                chapterStepButton(
                    systemName: "backward.end.fill",
                    accessibilityLabel: "Previous chapter",
                    isEnabled: hasPrevious,
                    action: onPrevious
                )
                .accessibilityIdentifier("briefing.narration.previous")

                NarrationScrubber(snapshot: snapshot, onSeek: onSeek)
                    .padding(.top, 4)

                chapterStepButton(
                    systemName: "forward.end.fill",
                    accessibilityLabel: "Next chapter",
                    isEnabled: hasNext,
                    action: onNext
                )
                .accessibilityIdentifier("briefing.narration.next")
            }
            .padding(.horizontal, -8)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .briefingPlayerSurface()
    }

    /// Chapter position plus chapter title; the whole block opens the chapter list.
    private var chapterHeading: some View {
        Button(action: onShowChapters) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(kickerText)
                        .kicker()
                        .lineLimit(1)
                    if chapterCount > 0 {
                        Image(systemName: "chevron.down")
                            .font(.appSymbol(size: 8, weight: .bold))
                            .foregroundStyle(Color.onSurfaceSecondary)
                    }
                }

                Text(headingTitle)
                    .font(.appHeadline)
                    .foregroundStyle(Color.onSurface)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chapterCount == 0)
        .accessibilityLabel("Choose chapter. \(kickerText). \(headingTitle)")
        .accessibilityIdentifier("briefing.narration.chapters")
    }

    private var kickerText: String {
        guard chapterCount > 0 else { return lensTitle }
        var parts = ["Chapter \(boundedIndex + 1) of \(chapterCount)"]
        if let duration = selectedChapter?.durationSeconds, duration > 0 {
            parts.append("\(max(1, Int((Double(duration) / 60).rounded()))) min")
        }
        return parts.joined(separator: " · ")
    }

    private var headingTitle: String {
        if let selectedChapter {
            return selectedChapter.title
        }
        return snapshot.isPreparing ? "Preparing your audio…" : lensTitle
    }

    private func chapterStepButton(
        systemName: String,
        accessibilityLabel: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.appSymbol(size: 15, weight: .semibold))
                .foregroundStyle(Color.onSurface)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || snapshot.isPreparing)
        .opacity(isEnabled ? 1 : 0.3)
        .accessibilityLabel(accessibilityLabel)
    }

    /// Stops audio and clears the player. Quiet on purpose: the accent
    /// belongs to Play, and this should read as "put it away", not "cancel".
    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.appSymbol(size: 12, weight: .bold))
                .foregroundStyle(Color.onSurfaceSecondary)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop audio and close player")
        .accessibilityIdentifier("briefing.narration.dismiss")
    }

    // MARK: Minimized bar

    private var minimizedBar: some View {
        HStack(spacing: 10) {
            NarrationPlayButton(
                snapshot: snapshot,
                diameter: 30,
                subject: "briefing audio",
                action: onTogglePlayback
            )
            .accessibilityIdentifier("briefing.narration.play")

            Button(action: onExpand) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(headingTitle)
                        .font(.appCaption.weight(.semibold))
                        .foregroundStyle(Color.onSurface)
                        .lineLimit(1)
                    Text(minimizedDetail)
                        .font(.appCaption2.monospacedDigit())
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show audio controls. \(headingTitle). \(minimizedDetail)")
            .accessibilityIdentifier("briefing.narration.expand")

            chapterStepButton(
                systemName: "forward.end.fill",
                accessibilityLabel: "Next chapter",
                isEnabled: hasNext,
                action: onNext
            )
            .accessibilityIdentifier("briefing.narration.next")
            .padding(.trailing, -10)

            dismissButton
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .padding(.top, 4)
        .padding(.bottom, 7)
        .briefingPlayerSurface()
        .overlay(alignment: .bottom) {
            // Hairline progress along the bottom edge stands in for the scrubber.
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.outlineVariant.opacity(0.6))
                    Capsule()
                        .fill(Color.brandPrimary)
                        .frame(width: max(geometry.size.width * snapshot.progress, 0))
                }
            }
            .frame(height: 2)
            .padding(.horizontal, 14)
            .padding(.bottom, 3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var minimizedDetail: String {
        var parts: [String] = []
        if chapterCount > 0 {
            parts.append("Chapter \(boundedIndex + 1) of \(chapterCount)")
        } else {
            parts.append(lensTitle)
        }
        if snapshot.canSeek {
            parts.append("\(narrationTimeLabel(snapshot.remainingTime)) left")
        } else if snapshot.isPreparing {
            parts.append("Preparing")
        }
        return parts.joined(separator: " · ")
    }
}
