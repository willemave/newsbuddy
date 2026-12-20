//
//  ContentDetailView.swift
//  newsly
//
//  Created by Assistant on 7/8/25.
//

import SwiftUI
import os.log

private let detailLogger = Logger(subsystem: "com.newsly", category: "ContentDetailView")

private struct ContentDetailOwnedModels {
    let viewModel: ContentDetailViewModel
    let chatCoordinator: DetailChatCoordinator
    let podcastAudioController: PodcastAudioController
    let discussionCoordinator: DiscussionSummaryCoordinator
}

struct ContentDetailView: View {
    @Environment(ActiveChatSessionManager.self) private var activeChatSessionManager
    @Environment(RootDependencyFactory.self) private var dependencyFactory

    private let contentId: Int
    private let contentType: APIContentType?
    private let allContentIds: [Int]
    private let navigationSurface: ContentDetailNavigationSurface
    private let initialScrollTarget: ContentDetailScrollTarget?
    private let readStateCache: ReadStateCache

    @State private var ownedModels: ContentDetailOwnedModels?

    init(
        contentId: Int,
        contentType: APIContentType? = nil,
        allContentIds: [Int] = [],
        navigationSurface: ContentDetailNavigationSurface = .direct,
        initialScrollTarget: ContentDetailScrollTarget? = nil,
        readStateCache: ReadStateCache
    ) {
        self.contentId = contentId
        self.contentType = contentType
        self.allContentIds = allContentIds
        self.navigationSurface = navigationSurface
        self.initialScrollTarget = initialScrollTarget
        self.readStateCache = readStateCache
    }

    var body: some View {
        Group {
            if let ownedModels {
                ContentDetailContentView(
                    contentId: contentId,
                    contentType: contentType,
                    allContentIds: allContentIds,
                    navigationSurface: navigationSurface,
                    initialScrollTarget: initialScrollTarget,
                    viewModel: ownedModels.viewModel,
                    chatCoordinator: ownedModels.chatCoordinator,
                    podcastAudioController: ownedModels.podcastAudioController,
                    discussionCoordinator: ownedModels.discussionCoordinator,
                    dependencyFactory: dependencyFactory
                )
            } else {
                ContentDetailSkeletonView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Color.surfacePrimary.ignoresSafeArea())
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationBarBackButtonHidden(true)
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
            }
        }
        .onAppear {
            guard ownedModels == nil else { return }
            ownedModels = ContentDetailOwnedModels(
                viewModel: dependencyFactory.makeContentDetailViewModel(
                    contentId: contentId,
                    contentType: contentType,
                    readStateCache: readStateCache
                ),
                chatCoordinator: dependencyFactory.makeDetailChatCoordinator(
                    chatSessionManager: activeChatSessionManager
                ),
                podcastAudioController: dependencyFactory.makePodcastAudioController(),
                discussionCoordinator: dependencyFactory.makeDiscussionSummaryCoordinator()
            )
        }
    }
}

