import SwiftUI

struct BriefingDigSheet: View {
    let viewModel: BriefingDigViewModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var safariItem: BriefingSafariItem?

    var body: some View {
        VStack(spacing: 0) {
            MiniSheetHeader(
                title: "Dig deeper",
                titleAccessibilityIdentifier: "briefing.dig_sheet"
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    fragmentHeader
                    stateContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.top, 4)
                .padding(.bottom, 32)
            }
        }
        .background(Color.surfacePrimary.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .animation(
            AppMotion.respectingReduceMotion(reduceMotion, AppMotion.subtle),
            value: viewModel.stateKey
        )
        .sheet(item: $safariItem) { item in
            SafariView(url: item.url)
                .ignoresSafeArea()
        }
    }

    private var fragmentHeader: some View {
        Label(viewModel.fragment ?? "Dig deeper", systemImage: "magnifyingglass")
            .font(.appControl.weight(.semibold))
            .foregroundStyle(Color.onSurfaceSecondary)
            .lineLimit(2)
    }

    @ViewBuilder
    private var stateContent: some View {
        switch viewModel.state {
        case .idle:
            EmptyView()
        case .searching:
            loadingRow("Searching the web…")
                .transition(.opacity)
        case .summarizing(let results):
            VStack(alignment: .leading, spacing: 16) {
                loadingRow("Summarizing…")
                resultLinks(results)
            }
            .transition(.opacity)
        case .loaded(let results, let summary):
            VStack(alignment: .leading, spacing: 16) {
                SelectableMarkdownView(
                    markdown: BriefingDigViewModel.citationLinkedMarkdown(summary),
                    adjustsFontForContentSizeCategory: true,
                    linkAction: { citationAction(for: $0, results: results) }
                )
                    .accessibilityIdentifier("briefing.dig_summary")
                resultLinks(results)
            }
            .transition(.opacity)
        case .error(let message):
            VStack(alignment: .leading, spacing: 12) {
                Text(message)
                    .font(.appControl)
                    .foregroundStyle(Color.statusDestructive)
                Button("Try again") {
                    viewModel.retry()
                }
                .font(.appControl.weight(.semibold))
                .foregroundStyle(Color.brandPrimary)
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .accessibilityIdentifier("briefing.dig_retry")
            }
            .transition(.opacity)
        }
    }

    private func loadingRow(_ label: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(label)
                .font(.appControl)
                .foregroundStyle(Color.onSurfaceSecondary)
        }
    }

    private func citationAction(
        for url: URL,
        results: [APIBriefingDigSearchResult]
    ) -> UIAction? {
        guard url.scheme == "digsource",
              let index = Int(url.host ?? ""),
              index >= 1,
              index <= results.count,
              let sourceURL = URL(string: results[index - 1].url)
        else { return nil }
        return UIAction { _ in
            safariItem = BriefingSafariItem(url: sourceURL)
        }
    }

    @ViewBuilder
    private func resultLinks(_ results: [APIBriefingDigSearchResult]) -> some View {
        if !results.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Sources")
                    .kicker()
                ForEach(Array(results.prefix(5).enumerated()), id: \.offset) { _, result in
                    if let url = URL(string: result.url) {
                        Button {
                            safariItem = BriefingSafariItem(url: url)
                        } label: {
                            Text(result.title)
                                .font(.appControl.weight(.semibold))
                                .foregroundStyle(Color.brandPrimary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
struct BriefingSafariItem: Identifiable {
    let url: URL

    var id: String {
        url.absoluteString
    }
}

struct BriefingNarrationChapterSheetItem: Identifiable {
    let lensKey: String
    let episodeGroupID: String

    var id: String { episodeGroupID }
}

struct BriefingNarrationChapterSheet: View {
    @Environment(\.dismiss) private var dismiss

    let narration: BriefingNarration
    let selectedIndex: Int
    let isPreparing: Bool
    let onSelect: (Int) -> Void

    var body: some View {
        EditorialSheetContainer(fallbackHeight: 340) {
            VStack(spacing: 0) {
                MiniSheetHeader(
                    title: "Chapters",
                    titleAccessibilityIdentifier: "briefing.narration.chapter_sheet"
                )

                VStack(spacing: 0) {
                    ForEach(
                        Array(narration.chapters.enumerated()),
                        id: \.element.id
                    ) { index, chapter in
                        if index > 0 {
                            HairlineRule()
                        }

                        Button {
                            onSelect(index)
                            dismiss()
                        } label: {
                            chapterRow(chapter, index: index)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(chapterAccessibilityLabel(chapter, index: index))
                        .accessibilityIdentifier("briefing.narration.chapter.\(index + 1)")
                    }
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.bottom, 20)
            }
        }
    }

    private func chapterRow(_ chapter: AudioEpisode, index: Int) -> some View {
        let isCurrent = index == selectedIndex
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(chapter.title)
                    .font(isCurrent ? .sheetRowTitle : .appControl)
                    .foregroundStyle(Color.onSurface)
                    .multilineTextAlignment(.leading)

                let detail = chapterDetail(chapter)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.sheetRowSubtitle)
                        .foregroundStyle(
                            chapter.isFailed ? Color.statusDestructive : Color.onSurfaceSecondary
                        )
                        .multilineTextAlignment(.leading)
                }
            }

            Spacer(minLength: 8)

            if isPreparing && isCurrent {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.brandPrimary)
            } else if isCurrent {
                Image(systemName: "checkmark")
                    .font(.appSymbol(size: 13, weight: .semibold))
                    .foregroundStyle(Color.brandPrimary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func chapterDetail(_ chapter: AudioEpisode) -> String {
        var parts: [String] = []
        if let subtitle = chapter.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if let duration = chapter.durationSeconds, duration > 0 {
            parts.append("\(max(1, Int((Double(duration) / 60).rounded()))) min")
        }
        if chapter.isGenerating {
            parts.append("preparing")
        } else if chapter.isFailed {
            parts.append("tap to retry")
        }
        return parts.joined(separator: " · ")
    }

    private func chapterAccessibilityLabel(_ chapter: AudioEpisode, index: Int) -> String {
        let detail = chapterDetail(chapter)
        let detailSuffix = detail.isEmpty ? "" : ", \(detail)"
        return "Chapter \(index + 1) of \(narration.chapters.count), \(chapter.title)\(detailSuffix)"
    }
}

/// Keeps deck creation and errors in the briefing's existing creation form.
struct BriefingSourceDeckCreateSheet: View {
    let source: APIBriefingSource
    let viewModel: BriefingSourceActionViewModel
    let focusRecorder: LearningDeckFocusRecorder
    let onCreated: (LearningDeck) -> Void

    @State private var errorMessage: String?

    var body: some View {
        LearningDeckCreateSheet(
            sourceTitle: source.title,
            isSubmitting: viewModel.isCreatingDeck,
            focusRecorder: focusRecorder,
            onCreate: createDeck
        )
        .alert("Couldn’t create deck", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "Check your connection and try again.")
        }
        .interactiveDismissDisabled(viewModel.isCreatingDeck)
    }

    private func createDeck(focus: String?) async -> Bool {
        guard let identity = BriefingSourceActionViewModel.knowledgeSource(for: source) else {
            return false
        }
        let deck = await viewModel.createDeck(source: identity, focus: focus)
        guard !Task.isCancelled else { return false }
        if let deck {
            onCreated(deck)
            return true
        }
        errorMessage = "Check your connection and try again."
        return false
    }
}
