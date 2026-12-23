//
//  EditorialNarrativeSummaryView.swift
//  newsly
//
//  Narrative-first longform summary renderer.
//

import SwiftUI

private enum EditorialNarrativeDesign {
    static let sectionSpacing: CGFloat = 20
    static let itemSpacing: CGFloat = 10
}

struct EditorialNarrativeSummaryView: View {
    let summary: EditorialNarrativeSummary

    var body: some View {
        VStack(alignment: .leading, spacing: EditorialNarrativeDesign.sectionSpacing) {
            if !summary.narrativeParagraphs.isEmpty {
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

            if !summary.keyPoints.isEmpty {
                ReaderSectionHeader("Key points")
                VStack(alignment: .leading, spacing: EditorialNarrativeDesign.itemSpacing) {
                    ForEach(Array(summary.keyPoints.enumerated()), id: \.offset) { index, point in
                        EditorialKeyPointRow(number: index + 1, text: point.point)
                    }
                }
            }

            if !summary.sourceDetailSections.isEmpty {
                ReaderSectionHeader(summary.sourceTemplateDisplayName ?? "Structured details")
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(summary.sourceDetailSections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title)
                                .font(.readerBody.weight(.bold))
                                .foregroundColor(Color.readerBodyText)

                            VStack(alignment: .leading, spacing: EditorialNarrativeDesign.itemSpacing) {
                                ForEach(section.items, id: \.self) { item in
                                    bulletRow(text: item)
                                }
                            }
                        }
                    }
                }
            }

            if !summary.quotes.isEmpty {
                ReaderSectionHeader("Notable quotes")
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(summary.quotes.enumerated()), id: \.offset) { _, quote in
                        quoteCard(quote)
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
        .padding(.leading, LayoutMetrics.timeColumnWidth + LayoutMetrics.timeColumnGap)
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
