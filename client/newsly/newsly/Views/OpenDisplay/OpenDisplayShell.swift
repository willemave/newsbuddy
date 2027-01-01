//
//  OpenDisplayShell.swift
//  newsly
//

import SwiftUI
import UIKit

/// The open iPhone Duo layout: a tight icon rail, then the selected tier.
///
/// - News reads in one column centred in the full view. Opening a story
///   moves News to the shared 300 pt sidebar beside the story.
/// - Podcasts, Articles, and Knowledge use the same 300 pt sidebar list with
///   the selected item flush beside it and an interstitial before the first pick.
/// - Nothing overlays content: attached chats take a page of their own.
/// - Held upright, a list and an item share one page; the list slides in
///   over the item on demand.
/// - The status bar and camera float over content; no column is reserved.
///
/// Selection lives above this shell (`ContentView`'s typed Briefing path and
/// Knowledge path, `TabCoordinatorViewModel`, `BriefingViewModel`), so opening
/// or closing the phone swaps shells without losing the item on screen.
struct OpenDisplayShell: View {
    let session: AuthenticatedSession
    @Binding var briefingPath: [ContentDetailRoute]
    @Binding var knowledgePath: NavigationPath
    let contentTextSize: DynamicTypeSize
    let onSourceMutation: () -> Void
    let onOpenSettings: () -> Void
    let onSelectSession: (ChatSessionRoute) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var contentWidth: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    /// The system's fold, in the content area's coordinates (iOS 27.1+).
    @State private var foldFrame: CGRect?
    /// Held upright, an open item fills the page and its list slides in over
    /// it on demand.
    @State private var showsUprightList = false
    @State private var uprightSlideOverDragOffset: CGFloat = 0
    @State private var railMarkAllReadPrompt: BriefingMarkAllReadPrompt?
    @Namespace private var chatTransitionNamespace

    private var tabCoordinator: TabCoordinatorViewModel { session.tabCoordinator }
    private var briefing: BriefingViewModel { session.tabCoordinator.briefingVM }
    private var attachedChat: AttachedChatController { session.attachedChat }

    private var inlineChat: AttachedChatController.Presentation? {
        guard let presentation = attachedChat.presentation, presentation.host == .root else { return nil }
        return presentation
    }

    /// The chat renders only in the visible area. Both areas stay mounted, so
    /// rendering it in each would give one session two live views (two loads,
    /// two polls).
    private func inlineChat(in tab: RootTab) -> AttachedChatController.Presentation? {
        tabCoordinator.selectedTab == tab ? inlineChat : nil
    }

    var body: some View {
        HStack(spacing: 0) {
            OpenDisplayRail(
                briefingItems: briefing.railItems,
                knowledgeItem: .knowledge,
                selection: railSelection,
                player: briefing.railPlayerState,
                onSelect: selectRail,
                onMarkAllRead: requestRailMarkAllRead,
                onSearch: openKnowledgeSearch,
                onOpenSettings: onOpenSettings,
                settingsNeedsAttention: session.xConnectionStore.needsAttention
            )

            divider()

            contentArea
                // The status bar and camera float over content on the open
                // display; no column is reserved for them.
                .ignoresSafeArea(.container, edges: .trailing)
        }
        .background(Color.surfacePrimary.ignoresSafeArea())
        .briefingMarkAllReadAlert(prompt: $railMarkAllReadPrompt, viewModel: briefing)
        // The rail shows Briefing's tiers and badges even when Knowledge is
        // selected, so the index must load without Briefing being active.
        .task {
            await briefing.loadIndexIfNeeded()
        }
    }

    // MARK: Geometry

