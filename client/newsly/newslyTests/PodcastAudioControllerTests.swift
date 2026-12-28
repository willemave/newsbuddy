import XCTest
@testable import newsly

@MainActor
final class PodcastAudioControllerTests: XCTestCase {
    func testNavigationInvalidatesDeferredEpisodeCreation() async throws {
        let content = try makeContent(id: 41)
        let service = DeferredPodcastAudioEpisodeService(
            episodesByContentID: [content.id: makeEpisode(id: 141, contentID: content.id)],
            deferredCreationContentIDs: [content.id]
        )
        let playbackService = makePlaybackService()
        let controller = PodcastAudioController(
            playbackService: playbackService,
            audioEpisodeService: service
        )

        let playbackTask = Task { @MainActor in
            try await controller.handleAudio(for: content, currentContentId: content.id)
        }
        let didBeginCreation = await waitUntil(attempts: 200) {
            service.isCreationPending(for: content.id)
        }
        XCTAssertTrue(didBeginCreation)

        controller.stopIfSpeaking(forContentId: content.id)
        service.resolveCreation(for: content.id)
        try await playbackTask.value

        XCTAssertTrue(service.streamEpisodeIDs.isEmpty)
        XCTAssertFalse(playbackService.isSpeaking)
        XCTAssertNil(playbackService.speakingTarget)
    }

    func testDismissWithoutLoadedContentInvalidatesDeferredStream() async throws {
        let content = try makeContent(id: 42)
        let episode = makeEpisode(id: 142, contentID: content.id)
        let service = DeferredPodcastAudioEpisodeService(
            episodesByContentID: [content.id: episode],
            deferredStreamEpisodeIDs: [episode.id]
        )
        let playbackService = makePlaybackService()
        let controller = PodcastAudioController(
            playbackService: playbackService,
            audioEpisodeService: service
        )

        let playbackTask = Task { @MainActor in
            try await controller.handleAudio(for: content, currentContentId: content.id)
        }
        let didBeginStream = await waitUntil(attempts: 200) {
            service.isStreamPending(for: episode.id)
        }
        XCTAssertTrue(didBeginStream)

        controller.stopIfSpeaking(forContentId: nil)
        service.resolveStream(for: episode.id)
        try await playbackTask.value

        XCTAssertFalse(playbackService.isSpeaking)
        XCTAssertNil(playbackService.speakingTarget)
    }

    func testLatestContentWinsWhenEarlierEpisodeCreationFinishesLast() async throws {
        let firstContent = try makeContent(id: 43)
        let latestContent = try makeContent(id: 44)
        let firstEpisode = makeEpisode(id: 143, contentID: firstContent.id)
        let latestEpisode = makeEpisode(id: 144, contentID: latestContent.id)
        let service = DeferredPodcastAudioEpisodeService(
            episodesByContentID: [
                firstContent.id: firstEpisode,
                latestContent.id: latestEpisode,
            ],
            deferredCreationContentIDs: [firstContent.id, latestContent.id]
        )
        let playbackService = makePlaybackService()
        let controller = PodcastAudioController(
            playbackService: playbackService,
            audioEpisodeService: service
        )

        let firstTask = Task { @MainActor in
            try await controller.handleAudio(
                for: firstContent,
                currentContentId: firstContent.id
            )
        }
        let didBeginFirstCreation = await waitUntil(attempts: 200) {
            service.isCreationPending(for: firstContent.id)
        }
        XCTAssertTrue(didBeginFirstCreation)

        let latestTask = Task { @MainActor in
            try await controller.handleAudio(
                for: latestContent,
                currentContentId: latestContent.id
            )
        }
        let didBeginLatestCreation = await waitUntil(attempts: 200) {
            service.isCreationPending(for: latestContent.id)
        }
        XCTAssertTrue(didBeginLatestCreation)

        service.resolveCreation(for: latestContent.id)
        try await latestTask.value
        service.resolveCreation(for: firstContent.id)
        try await firstTask.value

        XCTAssertEqual(service.streamEpisodeIDs, [latestEpisode.id])
        XCTAssertEqual(playbackService.speakingTarget, .audioEpisode(latestEpisode.id))
        playbackService.stop()
    }

