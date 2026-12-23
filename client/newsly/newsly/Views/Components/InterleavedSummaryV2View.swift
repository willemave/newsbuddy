//
//  InterleavedSummaryV2View.swift
//  newsly
//
//  Created by Assistant on 1/20/26.
//

import SwiftUI

private enum InterleavedV2Design {
    static let sectionSpacing: CGFloat = 20
    static let itemSpacing: CGFloat = 10
}

struct InterleavedSummaryV2View: View {
    let summary: InterleavedSummaryV2

    var body: some View {
        VStack(alignment: .leading, spacing: InterleavedV2Design.sectionSpacing) {
            Text(summary.hook)
                .font(.editorialReadingBody)
                .foregroundColor(Color.readerBodyText)
                .lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)

            if !summary.keyPoints.isEmpty {
                ReaderSectionHeader("Key points")
                VStack(alignment: .leading, spacing: InterleavedV2Design.itemSpacing) {
                    ForEach(Array(summary.keyPoints.enumerated()), id: \.offset) { index, point in
                        numberedRow(index: index + 1, text: point.text)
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

            if !summary.topics.isEmpty {
                ReaderSectionHeader("Topics")
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(summary.topics) { topic in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(topic.topic)
                                .font(.appHeadline)
                                .foregroundColor(Color.onSurface)

                            VStack(alignment: .leading, spacing: InterleavedV2Design.itemSpacing) {
                                ForEach(Array(topic.bullets.enumerated()), id: \.offset) { index, bullet in
                                    numberedRow(index: index + 1, text: bullet.text)
                                }
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ReaderSectionHeader("Takeaway")
                Text(summary.takeaway)
                    .font(.editorialReadingBody)
                    .foregroundColor(Color.readerBodyText)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func numberedRow(index: Int, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LayoutMetrics.timeColumnGap) {
            Text("\(index)")
                .font(.editorialTimeColumn)
                .monospacedDigit()
                .foregroundColor(Color.onSurfaceTertiary)
                .frame(width: LayoutMetrics.timeColumnWidth, alignment: .leading)
            Text(text)
                .font(.editorialReadingBody)
                .foregroundColor(Color.readerBodyText)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func quoteCard(_ quote: Quote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(quote.text)
                .font(.editorialReadingBodyItalic)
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
