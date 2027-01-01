import Foundation
import Observation

private let briefingReadFlushDebounceNanoseconds: UInt64 = 300_000_000
private let briefingReadFlushRetryNanoseconds: UInt64 = 2_000_000_000
private let briefingFirstRunCompletionRetryNanoseconds: UInt64 = 2_000_000_000
private let briefingIndexFreshnessInterval: TimeInterval = 15 * 60
private let briefingRefreshLogger = BriefingPerformance.logger

private enum BriefingDestination: Equatable {
    case lens(String)
}

@MainActor
@Observable
final class BriefingViewModel {
    static let firstRunNewsLensKey = "news-first-run"
    enum TaskKey: Hashable {
        case lens(String)
        case readDebounce
        case readPersistence
        case snapshotSave
    }

    struct ReadVersionCompatibility {
        let oldestCompatibleVersion: Int
        let currentVersion: Int
    }

    enum PagingError: LocalizedError {
        case missingCursor

        var errorDescription: String? {
            "The Briefing page was incomplete but did not include a continuation cursor."
        }
    }

    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case empty
        case error(String)
    }

    typealias RefreshPhase = BriefingIndexSynchronizer.RefreshPhase

    private(set) var index: APIBriefingIndexResponse?
    private(set) var orderedLenses: [APIBriefingLensSummary] = []
    var lensStates: [String: BriefingLensState] = [:]
    private(set) var state: LoadState = .idle
    private(set) var refreshPhase: RefreshPhase = .idle
    private var destination: BriefingDestination?
    private(set) var isActive = false
    /// Direct loads may prefetch; lifecycle deactivation pauses speculative neighbors.
    @ObservationIgnored private var allowsNeighborPrefetch = true
    /// True while the selected lens is scrolled into reading — the masthead
    /// above the pager collapses to hand the space to the content.
    private(set) var isMastheadCompact = false
    private(set) var markingAllReadLensKey: String?
    private var dismissedFirstRunID: Int?

    @ObservationIgnored let service: BriefingServicing
    @ObservationIgnored let narrationController: BriefingNarrationController
    @ObservationIgnored private let snapshotStore: BriefingSnapshotStoring?
    @ObservationIgnored private let indexSynchronizer: BriefingIndexSynchronizer
    @ObservationIgnored private let firstRunCoordinator: BriefingFirstRunCoordinator
    @ObservationIgnored private let indexFreshnessInterval: TimeInterval
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored let lensRetention: BriefingLensRetentionPolicy
    @ObservationIgnored let tasks = TaskBag<TaskKey>()
    @ObservationIgnored private var pendingReadKeys: Set<String> = []
    @ObservationIgnored var optimisticallyReadSourceKeys: Set<String> = []
    @ObservationIgnored private var sourceByKey: [String: APIBriefingSource] = [:]
    @ObservationIgnored private var lensKeysBySourceKey: [String: Set<String>] = [:]
    @ObservationIgnored var readVersionCompatibility: ReadVersionCompatibility?
    @ObservationIgnored private var staleReadReconciliationVersions: Range<Int>?
    @ObservationIgnored private var headerPinnedLensKeys: Set<String> = []
    /// The news category to return to when the reader re-enters the news tier.
    @ObservationIgnored private var lastNewsLensKey: String?
    @ObservationIgnored private var lastValidatedAt: Date?

    init(
        service: BriefingServicing,
        audioEpisodeService: any BriefingAudioEpisodeServicing,
        playbackService: any BriefingNarrationPlaybackControlling,
        snapshotStore: BriefingSnapshotStoring? = nil,
        refreshPollDelays: [UInt64] = briefingRefreshPollDelaysNanoseconds,
        firstRunCompletionRetryDelay: UInt64 = briefingFirstRunCompletionRetryNanoseconds,
        firstRunPollingDelay: UInt64 = 1_500_000_000,
        lensRetentionScheduler: (any BriefingLensRetentionScheduling)? = nil,
        indexFreshnessInterval: TimeInterval = briefingIndexFreshnessInterval,
        now: @escaping () -> Date = { AppClock.now }
    ) {
        self.service = service
        self.snapshotStore = snapshotStore
        self.indexFreshnessInterval = indexFreshnessInterval
        self.now = now
        self.narrationController = BriefingNarrationController(
            briefingService: service,
            audioEpisodeService: audioEpisodeService,
            playbackService: playbackService
        )
        self.lensRetention = BriefingLensRetentionPolicy(
            scheduler: lensRetentionScheduler ?? BriefingLensRetentionScheduler()
        )
        self.firstRunCoordinator = BriefingFirstRunCoordinator(
            service: service,
            completionRetryDelay: firstRunCompletionRetryDelay,
            pollingDelay: firstRunPollingDelay
        )
        let indexSynchronizer = BriefingIndexSynchronizer(
            service: service,
            refreshPollDelays: refreshPollDelays
        )
        self.indexSynchronizer = indexSynchronizer
        indexSynchronizer.onRefreshPhaseChange = { [weak self] phase in
            self?.refreshPhase = phase
        }
    }

    deinit {
        tasks.cancelAll()
    }

    var selectedLens: APIBriefingLensResponse? {
        guard let selectedLensKey else { return nil }
        return lensStates[selectedLensKey]?.document
    }

    func noteFirstPassageVisible(for lensKey: String) {
        BriefingPerformance.signposter.emitEvent("first-passage-visible")
        briefingRefreshLogger.info(
            "First Lens passage visible | key=\(lensKey, privacy: .public)"
        )
    }

    var selectedLensKey: String? {
        guard case .lens(let key) = destination else { return nil }
        return key
    }

    var firstRun: APIBriefingFirstRunProgress? {
        guard let progress = index?.firstRun, progress.runId != dismissedFirstRunID else {
            return nil
        }
        return progress
    }

    var newsLenses: [APIBriefingLensSummary] {
        orderedLenses.filter { $0.tier == .news }
    }

    var isProvisionalFirstRunNewsOnly: Bool {
        newsLenses.count == 1 && newsLenses[0].key == Self.firstRunNewsLensKey
    }

    var showsNewsCategoryStrip: Bool {
        isNewsTierSelected && !newsLenses.isEmpty && !isProvisionalFirstRunNewsOnly
    }

    /// Podcasts / articles — every non-news lens keeps its own pill.
    var fixedLenses: [APIBriefingLensSummary] {
        orderedLenses.filter { $0.tier != .news }
    }

    var isNewsTierSelected: Bool {
        selectedLensSummary?.tier == .news
    }

    var newsUnreadSourceCount: Int {
        newsLenses.reduce(0) { $0 + $1.unreadSourceCount }
    }

    /// Pages the content pager swipes through: news categories followed by the
    /// fixed podcast and article lenses, matching the top-level tier strip.
    var pagerLenses: [APIBriefingLensSummary] {
        newsLenses + fixedLenses
    }

    var selectedLensSummary: APIBriefingLensSummary? {
        orderedLenses.first { $0.key == selectedLensKey }
    }

    var activeSectionTitle: String {
        if isNewsTierSelected { return "News" }
        return selectedLensSummary?.title ?? "News"
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        if !active, let selectedLensKey {
            beginLensRetention(for: selectedLensKey)
        }
        isActive = active
        allowsNeighborPrefetch = active
        if active, let selectedLensKey {
            protectLens(selectedLensKey)
            resumeSelectedLensLoadOnReactivation(key: selectedLensKey)
        }
        indexSynchronizer.setActive(active) { [weak self] in
            await self?.loadIndexIfNeeded()
        }
        if !active {
            cancelBackgroundLensLoads()
            firstRunCoordinator.stopPolling()
        } else {
            scheduleFirstRunPollIfNeeded()
        }
    }

    func loadIndexIfNeeded() async {
        guard index == nil else {
            await refreshIndexIfStale()
            return
        }
        // Cold start: paint the last briefing immediately, then revalidate
        // against the server via ETag; a version bump refetches the lenses.
        if await restoreFromSnapshot() {
            await refreshIndexIfStale()
            return
        }
        await loadIndex(force: true)
    }

    func refreshIndex() async {
        await loadIndex(force: false)
    }

    private func refreshIndexIfStale() async {
        if let lastValidatedAt {
            let age = now().timeIntervalSince(lastValidatedAt)
            if age >= 0, age < indexFreshnessInterval {
                briefingRefreshLogger.info(
                    "Index refresh skipped | reason=fresh age_seconds=\(Int(age), privacy: .public) freshness_seconds=\(Int(self.indexFreshnessInterval), privacy: .public)"
                )
                loadWorkingSet()
                return
            }
        }
        await refreshIndex()
    }

    func pullToRefresh() async {
        await indexSynchronizer.refresh(
            prepare: { [weak self] in
                self?.cancelBackgroundLensLoads()
                await self?.flushPendingReadMarks()
                self?.reconcileReadRetirementsForManualRefresh()
            },
            onIndexResult: { [weak self] result in
                self?.applyValidatedIndexResult(result)
            }
        )
    }

    private func shouldDismissReadyFirstRun(navigatingTo key: String) -> Bool {
        guard let progress = firstRun, progress.phase == .ready else { return false }
        // Keep first-run progress alive while any subscribed tier settled with zero
        // ready items (e.g. all-failed Podcasts), or when navigating directly to a
        // tier with zero ready items (e.g. empty "Add a podcast" state).
        let hasFailedSubscribedTier = progress.tiers.contains {
            $0.sourceCount > 0 && $0.ready == 0
        }
        if hasFailedSubscribedTier {
            return false
        }
        if let targetTier = orderedLenses.first(where: { $0.key == key })?.tier.rawValue,
           let targetProgress = progress.tiers.first(where: { $0.tier == targetTier }),
           targetProgress.ready == 0 {
            return false
        }
        return true
    }

    func selectLens(key: String) {
        guard destination != .lens(key) else { return }
        if shouldDismissReadyFirstRun(navigatingTo: key) {
            dismissFirstRun()
        }
        if let selectedLensKey {
            beginLensRetention(for: selectedLensKey)
        }
        destination = .lens(key)
        protectLens(key)
        cancelLensLoads(except: key)
        noteSelectionChanged()
        loadWorkingSet()
    }

    /// Tapping the single News pill: return to the last-read category, or the
    /// first one on the first visit.
    func selectNewsTier() {
        guard let targetKey = resolvedNewsLensKey() else { return }
        selectLens(key: targetKey)
    }

    func setHeaderPinned(_ pinned: Bool, forLens key: String) {
        // Called on every collapse sample; skip the observable write when
        // nothing changed.
        guard headerPinnedLensKeys.contains(key) != pinned else {
            refreshHeaderChrome()
            return
        }
        if pinned {
            headerPinnedLensKeys.insert(key)
        } else {
            headerPinnedLensKeys.remove(key)
        }
        refreshHeaderChrome()
    }

    private func noteSelectionChanged() {
        if let selectedLensKey {
            materializeRenderModelIfNeeded(for: selectedLensKey)
        }
        if selectedLensSummary?.tier == .news {
            lastNewsLensKey = selectedLensKey
        }
        refreshHeaderChrome()
    }

    private func resolvedNewsLensKey() -> String? {
        if let lastNewsLensKey, newsLenses.contains(where: { $0.key == lastNewsLensKey }) {
            return lastNewsLensKey
        }
        return newsLenses.first?.key
    }

    private func refreshHeaderChrome() {
        let compact = selectedLensKey.map(headerPinnedLensKeys.contains) ?? false
        if isMastheadCompact != compact {
            isMastheadCompact = compact
        }
    }
    func markSegmentSeen(_ segment: APIBriefingSegment) {
        var keys = segment.sourceKeys
        if let related = segment.storyGroup?.relatedSourceKeys {
            keys.append(contentsOf: related)
        }
        markSourcesSeen(keys)
    }

    /// Discards cached lens bodies when the user flips News layout in Settings
    /// so Briefing immediately fetches the newly selected representation.
    func reloadForReadingExperienceChange() {
        indexSynchronizer.cancelIndexLoad()
        for key in Array(lensStates.keys) {
            tasks.cancel(.lens(key))
        }
        lensStates.removeAll()
        readVersionCompatibility = nil
        staleReadReconciliationVersions = nil
        rebuildSourceIndex()
        Task { [weak self] in
            await self?.loadIndex(force: true)
        }
    }

    func markSourcesSeen(_ sourceKeys: [String]) {
        let unreadKeys = uniqueBriefingSourceKeys(sourceKeys)
            .filter { source(for: $0)?.read == false }
        guard !unreadKeys.isEmpty else { return }
        // A lifecycle refresh may already have fetched the pre-read index but
        // not published it yet. Invalidate that delivery before changing local
        // state so it cannot immediately restore stale unread counters.
        indexSynchronizer.cancelIndexLoad()
        // Optimistic: grey-out and chip counters react as the reader scrolls,
        // before the debounced network flush. The server tolerates stale keys,
        // and failed flushes re-queue, so local state stays eventually consistent.
        markSourcesReadLocally(unreadKeys)
        pendingReadKeys.formUnion(unreadKeys)
        scheduleReadFlush()
    }

    func markAllSourcesRead(in lensKey: String) async throws {
        guard markingAllReadLensKey == nil else { return }
        guard orderedLenses.contains(where: {
            $0.key == lensKey && $0.unreadSourceCount > 0
        }) else { return }

        markingAllReadLensKey = lensKey
        defer { markingAllReadLensKey = nil }

        await flushPendingReadMarks()
        let response = try await service.markLensRead(key: lensKey)

        let loadedUnreadKeys = lensStates[lensKey]?.document?.sources.compactMap { source in
            source.read ? nil : source.sourceKey
        } ?? []
        if !loadedUnreadKeys.isEmpty {
            markSourcesReadLocally(loadedUnreadKeys)
        }
        setUnreadSourceCount(0, for: lensKey)

        indexSynchronizer.cancelIndexLoad()
        do {
            if let result = try await indexSynchronizer.load(force: true) {
                applyValidatedIndexResult(result)
            }
        } catch {
            briefingRefreshLogger.error(
                "Category read reconciliation failed | lens_key=\(lensKey, privacy: .public) version=\(response.version, privacy: .public) error=\(error.localizedDescription, privacy: .private)"
            )
        }
    }

    func source(for sourceKey: String) -> APIBriefingSource? {
        sourceByKey[sourceKey]
    }

    private func loadIndex(force: Bool) async {
        if index == nil {
            state = .loading
        }
        do {
            if let result = try await indexSynchronizer.load(force: force) {
                applyValidatedIndexResult(result)
            }
        } catch where ClientFailure.classify(error) == .cancelled {
            return
        } catch {
            if orderedLenses.isEmpty {
                let transportCode: String
                if case .connectivity(let code) = ClientFailure.classify(error) {
                    transportCode = String(code.rawValue)
                } else {
                    transportCode = "none"
                }
                briefingRefreshLogger.error(
                    "Initial index load failed | transport_code=\(transportCode, privacy: .public) error=\(error.localizedDescription, privacy: .private)"
                )
                state = .error(error.localizedDescription)
            }
        }
    }

    private func applyValidatedIndexResult(_ result: BriefingIndexFetchResult) {
        if case .value(let response, _) = result,
           staleReadReconciliationVersions?.contains(response.version) == true {
            briefingRefreshLogger.info(
                "Pre-mutation index response discarded | response_version=\(response.version, privacy: .public)"
            )
            return
        }
        lastValidatedAt = now()
        applyIndexResult(result)
        scheduleSnapshotSave()
    }

    private func applyIndexResult(_ result: BriefingIndexFetchResult) {
        switch result {
        case .notModified:
            state = orderedLenses.isEmpty && firstRun == nil ? .empty : .loaded
            loadWorkingSet()
        case .value(let response, _):
            applyIndex(response)
        }
    }

    private func applyIndex(_ response: APIBriefingIndexResponse) {
        if response.firstRun == nil {
            dismissedFirstRunID = nil
        }
        let versionChanged = index.map { $0.version != response.version } ?? false
        let layoutChanged = index.map { $0.readingExperience != response.readingExperience } ?? false
        if let compatibility = readVersionCompatibility,
           response.version != compatibility.currentVersion {
            readVersionCompatibility = nil
        }
        if layoutChanged {
            for key in Array(lensStates.keys) {
                tasks.cancel(.lens(key))
            }
            lensStates.removeAll()
            rebuildSourceIndex()
        } else if versionChanged {
            markLensesStale(validLensKeys: Set(response.lenses.map(\.key)))
        } else {
            let validKeys = Set(response.lenses.map(\.key))
            lensStates = lensStates.filter { validKeys.contains($0.key) }
            rebuildSourceIndex()
        }
        publishIndex(response)
        state = response.lenses.isEmpty && firstRun == nil ? .empty : .loaded
        if selectedLensKey == nil
            || !response.lenses.contains(where: { $0.key == selectedLensKey }) {
            let preferredLens = selectedLensKey == Self.firstRunNewsLensKey
                ? (newsLenses.first ?? orderedLenses.first)
                : orderedLenses.first
            destination = preferredLens.map { .lens($0.key) }
        }
        noteSelectionChanged()
        loadWorkingSet()
        scheduleSnapshotSave()
        scheduleFirstRunPollIfNeeded()
    }

    private func loadWorkingSet() {
        let workingSetKeys = workingSetLensKeys()
        let workingSet = Set(workingSetKeys)
        for key in Set(orderedLenses.map(\.key)).union(lensStates.keys)
            where !workingSet.contains(key) {
            tasks.cancel(.lens(key))
            mutateLensState(key) { $0.loadPhase = .idle }
        }
        guard let selectedKey = workingSetKeys.first else { return }
        loadLensIfNeeded(key: selectedKey)
        if let selected = lensStates[selectedKey]?.document,
           lensStates[selectedKey]?.isStale != true,
           !selected.hasMore,
           selected.version == index?.version {
            prefetchNeighborsIfSelected(selectedKey)
        }
    }

    func prefetchNeighborsIfSelected(_ loadedKey: String) {
        guard allowsNeighborPrefetch,
              loadedKey == selectedLensKey,
              let selected = lensStates[loadedKey]?.document,
              !selected.hasMore,
              lensStates[loadedKey]?.isStale != true else {
            return
        }
        for key in workingSetLensKeys().dropFirst() {
            loadLensIfNeeded(key: key)
        }
    }

    private func workingSetLensKeys() -> [String] {
        guard let selectedLensKey else { return [] }
        var keys = [selectedLensKey]
        let pages = pagerLenses
        guard let selectedIndex = pages.firstIndex(where: { $0.key == selectedLensKey }) else {
            return keys
        }
        for neighborIndex in [selectedIndex - 1, selectedIndex + 1]
            where pages.indices.contains(neighborIndex) {
            keys.append(pages[neighborIndex].key)
        }
        return keys
    }

    private func cancelBackgroundLensLoads() {
        let selectedKey = selectedLensKey
        for key in orderedLenses.map(\.key) where key != selectedKey {
            tasks.cancel(.lens(key))
            mutateLensState(key) { $0.loadPhase = .idle }
        }
    }

    private func cancelLensLoads(except retainedKey: String) {
        for key in Set(orderedLenses.map(\.key)).union(lensStates.keys) where key != retainedKey {
            tasks.cancel(.lens(key))
            mutateLensState(key) { $0.loadPhase = .idle }
        }
    }

    /// Applies the persisted briefing so the tab renders without waiting on
    /// the network. Returns false when there is nothing usable to restore.
    private func restoreFromSnapshot() async -> Bool {
        guard let snapshot = await snapshotStore?.load(),
              !snapshot.index.lenses.isEmpty || snapshot.index.firstRun != nil
        else { return false }
        publishIndex(snapshot.index)
        lensStates = snapshot.lenses.mapValues { BriefingLensState(document: $0) }
        rebuildSourceIndex()
        indexSynchronizer.restore(etag: snapshot.etag)
        lastValidatedAt = snapshot.lastValidatedAt
        state = .loaded
        if let savedKey = snapshot.selectedLensKey,
           snapshot.index.lenses.contains(where: { $0.key == savedKey }) {
            destination = .lens(savedKey)
        } else if selectedLensKey == nil
                    || !snapshot.index.lenses.contains(where: { $0.key == selectedLensKey }) {
            destination = orderedLenses.first.map { .lens($0.key) }
        }
        noteSelectionChanged()
        scheduleFirstRunPollIfNeeded()
        return true
    }

    func scheduleSnapshotSave() {
        guard let snapshotStore else { return }
        tasks.runReplacing(.snapshotSave) { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, let index = self.index else { return }
            let workingSet = Set(self.workingSetLensKeys())
            let snapshotLenses = self.lensStates.reduce(
                into: [String: APIBriefingLensResponse]()
            ) { result, entry in
                guard workingSet.contains(entry.key),
                      !entry.value.isStale,
                      let document = entry.value.document else { return }
                result[entry.key] = document
            }
            await snapshotStore.save(
                BriefingSnapshot(
                    userID: snapshotStore.userID,
                    index: self.indexForSnapshot(index),
                    etag: self.indexSynchronizer.etag,
                    selectedLensKey: self.selectedLensKey,
                    lenses: snapshotLenses,
                    lastValidatedAt: self.lastValidatedAt,
                    savedAt: AppClock.now
                )
            )
        }
    }

    private func indexForSnapshot(
        _ currentIndex: APIBriefingIndexResponse
    ) -> APIBriefingIndexResponse {
        guard currentIndex.firstRun?.runId == dismissedFirstRunID else {
            return currentIndex
        }
        return currentIndex.withoutFirstRun()
    }

    private func markLensesStale(validLensKeys: Set<String>) {
        let oldLensKeys = Set(index?.lenses.map(\.key) ?? [])
        let knownLensKeys = validLensKeys
            .union(oldLensKeys)
            .union(lensStates.keys)
        for key in knownLensKeys where !validLensKeys.contains(key) {
            tasks.cancel(.lens(key))
            lensRetention.protect(key)
        }
        lensStates = lensStates.filter { validLensKeys.contains($0.key) }
        for key in validLensKeys {
            invalidateLensForIndexChange(key)
        }
        rebuildSourceIndex()
    }

    private func scheduleReadFlush(
        delayNanoseconds: UInt64 = briefingReadFlushDebounceNanoseconds
    ) {
        tasks.runReplacing(.readDebounce) { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            self?.startReadPersistence()
        }
    }

    private func flushPendingReadMarks() async {
        tasks.cancel(.readDebounce)
        if let persistence = tasks.task(for: .readPersistence) {
            await persistence.value
        }
        tasks.cancel(.readDebounce)
        guard !pendingReadKeys.isEmpty else { return }
        let persistence = tasks.runReplacing(.readPersistence) { [weak self] in
            await self?.drainPendingReadMarks()
        }
        await persistence.value
    }

    private func startReadPersistence() {
        guard !pendingReadKeys.isEmpty,
              !tasks.isRunning(.readPersistence) else { return }
        tasks.runReplacing(.readPersistence) { [weak self] in
            await self?.drainPendingReadMarks()
        }
    }

    /// Drain batches in order. A new scroll may reset the debounce timer, but
    /// it must never cancel a request that may already have reached the server.
    private func drainPendingReadMarks() async {
        while !pendingReadKeys.isEmpty {
            let keys = Array(pendingReadKeys).sorted()
            pendingReadKeys.removeAll()
            do {
                try await persistReadMarks(keys)
            } catch {
                pendingReadKeys.formUnion(keys)
                scheduleReadFlush(delayNanoseconds: briefingReadFlushRetryNanoseconds)
                return
            }
        }
    }

    private func persistReadMarks(_ keys: [String]) async throws {
        let acceptedVersion = index?.version
        let response = try await service.markRead(sourceKeys: keys)
        indexSynchronizer.cancelIndexLoad()
        if let acceptedVersion,
           response.retired == 0,
           response.version == acceptedVersion + 1 {
            readVersionCompatibility = ReadVersionCompatibility(
                oldestCompatibleVersion: min(
                    readVersionCompatibility?.oldestCompatibleVersion ?? acceptedVersion,
                    acceptedVersion
                ),
                currentVersion: response.version
            )
            fastForwardLoadedBriefing(to: response.version)
            scheduleSnapshotSave()
            return
        }

        readVersionCompatibility = nil
        markCachedLensesStale(containing: keys)
        if var currentIndex = index {
            currentIndex = currentIndex.with(version: response.version)
            publishIndex(currentIndex)
        }
        scheduleSnapshotSave()
        if let acceptedVersion, acceptedVersion < response.version {
            staleReadReconciliationVersions = acceptedVersion..<response.version
        }
        defer { staleReadReconciliationVersions = nil }
        await refreshIndex()
    }

    private func fastForwardLoadedBriefing(to version: Int) {
        if let currentIndex = index {
            let updatedIndex = currentIndex.with(version: version)
            publishIndex(updatedIndex)
        }
        lensStates = lensStates.mapValues { state in
            guard let lens = state.document else { return state }
            var updated = state
            updated.document = lens.with(version: version)
            return updated
        }
    }

    private func markCachedLensesStale(containing sourceKeys: [String]) {
        let keySet = Set(sourceKeys)
        guard !keySet.isEmpty else { return }
        let affectedLensKeys = keySet.reduce(into: Set<String>()) { result, sourceKey in
            result.formUnion(lensKeysBySourceKey[sourceKey] ?? [])
        }
        for lensKey in affectedLensKeys {
            invalidateLens(lensKey, staleness: .readRetirement)
        }
    }

    /// Optimistic seen-time update: flip sources to read and rederive lens-chip
    /// unread counts. Read segments stay visible (greyed by the view); the server
    /// retires them and the next index fetch reconciles.
    private func markSourcesReadLocally(_ keys: [String]) {
        let signpostState = BriefingPerformance.signposter.beginInterval("optimistic-read-update")
        defer { BriefingPerformance.signposter.endInterval("optimistic-read-update", signpostState) }
        let startedAt = Date()
        let keySet = Set(keys)
        optimisticallyReadSourceKeys.formUnion(keySet)
        for key in keySet {
            if let source = sourceByKey[key] {
                sourceByKey[key] = applyingOptimisticReadOverlay(source)
            }
        }
        let affectedLensKeys = keySet.reduce(into: Set<String>()) { result, sourceKey in
            result.formUnion(lensKeysBySourceKey[sourceKey] ?? [])
        }
        var updatedSummaries: [String: APIBriefingLensSummary] = [:]
        for lensKey in affectedLensKeys {
            guard var state = lensStates[lensKey], let lens = state.document else { continue }
            let newlyReadCount = lens.sources.count(where: { source in
                keySet.contains(source.sourceKey) && !source.read
            })
            let updatedSources = lens.sources.map { source in
                guard keySet.contains(source.sourceKey) else { return source }
                return source.markedRead()
            }
            let updatedSummary = lens.lens.with(
                unreadSourceCount: max(lens.lens.unreadSourceCount - newlyReadCount, 0)
            )
            let updatedLens = lens.with(lens: updatedSummary, sources: updatedSources)
            state.document = updatedLens
            if lensKey == selectedLensKey {
                state.renderModel = makeRenderModel(
                    updatedLens,
                    for: lensKey,
                    reusing: state.renderModel,
                    affectedSourceKeys: keySet
                )
            } else {
                state.renderModel = nil
            }
            lensStates[lensKey] = state
            updatedSummaries[lensKey] = updatedSummary
        }
        if var currentIndex = index {
            currentIndex = currentIndex.with(
                lenses: currentIndex.lenses.map { updatedSummaries[$0.key] ?? $0 }
            )
            publishIndex(currentIndex)
        }
        briefingRefreshLogger.info(
            "Optimistic read state published | source_count=\(keySet.count, privacy: .public) affected_lenses=\(affectedLensKeys.count, privacy: .public) duration_ms=\(Int(Date().timeIntervalSince(startedAt) * 1_000), privacy: .public)"
        )
        scheduleSnapshotSave()
    }

    private func setUnreadSourceCount(_ count: Int, for lensKey: String) {
        guard let currentIndex = index,
              currentIndex.lenses.contains(where: {
                  $0.key == lensKey && $0.unreadSourceCount != count
              }) else { return }
        let updatedIndex = currentIndex.with(
            lenses: currentIndex.lenses.map { lens in
                guard lens.key == lensKey else { return lens }
                return lens.with(unreadSourceCount: count)
            }
        )
        publishIndex(updatedIndex)
        scheduleSnapshotSave()
    }

    func reindexSources(
        for lensKey: String,
        replacing previousLens: APIBriefingLensResponse?,
        with lens: APIBriefingLensResponse?
    ) {
        for sourceKey in previousLens?.sources.map(\.sourceKey) ?? [] {
            lensKeysBySourceKey[sourceKey]?.remove(lensKey)
            if lensKeysBySourceKey[sourceKey]?.isEmpty == true {
                lensKeysBySourceKey.removeValue(forKey: sourceKey)
                sourceByKey.removeValue(forKey: sourceKey)
            } else if let replacementLensKey = lensKeysBySourceKey[sourceKey]?.first,
                      let replacement = lensStates[replacementLensKey]?.document?.sources.first(where: {
                          $0.sourceKey == sourceKey
                      }) {
                sourceByKey[sourceKey] = replacement
            }
        }
        for source in lens?.sources ?? [] {
            lensKeysBySourceKey[source.sourceKey, default: []].insert(lensKey)
            sourceByKey[source.sourceKey] = source
        }
    }

    private func rebuildSourceIndex() {
        sourceByKey.removeAll(keepingCapacity: true)
        lensKeysBySourceKey.removeAll(keepingCapacity: true)
        for (lensKey, state) in lensStates {
            guard let lens = state.document else { continue }
            for source in lens.sources {
                lensKeysBySourceKey[source.sourceKey, default: []].insert(lensKey)
                sourceByKey[source.sourceKey] = source
            }
        }
    }

    private func publishIndex(_ response: APIBriefingIndexResponse) {
        index = response
        orderedLenses = Self.sortedLenses(response.lenses)
    }

    private static func sortedLenses(_ lenses: [APIBriefingLensSummary]) -> [APIBriefingLensSummary] {
        lenses.sorted { left, right in
            if left.position == right.position {
                return left.key < right.key
            }
            return left.position < right.position
        }
    }

    private func scheduleFirstRunPollIfNeeded() {
        firstRunCoordinator.setPolling(
            isActive && firstRun != nil && firstRun?.phase != .ready
        ) { [weak self] in
            await self?.refreshIndex()
        }
    }

    private func dismissFirstRun() {
        guard let progress = firstRun, let currentIndex = index else { return }
        dismissedFirstRunID = progress.runId
        publishIndex(currentIndex)
        firstRunCoordinator.stopPolling()
        scheduleSnapshotSave()
        firstRunCoordinator.complete()
    }
}
