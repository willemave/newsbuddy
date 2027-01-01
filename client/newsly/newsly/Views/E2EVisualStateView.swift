#if DEBUG
import SwiftUI

/// Stable, backend-free rendering of real product views for visual regression evidence.
/// It is reachable only from an explicit DEBUG E2E launch argument.
struct E2EVisualStateView: View {
    let state: String
    let authViewModel: AuthenticationController

    var body: some View {
        switch state {
        case "launch":
            LoadingView()
        case "landing":
            LandingView()
                .environment(authViewModel)
        case "news-filter":
            E2ENewsFilterVisualState()
        case "onboarding-news-filter":
            OnboardingFlowView(viewModel: makeOnboardingViewModel(step: .newsFilter)) { _ in }
        case "onboarding-intro":
            OnboardingFlowView(viewModel: makeOnboardingViewModel(step: .intro)) { _ in }
        case "onboarding-audio":
            OnboardingFlowView(viewModel: makeOnboardingViewModel(step: .audio)) { _ in }
        case "onboarding-audio-failed":
            OnboardingFlowView(viewModel: makeOnboardingViewModel(step: .audio, audioFailed: true)) { _ in }
        case "onboarding-loading":
            OnboardingFlowView(viewModel: makeOnboardingViewModel(step: .loading)) { _ in }
        case "onboarding-loading-slow":
            OnboardingFlowView(viewModel: makeOnboardingViewModel(step: .loading, slowLoading: true)) { _ in }
        case "onboarding-picks-empty":
            OnboardingFlowView(viewModel: makeOnboardingViewModel(step: .suggestions)) { _ in }
        case "onboarding-aggregators":
            OnboardingFlowView(viewModel: makeOnboardingViewModel(step: .aggregators)) { _ in }
        case "briefing-dig-markdown":
            E2EBriefingDigMarkdownVisualState()
        case "briefing-source-actions":
            E2EBriefingSourceActionsVisualState()
        case "briefing-list-metadata":
            E2EBriefingListMetadataVisualState()
        case "briefing-loading":
            BriefingLoadingView()
        case "briefing-header":
            VStack(spacing: 0) {
                EditorialMastheadHeader(
                    title: "Briefing",
                    titleAccessibilityIdentifier: "briefing.screen",
                    trailingAccessory: AnyView(
                        BriefingListenButton(
                            isPreparing: false,
                            isPlaying: false,
                            onToggle: {}
                        )
                    )
                )
                Spacer()
            }
            .background(Color.surfacePrimary)
        case "detail-action-bar":
            E2EDetailActionBarVisualState()
        case "detail-header-swipe":
            E2EDetailHeaderSwipeVisualState()
        case "briefing-player":
            E2EBriefingPlayerVisualState()
        case "knowledge-processing":
            E2EKnowledgeProcessingVisualState()
        case "knowledge-source-activity":
            E2EKnowledgeSourceActivityVisualState()
        case "learning-deck-create":
            E2ELearningDeckCreateVisualState()
        case "learning-deck-reader":
            E2ELearningDeckReaderVisualState()
        case "assistant-source-activity":
            E2EAssistantSourceActivityVisualState()
        case "modal-share", "modal-download", "modal-feedback", "modal-filters":
            E2EMiniSheetVisualState(state: state)
        case "modal-knowledge-status", "modal-chapters", "modal-dig", "modal-audio-error", "modal-news-thumb":
            E2EModalReviewVisualState(state: state)
        case "briefing-tier-error":
            E2EBriefingTierErrorVisualState()
        case "briefing-tier-empty":
            NavigationStack {
                BriefingTierProgressView(
                    progress: APIBriefingFirstRunTierProgress(tier: "audio", discovered: 0, ready: 0, processing: 0, failed: 0, skipped: 0, sourceCount: 0, pendingSources: 0, unavailableSources: 0)
                )
            }
        case "briefing-tier-progress":
            ScrollView {
                BriefingTierProgressView(
                    progress: APIBriefingFirstRunTierProgress(tier: "audio", sourceNames: ["Acquired", "The Knowledge Project"], discovered: 8, ready: 0, processing: 6, failed: 2, skipped: 0, sourceCount: 4, pendingSources: 1, unavailableSources: 0)
                )
                .padding(.top, 80)
            }
            .background(Color.surfacePrimary)
        case "briefing-tier-failed":
            ScrollView {
                BriefingTierProgressView(
                    progress: APIBriefingFirstRunTierProgress(tier: "audio", sourceNames: ["Acquired", "The Knowledge Project"], discovered: 8, ready: 0, processing: 0, failed: 8, skipped: 0, sourceCount: 2, pendingSources: 0, unavailableSources: 0)
                )
                .padding(.top, 80)
            }
            .background(Color.surfacePrimary)
        default:
            Text("Unknown E2E visual state")
                .accessibilityIdentifier("e2e.visual.unknown")
        }
    }

