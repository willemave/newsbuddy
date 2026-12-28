import AVFoundation
import XCTest
@testable import newsly

@MainActor
final class NarrationPlaybackServiceTests: XCTestCase {
    func testStaleEndNotificationCannotStopReplacementPlayback() async throws {
        let service = makeService()
        let firstTarget = NarrationTarget.audioEpisode(41)
        let replacementTarget = NarrationTarget.audioEpisode(42)
        var finishedTargets: [NarrationTarget] = []
        let firstItem = try service.playAudioStream(
            resource(id: 41),
            for: firstTarget,
            onFinished: { target, _ in finishedTargets.append(target) }
        )

        NotificationCenter.default.post(
            name: .AVPlayerItemDidPlayToEndTime,
            object: firstItem
        )
        _ = try service.playAudioStream(resource(id: 42), for: replacementTarget)
        await Task.yield()

        XCTAssertTrue(service.isSpeaking)
        XCTAssertEqual(service.speakingTarget, replacementTarget)
        XCTAssertTrue(finishedTargets.isEmpty)
        service.stop()
    }

    func testStaleFailureNotificationCannotStopReplacementPlayback() async throws {
        let service = makeService()
        let firstItem = try service.playAudioStream(
            resource(id: 41),
            for: .audioEpisode(41)
        )

        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: firstItem
        )
        _ = try service.playAudioStream(resource(id: 42), for: .audioEpisode(42))
        await Task.yield()

        XCTAssertTrue(service.isSpeaking)
        XCTAssertEqual(service.speakingTarget, .audioEpisode(42))
        service.stop()
    }

    func testPlaybackWithoutExplicitRatePreservesCurrentPreference() async throws {
        let service = makeService()
        service.setPlaybackRate(1.5)

        try await service.playStreamingNarration(for: .audioEpisode(42)) {
            self.resource(id: 42)
        }

        XCTAssertEqual(service.playbackRate, 1.5)
        service.stop()
    }

    func testSameTargetResumeReplacesCompletionHandler() async throws {
        let service = makeService()
        let target = NarrationTarget.audioEpisode(42)
        var firstFinishedTargets: [NarrationTarget] = []
        var resumedFinishedTargets: [NarrationTarget] = []
        var fetchCount = 0
        let item = try service.playAudioStream(
            resource(id: 42),
            for: target,
            onFinished: { target, _ in firstFinishedTargets.append(target) }
        )
        service.pause()

        try await service.playStreamingNarration(
            for: target,
            onFinished: { target, _ in resumedFinishedTargets.append(target) }
        ) {
            fetchCount += 1
            return self.resource(id: 42)
        }
        NotificationCenter.default.post(
            name: .AVPlayerItemDidPlayToEndTime,
            object: item
        )
        await Task.yield()

        XCTAssertEqual(fetchCount, 0)
        XCTAssertTrue(firstFinishedTargets.isEmpty)
        XCTAssertEqual(resumedFinishedTargets, [target])
    }

    func testNewStreamStartsBufferingAndShowsLoadingSnapshotWithoutZeroDuration() throws {
        let service = makeService()
        let target = NarrationTarget.audioEpisode(51)

        _ = try service.playAudioStream(resource(id: 51), for: target)
        XCTAssertTrue(service.isSpeaking)
        XCTAssertTrue(service.isBuffering)

        let loadingSnapshot = NarrationPlaybackSnapshot(
            playbackService: service,
            target: target,
            isPreparing: false
        )
        XCTAssertTrue(loadingSnapshot.isPreparing)
        XCTAssertFalse(loadingSnapshot.isPlaying)
        XCTAssertFalse(loadingSnapshot.canSeek)
        XCTAssertEqual(loadingSnapshot.loadingDurationLabel, "")

        service.pause()
        XCTAssertFalse(service.isBuffering)

        service.stop()
        XCTAssertFalse(service.isBuffering)
    }

    func testSnapshotDoesNotLeakAnotherTargetsProgressWhilePreparing() throws {
        let service = makeService()
        _ = try service.playAudioStream(resource(id: 61), for: .audioEpisode(61))
        service.progress.update(currentTime: 24, duration: 95)

        let otherTargetSnapshot = NarrationPlaybackSnapshot(
            playbackService: service,
            target: .audioEpisode(62),
            isPreparing: true
        )
        XCTAssertTrue(otherTargetSnapshot.isPreparing)
        XCTAssertEqual(otherTargetSnapshot.currentTime, 0)
        XCTAssertEqual(otherTargetSnapshot.duration, 0)
        XCTAssertEqual(otherTargetSnapshot.loadingDurationLabel, "")
        service.stop()
    }

    private func makeService() -> NarrationPlaybackService {
        let suiteName = "NarrationPlaybackServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let preferenceStore = NarrationPlaybackPreferenceStore(
            defaults: defaults,
            storageKey: "playbackRate"
        )
        return NarrationPlaybackService(preferenceStore: preferenceStore)
    }

    private func resource(id: Int) -> AuthorizedMediaResource {
        AuthorizedMediaResource(
            url: URL(string: "https://example.test/audio/\(id).mp3")!,
            headers: [:]
        )
    }
}
