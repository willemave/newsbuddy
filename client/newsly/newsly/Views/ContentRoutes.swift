//
//  ContentRoutes.swift
//  newsly
//

import SwiftUI

extension View {
    /// The content detail destination alone, for stacks whose path holds only
    /// `ContentDetailRoute` (the typed Briefing path).
    func withContentDetailRoute(
        readStateCache: ReadStateCache,
        contentTextSize: DynamicTypeSize,
        contentTransitionNamespace: Namespace.ID? = nil
    ) -> some View {
        navigationDestination(for: ContentDetailRoute.self) { route in
            ContentDetailView(
                contentId: route.contentId,
                contentType: route.contentType,
                allContentIds: route.allContentIds,
                navigationSurface: route.navigationSurface,
                initialScrollTarget: route.initialScrollTarget,
                readStateCache: readStateCache
            )
            .dynamicTypeSize(contentTextSize)
            .environment(readStateCache)
            // News rows do not register a matchedTransitionSource, so attaching
            // a zoom transition there causes an orphan zoom instead of the
            // standard iOS horizontal push and interactive pop.
            .contentZoomNavigationTransition(
                id: route.contentId,
                namespace: route.contentType == .news ? nil : contentTransitionNamespace
            )
            // The open-display Knowledge pane replaces its one route when the
            // reader picks another item; without an identity per route the
            // stack keeps the first detail and its state.
            .id(route)
        }
    }

    func withContentRoutes(
        path: Binding<NavigationPath>,
        readStateCache: ReadStateCache,
        contentTextSize: DynamicTypeSize,
        contentTransitionNamespace: Namespace.ID? = nil,
        chatTransitionNamespace: Namespace.ID? = nil,
        allowsChatHistory: Bool = false,
        chatHistoryViewModel: KnowledgeChatViewModel
    ) -> some View {
        withContentDetailRoute(
            readStateCache: readStateCache,
            contentTextSize: contentTextSize,
            contentTransitionNamespace: contentTransitionNamespace
        )
        .navigationDestination(for: ChatSessionRoute.self) { route in
            ChatSessionView(
                route: route,
                onShowHistory: allowsChatHistory
                    ? {
                        path.wrappedValue = NavigationPath()
                        path.wrappedValue.append(SessionHistoryRoute())
                    }
                    : nil,
                onClose: {
                    guard !path.wrappedValue.isEmpty else { return }
                    path.wrappedValue.removeLast()
                }
            )
            .id(route.stableKey)
            .dynamicTypeSize(contentTextSize)
            .contentZoomNavigationTransition(
                id: route.sessionId,
                namespace: route.usesZoomTransition ? chatTransitionNamespace : nil
            )
        }
        .navigationDestination(for: SessionHistoryRoute.self) { _ in
            ChatSessionHistoryView(
                onSelectSession: { route in
                    path.wrappedValue.append(route)
                },
                viewModel: chatHistoryViewModel,
                chatTransitionNamespace: chatTransitionNamespace
            )
            .dynamicTypeSize(contentTextSize)
        }
    }
}
