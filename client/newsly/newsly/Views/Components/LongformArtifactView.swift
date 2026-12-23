//
//  LongformArtifactView.swift
//  newsly
//
//  Renderer for typed long-form artifacts.
//

import SwiftUI

private enum ArtifactDesign {
    static let sectionSpacing: CGFloat = 20
}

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
        VStack(alignment: .leading, spacing: ArtifactDesign.sectionSpacing) {
            ForEach(artifact.detailSections) { section in
                ArtifactDetailSectionView(section: section, tint: accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ArtifactDetailSectionView: View {
    let section: LongformArtifactDetailSection
    let tint: Color

    var body: some View {
        switch section {
        case .takeaway(let text):
            TakeawayBanner(text: text, tint: tint)
        case .keyPoints(let points):
            KeyPointList(points: points, tint: tint)
        case .sourceQuotes(let quotes):
            SourceQuotesSection(quotes: quotes, tint: tint)
        case .extra(let sections):
            ForEach(sections) { extra in
                ExtraPeerSection(section: extra)
            }
        }
    }
}

private struct ExtraPeerSection: View {
    let section: LongformExtrasSection

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ReaderSectionHeader(section.title)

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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ReaderSectionHeader("Source quotes")
            ForEach(Array(quotes.enumerated()), id: \.offset) { _, quote in
                ArtifactQuoteCard(quote: quote, tint: tint)
            }
        }
    }
}

private struct KeyPointList: View {
    let points: [LongformArtifactKeyPoint]
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ReaderSectionHeader("Key points")

            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    VStack(alignment: .leading, spacing: 5) {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ReaderSectionHeader("Takeaway")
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
            .font(.appFootnote.weight(.semibold))
            .foregroundColor(Color.onSurfaceSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
