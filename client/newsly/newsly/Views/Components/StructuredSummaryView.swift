//
//  StructuredSummaryView.swift
//  newsly
//
//  Created by Assistant on 7/8/25.
//

import SwiftUI
import UIKit
import os.log

private let structuredSummaryLogger = Logger(subsystem: "com.newsly", category: "StructuredSummary")

// MARK: - Design Tokens
private enum SummaryDesign {
    static let itemSpacing: CGFloat = 12
}

struct StructuredSummaryView: View {
    let summary: StructuredSummary
    var contentId: Int?
    let startTopicSession: (String) async throws -> ChatSessionSummary

    @State private var isQuotesExpanded = true
    @State private var isKeyPointsExpanded = true
    @State private var isQuestionsExpanded = false
    @State private var isCounterArgsExpanded = false
    @Environment(AttachedChatController.self) private var attachedChat: AttachedChatController?
    @Environment(\.attachedChatHost) private var attachedChatHost
    @State private var showsTopicChatError = false

    var body: some View {
        let hasQuotes = !summary.quotes.isEmpty
        let hasBullets = !summary.bulletPoints.isEmpty
        let hasQuestions = !(summary.questions ?? []).isEmpty
        let hasCounterArgs = !(summary.counterArguments ?? []).isEmpty

        VStack(alignment: .leading, spacing: 0) {
            // Quotes Section (first, expanded by default)
            if hasQuotes {
                modernSection(
                    title: "Notable quotes",
                    showsTopRule: false,
                    isExpanded: $isQuotesExpanded
                ) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(summary.quotes.enumerated()), id: \.offset) { index, quote in
                            if index > 0 {
                                EditorialItemDivider()
                            }
                            modernQuoteCard(quote: quote)
                        }
                    }
                }
            }

            // Key Points Section (expanded by default)
            if hasBullets {
                modernSection(
                    title: "Key points",
                    showsTopRule: hasQuotes,
                    isExpanded: $isKeyPointsExpanded
                ) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(summary.bulletPoints.enumerated()), id: \.offset) { index, point in
                            if index > 0 {
                                EditorialItemDivider()
                            }
                            ModernKeyPointRow(
                                point: point,
                                contentId: contentId,
                                onDigDeeper: { pointText in
                                    startKeyPointChat(keyPoint: pointText)
                                }
                            )
                        }
                    }
                }
            }

            // Questions Section
            if hasQuestions {
                modernSection(
                    title: "Questions to explore",
                    showsTopRule: hasQuotes || hasBullets,
                    isExpanded: $isQuestionsExpanded
                ) {
                    VStack(alignment: .leading, spacing: SummaryDesign.itemSpacing) {
                        ForEach(Array((summary.questions ?? []).enumerated()), id: \.offset) { index, question in
                            modernQuestionRow(index: index + 1, question: question)
                        }
                    }
                }
            }

            // Counter Arguments Section
            if hasCounterArgs {
                modernSection(
                    title: "Counter arguments",
                    showsTopRule: hasQuotes || hasBullets || hasQuestions,
                    isExpanded: $isCounterArgsExpanded
                ) {
                    VStack(alignment: .leading, spacing: SummaryDesign.itemSpacing) {
                        ForEach(summary.counterArguments ?? [], id: \.self) { argument in
                            modernCounterArgRow(argument: argument)
                        }
                    }
                }
            }

            // Topics Section (always visible, no disclosure)
            if !summary.topics.isEmpty {
                VStack(alignment: .leading, spacing: EditorialSectionMetrics.headingBottomSpacing) {
                    ReaderSectionHeader(
                        "Topics",
                        showsTopRule: hasQuotes || hasBullets || hasQuestions || hasCounterArgs
                    )

                    FlowLayout(spacing: 8) {
                        ForEach(summary.topics, id: \.self) { topic in
                            modernTopicPill(topic: topic)
                        }
                    }
                }
            }
        }
        .alert(
            "Couldn’t start chat",
            isPresented: $showsTopicChatError
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your connection and try again.")
        }
    }

    // MARK: - Modern Section Component
    @ViewBuilder
    private func modernSection<Content: View>(
        title: String,
        showsTopRule: Bool,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(AppMotion.subtle) {
                    isExpanded.wrappedValue.toggle()
                }
            } label: {
                ReaderSectionHeader(title, showsTopRule: showsTopRule) {
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.appCaption2)
                        .fontWeight(.bold)
                        .foregroundColor(Color.onSurfaceTertiary)
                        .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                }
            }
            .buttonStyle(.plain)

            if isExpanded.wrappedValue {
                content()
                    .padding(.top, EditorialSectionMetrics.headingBottomSpacing)
            }
        }
    }

    // MARK: - Modern Quote Card
    @ViewBuilder
    private func modernQuoteCard(quote: Quote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(quote.text)
                .font(.editorialReadingBodyItalic)
                .lineSpacing(5)
                .foregroundColor(Color.readerBodyText)
                .fixedSize(horizontal: false, vertical: true)

            if let context = quote.context {
                Text("— \(context)")
                    .font(.appFootnote)
                    .foregroundColor(Color.onSurfaceSecondary)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Modern Question Row
    @ViewBuilder
    private func modernQuestionRow(index: Int, question: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(index)")
                .font(.appCaption)
                .fontWeight(.bold)
                .foregroundColor(Color.surfacePrimary)
                .frame(width: 22, height: 22)
                .background(
                    Circle()
                        .fill(Color.brandPrimaryStrong.opacity(0.8))
                )

            Text(question)
                .font(.appBody)
                .foregroundColor(Color.readerBodyText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Modern Counter Argument Row (no background)
    @ViewBuilder
    private func modernCounterArgRow(argument: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.appCaption)
                .foregroundColor(.onSurfaceSecondary)
                .frame(width: 16)
                .padding(.top, 2)

            Text(argument)
                .font(.appBody)
                .foregroundColor(Color.readerBodyText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Modern Topic Pill (flat, no border)
    @ViewBuilder
    private func modernTopicPill(topic: String) -> some View {
        Text(topic)
            .font(.appFootnote)
            .fontWeight(.medium)
            .foregroundColor(Color.onSurfaceSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.surfaceTertiary)
            .clipShape(Capsule())
            .contextMenu {
                if contentId != nil {
                    Button {
                        startTopicChat(topic: topic)
                    } label: {
                        Label("Deep Dive: \(topic)", systemImage: "brain.head.profile")
                    }
                }
            }
    }

    private func startTopicChat(topic: String) {
        Task {
            if let session = await startChatSession(topic: topic) {
                openTopicChat(session)
            }
        }
    }

    private func startKeyPointChat(keyPoint: String) {
        Task {
            if let session = await startChatSession(topic: "Dig deeper: \(keyPoint)") {
                openTopicChat(session)
            }
        }
    }

    /// Topic chats attach to the content like every other content chat.
    private func openTopicChat(_ session: ChatSessionSummary) {
        attachedChat?.present(ChatSessionRoute(session: session), host: attachedChatHost)
    }

    private func startChatSession(topic: String) async -> ChatSessionSummary? {
        do {
            return try await startTopicSession(topic)
        } catch where ClientFailure.classify(error) == .cancelled {
            return nil
        } catch {
            structuredSummaryLogger.error(
                "Topic chat start failed: \(error.localizedDescription, privacy: .public)"
            )
            showsTopicChatError = true
            return nil
        }
    }

}

// MARK: - Modern Key Point Row

struct ModernKeyPointRow: View {
    let point: BulletPoint
    let contentId: Int?
    var onDigDeeper: ((String) -> Void)?

    private func categoryConfig(for category: String) -> (color: Color, icon: String) {
        switch category.lowercased() {
        case "key_finding":
            return (.onSurfaceSecondary, "checkmark.circle.fill")
        case "warning":
            return (.statusDestructive, "exclamationmark.triangle.fill")
        case "recommendation":
            return (.brandPrimary, "lightbulb.fill")
        default:
            return (.onSurfaceTertiary, "circle.fill")
        }
    }

    private var bulletColor: Color {
        if let category = point.category {
            return categoryConfig(for: category).color
        }
        return Color.onSurfaceTertiary.opacity(0.7)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // Modern bullet with category color
            Circle()
                .fill(bulletColor)
                .frame(width: 6, height: 6)
                .padding(.top, 7)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text(point.text)
                    .font(.appBody)
                    .foregroundColor(Color.readerBodyText)
                    .fixedSize(horizontal: false, vertical: true)

                if let category = point.category {
                    let config = categoryConfig(for: category)
                    HStack(spacing: 4) {
                        Image(systemName: config.icon)
                            .font(.appCaption2)
                        Text(category.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.appCaption)
                            .fontWeight(.medium)
                    }
                    .foregroundColor(config.color)
                }
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                UIPasteboard.general.string = point.text
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }

            if contentId != nil {
                Button {
                    onDigDeeper?(point.text)
                } label: {
                    Label("Dig Deeper", systemImage: "brain.head.profile")
                }
            }
        }
    }
}

// Simple flow layout for topics
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = FlowResult(
            in: proposal.replacingUnspecifiedDimensions().width,
            subviews: subviews,
            spacing: spacing
        )
        return result.bounds
    }
    
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = FlowResult(
            in: bounds.width,
            subviews: subviews,
            spacing: spacing
        )
        for row in result.rows {
            for (frameIndex, subviewIndex) in row.indices.enumerated() {
                let frame = row.frames[frameIndex]
                let position = CGPoint(
                    x: bounds.minX + frame.minX,
                    y: bounds.minY + frame.minY
                )
                subviews[subviewIndex].place(at: position, proposal: ProposedViewSize(frame.size))
            }
        }
    }
    
    struct FlowResult {
        var bounds = CGSize.zero
        var rows = [Row]()
        
        struct Row {
            var indices: Range<Int>
            var frames: [CGRect]
        }
        
        init(in maxPossibleWidth: CGFloat, subviews: Subviews, spacing: CGFloat) {
            let maxWidth = maxPossibleWidth.isFinite ? maxPossibleWidth : .greatestFiniteMagnitude
            var rows = [Row]()
            var rowStart = 0
            var frames = [CGRect]()
            var rowMinY: CGFloat = 0.0
            var rowHeight: CGFloat = 0.0
            var maxRowWidth: CGFloat = 0.0

            for (index, subview) in zip(subviews.indices, subviews) {
                let idealSize = subview.sizeThatFits(
                    ProposedViewSize(width: maxWidth, height: nil)
                )
                let itemSize = CGSize(
                    width: min(idealSize.width, maxWidth),
                    height: idealSize.height
                )
                let originX = frames.isEmpty ? 0 : (frames[frames.count - 1].maxX + spacing)
                if !frames.isEmpty, originX + itemSize.width > maxWidth {
                    rows.append(Row(indices: rowStart..<index, frames: frames))
                    maxRowWidth = max(maxRowWidth, frames[frames.count - 1].maxX)
                    rowMinY += rowHeight + spacing
                    rowStart = index
                    frames = []
                    rowHeight = 0
                }
                let x = frames.isEmpty ? 0 : (frames[frames.count - 1].maxX + spacing)
                frames.append(CGRect(x: x, y: rowMinY, width: itemSize.width, height: itemSize.height))
                rowHeight = max(rowHeight, itemSize.height)
            }

            if !frames.isEmpty {
                rows.append(Row(indices: rowStart..<subviews.count, frames: frames))
                maxRowWidth = max(maxRowWidth, frames[frames.count - 1].maxX)
            }

            bounds = CGSize(width: maxRowWidth, height: rowMinY + rowHeight)
            self.rows = rows
        }
    }
}

#Preview {
    StructuredSummaryView(
        summary: StructuredSummary(
            title: "Sample Title",
            overview: "This is a sample overview",
            bulletPoints: [
                BulletPoint(text: "Point 1", category: "key_finding"),
                BulletPoint(text: "Point 2", category: nil)
            ],
            quotes: [
                Quote(text: "Sample quote", context: "John Doe", attribution: nil)
            ],
            topics: ["Topic 1", "Topic 2"],
            questions: [
                "What are the implications of this approach?",
                "How might this affect existing systems?"
            ],
            counterArguments: [
                "Some critics argue that this approach is too complex",
                "Alternative methods might be more efficient"
            ],
            summarizationDate: nil,
            classification: "to_read"
        ),
        startTopicSession: { _ in throw CancellationError() }
    )
    .padding()
}