    @MainActor
    private func makeOnboardingViewModel(
        step: OnboardingStep,
        audioFailed: Bool = false,
        slowLoading: Bool = false
    ) -> OnboardingViewModel {
        let defaults = UserDefaults(suiteName: "newsly.e2e.visual-state") ?? .standard
        defaults.removePersistentDomain(forName: "newsly.e2e.visual-state")
        let now = Date(timeIntervalSince1970: 0)
        let user = User(
            id: 999_901,
            appleId: "e2e-visual-state",
            email: "visual-state@example.invalid",
            fullName: nil,
            twitterUsername: nil,
            hasXBookmarkSync: false,
            isAdmin: false,
            isActive: true,
            hasCompletedOnboarding: false,
            hasCompletedNewUserTutorial: true,
            createdAt: now,
            updatedAt: now
        )
        let viewModel = OnboardingViewModel(
            user: user,
            service: E2EVisualOnboardingService(suspendDiscoveryStatus: slowLoading),
            dictationService: E2EScriptedSpeechTranscriber.shared,
            onboardingStateStore: OnboardingStateStore(defaults: defaults)
        )
        viewModel.step = step
        viewModel.isPersonalized = step == .audio
            || step == .loading
            || step == .suggestions
            || step == .aggregators
            || step == .reddit
            || step == .newsFilter
        if step == .aggregators, let first = onboardingAggregatorOptions.first {
            viewModel.toggleAggregator(first)
        }
        if step == .reddit || step == .newsFilter {
            viewModel.discoveryRunId = 999_902
            viewModel.updateNewsFilter(text: "Space launches, but never celebrity news or sports.", enabled: true)
        }
        if step == .audio {
            if audioFailed {
                viewModel.audioState = .failed
                viewModel.audioDurationSeconds = 0
                viewModel.errorMessage = nil
            } else {
                viewModel.audioState = .recording
                viewModel.audioDurationSeconds = 2
            }
        }
        if step == .loading {
            viewModel.discoveryRunId = 999_902
            viewModel.discoveryRunStatus = "processing"
            viewModel.inferredTopics = [
                "AI engineering",
                "Semiconductors",
                "Distributed systems",
            ]
            viewModel.discoveryLanes = [
                OnboardingDiscoveryLaneStatus(name: "Newsletters", status: "completed", completedQueries: 3, queryCount: 3),
                OnboardingDiscoveryLaneStatus(name: "Podcasts", status: "processing", completedQueries: 1, queryCount: 3),
                OnboardingDiscoveryLaneStatus(name: "Reddit", status: "queued", completedQueries: 0, queryCount: 2),
            ]
            if slowLoading {
                viewModel.hasReachedDiscoveryPollingLimit = true
                viewModel.discoveryErrorMessage = nil
            }
        }
        return viewModel
    }
}

private struct E2ELearningDeckCreateVisualState: View {
    @State private var isPresented = true
    @State private var focusRecorder = LearningDeckFocusRecorder(
        transcriptionService: E2EScriptedSpeechTranscriber(
            scenario: .success,
            transcript: "Focus on the practical tradeoffs"
        ),
        refreshTranscriptionAvailability: { true }
    )

