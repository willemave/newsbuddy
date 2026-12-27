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
            VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
                summaryHeader(summary: summary)

                if !summary.topics.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(summary.topics.prefix(4))) { topic in
                            topicRow(topic)
                        }
                    }
                }
            }
        }
    }

    private func summaryHeader(summary: DiscussionSummary) -> some View {
        ReaderSectionHeader("Comments", showsTopRule: showsTopRule) {
            Spacer(minLength: 10)

            if let url = discussionSummaryURL(summary: summary) {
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
        let trimmedSummary = topic.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedLabel = Self.runInLabel(for: topic.stance)

        return topicText(label: formattedLabel, summary: trimmedSummary)
            .lineSpacing(6)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("content.comments.topic")
    }

    private func topicText(label: String?, summary: String) -> Text {
        if let label {
            let leadText = Text(summary.isEmpty ? label : "\(label) ")
                .font(.editorialReadingBodySemibold)
                .foregroundStyle(Color.onSurface)
            if summary.isEmpty {
                return leadText
            }
            let bodyText = Text(summary)
                .font(.editorialReadingBody)
                .foregroundStyle(Color.readerBodyText)
            return Text("\(leadText)\(bodyText)")
        }

        return Text(summary)
            .font(.editorialReadingBody)
            .foregroundStyle(Color.readerBodyText)
    }

    static func runInLabel(for rawStance: String?) -> String? {
        guard let trimmed = rawStance?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if let last = trimmed.last, ".!?".contains(last) {
            return trimmed
        }
        return "\(trimmed)."
    }

    private func discussionSummaryURL(summary: DiscussionSummary) -> URL? {
        let rawURL = summary.externalDiscussionUrl ?? discussion.discussionUrl ?? discussion.sourceUrl
        guard let rawURL else { return nil }
        return URL(string: rawURL)
    }
}
