//
//  SettingsLibrarySection.swift
//  newsly
//

import SwiftUI

struct SettingsLibrarySection: View {
    @Environment(BadgeStatsStore.self) private var badgeStatsStore
    @Environment(ReadStateCache.self) private var readStateCache
    @Environment(RootDependencyFactory.self) private var dependencyFactory
    @Environment(SubmissionStatusViewModel.self) private var submissionsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Library", font: .appSubheadline.weight(.semibold))

            VStack(spacing: 0) {
                libraryLink(
                    icon: "magnifyingglass",
                    title: "Search",
                    accessibilityIdentifier: "settings.search"
                ) {
                    SearchView(
                        viewModel: dependencyFactory.makeSearchViewModel()
                    )
                }

                divider

                libraryLink(
                    icon: "clock",
                    title: "Recently read",
                    accessibilityIdentifier: "settings.recently_read"
                ) {
                    RecentlyReadView(
                        viewModel: dependencyFactory.makeContentListViewModel(
                            readStateCache: readStateCache
                        )
                    )
                }

                divider

                NavigationLink {
                    SubmissionsView(viewModel: submissionsViewModel)
                } label: {
                    SettingsRow(icon: "tray.and.arrow.up", title: "Submissions") {
                        HStack(spacing: 8) {
                            if submissionsViewModel.unseenCount > 0 {
                                CountBadge(
                                    count: submissionsViewModel.unseenCount,
                                    color: .onSurfaceTertiary
                                )
                            }
                            NavigationChevron()
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.submissions")

                divider

                NavigationLink {
                    LazyView {
                        ProcessingStatsView(
                            sourcesViewModel: dependencyFactory.makeScraperSettingsViewModel(
                                filterTypes: APIScraperType.libraryRawValues
                            ),
                            feedHistoryService: dependencyFactory.scraperConfigService
                        )
                    }
                } label: {
                    SettingsRow(icon: "clock.arrow.circlepath", title: "Feed status") {
                        HStack(spacing: 8) {
                            if badgeStatsStore.processingCount > 0 {
                                CountBadge(
                                    count: badgeStatsStore.processingCount,
                                    color: .onSurfaceTertiary
                                )
                            }
                            NavigationChevron()
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.processing")
            }
            .settingsCard()
        }
        .task {
            await submissionsViewModel.load()
            await badgeStatsStore.refreshStats()
        }
    }

    private var divider: some View {
        RowDivider(leadingInset: Spacing.appHorizontalMargin)
    }

    private func libraryLink<Destination: View>(
        icon: String,
        title: String,
        accessibilityIdentifier: String,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        NavigationLink {
            LazyView(destination)
        } label: {
            SettingsRow(icon: icon, title: title)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}
