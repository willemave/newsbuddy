//
//  ArticlePreviewCard.swift
//  newsly
//

import SwiftUI

struct ArticlePreviewCard: View {
    let title: String
    let source: String?
    let summary: String?
    let url: String?

    var body: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.appHeadline)
                    .lineLimit(3)

                if let source, !source.isEmpty {
                    Text(source)
                        .font(.appCaption)
                        .foregroundStyle(Color.onSurfaceSecondary)
                }

                if let summary, !summary.isEmpty {
                    Text(summary)
                        .font(.appSubheadline)
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .lineLimit(4)
                }

                if let urlString = url, let articleUrl = URL(string: urlString) {
                    Link(destination: articleUrl) {
                        HStack(spacing: 4) {
                            Text("Open original")
                                .font(.appCaption)
                            Image(systemName: "arrow.up.right.square")
                                .font(.appCaption2)
                        }
                        .foregroundStyle(Color.chatAccent)
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surfaceSecondary)
            .clipShape(RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous))

            VStack(spacing: 6) {
                Text("Ask anything about this")
                    .font(.appSubheadline)
                    .foregroundStyle(Color.onSurfaceSecondary)
                Text("I can summarize, explain, find related topics, or answer your questions.")
                    .font(.appCaption)
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.article_context")
    }
}

#if DEBUG
#Preview("Article Preview Card") {
    ArticlePreviewCard(
        title: ChatPreviewFixtures.session.articleTitle ?? "Preview Article",
        source: ChatPreviewFixtures.session.articleSource,
        summary: ChatPreviewFixtures.session.articleSummary,
        url: ChatPreviewFixtures.session.articleUrl
    )
    .padding()
    .background(Color.surfacePrimary)
}
#endif