    var body: some View {
        VStack {
            EditorialMastheadHeader(
                title: "Knowledge",
                titleAccessibilityIdentifier: "knowledge.screen"
            )
            Button("Create Learning Deck") { isPresented = true }
            Spacer()
        }
        .background(Color.surfacePrimary)
        .sheet(isPresented: $isPresented) {
            LearningDeckCreateSheet(
                sourceTitle: "Jev’s case: useful bounded decisions, not a universal AI foundation",
                isSubmitting: false,
                focusRecorder: focusRecorder,
                onCreate: { _ in true }
            )
        }
    }
}

private struct E2EMiniSheetVisualState: View {
    let state: String
    @State private var isPresented = true
    @State private var selectedContentType = "all"
    @State private var selectedDate = ""

    var body: some View {
        Button("Open modal") { isPresented = true }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surfacePrimary)
            .sheet(isPresented: $isPresented) {
                Group {
                    switch state {
                    case "modal-share":
                        DetailShareSheet(
                            onQueueShare: { _ in },
                            onOpenTweetSuggestions: {}
                        )
                    case "modal-download":
                        DetailDownloadSheet(
                            onDownload: { _ in }
                        )
                    case "modal-feedback":
                        SettingsFeedbackSheet(onSubmit: { _ in })
                    case "modal-filters":
                        FilterSheet(
                            selectedContentType: $selectedContentType,
                            selectedDate: $selectedDate,
                            contentTypes: ["article", "podcast"],
                            availableDates: ["2026-10-04", "2026-10-03"]
                        )
                    default:
                        DetailShareSheet(
                            onQueueShare: { _ in },
                            onOpenTweetSuggestions: {}
                        )
                    }
                }
            }
    }
}

private struct E2EKnowledgeProcessingVisualState: View {
    @State private var isProcessing = true

    private let rows = [
        ("Saved article", "photo"),
        ("Learning deck", "rectangle.on.rectangle"),
        ("Chat answer", "bubble.left.and.bubble.right"),
        ("Audio narration", "waveform"),
    ]

    var body: some View {
        VStack(spacing: 16) {
            EditorialMastheadHeader(title: "Knowledge")
            ForEach(rows, id: \.0) { title, icon in
                KnowledgeTimelineRow(
                    icon: icon,
                    isBusy: isProcessing,
                    busyAccessibilityIdentifier: "knowledge.processing.\(icon)",
                    title: title,
                    subtitle: isProcessing ? "Processing" : "Ready",
                    kicker: "TODAY"
                ) {
                    EmptyView()
                }
            }
            Button(isProcessing ? "Finish processing" : "Start processing") {
                isProcessing.toggle()
            }
            .accessibilityIdentifier("knowledge.processing.toggle")
            Spacer()
        }
        .background(Color.surfacePrimary)
    }
}

private struct E2EDetailActionBarVisualState: View {
    private static let content = content(id: 999_902, type: .podcast)
    private static let article = content(id: 999_903, type: .article)
    private static let news = content(
        id: 999_904, type: .news, title: "A new way to improve video generation"
    )

    private static func content(
        id: Int,
        type: APIContentType,
        title: String = "A calmer way to follow the news"
    ) -> ContentDetail {
        ContentDetail(
            api: APIContentDetailResponse(
                id: id,
                contentType: type,
                url: "https://example.com/",
                sourceUrl: nil,
                discussionUrl: nil,
                title: title,
                displayTitle: title,
                source: "Newsbuddy Radio",
                status: .completed,
                errorMessage: nil,
                retryCount: 0,
                metadata: [:],
                createdAt: Date(timeIntervalSince1970: 0),
                updatedAt: nil,
                processedAt: nil,
                checkedOutBy: nil,
                checkedOutAt: nil,
                publicationDate: nil,
                summary: nil,
                shortSummary: nil,
                summaryKind: nil,
                summaryVersion: nil,
                structuredSummary: nil,
                longformArtifact: nil,
                feedPreview: nil,
                artifactType: nil,
                previewBullets: nil,
                reasonToRead: nil,
                fullMarkdown: nil,
                bodyKind: nil,
                bodyFormat: nil,
                newsArticleUrl: nil,
                newsDiscussionUrl: nil,
                newsKeyPoints: nil,
                newsSummary: nil,
                imageUrl: nil,
                thumbnailUrl: nil,
                detectedFeed: nil
            )
        )
    }

