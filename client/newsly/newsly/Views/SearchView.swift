//
//  SearchView.swift
//  newsly
//
//  Created by Assistant on 9/15/25.
//

import SwiftUI

struct SearchView: View {
    @State private var viewModel: SearchViewModel
    @State private var browserDestination: BrowserDestination?

    init(
        viewModel: SearchViewModel
    ) {
        self._viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        List {
            searchSection

            if !viewModel.hasQuery {
                introSection
            } else {
                contentSection
                externalSectionPrompt

                if viewModel.hasSubmittedSearch || viewModel.isLoadingMixed {
                    mixedSearchErrorSection
                    feedSection
                    podcastSection
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.horizontal, Spacing.appHorizontalMargin, for: .scrollContent)
        .background(Color.surfacePrimary.ignoresSafeArea())
        .toolbarBackground(Color.surfacePrimary, for: .navigationBar)
        .navigationTitle("Search")
        .onChange(of: viewModel.searchText, initial: true) { _, searchText in
            viewModel.searchTextDidChange(to: searchText)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    viewModel.submitSearch()
                } label: {
                    if viewModel.isLoadingMixed {
                        ProgressView()
                    } else {
                        Text("Search")
                    }
                }
                .disabled(!viewModel.hasQuery || viewModel.isLoadingMixed)
                .accessibilityIdentifier("search.submit")
            }
        }
        .sheet(item: $browserDestination) { destination in
            SafariView(url: destination.url)
        }
    }