    /// Both areas stay mounted, as the phone's tabs do, so News keeps its
    /// place while the reader visits Knowledge and back. Only the selected
    /// one is visible, interactive, and read by VoiceOver.
    private var contentArea: some View {
        ZStack {
            briefingArea
                .openDisplayAreaVisibility(tabCoordinator.selectedTab == .briefing)
            knowledgeArea
                .openDisplayAreaVisibility(tabCoordinator.selectedTab == .knowledge)
        }
        .background { OpenDisplayFoldReader(foldFrame: $foldFrame) }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            contentWidth = size.width
            contentHeight = size.height
        }
        // The slide-over list closes once the page shows something else.
        .onChange(of: pageState) { dismissUprightSlideOver() }
        .onChange(of: showsUprightList) { _, isShown in
            if !isShown {
                uprightSlideOverDragOffset = 0
            }
        }
    }

    private struct PageState: Equatable {
        let tab: RootTab
        let briefingPath: [ContentDetailRoute]
        let knowledgePath: NavigationPath
        let chat: AttachedChatController.Presentation?
        let isUpright: Bool
    }

    private var pageState: PageState {
        PageState(
            tab: tabCoordinator.selectedTab,
            briefingPath: briefingPath,
            knowledgePath: knowledgePath,
            chat: attachedChat.presentation,
            isUpright: isUpright
        )
    }

    /// Held upright the display is too narrow for a list and an item side by
    /// side, so they share one page.
    private var isUpright: Bool {
        contentHeight > contentWidth
    }

    private var hingeX: CGFloat? {
        OpenDisplayMetrics.hingeX(foldFrame: foldFrame, contentHeight: contentHeight)
    }

    private func divider() -> some View {
        Rectangle()
            .fill(Color.borderSubtle)
            .frame(width: 1)
            .ignoresSafeArea()
    }

    // MARK: Briefing

    private var isNewsLike: Bool {
        briefing.isNewsTierSelected
    }

    private var arrangement: OpenBriefingArrangement {
        OpenBriefingArrangement.resolve(
            isNewsLike: isNewsLike,
            hasStory: briefingPath.last != nil,
            hasChat: inlineChat(in: .briefing) != nil
        )
    }

    /// News, Podcasts, or Articles in the leading slot, kept mounted across
    /// arrangements so its scroll position survives a story opening.
    private var briefingArea: some View {
        let arrangement = arrangement
        let pane = isUpright ? uprightPane(for: arrangement) : trailingPane(for: arrangement)
        let isNewsObscured = !isUpright && arrangement == .chatBesideStory
        return splitPage(
            hasPane: pane != nil,
            listWidth: leadingWidth(for: arrangement),
            onBack: { briefingPath = [] }
        ) { isListHidden in
            briefingLeading(
                arrangement,
                isNewsObscured: isNewsObscured,
                isReadTrackingSuspended: isNewsObscured || isListHidden
            )
        } pane: {
            if let pane {
                trailingContent(pane, closable: isNewsLike && !isUpright)
            }
        }
        .animation(AppMotion.subtle, value: arrangement)
    }

    /// Upright the page shows one thing beside the list: an attached chat
    /// (closing it returns to its source), else the open item, else nothing,
    /// so the list fills the page.
    private func uprightPane(for arrangement: OpenBriefingArrangement) -> OpenTrailingPane? {
        if arrangement == .chatBesideStory { return .chat }
        let pane = trailingPane(for: arrangement)
        return pane == .interstitial ? nil : pane
    }

    private func briefingLeading(
        _ arrangement: OpenBriefingArrangement,
        isNewsObscured: Bool,
        isReadTrackingSuspended: Bool
    ) -> some View {
        ZStack {
            // A stack only for the empty-state and first-run links
            // ("All News", "Manage sources"); stories open beside it.
            NavigationStack {
                BriefingView(
                    viewModel: briefing,
                    playbackService: session.dependencyFactory.narrationPlaybackService,
                    scrollToTopRequest: tabCoordinator.scrollToTopRequest(for: .briefing),
                    contentTextSize: contentTextSize,
                    layout: briefingLayout(for: arrangement),
                    isReadTrackingSuspended: isReadTrackingSuspended,
                    onOpenContent: openBriefingContent,
                    onSourceMutation: onSourceMutation,
                    onOpenSettings: onOpenSettings
                )
                .extendsToOpenDisplayEdge()
            }
            .environment(\.isInOpenDisplayPane, true)
            .opacity(isNewsObscured ? 0 : 1)
            .allowsHitTesting(!isNewsObscured)
            .accessibilityHidden(isNewsObscured)

            if isNewsObscured, let chat = inlineChat(in: .briefing) {
                chatPane(chat)
            }
        }
    }

    /// Picking a Podcasts or Articles row shows it in place of any chat;
    /// opening a News story keeps the chat beside it (chat | story).
    private func openBriefingContent(_ route: ContentDetailRoute) {
        if !isNewsLike, inlineChat != nil {
            attachedChat.close()
        }
        briefingPath = [route]
        // Also when the pick is the item already open.
        dismissUprightSlideOver()
    }

    private func briefingLayout(for arrangement: OpenBriefingArrangement) -> BriefingLayout {
        switch arrangement {
        case .newsAlone:
            .column(BriefingColumnLayout(readingWidth: OpenDisplayMetrics.newsReadingWidth))
        case .newsBeside, .chatBesideStory:
            .column(BriefingColumnLayout(rowDensity: .compact, selectedSourceKey: selectedBriefingSourceKey))
        case .listBeside:
            .column(BriefingColumnLayout(presentsCardsAsRows: true, rowDensity: .compact, selectedSourceKey: selectedBriefingSourceKey))
        }
    }

    private func leadingWidth(for arrangement: OpenBriefingArrangement) -> CGFloat? {
        switch arrangement {
        case .newsAlone: nil
        case .newsBeside, .chatBesideStory, .listBeside: OpenDisplayMetrics.sidebarWidth
        }
    }

    private func trailingPane(for arrangement: OpenBriefingArrangement) -> OpenTrailingPane? {
        switch arrangement {
        case .newsAlone: nil
        case .newsBeside(let pane), .listBeside(let pane): pane
        case .chatBesideStory: .detail
        }
    }

    @ViewBuilder
    private func trailingContent(_ pane: OpenTrailingPane, closable: Bool) -> some View {
        switch pane {
        case .detail:
            if let route = briefingPath.last {
                briefingDetail(route)
                    .overlay(alignment: .topLeading) {
                        if closable { closeButton }
                    }
            }
        case .chat:
            if let chat = inlineChat(in: .briefing) {
                chatPane(chat)
            }
        case .interstitial:
            briefingInterstitial
        }
    }

    /// News keeps a close control on the story so the reader can return to
    /// News on its own. Steps past a vertical hinge only if the button would
    /// overlap it.
    private var closeButton: some View {
        let paneMinX = OpenDisplayMetrics.sidebarWidth + 1
        let leading: CGFloat
        if let hingeX, hingeX > paneMinX, hingeX < paneMinX + 48 {
            leading = max(hingeX - paneMinX + 12, 14)
        } else {
            leading = 14
        }
        return OpenDisplayPaneButton(
            systemImage: "xmark",
            label: "Close story",
            identifier: "open.story.close"
        ) {
            briefingPath = []
        }
        .padding(.leading, leading - 4)
        .padding(.top, 6)
    }

    // MARK: Split page

    /// The list and the pane beside it. Held wide they sit side by side.
    /// Held upright they share one page: the list fills it until something
    /// opens, then hides under the rail and slides back in over the item from
    /// the list control. One structure for both, so rotating keeps the list's
    /// scroll position and the pane's state. `listWidth` nil lets the list
    /// fill the page. Upright, a detail at the pane's root draws Back
    /// (`onBack`) and list controls; chats and pushed screens keep their own.
    /// `list` learns whether it is hidden.
    private func splitPage<List: View, Pane: View>(
        hasPane: Bool,
        listWidth: CGFloat?,
        onBack: @escaping () -> Void,
        @ViewBuilder list: (_ isHidden: Bool) -> List,
        @ViewBuilder pane: () -> Pane
    ) -> some View {
        let listWidth = hasPane ? listWidth : nil
        let showsSlideOver = isUpright && hasPane && showsUprightList
        let isListHidden = isUpright && hasPane && !showsUprightList
        return ZStack(alignment: .topLeading) {
            if hasPane {
                pane()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(
                        \.uprightPaneActions,
                        isUpright
                            ? UprightPaneActions(back: onBack, showList: { showsUprightList = true })
                            : nil
                    )
                    .padding(.leading, isUpright ? 0 : (listWidth ?? 0) + 1)
                    .accessibilityHidden(showsSlideOver)

                if showsSlideOver {
                    Color.black.opacity(0.25)
                        .ignoresSafeArea()
                        .onTapGesture { dismissUprightSlideOver() }
                        .gesture(
                            UprightSlideOverDismissPanGesture(
                                isEnabled: true,
                                trailingEdgeStripWidth: nil,
                                containerWidth: contentWidth,
                                onChanged: { handleUprightSlideOverDragChanged($0, maxWidth: listWidth ?? OpenDisplayMetrics.sidebarWidth) },
                                onEnded: handleUprightSlideOverDragEnded
                            )
                        )
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("Hide list")
                        .transition(.opacity)
                }
            }

            list(isListHidden)
                .frame(width: listWidth)
                .frame(maxWidth: listWidth == nil ? .infinity : nil, maxHeight: .infinity)
                .background(Color.surfacePrimary.ignoresSafeArea())
                .overlay(alignment: .trailing) {
                    if hasPane { divider().offset(x: 1) }
                }
                // Trailing edge pan recognizer lets the reader swipe the
                // slide-over drawer shut without swallowing taps on trailing
                // buttons (Knowledge composer mic/send, row shortcuts).
                .gesture(
                    UprightSlideOverDismissPanGesture(
                        isEnabled: showsSlideOver,
                        trailingEdgeStripWidth: 28,
                        containerWidth: listWidth ?? OpenDisplayMetrics.sidebarWidth,
                        onChanged: { handleUprightSlideOverDragChanged($0, maxWidth: listWidth ?? OpenDisplayMetrics.sidebarWidth) },
                        onEnded: handleUprightSlideOverDragEnded
                    )
                )
                // Hidden off the leading edge under the rail, which draws
                // above the content.
                .offset(x: isListHidden ? -((listWidth ?? 0) + 1) : (showsSlideOver ? uprightSlideOverDragOffset : 0))
                .opacity(isListHidden ? 0 : 1)
                .allowsHitTesting(!isListHidden)
                .accessibilityHidden(isListHidden)
        }
        .animation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.subtle), value: showsUprightList)
        .animation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.subtle), value: hasPane)
    }

    private func dismissUprightSlideOver() {
        uprightSlideOverDragOffset = 0
        showsUprightList = false
    }

    private func handleUprightSlideOverDragChanged(_ translationX: CGFloat, maxWidth: CGFloat) {
        uprightSlideOverDragOffset = min(max(translationX, -maxWidth), 0)
    }

    private func handleUprightSlideOverDragEnded(
        _ translationX: CGFloat,
        velocityX: CGFloat,
        cancelled: Bool
    ) {
        guard !cancelled else {
            withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.press)) {
                uprightSlideOverDragOffset = 0
            }
            return
        }
        let projected = translationX + velocityX * 0.18
        if translationX <= -56 || projected <= -100 {
            dismissUprightSlideOver()
        } else {
            withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.press)) {
                uprightSlideOverDragOffset = 0
            }
        }
    }

    /// No navigation stack: the detail never pushes, and a UIKit-backed
    /// stack would re-impose the status column's safe area under the pane.
    private func briefingDetail(_ route: ContentDetailRoute) -> some View {
        ContentDetailView(
            contentId: route.contentId,
            contentType: route.contentType,
            // Picking another source replaces paging.
            allContentIds: [route.contentId],
            navigationSurface: route.navigationSurface,
            initialScrollTarget: route.initialScrollTarget,
            readStateCache: session.readStateCache
        )
        .dynamicTypeSize(contentTextSize)
        .environment(\.isDetailPaneRoot, true)
        .environment(\.isInOpenDisplayPane, true)
        .id(route)
    }

    private func chatPane(_ presentation: AttachedChatController.Presentation) -> some View {
        AttachedChatPane(
            presentation: presentation,
            controller: attachedChat,
            presentationStyle: .openDisplayPane
        )
        .dynamicTypeSize(contentTextSize)
        .environment(\.isInOpenDisplayPane, true)
        .background(Color.surfacePrimary.ignoresSafeArea())
    }

    private var briefingInterstitial: OpenDisplayInterstitial {
        let lensKey = briefing.selectedLensKey
        let summary = briefing.selectedLensSummary
        let isPodcasts = summary?.tier == .audio
        let renderModel = lensKey.flatMap { briefing.renderModel(for: $0) }
        let tierProgress = summary.flatMap { lens in
            briefing.firstRun?.tiers.first { $0.tier == lens.tier.rawValue }
        }
        let isShowingFirstRunTierProgress = renderModel?.segments.isEmpty != false
            && tierProgress.map { $0.ready == 0 || $0.processing > 0 || $0.pendingSources > 0 } == true
        if isShowingFirstRunTierProgress {
            return OpenDisplayInterstitial(
                kind: isPodcasts ? .podcasts : .articles,
                meta: nil,
                action: nil
            )
        }
        if let renderModel, renderModel.segments.isEmpty, !renderModel.hasMore {
            return OpenDisplayInterstitial(
                kind: .caughtUp,
                action: .init(title: "Refresh", systemImage: "arrow.clockwise") {
                    Task { await briefing.pullToRefresh() }
                }
            )
        }
        // Loaded unread sources only, to match the unread count beside it.
        let unreadSources = (briefing.selectedLens?.sources ?? []).filter { !$0.read }
        let totalSeconds = unreadSources.reduce(0) { total, source in
            total + (isPodcasts ? (source.durationSeconds ?? 0) : (source.readingMinutes ?? 0) * 60)
        }
        let lensTitle = summary?.title ?? (isPodcasts ? "Podcasts" : "Articles")
        return OpenDisplayInterstitial(
            kind: isPodcasts ? .podcasts : .articles,
            meta: openDisplayInterstitialMeta(
                isPodcasts: isPodcasts,
                unreadCount: summary?.unreadSourceCount ?? 0,
                totalSeconds: totalSeconds
            ),
            action: lensKey.map { key in
                OpenDisplayInterstitial.Action(
                    title: isPodcasts ? "Play the \(lensTitle.lowercased()) briefing" : "Listen to \(lensTitle.lowercased())",
                    systemImage: isPodcasts ? "play.fill" : "headphones"
                ) {
                    Task { await briefing.narrationController.togglePlayback(for: key) }
                }
            }
        )
    }

    /// The source in the pane, matched within the selected lens so news and
    /// content ids that happen to coincide never highlight the wrong row.
    private var selectedBriefingSourceKey: String? {
        guard let route = briefingPath.last else { return nil }
        let wantsNews = route.contentType == .news
        return briefing.selectedLens?.sources.first { source in
            source.id == route.contentId && (source.kind == "news") == wantsNews
        }?.sourceKey
    }

    // MARK: Knowledge

    /// One Knowledge list, as on the phone (saved items, chats, decks), in
    /// the sidebar. The Knowledge navigation stack is the pane beside it, so
    /// global chat routes, search, and detail land there exactly as they push
    /// on compact. Held upright, the list fills the page until something
    /// opens.
    private var knowledgeArea: some View {
        let hasPane = !isUpright || inlineChat(in: .knowledge) != nil || !knowledgePath.isEmpty
        return splitPage(
            hasPane: hasPane,
            listWidth: OpenDisplayMetrics.sidebarWidth,
            onBack: { knowledgePath = NavigationPath() }
        ) { _ in
            knowledgeList
                .environment(\.listRowDensity, hasPane ? .compact : .regular)
        } pane: {
            knowledgeTrailing
        }
    }

    private var knowledgeList: some View {
        KnowledgeView(
            scrollToTopRequest: tabCoordinator.scrollToTopRequest(for: .knowledge),
            isVisible: tabCoordinator.selectedTab == .knowledge,
            onSelectContent: { route in
                closeInlineChat()
                knowledgePath = NavigationPath([route])
                // Also when the pick is the item already open.
                dismissUprightSlideOver()
            },
            onSelectSession: onSelectSession,
            onSearch: openKnowledgeSearch,
            onOpenSettings: onOpenSettings,
            viewModel: session.knowledgeViewModel,
            contentTextSize: contentTextSize,
            chatTransitionNamespace: chatTransitionNamespace,
            showsHeaderActions: false
        )
    }

    @ViewBuilder
    private var knowledgeTrailing: some View {
        if let chat = inlineChat(in: .knowledge) {
            chatPane(chat)
        } else {
            knowledgePane
        }
    }

    private var knowledgePane: some View {
        NavigationStack(path: $knowledgePath) {
            OpenDisplayInterstitial(kind: .knowledge)
                .extendsToOpenDisplayEdge()
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: KnowledgeSearchRoute.self) { _ in
                    KnowledgeSearchView(
                        onSelectContent: { route in knowledgePath.append(route) },
                        viewModel: session.dependencyFactory.makeContentListViewModel(
                            readStateCache: session.readStateCache
                        )
                    )
                }
                .withContentRoutes(
                    path: $knowledgePath,
                    readStateCache: session.readStateCache,
                    contentTextSize: contentTextSize,
                    chatTransitionNamespace: chatTransitionNamespace,
                    allowsChatHistory: true,
                    chatHistoryViewModel: session.knowledgeViewModel.chats
                )
        }
        // Only the pane's first screen drops its back button; anything pushed
        // above it (a search result, chat history) keeps one.
        .environment(\.isDetailPaneRoot, knowledgePath.count <= 1)
        .environment(\.isInOpenDisplayPane, true)
        .ignoresSafeArea(.container, edges: .trailing)
    }

    /// Search opens in the Knowledge pane, from any tier.
    private func openKnowledgeSearch() {
        closeInlineChat()
        knowledgePath = NavigationPath([KnowledgeSearchRoute()])
        if tabCoordinator.selectedTab != .knowledge {
            tabCoordinator.select(.knowledge)
        }
    }

    /// A chat attached to content gives way when the reader picks something
    /// else to look at.
    private func closeInlineChat() {
        if inlineChat != nil { attachedChat.close() }
    }

    // MARK: Rail

    private var railSelection: OpenRailDestination? {
        OpenRailDestination.current(
            selectedTab: tabCoordinator.selectedTab,
            isNewsTierSelected: briefing.isNewsTierSelected,
            selectedLensKey: briefing.selectedLensKey
        )
    }

    /// Writes the root and Briefing owners, so activity, read tracking, and
    /// chat routing behave exactly as on compact. Reselecting the current item
    /// scrolls its list to the top.
    private func requestRailMarkAllRead(lensKey: String) {
        railMarkAllReadPrompt = BriefingMarkAllReadPrompt(lensKey: lensKey, in: briefing)
    }

    private func selectRail(_ destination: OpenRailDestination) {
        let isReselection = destination == railSelection
        // The Briefing tier as it was, even if Knowledge is showing now.
        let previousBriefingDestination = briefing.railSelection
        // An attached chat belongs beside its source; another destination
        // hands it to background tracking.
        if !isReselection {
            closeInlineChat()
        }
        let tab: RootTab
        switch destination {
        case .news:
            if !briefing.isNewsTierSelected { briefing.selectNewsTier() }
            tab = .briefing
        case .lens(let key):
            briefing.selectLens(key: key)
            tab = .briefing
        case .knowledge:
            tab = .knowledge
        }
        // The open item belongs to the tier it came from; another Briefing
        // tier starts at its list or News on its own.
        if tab == .briefing, destination != previousBriefingDestination {
            briefingPath = []
        }
        // `select` bumps scroll-to-top when the tab is already selected, so a
        // different tier inside Briefing switches without that request.
        if tabCoordinator.selectedTab != tab || isReselection {
            tabCoordinator.select(tab)
        }
    }
}