    private static let readerBody = ContentBody(
        contentId: 999_902,
        variant: "rendered",
        kind: "transcript",
        format: "markdown",
        text: """
        **Host:** Welcome back. Today we're asking whether following the news has to feel like drinking from a firehose.

        **Guest:** It doesn't. The trick is choosing a few sources you trust and letting them come to you, instead of refreshing all day.

        **Host:** So fewer inputs, read more carefully.

        **Guest:** Exactly. Depth beats volume, and you remember more of what you read.
        """,
        updatedAt: nil
    )

    @Environment(RootDependencyFactory.self) private var dependencyFactory
    @State private var showsReader = false
    @State private var deckSource: ContentDetail?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("DETAIL ACTIONS")
                .kicker()

            Text("PODCAST").kicker()
            actionBar(for: Self.content)
            Text("ARTICLE").kicker()
            actionBar(for: Self.article)
            Text("NEWS").kicker()
            actionBar(for: Self.news)
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 120)
        .background(Color.surfacePrimary)
        .fullScreenCover(isPresented: $showsReader) {
            ArticleReaderView(
                content: Self.content,
                articleBody: Self.readerBody,
                isLoading: false,
                errorMessage: nil,
                showsReaderText: true,
                onRetry: {},
                onDigDeeper: { _ in }
            )
        }
        .sheet(item: $deckSource) { source in
            LearningDeckContentCreateSheet(
                content: source,
                focusRecorder: dependencyFactory.makeLearningDeckFocusRecorder(),
                learningDeckService: dependencyFactory.learningDeckService,
                onCreated: { _ in }
            )
        }
    }

    private func actionBar(for content: ContentDetail) -> some View {
        DetailActionBar(
            content: content,
            externalURL: URL(string: content.url),
            canShowReader: true,
            isLoadingReaderBody: false,
            isConverting: false,
            supportsPodcastAudio: true,
            isPodcastAudioLoading: false,
            isPodcastAudioActive: false,
            podcastAudioAccessibilityLabel: "Play episode",
            onShare: {},
            readerTransitionNamespace: nil,
            onOpenReader: { showsReader = true },
            onDownloadMore: {},
            onConvertLinkedArticle: {},
            onToggleKnowledgeSave: {},
            isLookingUpDeck: false,
            onDeck: { deckSource = content },
            onPodcastAudio: {},
            onPodcastAudioSpeed: { _ in },
            onStartChat: {}
        )
    }
}

/// The briefing now-playing card in both shapes: the full card shown at the
/// top of a lens and the one-line bar shown once the masthead has collapsed.
private struct E2EBriefingPlayerVisualState: View {
    private static func chapter(_ id: Int, _ title: String, minutes: Int) -> AudioEpisode {
        AudioEpisode(
            id: id,
            kind: .briefing_narration,
            status: .completed,
            title: title,
            sourceContentId: nil,
            subtitle: nil,
            artworkUrl: nil,
            durationSeconds: minutes * 60,
            audioUrl: nil,
            streamUrl: nil,
            scriptText: nil,
            errorMessage: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: nil
        )
    }

    private static let narration = BriefingNarration(
        episodeGroupId: "e2e-visual-briefing-player",
        lensKey: "ai_society",
        scope: .lens,
        title: "AI & Society",
        status: .completed,
        playable: true,
        durationSeconds: 14 * 60,
        chapters: [
            chapter(1, "Regulators circle the frontier labs", minutes: 4),
            chapter(2, "What the new copyright rulings mean for training data", minutes: 5),
            chapter(3, "A quieter week for chip export rules", minutes: 5)
        ]
    )

    @State private var podcastPlaybackService = NarrationPlaybackService()

