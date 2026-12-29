//
//  LongformArtifactView.swift
//  newsly
//
//  Renderer for typed long-form artifacts.
//

import SwiftUI

struct LongformArtifactView: View {
    let artifact: LongformArtifactEnvelope

    private var accent: Color {
        artifact.detailAccent
    }

    var body: some View {
        ArtifactScaffold(artifact: artifact, accent: accent)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension LongformArtifactEnvelope {
    // Single accent across all artifact types; section text stays neutral.
    var detailAccent: Color { .brandPrimary }
}

private struct ArtifactScaffold: View {
    let artifact: LongformArtifactEnvelope
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(artifact.detailSections.enumerated()), id: \.element.id) { index, section in
                ArtifactDetailSectionView(
                    section: section,
                    tint: accent,
                    isFirstSection: index == 0
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ArtifactDetailSectionView: View {
    let section: LongformArtifactDetailSection
    let tint: Color
    let isFirstSection: Bool

    var body: some View {
        switch section {
        case .takeaway(let text):
            TakeawayBanner(text: text, tint: tint, showsTopRule: !isFirstSection)
        case .keyPoints(let points):
            KeyPointList(points: points, tint: tint, showsTopRule: !isFirstSection)
        case .sourceQuotes(let quotes):
            SourceQuotesSection(quotes: quotes, tint: tint, showsTopRule: !isFirstSection)
        case .extra(let sections):
            ForEach(Array(sections.enumerated()), id: \.element.id) { extraIndex, extra in
                ExtraPeerSection(
                    section: extra,
                    showsTopRule: !(isFirstSection && extraIndex == 0)
                )
            }
        }
    }
}

private struct ExtraPeerSection: View {
    let section: LongformExtrasSection
    let showsTopRule: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
            ReaderSectionHeader(section.title, showsTopRule: showsTopRule)

            VStack(alignment: .leading, spacing: 12) {
                ForEach(section.items, id: \.self) { item in
                    Text(item)
                        .font(.editorialReadingBody)
                        .foregroundStyle(Color.readerBodyText)
                        .lineSpacing(6)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct SourceQuotesSection: View {
    let quotes: [LongformArtifactQuote]
    let tint: Color
    let showsTopRule: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
            ReaderSectionHeader("Source quotes", showsTopRule: showsTopRule)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(quotes.enumerated()), id: \.offset) { index, quote in
                    if index > 0 {
                        EditorialItemDivider()
                    }
                    ArtifactQuoteCard(quote: quote, tint: tint)
                }
            }
        }
    }
}

private struct KeyPointList: View {
    let points: [LongformArtifactKeyPoint]
    let tint: Color
    let showsTopRule: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: EditorialSectionMetrics.titledListHeadingBottomSpacing) {
            ReaderSectionHeader("Key points", showsTopRule: showsTopRule)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                    if index > 0 {
                        EditorialItemDivider()
                    }
                    VStack(alignment: .leading, spacing: EditorialSectionMetrics.itemHeadingBottomSpacing) {
                        ArtifactEyebrowText(point.heading)

                        Text(point.content)
                            .font(.editorialReadingBody)
                            .foregroundStyle(Color.readerBodyText)
                            .lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct TakeawayBanner: View {
    let text: String
    let tint: Color
    let showsTopRule: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
            ReaderSectionHeader("Takeaway", showsTopRule: showsTopRule)
            Text(text)
                .font(.editorialReadingBody)
                .lineSpacing(6)
                .foregroundStyle(Color.readerBodyText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ArtifactQuoteCard: View {
    let quote: LongformArtifactQuote
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(quote.text)
                .font(.editorialReadingBodyItalic)
                .lineSpacing(6)
                .foregroundStyle(Color.readerBodyText)
                .fixedSize(horizontal: false, vertical: true)

            if let attribution = quote.attribution?.trimmingCharacters(in: .whitespacesAndNewlines),
               !attribution.isEmpty {
                Text("— \(attribution)")
                    .font(.appFootnote)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.onSurfaceSecondary)
            }
        }
    }
}

private struct ArtifactEyebrowText: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.editorialKeyPointLabel)
            .tracking(-0.1)
            .lineSpacing(2)
            .foregroundStyle(Color.onSurface)
            .fixedSize(horizontal: false, vertical: true)
    }
}
