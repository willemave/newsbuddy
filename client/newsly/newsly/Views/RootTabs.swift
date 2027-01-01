//
//  RootTabs.swift
//  newsly
//

import os.log
import SwiftUI

private let rootTabLogger = Logger(subsystem: "com.newsly", category: "ContentView")

private func pushBriefingContentDetail(
    _ route: ContentDetailRoute,
    path: Binding<[ContentDetailRoute]>
) {
    guard path.wrappedValue.isEmpty else {
        rootTabLogger.info(
            "[Navigation] ignoredDuplicatePush tab=briefing contentId=\(route.contentId, privacy: .public) activePathCount=\(path.wrappedValue.count, privacy: .public)"
        )
        return
    }

    rootTabLogger.info(
        "[Navigation] pushDetail tab=briefing contentId=\(route.contentId, privacy: .public) type=\(route.contentType.rawValue, privacy: .public) idsCount=\(route.allContentIds.count, privacy: .public) pathCountBefore=\(path.wrappedValue.count, privacy: .public)"
    )
    path.wrappedValue.append(route)
}

struct BriefingTab: View {
    /// Typed and at most one deep: the pushed detail is the Briefing
    /// selection, shared with the open-display layout's detail pane.
    @Binding var path: [ContentDetailRoute]
    let scrollToTopRequest: Int
    @Namespace private var contentTransitionNamespace
    let viewModel: BriefingViewModel
    let readStateCache: ReadStateCache
    let contentTextSize: DynamicTypeSize
    let dependencyFactory: RootDependencyFactory
    var showsTierAndListenChrome = true
    var onSourceMutation: () -> Void = {}
    var onOpenSettings: () -> Void = {}

    var body: some View {
        NavigationStack(path: $path) {
            BriefingView(
                viewModel: viewModel,
                playbackService: dependencyFactory.narrationPlaybackService,
                scrollToTopRequest: scrollToTopRequest,
                contentTextSize: contentTextSize,
                contentTransitionNamespace: contentTransitionNamespace,
                showsTierAndListenChrome: showsTierAndListenChrome,
                onOpenContent: pushDetail,
                onSourceMutation: onSourceMutation,
                onOpenSettings: onOpenSettings
            )
                .withContentDetailRoute(
                    readStateCache: readStateCache,
                    contentTextSize: contentTextSize,
                    contentTransitionNamespace: contentTransitionNamespace
                )
        }
        .toolbar(.hidden, for: .tabBar)
    }

    private func pushDetail(_ route: ContentDetailRoute) {
        pushBriefingContentDetail(route, path: $path)
    }
}

struct KnowledgeTab: View {
    @Binding var path: NavigationPath
    let scrollToTopRequest: Int
    let isSelectedRootTab: Bool
    @Namespace private var chatTransitionNamespace
    let viewModel: KnowledgeTimelineViewModel
    let readStateCache: ReadStateCache
    let contentTextSize: DynamicTypeSize
    let dependencyFactory: RootDependencyFactory
    var showsHeaderActions = true
    let onOpenSettings: () -> Void
    let onSelectSession: (ChatSessionRoute) -> Void

    var body: some View {
        NavigationStack(path: $path) {
            KnowledgeView(
                scrollToTopRequest: scrollToTopRequest,
                isVisible: isSelectedRootTab && path.isEmpty,
                onSelectContent: pushContent,
                onSelectSession: onSelectSession,
                onSearch: { path.append(KnowledgeSearchRoute()) },
                onOpenSettings: onOpenSettings,
                viewModel: viewModel,
                contentTextSize: contentTextSize,
                chatTransitionNamespace: chatTransitionNamespace,
                showsHeaderActions: showsHeaderActions
            )
            .navigationDestination(for: KnowledgeSearchRoute.self) { _ in
                KnowledgeSearchView(
                    onSelectContent: pushContent,
                    viewModel: dependencyFactory.makeContentListViewModel(
                        readStateCache: readStateCache
                    )
                )
            }
            .withContentRoutes(
                path: $path,
                readStateCache: readStateCache,
                contentTextSize: contentTextSize,
                chatTransitionNamespace: chatTransitionNamespace,
                allowsChatHistory: true,
                chatHistoryViewModel: viewModel.chats
            )
        }
        .toolbar(.hidden, for: .tabBar)
    }

    private func pushContent(_ route: ContentDetailRoute) {
        path.append(route)
    }
}

struct RootCompactTabBarInset: View {
    let selectedTab: RootTab
    let briefingTitle: String
    let isVisible: Bool
    /// Read here rather than at the root, so condensing re-renders only the bar.
    let minimizer: RootTabBarMinimizer
    let onSelect: (RootTab) -> Void

    var body: some View {
        if isVisible {
            CompactTabBar(
                items: items,
                selection: selectedTab,
                isMinimized: minimizer.isMinimized,
                onSelect: onSelect
            )
            .background { bottomEdgeFade }
        }
    }

    /// A short, faint fade hugging the bottom screen edge so text settles into
    /// the home-indicator area; everything above it stays readable through the
    /// glass bar.
    private var bottomEdgeFade: some View {
        LinearGradient(
            colors: [Color.surfacePrimary.opacity(0), Color.surfacePrimary.opacity(0.75)],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 24)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }

    private var items: [CompactTabBar.Item] {
        [
            CompactTabBar.Item(
                tab: .briefing,
                label: briefingTitle,
                icon: "newspaper",
                accessibilityIdentifier: "tab.briefing"
            ),
            CompactTabBar.Item(
                tab: .knowledge,
                label: "Knowledge",
                icon: "books.vertical.fill",
                accessibilityIdentifier: "tab.knowledge"
            ),
        ]
    }
}