    private static let playing = NarrationPlaybackSnapshot(
        isPlaying: true,
        canSeek: true,
        currentTime: 72,
        duration: 5 * 60,
        playbackRate: 1.25
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("PLAYER · EXPANDED")
                .kicker()
            E2EBriefingPlayerPanel(narration: Self.narration, snapshot: Self.playing, isMinimized: false)

            Text("PLAYER · MINIMIZED")
                .kicker()
            E2EBriefingPlayerPanel(narration: Self.narration, snapshot: Self.playing, isMinimized: true)

            Text("PLAYER · PREPARING")
                .kicker()
            E2EBriefingPlayerPanel(
                narration: nil,
                snapshot: NarrationPlaybackSnapshot(isPreparing: true),
                isMinimized: false
            )

            Text("PODCAST ROW · LOADING")
                .kicker()
            NarrationPlaybackControlRow(
                playbackService: podcastPlaybackService,
                target: nil,
                isPreparing: true,
                onTogglePlayback: {}
            )

            Text("PODCAST ROW")
                .kicker()
            NarrationPlaybackControlRow(
                playbackService: podcastPlaybackService,
                target: nil,
                isPreparing: false,
                onTogglePlayback: {}
            )
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 100)
        .background(Color.surfacePrimary)
    }
}

/// Inert panel that owns the shape heights the real host normally tracks.
private struct E2EBriefingPlayerPanel: View {
    let narration: BriefingNarration?
    let snapshot: NarrationPlaybackSnapshot
    let isMinimized: Bool

    @State private var fullHeight: CGFloat = 0
    @State private var minimizedHeight: CGFloat = 0

    var body: some View {
        BriefingNowPlayingPanel(
            lensTitle: "AI & Society",
            narration: narration,
            selectedIndex: 1,
            snapshot: snapshot,
            isMinimized: isMinimized,
            onTogglePlayback: {},
            onPrevious: {},
            onNext: {},
            onShowChapters: {},
            onSeek: { _ in },
            onSetPlaybackRate: { _ in },
            onExpand: {},
            onDismiss: {},
            fullHeight: $fullHeight,
            minimizedHeight: $minimizedHeight
        )
    }
}

@MainActor
private final class E2EVisualOnboardingService: OnboardingServicing {
    private let runId = 999_901
    private let topics = ["AI research", "Climate tech", "Formula 1"]
    private let suspendDiscoveryStatus: Bool
    private var polls = 0

    init(suspendDiscoveryStatus: Bool = false) {
        self.suspendDiscoveryStatus = suspendDiscoveryStatus
    }

    func audioDiscover(
        request: OnboardingAudioDiscoverRequest
    ) async throws -> OnboardingAudioDiscoverResponse {
        _ = request
        polls = 0
        return OnboardingAudioDiscoverResponse(
            runId: runId,
            runStatus: "running",
            topicSummary: "AI research, climate tech and Formula 1",
            inferredTopics: topics,
            lanes: lanes(at: 0)
        )
    }

    /// Walks the lanes from queued to done over a few seconds of polling, so the loading
    /// step shows real progress before the picks arrive.
    func discoveryStatus(runId: Int) async throws -> OnboardingDiscoveryStatusResponse {
        if suspendDiscoveryStatus {
            try await Task.sleep(for: .seconds(600))
        }
        polls += 1
        let done = polls >= 12
        return OnboardingDiscoveryStatusResponse(
            runId: runId,
            runStatus: done ? "completed" : "running",
            topicSummary: "AI research, climate tech and Formula 1",
            inferredTopics: topics,
            lanes: lanes(at: polls),
            suggestions: done ? Self.suggestions : nil,
            errorMessage: nil
        )
    }

    private func lanes(at poll: Int) -> [OnboardingDiscoveryLaneStatus] {
        [("Newsletters", 2), ("Podcasts", 5), ("Reddit", 8)].map { name, finishesAt in
            let queries = 3
            let completed = min(queries, max(0, poll - finishesAt + queries))
            let status = poll >= finishesAt ? "completed" : (poll >= finishesAt - queries ? "processing" : "queued")
            return OnboardingDiscoveryLaneStatus(
                name: name, status: status, completedQueries: completed, queryCount: queries
            )
        }
    }

