//
//  SettingsSourcesSection.swift
//  newsly
//

import SwiftUI

struct SettingsSourcesSection: View {
    @Environment(RootDependencyFactory.self) private var dependencyFactory

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Sources", font: .appSubheadline.weight(.semibold))

            VStack(spacing: 0) {
                NavigationLink {
                    LazyView {
                        SourcesView(
                            kind: .feed,
                            viewModel: dependencyFactory.makeScraperSettingsViewModel(
                                filterTypes: APIScraperType.articleFeedRawValues
                            )
                        )
                    }
                } label: {
                    SettingsRow(
                        icon: "list.bullet.rectangle",
                        title: "Feed sources"
                    )
                }
                .buttonStyle(.plain)

                RowDivider(leadingInset: Spacing.appHorizontalMargin)

                NavigationLink {
                    LazyView {
                        SourcesView(
                            kind: .podcast,
                            viewModel: dependencyFactory.makeScraperSettingsViewModel(
                                filterTypes: APIScraperType.podcastRawValues
                            )
                        )
                    }
                } label: {
                    SettingsRow(
                        icon: "waveform",
                        title: "Podcast sources"
                    )
                }
                .buttonStyle(.plain)
            }
            .settingsCard()
        }
    }
}