private struct ContentDetailContentView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private static let scrollChromeStep: CGFloat = 4

    @Namespace private var readerTransitionNamespace
    private let navigationContext: ContentDetailNavigationContext
    private var initialContentId: Int { navigationContext.initialContentId }
    private var initialContentType: APIContentType? { navigationContext.initialContentType }
    private var allContentIds: [Int] { navigationContext.contentIds }
    private let viewModel: ContentDetailViewModel
    private let chatCoordinator: DetailChatCoordinator
    private let podcastAudioController: PodcastAudioController
    private let discussionCoordinator: DiscussionSummaryCoordinator
    private let dependencyFactory: RootDependencyFactory
    @Environment(AttachedChatController.self) private var attachedChat
    @Environment(\.attachedChatHost) private var attachedChatHost
    @Environment(\.isDetailPaneRoot) private var isDetailPaneRoot
    @Environment(\.isInOpenDisplayPane) private var isInOpenDisplayPane
    @Environment(\.uprightPaneActions) private var uprightPaneActions
    @Environment(\.onDetailVisibleContentChange) private var onDetailVisibleContentChange
    /// A chat requested from inside a sheet waits for that sheet to finish
    /// dismissing, because only one sheet can present from a host at a time.
    @State private var pendingChatRoute: ChatSessionRoute?
    /// The closed Duo's status column, when the device has one.
    @State private var statusGutter: SideStatusGutter?
    @Environment(AppLifecycle.self) private var lifecycle
    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int
    // Navigation skipping state
    @State private var didTriggerNavigation: Bool = false
    @State private var navigationDirection: Int = 0 // +1 next, -1 previous
    // Convert button state
    @State private var isConverting: Bool = false
    // Modal presentation state
    @State private var activeSheet: DetailSheetDestination?
    @State private var pendingSheetDestination: DetailSheetDestination?
    @State private var pendingShareOption: ShareContentOption?
    @State private var activeAlert: ViewAlert?
    @State private var activeReaderContent: ContentDetail?
    @State private var deckReader: LearningDeckReaderDestination?
    @State private var deckLookupTask: Task<Void, Never>?
    @State private var showsDeckLookupError = false
    @State private var activeBrowserDestination: BrowserDestination?
    @State private var pendingScrollTarget: ContentDetailScrollTarget?
    @State private var detailScrollOffsetY: CGFloat = 0
    @State private var handledActivationGeneration: UInt64?
    // Transcript/Full Article collapsed state
    @State private var isTranscriptExpanded: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(
        contentId: Int,
        contentType: APIContentType? = nil,
        allContentIds: [Int] = [],
        navigationSurface: ContentDetailNavigationSurface = .direct,
        initialScrollTarget: ContentDetailScrollTarget? = nil,
        viewModel: ContentDetailViewModel,
        chatCoordinator: DetailChatCoordinator,
        podcastAudioController: PodcastAudioController,
        discussionCoordinator: DiscussionSummaryCoordinator,
        dependencyFactory: RootDependencyFactory
    ) {
        let context = ContentDetailNavigationContext(
            initialContentId: contentId,
            initialContentType: contentType,
            contentIds: allContentIds,
            surface: navigationSurface,
            initialScrollTarget: initialScrollTarget
        )
        self.navigationContext = context
        self.viewModel = viewModel
        self.chatCoordinator = chatCoordinator
        self.podcastAudioController = podcastAudioController
        self.discussionCoordinator = discussionCoordinator
        self.dependencyFactory = dependencyFactory
        self._currentIndex = State(initialValue: context.initialIndex)
        self._pendingScrollTarget = State(initialValue: context.initialScrollTarget)
    }
    
    var body: some View {
        ContentDetailSwipeContainer(
            currentIndex: currentIndex,
            contentIds: allContentIds,
            surfaceName: navigationSurfaceName,
            edgeWidth: DetailDesign.edgeNavigationSwipeWidth,
            topHitExclusionHeight: DetailDesign.edgeNavigationTopExclusionHeight,
            onDismiss: isDetailPaneRoot ? nil : { dismiss() },
            onNext: navigateToNext,
            onPrevious: navigateToPrevious
        ) {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(spacing: 0) {
                        if viewModel.isLoading {
                            ContentDetailSkeletonView()
                                .frame(minHeight: 400)
                        } else if let error = viewModel.errorMessage {
                            ErrorView(message: error) {
                                Task { await viewModel.loadContent() }
                            }
                            .frame(minHeight: 400)
                        } else if let content = viewModel.content {
                            VStack(alignment: .leading, spacing: 0) {
                                // Parallax hero header (image + title + action bar)
                                heroHeader(content: content, scrollProxy: scrollProxy)

                                // Below the hero, text stays clear of the
                                // closed Duo's status column and caps at the
                                // canonical reading width on wide viewports.
                                VStack(alignment: .leading, spacing: 0) {
                                    HairlineRule(
                                        leadingInset: DetailDesign.horizontalPadding,
                                        trailingInset: DetailDesign.horizontalPadding
                                    )

                                    // Chat status banner (inline, under header)
                                    if let activeSession = chatCoordinator.activeSession(for: content) {
                                        ChatStatusBanner(
                                            session: activeSession,
                                            onTap: {
                                                openActiveChatSession(activeSession, content: content)
                                            },
                                            onDismiss: {
                                                chatCoordinator.markSessionViewed(sessionId: activeSession.id)
                                            },
                                            style: .inline
                                        )
                                        .padding(.horizontal, DetailDesign.horizontalPadding)
                                        .padding(.top, 12)
                                    }

                                    DetailContentSections(
                                        content: content,
                                        contentBodyText: viewModel.contentBody?.text,
                                        inlineDiscussion: discussionCoordinator.inlineSummaryPayload(for: content),
                                        isSubscribingToFeed: viewModel.isSubscribingToFeed,
                                        feedSubscriptionSuccess: viewModel.feedSubscriptionSuccess,
                                        feedSubscriptionSuccessMessage: viewModel.feedSubscriptionSuccessMessage,
                                        feedSubscriptionError: viewModel.feedSubscriptionError,
                                        isTranscriptExpanded: $isTranscriptExpanded,
                                        startTopicSession: { topic in
                                            try await chatCoordinator.startTopicSession(
                                                content: content,
                                                topic: topic
                                            )
                                        },
                                        onSummaryAppear: { section, bulletPointCount, insightCount in
                                            logSummarySection(
                                                content: content,
                                                section: section,
                                                bulletPointCount: bulletPointCount,
                                                insightCount: insightCount
                                            )
                                        },
                                        onSubscribeToDetectedFeed: {
                                            Task { await viewModel.subscribeToDetectedFeed() }
                                        },
                                        onOpenURL: openInAppBrowser,
                                        linkStateForLink: { viewModel.relevantLinkReadLaterState(for: $0) },
                                        onAddRelevantLink: { link in
                                            Task { await viewModel.addRelevantLinkToReadLater(link) }
                                        },
                                        onDigDeeper: { selectedText in
                                            startReaderDigDeeper(
                                                selectedText: selectedText,
                                                content: content
                                            )
                                        },
                                        onSelectRelatedNews: isDetailPaneRoot ? { relatedId in
                                            Task {
                                                viewModel.updateContentId(relatedId, contentType: .news)
                                                await viewModel.loadContent()
                                                onDetailVisibleContentChange?(relatedId)
                                            }
                                        } : nil
                                    )

                                    // Bottom spacing
                                    Spacer()
                                        .frame(height: 40)
                                }
                                .readingWidth()
                                .padding(.trailing, statusGutter?.width ?? 0)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            ContentDetailSkeletonView()
                                .frame(minHeight: 400)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .coordinateSpace(name: "detailScroll")
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    Self.scrollChromeOffset(for: geometry.contentOffset.y)
                } action: { _, offsetY in
                    detailScrollOffsetY = offsetY
                }
                .scrollClipDisabled()
                .textSelection(.enabled)
                .task(id: viewModel.content?.id) {
                    await Task.yield()
                    await requestInitialCommentsScrollIfNeeded(scrollProxy: scrollProxy)
                }
                .overlay(alignment: .topLeading) {
                    GeometryReader { proxy in
                        if !isDetailPaneRoot {
                            if let gutter = statusGutter {
                                // Closed Duo: back and the content actions
                                // stack in the status column, below the
                                // clock, off the reading area.
                                VStack(spacing: 12) {
                                    floatingBackButton(style: .surface)
                                        .scaleEffect(floatingBackScale)
                                    if let content = viewModel.content {
                                        actionBar(content: content, axis: .vertical, scrollProxy: scrollProxy)
                                    }
                                }
                                .placedInSideStatusGutter(gutter)
                            } else {
                                floatingBackButton(style: hasHeroImage && heroScrolledClearProgress < 0.5 ? .imageOverlay : .surface)
                                    .scaleEffect(floatingBackScale)
                                    .padding(.leading, 16)
                                    .padding(.top, floatingBackTopPadding(for: proxy))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            }
                        } else if let uprightPaneActions {
                            // Where the floating back button sits on a phone.
                            UprightPaneControls(actions: uprightPaneActions)
                                .padding(.leading, 16)
                                .padding(.top, floatingBackTopPadding(for: proxy))
                        }
                    }
                    .readsSideStatusGutter($statusGutter)
                }
            }
        }
        .ignoresSafeArea(edges: ignoredSafeAreaEdges)
        .background(Color.surfacePrimary.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        // Hide the main tab bar while viewing details
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            detailLogger.info(
                "[DetailNavigation] appear surface=\(navigationSurfaceName, privacy: .public) contentId=\(contentIdLogValue(at: currentIndex), privacy: .public) index=\(currentIndex, privacy: .public) idsCount=\(allContentIds.count, privacy: .public)"
            )
        }
        .task(id: currentIndex) {
            guard let idToLoad = contentId(at: currentIndex, context: "load") else { return }
            viewModel.updateContentId(idToLoad, contentType: initialContentType)
            await viewModel.loadContent()
        }
        .onChange(of: lifecycle.phase, initial: true) { _, newPhase in
            handleLifecyclePhase(newPhase)
        }
        .onChange(of: currentIndex) { _, newIndex in
            pendingScrollTarget = nil
            cancelDeckLookup()
            if let contentId = contentId(at: newIndex, context: "visible") {
                onDetailVisibleContentChange?(contentId)
            }
        }
        .onChange(of: viewModel.content?.id) { oldValue, newValue in
            if let oldValue, oldValue != newValue {
                podcastAudioController.stopIfSpeaking(forContentId: oldValue)
            }
            guard newValue != nil, let content = viewModel.content else {
                discussionCoordinator.reset()
                return
            }
            discussionCoordinator.reset()
            logSummarySnapshot(content: content, context: "content_change")
            if pendingScrollTarget != .comments && content.contentType == .news {
                Task {
                    await discussionCoordinator.loadStoredSummary(
                        for: content,
                        currentContentId: viewModel.content?.id
                    )
                }
            }
        }
        // If user is navigating (chevrons or swipe), skip items that were already read.
        // Keyed on the loaded content id rather than `wasAlreadyReadWhenLoaded`: two
        // consecutive already-read podcasts leave the read flag true->true, which emits
        // no onChange, so the cascade would otherwise stall on the first read item.
        .onChange(of: viewModel.content?.id) { _, newId in
            guard newId != nil else { return }
            guard didTriggerNavigation, viewModel.content?.contentType == .podcast else { return }
            if viewModel.wasAlreadyReadWhenLoaded {
                let nextIndex = currentIndex + navigationDirection
                guard nextIndex >= 0 && nextIndex < allContentIds.count else {
                    // Reached the end; stop skipping further
                    didTriggerNavigation = false
                    navigationDirection = 0
                    return
                }
                currentIndex = nextIndex
                // Keep didTriggerNavigation/navigationDirection to allow cascading skips
            } else {
                // Landed on an unread item; reset navigation flags
                didTriggerNavigation = false
                navigationDirection = 0
            }
        }
        .onDisappear {
            detailLogger.info(
                "[DetailNavigation] disappear surface=\(navigationSurfaceName, privacy: .public) contentId=\(contentIdLogValue(at: currentIndex), privacy: .public) index=\(currentIndex, privacy: .public)"
            )
            podcastAudioController.stopIfSpeaking(forContentId: viewModel.content?.id)
            viewModel.suspendAutomaticReads()
            cancelDeckLookup()
        }
        .alert(item: $activeAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .cancel(Text("OK"))
            )
        }
        .alert("Learning Deck", isPresented: $showsDeckLookupError) {
            Button("Try Again") {
                if let content = viewModel.content {
                    openDeckAction(for: content)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Couldn't look up the Learning Deck.")
        }
        .sheet(item: $activeSheet, onDismiss: {
            chatCoordinator.chatError = nil
            if let route = pendingChatRoute {
                pendingChatRoute = nil
                attachedChat.present(route, host: attachedChatHost)
                return
            }
            guard !presentPendingSheetIfNeeded() else { return }
            presentPendingShareIfNeeded()
        }) {
            sheetContent(for: $0)
        }
        .fullScreenCover(item: $activeReaderContent, onDismiss: {
            // A chat dug from the reader stays open over the detail.
            attachedChat.move(from: .reader, to: attachedChatHost)
        }) { content in
            ArticleReaderView(
                content: content,
                articleBody: viewModel.readerBody,
                isLoading: viewModel.isLoadingReaderBody,
                errorMessage: viewModel.readerErrorMessage,
                showsReaderText: viewModel.canShowReader(for: content),
                onRetry: {
                    Task { await viewModel.loadReaderBody(for: content, force: true) }
                },
                onDigDeeper: { selectedText in
                    startReaderDigDeeper(
                        selectedText: selectedText,
                        content: content,
                        host: .reader
                    )
                }
            )
            .attachedChatHost(.reader, controller: attachedChat)
            .task(id: content.id) {
                await viewModel.loadReaderBody(for: content)
            }
            .contentZoomNavigationTransition(id: content.id, namespace: readerTransitionNamespace)
        }
        .fullScreenCover(item: $deckReader) { destination in
            LearningDeckReaderView(
                deck: destination.deck,
                viewerURL: destination.url,
                onClose: { deckReader = nil }
            )
            .ignoresSafeArea(.container)
        }
        .fullScreenCover(item: $activeBrowserDestination) { destination in
            SafariView(url: destination.url)
                .ignoresSafeArea()
        }
    }

    private func handleLifecyclePhase(_ phase: AppLifecycle.Phase) {
        switch phase {
        case .inactive:
            break
        case .background:
            viewModel.suspendAutomaticReads()
        case .active:
            // A first load cancelled by backgrounding never resumes on its
            // own; without this the skeleton stays up after returning.
            if viewModel.needsInitialLoad {
                Task { await viewModel.loadContent() }
            }
            guard let generation = lifecycle.activation?.generation else { return }
            guard let previousGeneration = handledActivationGeneration else {
                handledActivationGeneration = generation
                return
            }
            guard generation != previousGeneration else { return }
            handledActivationGeneration = generation
            Task {
                async let revalidation: Void = viewModel.revalidateContent()
                async let readerResume: Void = viewModel.resumeReaderBodyIfNeeded(
                    for: activeReaderContent
                )
                _ = await (revalidation, readerResume)
            }
        }
    }

    private func podcastPlaybackControls(for content: ContentDetail) -> some View {
        NarrationPlaybackControlRow(
            playbackService: podcastAudioController.playbackService,
            target: podcastAudioController.target(for: content),
            isPreparing: podcastAudioController.isLoading(for: content),
            onTogglePlayback: {
                Task { await handlePodcastAudio(for: content) }
            }
        )
        .accessibilityIdentifier("content.audio.podcast.controls")
    }

    @MainActor
    private func handlePodcastAudio(
        for content: ContentDetail,
        rate: Float? = nil
    ) async {
        do {
            try await podcastAudioController.handleAudio(
                for: content,
                currentContentId: viewModel.content?.id,
                rate: rate
            )
        } catch {
            activeAlert = ViewAlert(
                title: "Audio",
                message: "Failed to load podcast audio: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Parallax Hero Header
    private func contentId(at index: Int, context: String) -> Int? {
        guard let contentId = navigationContext.contentId(at: index) else {
            detailLogger.error(
                "[DetailNavigation] invalidContentIndex context=\(context, privacy: .public) surface=\(navigationSurfaceName, privacy: .public) index=\(index, privacy: .public) idsCount=\(allContentIds.count, privacy: .public)"
            )
            return nil
        }
        return contentId
    }

    private func contentIdLogValue(at index: Int) -> String {
        guard let contentId = navigationContext.contentId(at: index) else { return "invalid" }
        return String(contentId)
    }

    private var hasHeroImage: Bool {
        guard let content = viewModel.content,
              let imageUrlString = content.imageUrl,
              !imageUrlString.isEmpty,
              content.contentType != .news,
              ServerImageURL.resolve(imageUrlString) != nil else {
            return false
        }
        return true
    }

    @ViewBuilder
    private func heroHeader(content: ContentDetail, scrollProxy: ScrollViewProxy) -> some View {
        DetailHeroHeader(
            content: content,
            reduceMotion: reduceMotion,
            showsPodcastPlaybackControls: podcastAudioController.shouldShowControls(for: content),
            trailingInset: statusGutter?.width ?? 0
        ) { overlaid in
            // The closed Duo's status column holds the actions instead.
            if statusGutter == nil {
                actionBar(content: content, overlaid: overlaid, scrollProxy: scrollProxy)
            }
        } podcastPlaybackControls: {
            podcastPlaybackControls(for: content)
        }
    }

    /// Darkened glass while it sits on hero art; surface glass once the art
    /// has scrolled out from under it, or in the closed Duo's status column.
    /// Glass carries its own contrast, so the button never fades.
    private func floatingBackButton(style: FloatingBackButton.Style) -> some View {
        FloatingBackButton(style: style) {
            detailLogger.info(
                "[DetailNavigation] backButtonTapped surface=\(navigationSurfaceName, privacy: .public) contentId=\(contentIdLogValue(at: currentIndex), privacy: .public) index=\(currentIndex, privacy: .public)"
            )
            dismiss()
        }
    }

    /// How far the hero has scrolled clear of the top, 0 to 1. The back button
    /// leaves its darkened image glass past halfway. Text-only views start at 1.
    private var heroScrolledClearProgress: Double {
        guard hasHeroImage else { return 1 }
        let distance = DetailDesign.heroScrolledClearEndOffset - DetailDesign.heroScrolledClearStartOffset
        guard distance > 0 else { return 1 }
        let raw = (detailScrollOffsetY - DetailDesign.heroScrolledClearStartOffset) / distance
        return Double(min(max(raw, 0), 1))
    }

    private var floatingBackScale: CGFloat {
        let progress = floatingBackReductionProgress
        return 1 - progress * (1 - DetailDesign.floatingBackMinimumScale)
    }

    private var floatingBackReductionProgress: CGFloat {
        guard hasHeroImage else { return 0 }
        let distance = DetailDesign.floatingBackFadeEndOffset - DetailDesign.floatingBackFadeStartOffset
        guard distance > 0 else { return 1 }
        let raw = (detailScrollOffsetY - DetailDesign.floatingBackFadeStartOffset) / distance
        return min(max(raw, 0), 1)
    }

    private static func scrollChromeOffset(for rawOffset: CGFloat) -> CGFloat {
        let maximumRelevantOffset = max(
            DetailDesign.heroScrolledClearEndOffset,
            DetailDesign.floatingBackFadeEndOffset
        )
        let boundedOffset = min(max(rawOffset, 0), maximumRelevantOffset)
        return (boundedOffset / scrollChromeStep).rounded(.down) * scrollChromeStep
    }

    private func floatingBackTopPadding(for proxy: GeometryProxy) -> CGFloat {
        if hasHeroImage {
            let fallbackTopInset: CGFloat = 56
            return max(proxy.safeAreaInsets.top, fallbackTopInset) + 8
        }

        return DetailDesign.textOnlyBackButtonTopPadding
    }

    // MARK: - Modern Action Bar (Minimal, Twitter-inspired)
    @ViewBuilder
    private func actionBar(
        content: ContentDetail,
        overlaid: Bool = false,
        axis: Axis = .horizontal,
        scrollProxy: ScrollViewProxy
    ) -> some View {
        DetailActionBar(
            content: content,
            overlaid: overlaid,
            externalURL: URL(string: content.url),
            canShowReader: viewModel.canShowReader(for: content),
            isLoadingReaderBody: viewModel.isLoadingReaderBody,
            isConverting: isConverting,
            supportsPodcastAudio: podcastAudioController.supportsAudio(for: content),
            isPodcastAudioLoading: podcastAudioController.isLoading(for: content),
            isPodcastAudioActive: podcastAudioController.isActive(for: content),
            podcastAudioAccessibilityLabel: podcastAudioController.accessibilityLabel(for: content),
            onShare: { activeSheet = .share },
            readerTransitionNamespace: readerTransitionNamespace,
            onOpenReader: { activeReaderContent = content },
            onDownloadMore: { activeSheet = .download },
            onConvertLinkedArticle: {
                Task {
                    isConverting = true
                    await viewModel.saveLinkedArticleAsKnowledge()
                    isConverting = false
                }
            },
            onToggleKnowledgeSave: {
                Task { await viewModel.toggleKnowledgeSave() }
            },
            isLookingUpDeck: deckLookupTask != nil,
            onDeck: { openDeckAction(for: content) },
            onPodcastAudio: {
                Task { await handlePodcastAudio(for: content) }
            },
            onPodcastAudioSpeed: { option in
                Task {
                    await handlePodcastAudio(
                        for: content,
                        rate: option.rate
                    )
                }
            },
            onOpenKnowledgeActions: {
                chatCoordinator.chatError = nil
                activeSheet = .knowledgeActions
            },
            axis: axis
        )
    }

    private func openDeckAction(for content: ContentDetail) {
        guard navigationContext.surface == .savedLibrary else {
            activeSheet = .learningDeckCreate
            return
        }
        guard deckLookupTask == nil,
              navigationContext.contentId(at: currentIndex) == content.id else { return }

        deckLookupTask = Task {
            defer {
                if !Task.isCancelled { deckLookupTask = nil }
            }
            do {
                let decks = try await dependencyFactory.learningDeckService.listDecks().decks
                guard !Task.isCancelled,
                      navigationContext.contentId(at: currentIndex) == content.id else { return }
                guard let deck = BriefingSourceDeckLookup.find(
                    source: .content(content.id),
                    sourceURL: content.url,
                    decks: decks
                ) else {
                    activeSheet = .learningDeckCreate
                    return
                }

                deckReader = LearningDeckReaderDestination(deck: deck, url: nil)
            } catch where ClientFailure.classify(error) == .cancelled {
                return
            } catch {
                guard !Task.isCancelled,
                      navigationContext.contentId(at: currentIndex) == content.id else { return }
                showsDeckLookupError = true
            }
        }
    }

    private func cancelDeckLookup() {
        deckLookupTask?.cancel()
        deckLookupTask = nil
        showsDeckLookupError = false
    }

    // MARK: - Sheets
    @ViewBuilder
    private func sheetContent(for destination: DetailSheetDestination) -> some View {
        switch destination {
        case .share:
            shareSheet
                .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationContentInteraction(.scrolls)
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(24)

        case .download:
            downloadSheet
                .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationContentInteraction(.scrolls)
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(24)

        case .tweet:
            if let content = viewModel.content {
                TweetSuggestionsSheet(
                    contentId: content.id,
                    viewModel: dependencyFactory.makeTweetSuggestionsViewModel()
                )
            }

        case .knowledgeActions:
            if let content = viewModel.content {
                knowledgeActionsSheet(content: content)
                    .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(320), .large])
                    .presentationContentInteraction(.scrolls)
                    .presentationDragIndicator(.hidden)
                    .presentationCornerRadius(24)
            }

        case .learningDeckCreate:
            if let content = viewModel.content {
                LearningDeckContentCreateSheet(
                    content: content,
                    focusRecorder: dependencyFactory.makeLearningDeckFocusRecorder(),
                    learningDeckService: dependencyFactory.learningDeckService,
                    onCreated: { _ in
                        dependencyFactory.toastService.show("Deck started", type: .info, duration: 2)
                    },
                    onNotice: { title, message in
                        activeAlert = ViewAlert(title: title, message: message)
                    }
                )
            }
        }
    }

    private var shareSheet: some View {
        DetailShareSheet(
            onClose: { activeSheet = nil },
            onQueueShare: queueShareContent,
            onOpenTweetSuggestions: {
                pendingSheetDestination = .tweet
                activeSheet = nil
            }
        )
    }

    private func queueShareContent(_ option: ShareContentOption) {
        pendingShareOption = option
        activeSheet = nil
    }

    /// Hero art bleeds under the status bar. In an open-display pane the
    /// detail also runs to the trailing screen edge, under the floating
    /// status bar and camera, instead of stopping at a reserved column.
    /// The closed Duo reserves its status column as a trailing safe area;
    /// the hero and background run under it so the page looks full, and the
    /// text is inset by the column instead.
    private var ignoredSafeAreaEdges: Edge.Set {
        var edges: Edge.Set = hasHeroImage ? .top : []
        if isInOpenDisplayPane || statusGutter != nil { edges.insert(.trailing) }
        return edges
    }

    private func presentPendingSheetIfNeeded() -> Bool {
        guard let destination = pendingSheetDestination else { return false }
        pendingSheetDestination = nil
        activeSheet = destination
        return true
    }

    private func presentPendingShareIfNeeded() {
        guard let option = pendingShareOption else { return }
        pendingShareOption = nil

        DispatchQueue.main.async {
            viewModel.shareContent(option: option)
        }
    }

    // MARK: - Download Sheet
    @ViewBuilder
    private var downloadSheet: some View {
        DetailDownloadSheet(
            onClose: { activeSheet = nil },
            onDownload: { count in
                activeSheet = nil
                Task { await viewModel.downloadMoreFromSeries(count: count) }
            }
        )
    }

    // MARK: - Knowledge Actions Sheet
    @ViewBuilder
    private func knowledgeActionsSheet(content: ContentDetail) -> some View {
        DetailKnowledgeActionsSheet(
            actionError: chatCoordinator.chatError,
            isStartingAction: chatCoordinator.isStartingChat,
            onClose: { activeSheet = nil },
            onStartChat: { startChat(for: content) },
            onCreateLearningDeck: {
                pendingSheetDestination = .learningDeckCreate
                activeSheet = nil
            }
        )
    }

    private func openActiveChatSession(
        _ session: ActiveChatSession,
        content: ContentDetail
    ) {
        openAttachedChat(
            chatCoordinator.chatRoute(sessionId: session.id, content: content)
        )
    }

    private func startChat(for content: ContentDetail) {
        Task {
            let route = await chatCoordinator.startChat(content: content)
            openAttachedChat(route)
        }
    }

    private func startReaderDigDeeper(
        selectedText: String,
        content: ContentDetail,
        host: AttachedChatHost? = nil
    ) {
        Task {
            let route = await chatCoordinator.startReaderDigDeeper(
                selectedText: selectedText,
                content: content,
                visibleContentIds: allContentIds
            )
            openAttachedChat(route, host: host)
        }
    }

    /// Opens the chat attached to this content. From inside a sheet it waits
    /// for that sheet to dismiss; the sheet's `onDismiss` then presents it.
    private func openAttachedChat(_ route: ChatSessionRoute?, host requestedHost: AttachedChatHost? = nil) {
        guard let route else { return }
        // Dig Deeper is async: if the reader closed while the chat was being
        // created, attach to this detail instead of an absent reader.
        let host = requestedHost == .reader && activeReaderContent == nil ? nil : requestedHost
        if activeSheet != nil, host != .reader {
            pendingChatRoute = route
            activeSheet = nil
            return
        }
        attachedChat.present(route, host: host ?? attachedChatHost)
    }

    @MainActor
    private func requestInitialCommentsScrollIfNeeded(scrollProxy: ScrollViewProxy) async {
        guard pendingScrollTarget == .comments,
              let content = viewModel.content else {
            return
        }
        pendingScrollTarget = nil
        await discussionCoordinator.loadStoredSummary(
            for: content,
            currentContentId: viewModel.content?.id
        )
        guard discussionCoordinator.inlineSummaryPayload(for: content) != nil else {
            return
        }
        withAnimation(AppMotion.subtle) {
            scrollProxy.scrollTo(ContentDetailScrollTarget.comments, anchor: .top)
        }
    }

    private func openInAppBrowser(_ url: URL) {
        if activeSheet != nil {
            activeSheet = nil
            DispatchQueue.main.async {
                activeBrowserDestination = BrowserDestination(url: url)
            }
            return
        }
        activeBrowserDestination = BrowserDestination(url: url)
    }

    private func logSummarySnapshot(content: ContentDetail, context: String) {
        let structuredCount = content.structuredSummary?.bulletPoints.count ?? 0
        let interleavedV1Count = content.interleavedSummary?.insights.count ?? 0
        let interleavedV2Count = content.interleavedSummaryV2?.keyPoints.count ?? 0
        let bulletedCount = content.bulletedSummary?.points.count ?? 0
        let editorialCount = content.editorialSummary?.keyPoints.count ?? 0
        detailLogger.info(
            "[ContentDetailView] summary snapshot (\(context)) id=\(content.id) type=\(content.contentType.rawValue, privacy: .public) editorial_v1=\(content.editorialSummary != nil) bulleted_v1=\(content.bulletedSummary != nil) structured=\(content.structuredSummary != nil) interleaved_v1=\(content.interleavedSummary != nil) interleaved_v2=\(content.interleavedSummaryV2 != nil) editorial_key_points=\(editorialCount) bulleted_points=\(bulletedCount) structured_points=\(structuredCount) interleaved_insights=\(interleavedV1Count) interleaved_key_points=\(interleavedV2Count) raw_bullets=\(content.bulletPoints.count)"
        )
    }

    private func logSummarySection(
        content: ContentDetail,
        section: String,
        bulletPointCount: Int,
        insightCount: Int
    ) {
        detailLogger.info(
            "[ContentDetailView] summary section (\(section)) id=\(content.id) type=\(content.contentType.rawValue, privacy: .public) points=\(bulletPointCount) insights=\(insightCount)"
        )
    }

    private var navigationSurfaceName: String {
        navigationContext.surface.rawValue
    }

    private func navigateToNext() {
        guard currentIndex < allContentIds.count - 1 else {
            return
        }
        guard let fromContentId = contentId(at: currentIndex, context: "navigate_next_from"),
              let toContentId = contentId(at: currentIndex + 1, context: "navigate_next_to") else {
            return
        }
        detailLogger.info(
            "[DetailNavigation] navigateNext surface=\(navigationSurfaceName, privacy: .public) fromIndex=\(currentIndex, privacy: .public) toIndex=\(currentIndex + 1, privacy: .public) fromContentId=\(fromContentId, privacy: .public) toContentId=\(toContentId, privacy: .public)"
        )
        didTriggerNavigation = true
        navigationDirection = 1
        currentIndex += 1
    }
    
    private func navigateToPrevious() {
        guard currentIndex > 0 else {
            return
        }
        guard let fromContentId = contentId(at: currentIndex, context: "navigate_previous_from"),
              let toContentId = contentId(at: currentIndex - 1, context: "navigate_previous_to") else {
            return
        }
        detailLogger.info(
            "[DetailNavigation] navigatePrevious surface=\(navigationSurfaceName, privacy: .public) fromIndex=\(currentIndex, privacy: .public) toIndex=\(currentIndex - 1, privacy: .public) fromContentId=\(fromContentId, privacy: .public) toContentId=\(toContentId, privacy: .public)"
        )
        didTriggerNavigation = true
        navigationDirection = -1
        currentIndex -= 1
    }

}