    private static let suggestions = OnboardingFastDiscoverResponse(
        recommendedPods: [
            suggestion(1, "podcast_rss", "Latent Space", "https://www.latent.space", "The AI engineer podcast"),
            suggestion(2, "podcast_rss", "Catalyst with Shayle Kann", "https://www.canarymedia.com", "Climate tech, deeply reported"),
        ],
        recommendedSubstacks: [
            suggestion(3, "substack", "Import AI", "https://importai.substack.com", "Weekly AI research digest"),
            suggestion(4, "substack", "Heatmap Daily", "https://heatmap.news", "Climate and the economy"),
            suggestion(5, "substack", "The Race", "https://the-race.com", "Formula 1 analysis"),
        ],
        recommendedSubreddits: [
            suggestion(6, "reddit", "MachineLearning", "https://www.reddit.com/r/MachineLearning", nil),
            suggestion(7, "reddit", "formula1", "https://www.reddit.com/r/formula1", nil),
        ]
    )

    private static func suggestion(
        _ id: Int, _ type: String, _ title: String, _ url: String, _ rationale: String?
    ) -> OnboardingSuggestion {
        OnboardingSuggestion(
            id: id,
            suggestionType: type,
            title: title,
            siteURL: url,
            feedURL: url + "/feed",
            subreddit: type == "reddit" ? title : nil,
            rationale: rationale,
            score: 0.9,
            isDefault: false
        )
    }

    func complete(request: OnboardingCompleteRequest) async throws -> OnboardingCompleteResponse {
        OnboardingCompleteResponse(
            status: "completed",
            taskId: nil,
            inboxCountEstimate: 0,
            configuredSourceCount: request.selectedSuggestionIds.count,
            longformStatus: "completed",
            hasCompletedOnboarding: true,
            hasCompletedNewUserTutorial: true
        )
    }
}
private struct E2EBriefingTierErrorVisualState: View {
    @State private var failed = true
    @State private var chromeCollapse = BriefingChromeCollapseModel()

    var body: some View {
        BriefingLensPageView(
            lensKey: "podcasts", lensTitle: "Podcasts", renderModel: nil,
            firstRunProgress: APIBriefingFirstRunTierProgress(tier: "audio", sourceNames: ["Acquired"], discovered: 1, ready: 0, processing: 1, failed: 0, skipped: 0, sourceCount: 1, pendingSources: 0, unavailableSources: 0),
            isReadTrackingEnabled: false, readBoundaryY: nil, documentGeneration: 0,
            scrollToTopRequest: 0, shouldScrollToTop: false,
            error: failed ? "Could not load Podcasts. Please try again." : nil,
            continuationError: nil, isLoadingContinuation: false,
            chromeCollapse: chromeCollapse, collapsibleChromeHeight: 0, topContentInset: 40,
            onOpenSource: { _ in }, onOpenDiscussion: { _ in }, onDig: { _, _ in },
            onRefresh: { failed = false }, onLoad: {}, onRetry: { failed = false },
            onFirstPassageVisible: {}, onScrolledDown: {}, onMarkSegmentSeen: { _ in }, onSetHeaderPinned: { _ in }
        )
        .background(Color.surfacePrimary)
    }
}


/// Uses the same native renderer and citation transport as the Dig sheet without provider calls.
private struct E2EBriefingDigMarkdownVisualState: View {
    @State private var citationOpened = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SelectableMarkdownView(
                        markdown: BriefingDigViewModel.citationLinkedMarkdown(
                            "**A useful finding** has a selectable explanation and a source [1].\n\nAn [ordinary web link](https://example.com) keeps its native action.\n\n- First detail\n- Second detail"
                        ),
                        adjustsFontForContentSizeCategory: true,
                        linkAction: { url in
                            guard url.scheme == "digsource" else { return nil }
                            return UIAction { _ in citationOpened = true }
                        }
                    )
                    .accessibilityIdentifier("briefing.dig_summary")
                    if citationOpened {
                        Text("Source 1 opened")
                            .accessibilityIdentifier("briefing.dig_source_opened")
                    }
                }
                .padding(Spacing.appHorizontalMargin)
            }
            .background(Color.surfacePrimary)
            .navigationTitle("Dig Deeper")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Real pushed detail headers (News, Article, Podcast, and undated) wrapped in
