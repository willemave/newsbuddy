//
//  DetailContentSections.swift
//  newsly
//

import SwiftUI
import UIKit

struct DetailContentSections: View {
    let content: ContentDetail
    let contentBodyText: String?
    let inlineDiscussion: ContentDiscussion?
    let isSubscribingToFeed: Bool
    let feedSubscriptionSuccess: Bool
    let feedSubscriptionSuccessMessage: String?
    let feedSubscriptionError: String?
    @Binding var isTranscriptExpanded: Bool
    let startTopicSession: (String) async throws -> ChatSessionSummary
    let onSummaryAppear: (_ section: String, _ bulletPointCount: Int, _ insightCount: Int) -> Void
    let onSubscribeToDetectedFeed: () -> Void
    let onOpenURL: (URL) -> Void
    let linkStateForLink: (String) -> LinkReadLaterState
    let onAddRelevantLink: (RelevantLink) -> Void
    let onDigDeeper: (String) -> Void
    var onSelectRelatedNews: ((Int) -> Void)? = nil

    private var hasSummarySection: Bool {
        content.longformArtifact != nil
            || content.editorialSummary != nil
            || content.bulletedSummary != nil
            || content.interleavedSummaryV2 != nil
            || content.interleavedSummary != nil
            || content.structuredSummary != nil
    }

    var body: some View {
        let hasMetadata = content.sourceMetadata != nil
        let relevantLinks = content.relevantLinks
        let hasNonNewsLinks = content.contentType != .news && !relevantLinks.isEmpty
        let hasNewsDetails = content.contentType == .news
        let hasInlineDiscussion = inlineDiscussion?.summary != nil

        if (content.canSubscribe ?? false), let feed = content.detectedFeed {
            DetectedFeedCard(
                feed: feed,
                isSubscribing: isSubscribingToFeed,
                hasSubscribed: feedSubscriptionSuccess,
                subscriptionSuccessMessage: feedSubscriptionSuccessMessage,
                subscriptionError: feedSubscriptionError,
                onSubscribe: onSubscribeToDetectedFeed
            )
            .padding(.horizontal, DetailContentSectionsDesign.horizontalPadding)
            .padding(.top, 12)
        }

        DetailSummarySections(
            content: content,
            startTopicSession: startTopicSession,
            onSummaryAppear: onSummaryAppear
        )

        if let sourceMetadata = content.sourceMetadata {
            VStack(alignment: .leading, spacing: 0) {
                if hasSummarySection {
                    EditorialDetailRule()
                        .padding(.top, EditorialSectionMetrics.ruleTopSpacing)
                        .padding(.bottom, EditorialSectionMetrics.ruleBottomSpacing)
                }
                SourceMetadataSection(
                    metadata: sourceMetadata,
                    openURL: onOpenURL
                )
            }
            .padding(.horizontal, DetailContentSectionsDesign.horizontalPadding)
            .padding(.top, hasSummarySection ? 0 : DetailContentSectionsDesign.sectionSpacing)
        }

        if hasNonNewsLinks {
            relevantLinksView(
                relevantLinks,
                showsTopRule: hasSummarySection || hasMetadata
            )
        }

        if hasNewsDetails {
            newsDetailsView
        }

        if let inlineDiscussion {
            let showsRule = hasSummarySection || hasMetadata || hasNonNewsLinks || hasNewsDetails
            CommunityDiscussionSummarySection(
                discussion: inlineDiscussion,
                showsTopRule: showsRule,
                onOpenURL: onOpenURL
            )
            .id(ContentDetailScrollTarget.comments)
            .padding(.horizontal, DetailContentSectionsDesign.horizontalPadding)
            .padding(.top, showsRule ? 0 : DetailContentSectionsDesign.sectionSpacing)
        }

        if content.contentType == .news, !relevantLinks.isEmpty {
            let showsRule = hasSummarySection || hasMetadata || hasNewsDetails || hasInlineDiscussion
            relevantLinksView(relevantLinks, showsTopRule: showsRule)
        }

        expandableBodySection
    }

    @ViewBuilder
    private var newsDetailsView: some View {
        if content.newsMetadata != nil || !content.relatedCoverage.isEmpty {
            NewsItemDetailView(
                content: content,
                onSelectRelatedNews: onSelectRelatedNews
            )
                .padding(.horizontal, DetailContentSectionsDesign.horizontalPadding)
                .padding(.top, DetailContentSectionsDesign.sectionSpacing)
        } else {
            VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
                ReaderSectionHeader("News updates")
                Text("No news metadata available.")
                    .font(.appSubheadline)
                    .foregroundColor(Color.onSurfaceSecondary)
            }
            .padding(.horizontal, DetailContentSectionsDesign.horizontalPadding)
            .padding(.top, DetailContentSectionsDesign.sectionSpacing)
        }
    }

    @ViewBuilder
    private var expandableBodySection: some View {
        if content.contentType != .news, let bodyText = contentBodyText {
            ExpandableSection(
                title: content.contentType == .podcast ? "Transcript" : "Full article",
                icon: content.contentType == .podcast ? "text.alignleft" : "doc.text",
                isExpanded: $isTranscriptExpanded
            ) {
                markdownBody(bodyText)
            }
            .padding(.horizontal, DetailContentSectionsDesign.horizontalPadding)
            .padding(.top, EditorialSectionMetrics.ruleTopSpacing)
        } else if content.contentType == .podcast,
                  let podcastMetadata = content.podcastMetadata,
                  let transcript = podcastMetadata.transcript {
            ExpandableSection(
                title: "Transcript",
                icon: "text.alignleft",
                isExpanded: $isTranscriptExpanded
            ) {
                markdownBody(transcript)
            }
            .padding(.horizontal, DetailContentSectionsDesign.horizontalPadding)
            .padding(.top, EditorialSectionMetrics.ruleTopSpacing)
        } else if let fullMarkdown = content.fullMarkdown {
            ExpandableSection(
                title: content.contentType == .podcast ? "Transcript" : "Full article",
                icon: "doc.text",
                isExpanded: $isTranscriptExpanded
            ) {
                markdownBody(fullMarkdown)
            }
            .padding(.horizontal, DetailContentSectionsDesign.horizontalPadding)
            .padding(.top, EditorialSectionMetrics.ruleTopSpacing)
        }
    }

    private func relevantLinksView(_ links: [RelevantLink], showsTopRule: Bool) -> some View {
        RelevantLinksSection(
            links: links,
            showsTopRule: showsTopRule,
            stateForLink: linkStateForLink,
            onOpenURL: onOpenURL,
            onAddToReadLater: onAddRelevantLink
        )
        .padding(.horizontal, DetailContentSectionsDesign.horizontalPadding)
        .padding(.top, showsTopRule ? 0 : DetailContentSectionsDesign.sectionSpacing)
    }

    private func markdownBody(_ markdown: String) -> some View {
        SelectableMarkdownView(
            markdown: markdown,
            textColor: .appReaderBodyText,
            baseFont: .appReaderBody,
            adjustsFontForContentSizeCategory: true,
            onDigDeeper: onDigDeeper
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private enum DetailContentSectionsDesign {
    static let horizontalPadding: CGFloat = Spacing.appHorizontalMargin
    static let sectionSpacing: CGFloat = 20
}
