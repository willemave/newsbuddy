//
//  EditorialNarrativeSummaryView.swift
//  newsly
//
//  Narrative-first longform summary renderer.
//

import SwiftUI

private enum EditorialNarrativeDesign {
    static let itemSpacing: CGFloat = 10
}

struct EditorialNarrativeSummaryView: View {
    let summary: EditorialNarrativeSummary

    var body: some View {
        let hasNarrative = !summary.narrativeParagraphs.isEmpty
        let hasKeyPoints = !summary.keyPoints.isEmpty
        let hasDetails = !summary.sourceDetailSections.isEmpty

        VStack(alignment: .leading, spacing: 0) {
            if hasNarrative {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(summary.narrativeParagraphs.enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph)
                            .font(.editorialReadingBody)
                            .foregroundColor(Color.readerBodyText)
                            .lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if hasKeyPoints {
                VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
                    ReaderSectionHeader("Key points", showsTopRule: hasNarrative)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(summary.keyPoints.enumerated()), id: \.offset) { index, point in
                            if index > 0 {
                                EditorialItemDivider()
                            }
                            EditorialKeyPointRow(number: index + 1, text: point.point)
                        }
                    }
                }
            }

            if hasDetails {
                VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
                    ReaderSectionHeader(
                        summary.sourceTemplateDisplayName ?? "Structured details",
                        showsTopRule: hasNarrative || hasKeyPoints
                    )
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(summary.sourceDetailSections) { section in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(section.title)
                                    .font(.editorialKeyPointLabel)
                                    .tracking(-0.1)
                                    .lineSpacing(2)
                                    .foregroundStyle(Color.onSurface)

                                VStack(alignment: .leading, spacing: EditorialNarrativeDesign.itemSpacing) {
                                    ForEach(section.items, id: \.self) { item in
                                        bulletRow(text: item)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if !summary.quotes.isEmpty {
                VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
                    ReaderSectionHeader(
                        "Notable quotes",
                        showsTopRule: hasNarrative || hasKeyPoints || hasDetails
                    )
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(summary.quotes.enumerated()), id: \.offset) { index, quote in
                            if index > 0 {
                                EditorialItemDivider()
                            }
                            quoteCard(quote)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func bulletRow(text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(Color.onSurface.opacity(0.5))
                .frame(width: 5, height: 5)
                .padding(.top, 7)
                .accessibilityHidden(true)
            Text(text)
                .font(.editorialReadingBody)
                .lineSpacing(6)
                .foregroundColor(Color.readerBodyText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func quoteCard(_ quote: Quote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(quote.text)
                .font(.editorialReadingBodyItalic)
                .lineSpacing(6)
                .foregroundColor(Color.readerBodyText)
                .fixedSize(horizontal: false, vertical: true)

            if let attributionLine = quoteAttributionLine(quote) {
                Text("— \(attributionLine)")
                    .font(.appFootnote)
                    .fontWeight(.medium)
                    .foregroundColor(Color.onSurfaceSecondary)
            }
        }
    }

    private func quoteAttributionLine(_ quote: Quote) -> String? {
        let candidates: [String?] = [quote.attribution, quote.context]
        let parts: [String] = candidates.compactMap { value in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { return nil }
            return trimmed
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

#Preview {
    ScrollView {
        EditorialNarrativeSummaryView(
            summary: EditorialNarrativeSummary(
                title: "AI Moves from Pilot to Operating Model",
                editorialNarrative: """
                Teams are no longer treating AI as a side project. The article argues that the operational center of gravity has moved into procurement, governance, and reliability engineering, where model usage is budgeted and audited like any other production dependency.

                It highlights a shift from one-off demos to system-level workflows, with leaders prioritizing measurable throughput and predictable failure handling over raw benchmark wins.
                """,
                quotes: [
                    Quote(
                        text: "We can’t scale this without clear ownership of model behavior in production.",
                        context: nil,
                        attribution: "Platform lead"
                    ),
                    Quote(
                        text: "The biggest upgrade was process discipline, not model size.",
                        context: nil,
                        attribution: "Engineering manager"
                    ),
                ],
                keyPoints: [
                    EditorialKeyPoint(point: "Budget planning now includes model spend at workflow granularity."),
                    EditorialKeyPoint(point: "Evaluation gates are becoming mandatory before broad internal rollout."),
                    EditorialKeyPoint(point: "Reliability and observability requirements are narrowing model/vendor choices."),
                    EditorialKeyPoint(point: "Teams with tighter operational controls are shipping faster despite stricter review."),
                ],
                sourceDetailsRaw: nil,
                classification: "to_read",
                summarizationDate: "2026-02-08T12:00:00Z"
            )
        )
        .padding()
    }
}
