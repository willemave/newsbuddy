#if DEBUG
import SwiftUI

/// DEBUG visual states for modal, alert, and News thumbnail visual verification.
struct E2EModalReviewVisualState: View {
    let state: String
    @State private var isSheetPresented = true
    @State private var showsAudioError = true
    @State private var digViewModel = BriefingDigViewModel(service: E2EDigStubService())

    var body: some View {
        Group {
            if state == "modal-news-thumb" {
                newsThumbnailFixture
            } else if state == "modal-audio-error" {
                Color.surfacePrimary.ignoresSafeArea()
                    .alert("Couldn’t load audio", isPresented: $showsAudioError) {
                        Button("Cancel", role: .cancel) {}
                        Button("Try again") {}
                    } message: {
                        Text("Check your connection and try again.")
                    }
            } else {
                Color.surfacePrimary.ignoresSafeArea()
                    .sheet(isPresented: $isSheetPresented) {
                        sheetBody
                    }
                    .task {
                        if state == "modal-dig" {
                            digViewModel.dig(
                                fragment: "harness-maxxing trap",
                                passageContext: "Benchmark scores reflect both model and harness."
                            )
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private var sheetBody: some View {
        switch state {
        case "modal-knowledge-status":
            KnowledgePreparationStatusSheet(
                content: ContentSummary(
                    id: 999_101,
                    contentType: .article,
                    url: "https://stratechery.com/2026/sample-essay",
                    title: "The Distribution Layer",
                    source: "Stratechery",
                    platform: nil,
                    status: .failed,
                    shortSummary: nil,
                    createdAt: "2026-12-28T10:00:00Z",
                    processedAt: nil,
                    isRead: false,
                    isSavedToKnowledge: true
                ),
                onRefresh: {},
                onReprocess: { true },
                onRemove: {}
            )
        case "modal-chapters":
            BriefingNarrationChapterSheet(
                narration: Self.sampleNarration,
                selectedIndex: 1,
                isPreparing: false,
                onSelect: { _ in }
            )
        case "modal-dig":
            BriefingDigSheet(viewModel: digViewModel)
                .presentationDetents([.fraction(0.75), .large])
                .presentationContentInteraction(.resizes)
                .presentationDragIndicator(.visible)
        default:
            EmptyView()
        }
    }

    private var newsThumbnailFixture: some View {
        ScrollView {
            VStack(spacing: 0) {
                EditorialMastheadHeader(
                    title: "Briefing",
                    titleAccessibilityIdentifier: "briefing.screen"
                )
                if let pair = Self.sampleNewsStory() {
                    BriefingStoryRowView(
                        model: pair.0,
                        story: pair.1,
                        isSelected: false,
                        onOpenSource: { _ in },
                        onOpenDiscussion: { _ in },
                        onMarkRead: {}
                    )
                    HairlineRule()
                        .padding(.horizontal, Spacing.appHorizontalMargin)
                }
            }
        }
        .background(Color.surfacePrimary.ignoresSafeArea())
    }

    private static var sampleNarration: BriefingNarration {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return BriefingNarration(
            episodeGroupId: "e2e-group",
            lensKey: "news",
            scope: nil,
            title: "Morning Briefing",
            status: .completed,
            playable: true,
            durationSeconds: 420,
            chapters: [
                AudioEpisode(
                    id: 1, kind: .briefing_narration, status: .completed,
                    title: "AI systems and inference economics",
                    sourceContentId: nil, sourceContentIds: [], sourceCount: 3, sourceTitles: [],
                    subtitle: "3 stories", artworkUrl: nil, durationSeconds: 150,
                    audioUrl: nil, streamUrl: nil, scriptText: nil, errorMessage: nil,
                    createdAt: now, updatedAt: nil
                ),
                AudioEpisode(
                    id: 2, kind: .briefing_narration, status: .completed,
                    title: "Cybersecurity and enterprise adoption",
                    sourceContentId: nil, sourceContentIds: [], sourceCount: 2, sourceTitles: [],
                    subtitle: "2 stories", artworkUrl: nil, durationSeconds: 120,
                    audioUrl: nil, streamUrl: nil, scriptText: nil, errorMessage: nil,
                    createdAt: now, updatedAt: nil
                ),
                AudioEpisode(
                    id: 3, kind: .briefing_narration, status: .processing,
                    title: "Semiconductors and supply chains",
                    sourceContentId: nil, sourceContentIds: [], sourceCount: 2, sourceTitles: [],
                    subtitle: "2 stories", artworkUrl: nil, durationSeconds: 150,
                    audioUrl: nil, streamUrl: nil, scriptText: nil, errorMessage: nil,
                    createdAt: now, updatedAt: nil
                ),
            ]
        )
    }

    private static func sampleNewsStory() -> (BriefingSegmentRenderModel, BriefingStoryRowModel)? {
        let source = APIBriefingSource(
            sourceKey: "news:9001",
            kind: "news",
            id: 9001,
            title: "Scott Wu on AI, Cybersecurity, and the Messy Middle",
            publisher: "Invest Like the Best",
            aggregator: nil,
            summary: "Cognition’s Scott Wu argues that AI’s promise depends on how quickly organizations put it to work—and defend against its risks.",
            keyPoints: nil,
            url: "https://example.com/scott-wu",
            imageUrl: "http://127.0.0.1:8100/static/images/thumbnails/61259-6dc4e3a1eacb447590f88f926efa547a.png",
            thumbnailUrl: "http://127.0.0.1:8100/static/images/thumbnails/61259-6dc4e3a1eacb447590f88f926efa547a.png",
            publishedAt: ServerDate.parse("2026-12-28T08:40:00Z"),
            contentType: .news,
            durationSeconds: nil,
            readingMinutes: nil,
            read: false,
            discussion: nil
        )
        let createdAt = ServerDate.parse("2026-12-28T08:40:00Z") ?? Date()
        let segment = APIBriefingSegment(
            id: 9001,
            createdAt: createdAt,
            status: "active",
            kind: .story_group,
            storyGroup: APIBriefingStoryGroup(
                leadSourceKey: source.sourceKey,
                relatedSourceKeys: [],
                sourceCount: 1,
                newestPublishedAt: createdAt
            ),
            narrationText: "",
            blocks: [],
            sourceKeys: [source.sourceKey]
        )
        let sourcesByKey = [source.sourceKey: source]
        guard let story = BriefingStoryRowModel(segment: segment, sourcesByKey: sourcesByKey) else {
            return nil
        }
        let renderModel = BriefingSegmentRenderModel(
            segment: segment,
            sourcesByKey: sourcesByKey
        )
        return (renderModel, story)
    }
}

private final class E2EDigStubService: BriefingServicing {
    func fetchIndex(ifNoneMatch etag: String?) async throws -> BriefingIndexFetchResult { throw CancellationError() }
    func fetchLens(key: String, limit: Int?, cursor: String?) async throws -> APIBriefingLensResponse { throw CancellationError() }
    func markRead(sourceKeys: [String]) async throws -> APIBriefingReadMarkResponse { throw CancellationError() }
    func markLensRead(key: String) async throws -> APIBriefingReadMarkResponse { throw CancellationError() }
    func requestRefresh() async throws -> APIBriefingRefreshResponse { throw CancellationError() }
    func fetchRefreshStatus(taskID: Int) async throws -> APIBriefingRefreshStatusResponse { throw CancellationError() }
    func completeFirstRun() async throws {}
    func digSearch(fragment: String) async throws -> APIBriefingDigSearchResponse {
        APIBriefingDigSearchResponse(
            results: [
                APIBriefingDigSearchResult(
                    title: "Evaluating agent harnesses on Terminal-Bench 2.0",
                    url: "https://example.com/terminal-bench",
                    snippet: "Harness changes accounted for a 14-point swing without model updates.",
                    publishedDate: "2026-11-12"
                ),
                APIBriefingDigSearchResult(
                    title: "Why deployment rules belong outside optimization loops",
                    url: "https://example.com/deployment-rules",
                    snippet: "Keeping safety invariants outside the loop prevents benchmark gaming.",
                    publishedDate: "2026-11-18"
                ),
            ],
            elapsedMs: 120
        )
    }
    func digSummarize(
        fragment: String,
        passageContext: String,
        results: [APIBriefingDigSearchResult]
    ) async throws -> APIBriefingDigSummarizeResponse {
        APIBriefingDigSummarizeResponse(
            summary: "**Harness choices often outweigh model swaps** on agent benchmarks [1]. Separating evaluation metrics from production policy constraints keeps teams from overfitting to a single scaffold [2].",
            model: "stub",
            elapsedMs: 240
        )
    }
    func requestNarration(lensKey: String) async throws -> BriefingNarration { throw CancellationError() }
    func retryNarration(episodeGroupID: String) async throws -> BriefingNarration { throw CancellationError() }
    func fetchNarration(episodeGroupID: String) async throws -> BriefingNarration { throw CancellationError() }
}
#endif