/// `ContentDetailSwipeContainer` with `currentIndex = 1` so UI tests verify
/// published dates and left-edge swipe back end-to-end.
private struct E2EDetailHeaderSwipeVisualState: View {
    @Namespace private var contentTransitionNamespace
    @State private var path: [E2EDetailSwipeRoute] = []
    @State private var showsRailOffsetDetail = false

    private enum E2EDetailSwipeRoute: Hashable {
        case newsDetail(depth: Int)
        case articleZoomDetail
        case widePaneRootDetail
    }

    var body: some View {
        ZStack {
            if showsRailOffsetDetail {
                HStack(spacing: 0) {
                    Color.surfaceSecondary
                        .frame(width: OpenDisplayMetrics.railWidth)
                    Rectangle()
                        .fill(Color.borderSubtle)
                        .frame(width: 1)
                    E2EDetailHeaderSwipeDestination(
                        depth: 1,
                        allowsDismiss: true,
                        onOpenNested: nil
                    ) {
                        showsRailOffsetDetail = false
                    }
                }
                .ignoresSafeArea()
            } else {
                NavigationStack(path: $path) {
                    VStack(spacing: 14) {
                        Button("Open detail") {
                            path.append(.newsDetail(depth: 1))
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("e2e.detail_swipe.open")

                        Button("Open article zoom detail") {
                            path.append(.articleZoomDetail)
                        }
                        .buttonStyle(.bordered)
                        .matchedContentZoomSource(id: 102, namespace: contentTransitionNamespace)
                        .accessibilityIdentifier("e2e.detail_swipe.open_zoom")

                        Button("Open wide pane root detail") {
                            path.append(.widePaneRootDetail)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("e2e.detail_swipe.open_pane_root")

                        Button("Open rail-offset detail") {
                            showsRailOffsetDetail = true
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("e2e.detail_swipe.open_rail")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.surfacePrimary.ignoresSafeArea())
                    .navigationDestination(for: E2EDetailSwipeRoute.self) { route in
                        switch route {
                        case .newsDetail(let depth):
                            E2EDetailHeaderSwipeDestination(
                                depth: depth,
                                allowsDismiss: true,
                                onOpenNested: depth == 1 ? { path.append(.newsDetail(depth: 2)) } : nil
                            ) {
                                if !path.isEmpty { path.removeLast() }
                            }
                            .id(route)
                        case .articleZoomDetail:
                            E2EDetailHeaderSwipeDestination(
                                depth: 1,
                                allowsDismiss: true,
                                onOpenNested: nil
                            ) {
                                if !path.isEmpty { path.removeLast() }
                            }
                            .contentZoomNavigationTransition(id: 102, namespace: contentTransitionNamespace)
                            .id(route)
                        case .widePaneRootDetail:
                            E2EDetailHeaderSwipeDestination(
                                depth: 1,
                                allowsDismiss: false,
                                onOpenNested: nil
                            ) {
                                if !path.isEmpty { path.removeLast() }
                            }
                            .id(route)
                        }
                    }
                }
            }
        }
    }
}

private struct E2EDetailHeaderSwipeDestination: View {
    let depth: Int
    let allowsDismiss: Bool
    let onOpenNested: (() -> Void)?
    let onDismiss: () -> Void

    @State private var currentIndex = 1
    @State private var statusGutter: SideStatusGutter?

    private static let newsItem = makeSample(
        id: 101,
        type: .news,
        source: "The Verge",
        title: "Open-source robotics stack reaches sub-millisecond control loop",
        publishedAt: ServerDate.parse("2026-12-27T12:00:00Z")
    )
    private static let articleItem = makeSample(
        id: 102,
        type: .article,
        source: "Stratechery",
        title: "The vertical integration of inference silicon and cloud compilers",
        publishedAt: ServerDate.parse("2026-12-24T14:00:00Z")
    )
    private static let podcastItem = makeSample(
        id: 103,
        type: .podcast,
        source: "Acquired",
        title: "How TSMC built an insurmountable lead in leading-edge lithography",
        publishedAt: ServerDate.parse("2026-12-18T08:00:00Z")
    )
    private static let undatedItem = makeSample(
        id: 104,
        type: .article,
        source: "Example Press",
        title: "An essay without an upstream publication timestamp",
        publishedAt: nil
    )

    var body: some View {
        ContentDetailSwipeContainer(
            currentIndex: currentIndex,
            contentIds: [101, 102, 103],
            surfaceName: "e2e_detail_swipe",
            edgeWidth: DetailDesign.edgeNavigationSwipeWidth,
            onDismiss: allowsDismiss ? onDismiss : nil,
            onNext: {
                if currentIndex < 2 {
                    currentIndex += 1
                }
            }
        ) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    FloatingBackButton(style: .surface, action: onDismiss)
                    Text("depth-\(depth)-index-\(currentIndex)")
                        .font(.appCaption)
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .accessibilityIdentifier("e2e.detail_swipe.state")
                    Spacer(minLength: 0)
                    if let onOpenNested {
                        Button("More coverage") {
                            onOpenNested()
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("e2e.detail_swipe.open_nested")
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 16)
                .padding(.top, 2)
                .padding(.bottom, 4)
                .background(Color.surfacePrimary.ignoresSafeArea(edges: .top))

                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        headerCard(Self.newsItem, tag: "News")
                        headerCard(Self.articleItem, tag: "Article")
                        headerCard(Self.podcastItem, tag: "Podcast")
                        headerCard(Self.undatedItem, tag: "Undated")
                    }
                    .padding(.bottom, 32)
                }
                .textSelection(.enabled)
            }
            .overlay(alignment: .topLeading) {
                GeometryReader { _ in
                    EmptyView()
                }
                .readsSideStatusGutter($statusGutter)
            }
        }
        .background(Color.surfacePrimary.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func headerCard(_ item: ContentDetail, tag: String) -> some View {
        DetailHeroHeader(
            content: item,
            showsPodcastPlaybackControls: false,
            trailingInset: 0,
            topPadding: 8
        ) {
            DetailActionBar(
                content: item,
                externalURL: URL(string: item.url),
                canShowReader: true,
                isLoadingReaderBody: false,
                isConverting: false,
                supportsPodcastAudio: item.contentType == .podcast,
                isPodcastAudioLoading: false,
                isPodcastAudioActive: false,
                podcastAudioAccessibilityLabel: "Play episode",
                onShare: {},
                readerTransitionNamespace: nil,
                onOpenReader: {},
                onDownloadMore: {},
                onConvertLinkedArticle: {},
                onToggleKnowledgeSave: {},
                isLookingUpDeck: false,
                onDeck: {},
                onPodcastAudio: {},
                onPodcastAudioSpeed: { _ in },
                onStartChat: {}
            )
        } podcastPlaybackControls: {
            EmptyView()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("e2e.detail_header.\(tag.lowercased())")
    }

    private static func makeSample(
        id: Int,
        type: APIContentType,
        source: String,
        title: String,
        publishedAt: Date?
    ) -> ContentDetail {
        ContentDetail(
            api: APIContentDetailResponse(
                id: id,
                contentType: type,
                url: "https://example.com/\(id)",
                sourceUrl: nil,
                discussionUrl: nil,
                title: title,
                displayTitle: title,
                source: source,
                status: .completed,
                errorMessage: nil,
                retryCount: 0,
                metadata: [:],
                createdAt: ServerDate.parse("2026-12-27T16:00:00Z")!,
                updatedAt: nil,
                processedAt: ServerDate.parse("2026-12-27T16:05:00Z")!,
                checkedOutBy: nil,
                checkedOutAt: nil,
                publicationDate: publishedAt,
                summary: nil,
                shortSummary: nil,
                summaryKind: nil,
                summaryVersion: nil,
                structuredSummary: nil,
                longformArtifact: nil,
                feedPreview: nil,
                artifactType: nil,
                previewBullets: nil,
                reasonToRead: nil,
                fullMarkdown: nil,
                bodyKind: nil,
                bodyFormat: nil,
                newsArticleUrl: nil,
                newsDiscussionUrl: nil,
                newsKeyPoints: nil,
                newsSummary: nil,
                imageUrl: nil,
                thumbnailUrl: nil,
                detectedFeed: nil
            )
        )
    }
}
#endif
