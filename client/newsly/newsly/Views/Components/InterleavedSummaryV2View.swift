//
//  InterleavedSummaryV2View.swift
//  newsly
//
//  Created by Assistant on 1/20/26.
//

import SwiftUI

struct InterleavedSummaryV2View: View {
    let summary: InterleavedSummaryV2

    var body: some View {
        let hasHook = !summary.hook.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasKeyPoints = !summary.keyPoints.isEmpty
        let hasQuotes = !summary.quotes.isEmpty
        let hasTopics = !summary.topics.isEmpty

        VStack(alignment: .leading, spacing: 0) {
            if hasHook {
                Text(summary.hook)
                    .font(.editorialReadingBody)
                    .foregroundColor(Color.readerBodyText)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if hasKeyPoints {
                VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
                    ReaderSectionHeader("Key points", showsTopRule: hasHook)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(summary.keyPoints.enumerated()), id: \.offset) { index, point in
                            if index > 0 {
                                EditorialItemDivider()
                            }
                            EditorialKeyPointRow(number: index + 1, text: point.text)
                        }
                    }
                }
            }

            if hasQuotes {
                VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
                    ReaderSectionHeader("Notable quotes", showsTopRule: hasHook || hasKeyPoints)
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

            if hasTopics {
                VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
                    ReaderSectionHeader("Topics", showsTopRule: hasHook || hasKeyPoints || hasQuotes)
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(summary.topics) { topic in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(topic.topic)
                                    .font(.editorialKeyPointLabel)
                                    .tracking(-0.1)
                                    .lineSpacing(2)
                                    .foregroundStyle(Color.onSurface)

                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(topic.bullets.enumerated()), id: \.offset) { index, bullet in
                                        if index > 0 {
                                            EditorialItemDivider()
                                        }
                                        EditorialKeyPointRow(number: index + 1, text: bullet.text)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
                ReaderSectionHeader(
                    "Takeaway",
                    showsTopRule: hasHook || hasKeyPoints || hasQuotes || hasTopics
                )
                Text(summary.takeaway)
                    .font(.editorialReadingBody)
                    .foregroundColor(Color.readerBodyText)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
        .padding(.vertical, 2)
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
        InterleavedSummaryV2View(
            summary: InterleavedSummaryV2(
                title: "Interleaved Summary v2",
                hook: "This article explains how modern AI models are reshaping product development and why the next year will feel like a step-change in how teams ship software.",
                keyPoints: [
                    BulletPoint(text: "Model accuracy improved ~40% on standard benchmarks.", category: nil),
                    BulletPoint(text: "Training cost dropped by roughly half.", category: nil),
                    BulletPoint(text: "Tooling shifts are compressing launch cycles to days.", category: nil)
                ],
                topics: [
                    InterleavedTopic(
                        topic: "Performance Gains",
                        bullets: [
                            BulletPoint(text: "Benchmark improvements are consistent across tasks.", category: nil),
                            BulletPoint(text: "Compute efficiency allows broader deployment.", category: nil)
                        ]
                    ),
                    InterleavedTopic(
                        topic: "Operational Impact",
                        bullets: [
                            BulletPoint(text: "Teams can iterate on product flows much faster.", category: nil),
                            BulletPoint(text: "Quality gates shift toward data pipelines.", category: nil)
                        ]
                    )
                ],
                quotes: [
                    Quote(
                        text: "We were surprised by the magnitude of the improvements, which exceeded our initial expectations significantly.",
                        context: "Lab interview",
                        attribution: "Lead Researcher"
                    )
                ],
                takeaway: "The biggest winners will be teams that treat AI as an operational capability, not just a feature, and invest in data and feedback loops early.",
                classification: "to_read",
                summarizationDate: nil
            )
        )
        .padding()
    }
}
