//
//  NewsItemDetailView.swift
//  newsly
//
//  Created by Assistant on 9/23/25.
//

import SwiftUI

struct NewsItemDetailView: View {
    let content: ContentDetail
    var onSelectRelatedNews: ((Int) -> Void)? = nil
    private let keyPoints: [String]

    init(
        content: ContentDetail,
        onSelectRelatedNews: ((Int) -> Void)? = nil
    ) {
        self.content = content
        self.onSelectRelatedNews = onSelectRelatedNews
        self.keyPoints = content.resolvedNewsKeyPoints.map(Self.plainKeyPointText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let summaryText = content.resolvedNewsSummaryText, !summaryText.isEmpty {
                Text(summaryText)
                    .font(.editorialReadingBody)
                    .lineSpacing(6)
                    .foregroundStyle(Color.readerBodyText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !keyPoints.isEmpty {
                keyPointsSection()
            }
            if !content.relatedCoverage.isEmpty {
                moreCoverageSection()
            }
        }
    }

    @ViewBuilder
    private func moreCoverageSection() -> some View {
        let relatedIds = content.relatedCoverage.map(\.id)
        let overflowCount = max(content.relatedCoverageTotal - content.relatedCoverage.count, 0)

        VStack(alignment: .leading, spacing: 14) {
            ReaderSectionHeader("More coverage")

            VStack(alignment: .leading, spacing: 12) {
                ForEach(content.relatedCoverage, id: \.id) { item in
                    if let onSelectRelatedNews {
                        Button {
                            onSelectRelatedNews(item.id)
                        } label: {
                            relatedCoverageRow(item)
                        }
                        .buttonStyle(.plain)
                    } else {
                        NavigationLink(
                            value: ContentDetailRoute(
                                contentId: item.id,
                                contentType: .news,
                                allContentIds: relatedIds,
                                navigationSurface: .briefing
                            )
                        ) {
                            relatedCoverageRow(item)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if overflowCount > 0 {
                    Text("and \(overflowCount) more \(overflowCount == 1 ? "article" : "articles")")
                        .font(.appFootnote)
                        .foregroundStyle(Color.onSurfaceTertiary)
                        .padding(.top, 2)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("news.detail.more_coverage")
    }

    private func relatedCoverageRow(_ item: APINewsRelatedCoverageItem) -> some View {
        let trimmedPublisher = item.publisher?.trimmingCharacters(in: .whitespacesAndNewlines)
        let publisher = (trimmedPublisher?.isEmpty == false ? trimmedPublisher : nil)
            .map(BriefingStoryRowModel.displayPublisher)
            ?? BriefingStoryRowModel.aggregatorDisplayName(for: item.aggregator)
        let age = EditorialAgeFormatter.age(item.publishedAt)
        let metadata = [publisher, age.isEmpty ? nil : age]
            .compactMap { $0 }
            .joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 3) {
            Text(item.title)
                .font(.appSubheadline.weight(.medium))
                .foregroundStyle(Color.onSurface)
                .multilineTextAlignment(.leading)
            if !metadata.isEmpty {
                Text(metadata)
                    .font(.appFootnote)
                    .foregroundStyle(Color.onSurfaceSecondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func keyPointsSection() -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ReaderSectionHeader("Key points")
            ForEach(Array(keyPoints.enumerated()), id: \.offset) { index, point in
                EditorialKeyPointRow(number: index + 1, text: point)
            }
        }
    }

    private static func plainKeyPointText(_ string: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attributed = try? AttributedString(markdown: string, options: options) {
            return stripLeadingMarkdownBullets(from: String(attributed.characters))
        }
        return stripLeadingMarkdownBullets(from: string)
    }

    private static func stripLeadingMarkdownBullets(from string: String) -> String {
        string
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { stripLeadingMarkdownBullet(from: String($0)) }
            .joined(separator: "\n")
    }

    private static func stripLeadingMarkdownBullet(from line: String) -> String {
        let whitespaceEnd = line.firstIndex { character in
            character != " " && character != "\t"
        } ?? line.endIndex
        let leadingWhitespace = line[..<whitespaceEnd]
        let remainder = line[whitespaceEnd...]

        for marker in ["* ", "- ", "+ "] where remainder.hasPrefix(marker) {
            return String(leadingWhitespace) + String(remainder.dropFirst(marker.count))
        }
        return line
    }
}