    func testTappingAudioWhileLoadingOrBufferingCancelsPlayback() async throws {
        let content = try makeContent(id: 45)
        let episode = makeEpisode(id: 145, contentID: content.id)
        let service = DeferredPodcastAudioEpisodeService(
            episodesByContentID: [content.id: episode],
            deferredCreationContentIDs: [content.id]
        )
        let playbackService = makePlaybackService()
        let controller = PodcastAudioController(
            playbackService: playbackService,
            audioEpisodeService: service
        )

        let creationTask = Task { @MainActor in
            try await controller.handleAudio(for: content, currentContentId: content.id)
        }
        let didBeginCreation = await waitUntil(attempts: 200) {
            service.isCreationPending(for: content.id)
        }
        XCTAssertTrue(didBeginCreation)
        XCTAssertTrue(controller.isLoading(for: content))
        XCTAssertFalse(controller.isActive(for: content))

        // Tapping while preparing cancels before any stream starts.
        try await controller.handleAudio(for: content, currentContentId: content.id)
        service.resolveCreation(for: content.id)
        try await creationTask.value
        XCTAssertFalse(controller.isLoading(for: content))
        XCTAssertNil(playbackService.speakingTarget)

        // Starting a stream keeps isLoading true while AVPlayer is buffering,
        // and tapping again stops and clears playback.
        let immediateService = DeferredPodcastAudioEpisodeService(
            episodesByContentID: [content.id: episode]
        )
        let bufferingController = PodcastAudioController(
            playbackService: playbackService,
            audioEpisodeService: immediateService
        )
        try await bufferingController.handleAudio(for: content, currentContentId: content.id)
        XCTAssertTrue(playbackService.isBuffering)
        XCTAssertTrue(bufferingController.isLoading(for: content))
        XCTAssertFalse(bufferingController.isActive(for: content))

        try await bufferingController.handleAudio(for: content, currentContentId: content.id)
        XCTAssertFalse(playbackService.isSpeaking)
        XCTAssertFalse(playbackService.isBuffering)
        XCTAssertFalse(bufferingController.isLoading(for: content))
        XCTAssertNil(playbackService.speakingTarget)
    }

    func testStaleFailureAfterCancellationDoesNotThrowOrClearRestartedLoading() async throws {
        let content = try makeContent(id: 46)
        let episode = makeEpisode(id: 146, contentID: content.id)
        let service = DeferredPodcastAudioEpisodeService(
            episodesByContentID: [content.id: episode],
            deferredCreationContentIDs: [content.id]
        )
        let playbackService = makePlaybackService()
        let controller = PodcastAudioController(
            playbackService: playbackService,
            audioEpisodeService: service
        )

        // Start generation 1.
        let firstTask = Task { @MainActor in
            try await controller.handleAudio(for: content, currentContentId: content.id)
        }
        let didBeginFirst = await waitUntil(attempts: 200) {
            service.pendingCreationCount(for: content.id) == 1
        }
        XCTAssertTrue(didBeginFirst)

        // Cancel generation 1, then immediately start generation 3 for the same content.
        controller.stopIfSpeaking(forContentId: content.id)
        XCTAssertFalse(controller.isLoading(for: content))

        let restartedTask = Task { @MainActor in
            try await controller.handleAudio(for: content, currentContentId: content.id)
        }
        let didBeginRestart = await waitUntil(attempts: 200) {
            service.pendingCreationCount(for: content.id) == 2
        }
        XCTAssertTrue(didBeginRestart)
        XCTAssertTrue(controller.isLoading(for: content))

        // Fail generation 1 with a non-cancellation error: it must not throw or clear generation 3.
        service.failOldestCreation(
            for: content.id,
            error: NSError(domain: "PodcastAudioControllerTests", code: 500)
        )
        try await firstTask.value
        XCTAssertTrue(controller.isLoading(for: content))

        // Now resolve generation 3 cleanly.
        service.resolveCreation(for: content.id)
        try await restartedTask.value
        XCTAssertEqual(playbackService.speakingTarget, .audioEpisode(episode.id))
        playbackService.stop()
    }

    private func makePlaybackService() -> NarrationPlaybackService {
        let suiteName = "PodcastAudioControllerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return NarrationPlaybackService(
            preferenceStore: NarrationPlaybackPreferenceStore(
                defaults: defaults,
                storageKey: "playbackRate"
            )
        )
    }

    private func makeContent(id: Int) throws -> ContentDetail {
        ContentDetail(
            api: APIContentDetailResponse(
                id: id,
                contentType: .article,
                url: "https://example.test/content/\(id)",
                sourceUrl: nil,
                discussionUrl: nil,
                title: nil,
                displayTitle: "Content \(id)",
                source: nil,
                status: .completed,
                errorMessage: nil,
                retryCount: 0,
                metadata: [:],
                createdAt: try XCTUnwrap(ServerDate.parse("2026-08-07T12:00:00Z")),
                updatedAt: nil,
                processedAt: nil,
                checkedOutBy: nil,
                checkedOutAt: nil,
                publicationDate: nil,
                summary: nil,
                shortSummary: nil,
                summaryKind: nil,
                summaryVersion: nil,
                structuredSummary: nil,
                longformArtifact: nil,
                feedPreview: nil,
                artifactType: nil,
                previewBullets: nil,
                reasonToRead: nil,
                fullMarkdown: nil,
                bodyKind: nil,
                bodyFormat: nil,
                newsArticleUrl: nil,
                newsDiscussionUrl: nil,
                newsKeyPoints: nil,
                newsSummary: nil,
                imageUrl: nil,
                thumbnailUrl: nil,
                detectedFeed: nil
            )
        )
    }

    private func makeEpisode(id: Int, contentID: Int) -> AudioEpisode {
        AudioEpisode(
            id: id,
            kind: .content_council_discussion,
            status: .completed,
            title: "Content discussion",
            sourceContentId: contentID,
            sourceContentIds: [contentID],
            sourceCount: 1,
            sourceTitles: ["Content \(contentID)"],
            subtitle: nil,
            artworkUrl: nil,
            durationSeconds: nil,
            audioUrl: nil,
            streamUrl: nil,
            scriptText: nil,
            errorMessage: nil,
            createdAt: Date(timeIntervalSince1970: 1_800_000_200),
            updatedAt: nil
        )
    }

}

