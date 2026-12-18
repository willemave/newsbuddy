import Foundation
import Observation

/// Owns state whose lifetime is exactly one authenticated Newsly account.
///
/// Route-owned models remain view-owned. This scope owns the root stores and
/// process-wide pollers so account replacement can end their work explicitly.
@MainActor
@Observable
final class AuthenticatedSession {
    private(set) var user: User

    let dependencyFactory: RootDependencyFactory
    let badgeStatsStore: BadgeStatsStore
    let xConnectionStore: XConnectionStore
    let activeChatSessionManager: ActiveChatSessionManager
    let chatNavigation: ChatNavigationCoordinator
    /// The chat a reader opened from content, kept attached to that content.
    let attachedChat: AttachedChatController
    let readStateCache: ReadStateCache
    let tabCoordinator: TabCoordinatorViewModel
    let knowledgeViewModel: KnowledgeTimelineViewModel
    let submissionStatusViewModel: SubmissionStatusViewModel
    /// Briefing card saves for this account only; content ids are global, so
    /// saved marks must never outlive the account that made them.
    let briefingSavedSources: BriefingSavedSources

    @ObservationIgnored
    private var handledActivationGeneration: UInt64?
    @ObservationIgnored
    private var isDetached = false
    @ObservationIgnored
    private let detachNotificationRouting: @MainActor () -> Void

    init(
        user: User,
        dependencyFactory: RootDependencyFactory,
        badgeStatsStore: BadgeStatsStore,
        xConnectionStore: XConnectionStore,
        activeChatSessionManager: ActiveChatSessionManager,
        chatNavigation: ChatNavigationCoordinator,
        attachedChat: AttachedChatController,
        readStateCache: ReadStateCache,
        tabCoordinator: TabCoordinatorViewModel,
        knowledgeViewModel: KnowledgeTimelineViewModel,
        submissionStatusViewModel: SubmissionStatusViewModel,
        briefingSavedSources: BriefingSavedSources,
        detachNotificationRouting: @escaping @MainActor () -> Void
    ) {
        self.user = user
        self.dependencyFactory = dependencyFactory
        self.badgeStatsStore = badgeStatsStore
        self.xConnectionStore = xConnectionStore
        self.activeChatSessionManager = activeChatSessionManager
        self.chatNavigation = chatNavigation
        self.attachedChat = attachedChat
        self.readStateCache = readStateCache
        self.tabCoordinator = tabCoordinator
        self.knowledgeViewModel = knowledgeViewModel
        self.submissionStatusViewModel = submissionStatusViewModel
        self.briefingSavedSources = briefingSavedSources
        self.detachNotificationRouting = detachNotificationRouting
    }

    func updateUser(_ user: User) {
        guard user.id == self.user.id else { return }
        let layoutChanged = user.readingExperience != self.user.readingExperience
        self.user = user
        if layoutChanged {
            tabCoordinator.briefingVM.reloadForReadingExperienceChange()
        }
    }

    /// Receives process lifecycle facts once, from `AppRuntime`.
    func synchronize(with lifecycle: AppLifecycle) {
        guard !isDetached else { return }
        switch lifecycle.phase {
        case .active:
            guard
                let generation = lifecycle.activation?.generation,
                generation != handledActivationGeneration
            else {
                return
            }
            handledActivationGeneration = generation
            activeChatSessionManager.setPollingSuspended(false)
            badgeStatsStore.activate()
            Task { [xConnectionStore] in await xConnectionStore.refresh() }
        case .inactive:
            break
        case .background:
            badgeStatsStore.suspend()
            activeChatSessionManager.setPollingSuspended(true)
        }
    }

    /// Ends all work owned by this authenticated account.
    func detach() {
        guard !isDetached else { return }
        isDetached = true
        badgeStatsStore.suspend()
        activeChatSessionManager.setPollingSuspended(true)
        activeChatSessionManager.reset()
        chatNavigation.clear()
        attachedChat.close()
        detachNotificationRouting()
        tabCoordinator.briefingVM.setActive(false)
        briefingSavedSources.detach()
        knowledgeViewModel.suspendAutomaticReads()
        handledActivationGeneration = nil
    }

}
