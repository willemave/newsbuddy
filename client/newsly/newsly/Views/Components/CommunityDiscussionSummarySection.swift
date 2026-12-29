//
//  CommunityDiscussionSummarySection.swift
//  newsly
//

import SwiftUI

struct CommunityDiscussionSummarySection: View {
    let discussion: ContentDiscussion
    var showsTopRule: Bool = false
    let onOpenURL: (URL) -> Void

    var body: some View {
        if let summary = discussion.summary {
            let externalURL = discussionSummaryURL(summary: summary)
            VStack(
                alignment: .leading,
                spacing: externalURL != nil
                    ? EditorialSectionMetrics.headingBottomSpacing
                    : EditorialSectionMetrics.titledListHeadingBottomSpacing
            ) {
                summaryHeader(externalURL: externalURL)

                if !summary.topics.isEmpty {
                    let visibleTopics = Array(summary.topics.prefix(4))
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(visibleTopics.enumerated()), id: \.element.id) { index, topic in
                            if index > 0 {
                                EditorialItemDivider()
                            }
                            topicRow(topic)
                        }
                    }
                }
            }
        }
    }

    private func summaryHeader(externalURL: URL?) -> some View {
        ReaderSectionHeader("Comments", showsTopRule: showsTopRule) {
            Spacer(minLength: 10)

            if let url = externalURL {
                Button {
                    onOpenURL(url)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.appSymbol(size: 17, weight: .regular))
                        .foregroundColor(Color.onSurfaceSecondary)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open original discussion")
                .accessibilityIdentifier("content.comments.open_original")
            }
        }
    }

    private func topicRow(_ topic: DiscussionSummaryTopic) -> some View {
        let heading = Self.headingText(for: topic)
        let trimmedSummary = topic.summary.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: EditorialSectionMetrics.itemHeadingBottomSpacing) {
            if let heading {
                Text(heading)
                    .font(.editorialKeyPointLabel)
                    .tracking(-0.1)
                    .lineSpacing(2)
                    .foregroundStyle(Color.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !trimmedSummary.isEmpty {
                Text(trimmedSummary)
                    .font(.editorialReadingBody)
                    .foregroundStyle(Color.readerBodyText)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("content.comments.topic")
    }

    static func headingText(for topic: DiscussionSummaryTopic) -> String? {
        let trimmedTitle = topic.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            return trimmedTitle
        }
        guard let trimmedStance = topic.stance?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmedStance.isEmpty else {
            return nil
        }
        return trimmedStance
    }

    private func discussionSummaryURL(summary: DiscussionSummary) -> URL? {
        let rawURL = summary.externalDiscussionUrl ?? discussion.discussionUrl ?? discussion.sourceUrl
        guard let rawURL else { return nil }
        return URL(string: rawURL)
    }
}