@MainActor
private final class DeferredPodcastAudioEpisodeService: PodcastAudioEpisodeServicing {
    private let episodesByContentID: [Int: AudioEpisode]
    private let deferredCreationContentIDs: Set<Int>
    private let deferredStreamEpisodeIDs: Set<Int>
    private var creationContinuations: [Int: [CheckedContinuation<AudioEpisode, Error>]] = [:]
    private var streamContinuations: [Int: CheckedContinuation<AuthorizedMediaResource, Error>] = [:]

    private(set) var streamEpisodeIDs: [Int] = []

    init(
        episodesByContentID: [Int: AudioEpisode],
        deferredCreationContentIDs: Set<Int> = [],
        deferredStreamEpisodeIDs: Set<Int> = []
    ) {
        self.episodesByContentID = episodesByContentID
        self.deferredCreationContentIDs = deferredCreationContentIDs
        self.deferredStreamEpisodeIDs = deferredStreamEpisodeIDs
    }

    func streamResource(for episode: AudioEpisode) async throws -> AuthorizedMediaResource {
        streamEpisodeIDs.append(episode.id)
        if deferredStreamEpisodeIDs.contains(episode.id) {
            return try await withCheckedThrowingContinuation { continuation in
                streamContinuations[episode.id] = continuation
            }
        }
        return resource(for: episode.id)
    }

    func createContentCouncilEpisode(contentId: Int) async throws -> AudioEpisode {
        return try await createEpisode(for: contentId)
    }

    func createNewsItemDiscussionEpisode(newsItemId: Int) async throws -> AudioEpisode {
        return try await createEpisode(for: newsItemId)
    }

    func isCreationPending(for contentID: Int) -> Bool {
        pendingCreationCount(for: contentID) > 0
    }

    func pendingCreationCount(for contentID: Int) -> Int {
        creationContinuations[contentID]?.count ?? 0
    }

    func isStreamPending(for episodeID: Int) -> Bool {
        streamContinuations[episodeID] != nil
    }

    func resolveCreation(for contentID: Int) {
        guard let episode = episodesByContentID[contentID] else {
            XCTFail("Missing episode fixture for content \(contentID)")
            return
        }
        popOldestCreationContinuation(for: contentID)?.resume(returning: episode)
    }

    func failOldestCreation(for contentID: Int, error: Error) {
        popOldestCreationContinuation(for: contentID)?.resume(throwing: error)
    }

    private func popOldestCreationContinuation(for contentID: Int) -> CheckedContinuation<AudioEpisode, Error>? {
        guard var list = creationContinuations[contentID], !list.isEmpty else {
            return nil
        }
        let first = list.removeFirst()
        if list.isEmpty {
            creationContinuations.removeValue(forKey: contentID)
        } else {
            creationContinuations[contentID] = list
        }
        return first
    }

    func resolveStream(for episodeID: Int) {
        streamContinuations.removeValue(forKey: episodeID)?.resume(
            returning: resource(for: episodeID)
        )
    }

    private func createEpisode(for contentID: Int) async throws -> AudioEpisode {
        guard let episode = episodesByContentID[contentID] else {
            throw NSError(domain: "DeferredPodcastAudioEpisodeService", code: contentID)
        }
        guard deferredCreationContentIDs.contains(contentID) else { return episode }
        return try await withCheckedThrowingContinuation { continuation in
            creationContinuations[contentID, default: []].append(continuation)
        }
    }

    private func resource(for episodeID: Int) -> AuthorizedMediaResource {
        AuthorizedMediaResource(
            url: URL(string: "https://example.test/audio/\(episodeID).mp3")!,
            headers: [:]
        )
    }
}