/// Reports the system's vertical fold (the division reserved region) in the
/// local coordinates of the view it backs. Nil before iOS 27.1 or without a
/// fold, which keeps the equal-halves fallback.
struct OpenDisplayFoldReader: View {
    @Binding var foldFrame: CGRect?

    var body: some View {
        GeometryReader { proxy in
            let fold = Self.fold(in: proxy)
            Color.clear
                .onAppear { foldFrame = fold }
                .onChange(of: fold) { _, newFold in foldFrame = newFold }
        }
    }

    static func fold(in proxy: GeometryProxy) -> CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return proxy.reservedRegions(kind: .division, options: .includeInactive).first?.frame
    }
}

private extension View {
    func openDisplayAreaVisibility(_ isVisible: Bool) -> some View {
        opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
    }
}

/// Leftward horizontal pan recognizer for dismissing the upright slide-over
/// drawer without swallowing taps on buttons near the drawer's trailing edge.
private struct UprightSlideOverDismissPanGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let trailingEdgeStripWidth: CGFloat?
    let containerWidth: CGFloat
    let onChanged: (_ translationX: CGFloat) -> Void
    let onEnded: (_ translationX: CGFloat, _ velocityX: CGFloat, _ cancelled: Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(
            converter: converter,
            isEnabled: isEnabled,
            trailingEdgeStripWidth: trailingEdgeStripWidth,
            containerWidth: containerWidth
        )
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.converter = context.converter
        context.coordinator.isEnabled = isEnabled
        context.coordinator.trailingEdgeStripWidth = trailingEdgeStripWidth
        context.coordinator.containerWidth = containerWidth
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translationX = recognizer.translation(in: recognizer.view).x
        let velocityX = recognizer.velocity(in: recognizer.view).x
        switch recognizer.state {
        case .began, .changed:
            onChanged(translationX)
        case .ended:
            onEnded(translationX, velocityX, false)
        case .cancelled, .failed:
            onEnded(translationX, velocityX, true)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var converter: CoordinateSpaceConverter
        var isEnabled: Bool
        var trailingEdgeStripWidth: CGFloat?
        var containerWidth: CGFloat

        init(
            converter: CoordinateSpaceConverter,
            isEnabled: Bool,
            trailingEdgeStripWidth: CGFloat?,
            containerWidth: CGFloat
        ) {
            self.converter = converter
            self.isEnabled = isEnabled
            self.trailingEdgeStripWidth = trailingEdgeStripWidth
            self.containerWidth = containerWidth
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldReceive touch: UITouch
        ) -> Bool {
            guard isEnabled else { return false }
            guard let stripWidth = trailingEdgeStripWidth else { return true }
            let localX = converter.convert(globalPoint: touch.location(in: nil), to: .local).x
            return containerWidth > 0 && localX >= containerWidth - stripWidth
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return false
            }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x < 0 && abs(velocity.x) > abs(velocity.y) * 1.25
        }
    }
}