    private var searchSection: some View {
        Section {
            SearchBar(
                placeholder: "Search content, feeds, and podcasts",
                text: $viewModel.searchText,
                isLoading: viewModel.isLoadingLocal || viewModel.isLoadingMixed,
                onSubmit: {
                    viewModel.submitSearch()
                },
                inputAccessibilityIdentifier: "search.input"
            )
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    private var introSection: some View {
        Section {
            EmptyStateView(
                icon: "magnifyingglass",
                title: "Search Knowledge",
                subtitle: "Type at least 2 characters for local content. Press Search to also look for feeds, sources, and podcast episodes."
            )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    private var contentSection: some View {
        Section("Content") {
            if viewModel.isLoadingLocal && viewModel.contentResults.isEmpty {
                HStack {
                    ProgressView()
                    Text("Searching your content...")
                        .foregroundStyle(Color.onSurfaceSecondary)
                }
            }

            if let error = viewModel.localErrorMessage {
                SearchInlineError(
                    message: error,
                    accessibilityIdentifier: "search.error.local",
                    retry: viewModel.retrySearch
                )
            }

            if viewModel.hasLocalSearch,
               viewModel.contentResults.isEmpty,
               viewModel.localErrorMessage == nil,
               !viewModel.isLoadingLocal {
                Text("No matching content.")
                    .foregroundStyle(Color.onSurfaceSecondary)
            }

            if !viewModel.contentResults.isEmpty {
                let contentIDs = viewModel.contentResults.map(\.id)
                ForEach(viewModel.contentResults, id: \.id) { item in
                    NavigationLink(value: ContentDetailRoute(
                        summary: item,
                        allContentIds: contentIDs,
                        navigationSurface: .search
                    )) {
                        HStack(spacing: 12) {
                            Image(systemName: item.contentType == .podcast ? "waveform" : "doc.text")
                                .foregroundStyle(Color.onSurfaceSecondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.displayTitle)
                                    .font(.appControl)
                                    .lineLimit(3)
                                if let summary = item.summaryDisplayText {
                                    Text(summary)
                                        .font(.appCaption)
                                        .foregroundStyle(Color.onSurfaceSecondary)
                                        .lineLimit(2)
                                }
                                HStack(spacing: 6) {
                                    if let source = item.source {
                                        Text(source)
                                            .font(.appCaption)
                                            .foregroundStyle(Color.onSurfaceSecondary)
                                    }
                                    Text(item.contentType.displayName)
                                        .font(.appCaption2.weight(.medium))
                                        .foregroundStyle(Color.onSurfaceSecondary)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityIdentifier("search.content.\(item.id)")
                }
            }
        }
    }

    @ViewBuilder
    private var mixedSearchErrorSection: some View {
        if let error = viewModel.mixedErrorMessage {
            Section {
                SearchInlineError(
                    message: error,
                    accessibilityIdentifier: "search.error.external",
                    retry: viewModel.submitSearch
                )
            }
        }
    }

    @ViewBuilder
    private var externalSectionPrompt: some View {
        if !viewModel.hasSubmittedSearch && !viewModel.isLoadingMixed {
            Section {
                Button {
                    viewModel.submitSearch()
                } label: {
                    HStack {
                        Image(systemName: "dot.radiowaves.left.and.right")
                        Text("Search feeds, sources, and podcasts")
                        Spacer()
                        Image(systemName: "arrow.right")
                            .font(.appCaption)
                    }
                }
            }
        }
    }

    private var feedSection: some View {
        Section("Feeds & Sources") {
            if viewModel.isLoadingMixed && viewModel.feedResults.isEmpty {
                HStack {
                    ProgressView()
                    Text("Finding subscribable sources...")
                        .foregroundStyle(Color.onSurfaceSecondary)
                }
            } else if viewModel.hasSubmittedSearch,
                      viewModel.feedResults.isEmpty,
                      viewModel.mixedErrorMessage == nil {
                Text("No feed or source matches.")
                    .foregroundStyle(Color.onSurfaceSecondary)
            } else {
                ForEach(viewModel.feedResults) { result in
                    let actionState = viewModel.actionState(for: .feed(result.id))
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(result.title)
                                .font(.appControl.weight(.semibold))
                            Text(result.rationale ?? result.description ?? result.siteURL)
                                .font(.appCaption)
                                .foregroundStyle(Color.onSurfaceSecondary)
                                .lineLimit(3)
                        }

                        HStack(spacing: 10) {
                            Button("Open") {
                                guard let url = URL(string: result.previewURLString) else { return }
                                browserDestination = BrowserDestination(url: url)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("search.feed.\(result.id).open")

                            Button {
                                Task { await viewModel.subscribeToFeed(result) }
                            } label: {
                                if let completedLabel = actionState.completedLabel {
                                    Label(completedLabel, systemImage: "checkmark")
                                } else if actionState.isInFlight {
                                    ProgressView()
                                } else {
                                    Text("Subscribe")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(
                                result.isSubscribed
                                    || actionState.completedLabel != nil
                                    || actionState.isInFlight
                            )
                            .accessibilityIdentifier("search.feed.\(result.id).subscribe")
                        }

                        if let actionError = actionState.errorMessage {
                            Text(actionError)
                                .font(.appCaption)
                                .foregroundStyle(Color.onSurfaceSecondary)
                                .accessibilityIdentifier("search.feed.\(result.id).error")
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("search.feed.\(result.id)")
                }
            }
        }
    }

    private var podcastSection: some View {
        Section("Podcasts") {
            if viewModel.isLoadingMixed && viewModel.podcastResults.isEmpty {
                HStack {
                    ProgressView()
                    Text("Searching podcast episodes...")
                        .foregroundStyle(Color.onSurfaceSecondary)
                }
            } else if viewModel.hasSubmittedSearch,
                      viewModel.podcastResults.isEmpty,
                      viewModel.mixedErrorMessage == nil {
                Text("No podcast matches.")
                    .foregroundStyle(Color.onSurfaceSecondary)
            } else {
                ForEach(viewModel.podcastResults) { result in
                    let episodeAction = viewModel.actionState(for: .episode(result.id))
                    let feedAction = result.feedURL.map {
                        viewModel.actionState(for: .podcastFeed($0))
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(result.title)
                                .font(.appControl.weight(.semibold))
                            Text(result.podcastTitle ?? result.source ?? result.episodeURL)
                                .font(.appCaption)
                                .foregroundStyle(Color.onSurfaceSecondary)
                            if let snippet = result.snippet, !snippet.isEmpty {
                                Text(snippet)
                                    .font(.appCaption)
                                    .foregroundStyle(Color.onSurfaceSecondary)
                                    .lineLimit(3)
                            }
                        }

                        HStack(spacing: 10) {
                            Button("Open") {
                                guard let url = URL(string: result.episodeURL) else { return }
                                browserDestination = BrowserDestination(url: url)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("search.podcast.\(result.id).open")

                            Button {
                                Task { await viewModel.addPodcastEpisode(result) }
                            } label: {
                                if let completedLabel = episodeAction.completedLabel {
                                    Label(completedLabel, systemImage: "checkmark")
                                } else if episodeAction.isInFlight {
                                    ProgressView()
                                } else {
                                    Text("Add Item")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(
                                episodeAction.completedLabel != nil || episodeAction.isInFlight
                            )
                            .accessibilityIdentifier("search.podcast.\(result.id).add")

                            if result.feedURL != nil {
                                Button {
                                    Task { await viewModel.subscribeToPodcast(result) }
                                } label: {
                                    if let completedLabel = feedAction?.completedLabel {
                                        Label(completedLabel, systemImage: "checkmark")
                                    } else if feedAction?.isInFlight == true {
                                        ProgressView()
                                    } else {
                                        Text("Subscribe")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(
                                    feedAction?.completedLabel != nil || feedAction?.isInFlight == true
                                )
                                .accessibilityIdentifier("search.podcast.\(result.id).subscribe")
                            }
                        }

                        if let actionError = episodeAction.errorMessage ?? feedAction?.errorMessage {
                            Text(actionError)
                                .font(.appCaption)
                                .foregroundStyle(Color.onSurfaceSecondary)
                                .accessibilityIdentifier("search.podcast.\(result.id).error")
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("search.podcast.\(result.id)")
                }
            }
        }
    }
}

private struct SearchInlineError: View {
    let message: String
    let accessibilityIdentifier: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(Color.onSurfaceSecondary)
                .accessibilityHidden(true)
            Text(message)
                .font(.appCaption)
                .foregroundStyle(Color.onSurfaceSecondary)
            Spacer(minLength: 8)
            Button("Try Again", action: retry)
                .buttonStyle(.bordered)
        }
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}
