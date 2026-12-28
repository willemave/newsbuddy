//
//  DetailMiniSheets.swift
//  newsly
//

import SwiftUI

struct DetailShareSheet: View {
    let onQueueShare: (ShareContentOption) -> Void
    let onOpenTweetSuggestions: () -> Void

    var body: some View {
        EditorialSheetContainer(fallbackHeight: 280) {
            VStack(spacing: 0) {
                MiniSheetHeader(
                    title: "Share",
                    titleAccessibilityIdentifier: "content.share.sheet"
                )

                VStack(spacing: 0) {
                    MiniSheetOptionRow(
                        title: "Title and link",
                        accessibilityIdentifier: "content.share.title_link",
                        action: { onQueueShare(.light) }
                    )
                    HairlineRule()
                    MiniSheetOptionRow(
                        title: "Key points",
                        subtitle: "Summary, top quotes and link",
                        accessibilityIdentifier: "content.share.key_points",
                        action: { onQueueShare(.medium) }
                    )
                    HairlineRule()
                    MiniSheetOptionRow(
                        title: "Full content",
                        accessibilityIdentifier: "content.share.full_content",
                        action: { onQueueShare(.full) }
                    )
                    HairlineRule()
                    MiniSheetOptionRow(
                        title: "Tweet suggestions",
                        accessibilityIdentifier: "content.share.tweet_suggestions",
                        action: onOpenTweetSuggestions
                    )
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.bottom, 20)
            }
        }
    }
}

struct DetailDownloadSheet: View {
    let onDownload: (Int) -> Void

    var body: some View {
        EditorialSheetContainer(fallbackHeight: 260) {
            VStack(spacing: 0) {
                MiniSheetHeader(
                    title: "Load more from series",
                    titleAccessibilityIdentifier: "content.download.sheet"
                )

                VStack(spacing: 0) {
                    MiniSheetOptionRow(
                        title: "3 episodes",
                        accessibilityIdentifier: "content.download.3",
                        action: { onDownload(3) }
                    )
                    HairlineRule()
                    MiniSheetOptionRow(
                        title: "5 episodes",
                        accessibilityIdentifier: "content.download.5",
                        action: { onDownload(5) }
                    )
                    HairlineRule()
                    MiniSheetOptionRow(
                        title: "10 episodes",
                        accessibilityIdentifier: "content.download.10",
                        action: { onDownload(10) }
                    )
                    HairlineRule()
                    MiniSheetOptionRow(
                        title: "20 episodes",
                        accessibilityIdentifier: "content.download.20",
                        action: { onDownload(20) }
                    )
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.bottom, 20)
            }
        }
    }
}
