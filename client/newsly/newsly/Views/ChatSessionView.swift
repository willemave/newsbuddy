import SwiftUI
import UIKit

enum ChatSessionPresentation: Equatable, Sendable {
    case pushed
    case attached(AttachedChatPresentationStyle)

    var isAttached: Bool {
        if case .attached = self { return true }
        return false
    }

    var isAttachedOpenDisplayPane: Bool {
        self == .attached(.openDisplayPane)
    }
}

/// Pure swipe-back policy for `ChatSessionView` across pushed, sheet, and
/// Open Duo hosts. Modal sheets rely on vertical sheet dismissal rather than
/// horizontal swipe-off, even when launched from inside an Open Duo reader.
struct ChatSessionSwipeBackPolicy: Equatable, Sendable {
    let allowsNativeInteractivePop: Bool
    let usesFallbackDismiss: Bool

    static func resolve(
        presentation: ChatSessionPresentation,
        isDetailPaneRoot: Bool,
        hasUprightPaneActions: Bool
    ) -> Self {
        switch presentation {
        case .attached(.sheet):
            return Self(allowsNativeInteractivePop: false, usesFallbackDismiss: false)
        case .attached(.openDisplayPane):
            return Self(
                allowsNativeInteractivePop: false,
                usesFallbackDismiss: hasUprightPaneActions
            )
        case .pushed:
            return Self(
                allowsNativeInteractivePop: !isDetailPaneRoot,
                usesFallbackDismiss: !isDetailPaneRoot || hasUprightPaneActions
            )
        }
    }
}

struct ChatSessionView: View {
    @Environment(AppLifecycle.self) private var lifecycle
    @Environment(ActiveChatSessionManager.self) private var activeSessionManager
    @Environment(RootDependencyFactory.self) private var dependencyFactory

    private let route: ChatSessionRoute
    private let onShowHistory: (() -> Void)?
    private let onClose: (() -> Void)?
    private let attachment: (AttachedChatController.Presentation, AttachedChatController, AttachedChatPresentationStyle)?

    @MainActor
    init(
        route: ChatSessionRoute,
        onShowHistory: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.route = route
        self.onShowHistory = onShowHistory
        self.onClose = onClose
        self.attachment = nil
    }

    /// A chat attached to its source. The controller owns the view model, so
    /// this view can be torn down and re-created in another host (a sheet or
    /// an open-display page) without ending the chat.
    @MainActor
    init(
        attached presentation: AttachedChatController.Presentation,
        controller: AttachedChatController,
        presentationStyle: AttachedChatPresentationStyle = .sheet
    ) {
        self.route = presentation.route
        self.onShowHistory = nil
        self.onClose = { controller.close() }
        self.attachment = (presentation, controller, presentationStyle)
    }

    var body: some View {
        let dependencies = dependencyFactory.makeChatDependencies(
            activeSessionManager: activeSessionManager
        )
        if let (presentation, controller, presentationStyle) = attachment {
            ChatSessionContent(
                route: route,
                lifecycle: lifecycle,
                dependencies: dependencies,
                feedOptionActionModel: controller.feedOptionActionModel {
                    dependencyFactory.makeAssistantFeedOptionActionModel()
                },
                presentation: .attached(presentationStyle),
                attachedViewModel: controller.viewModel(for: presentation) {
                    ChatSessionViewModel(
                        lifecycle: lifecycle,
                        route: route,
                        dependencies: dependencies
                    )
                },
                onClose: onClose
            )
            .id(presentation.id)
        } else {
            ChatSessionContent(
                route: route,
                lifecycle: lifecycle,
                dependencies: dependencies,
                feedOptionActionModel: dependencyFactory.makeAssistantFeedOptionActionModel(),
                presentation: .pushed,
                onShowHistory: onShowHistory,
                onClose: onClose
            )
        }
    }
}

private struct ChatSessionContent: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.persistentBottomChromeInset) private var persistentBottomChromeInset
    @Environment(\.isDetailPaneRoot) private var isDetailPaneRoot
    @Environment(\.uprightPaneActions) private var uprightPaneActions

    private let lifecycle: AppLifecycle
    private let route: ChatSessionRoute
    private let dependencies: ChatDependencies
    private let presentation: ChatSessionPresentation
    private let onShowHistory: (() -> Void)?
    private let onClose: (() -> Void)?
    /// Attached chats are owned by `AttachedChatController`: this view never
    /// tears the view model down.
    private var isAttached: Bool { presentation.isAttached }

    @State private var viewModel: ChatSessionViewModel
    @State private var feedOptionActionModel: AssistantFeedOptionActionModel
    @FocusState private var isInputFocused: Bool
    @State private var scrollToBottomRequest = 0

    private var swipeBackPolicy: ChatSessionSwipeBackPolicy {
        ChatSessionSwipeBackPolicy.resolve(
            presentation: presentation,
            isDetailPaneRoot: isDetailPaneRoot,
            hasUprightPaneActions: uprightPaneActions != nil
        )
    }

    @MainActor
    init(
        route: ChatSessionRoute,
        lifecycle: AppLifecycle,
        dependencies: ChatDependencies,
        feedOptionActionModel: AssistantFeedOptionActionModel,
        presentation: ChatSessionPresentation,
        attachedViewModel: ChatSessionViewModel? = nil,
        onShowHistory: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.route = route
        self.lifecycle = lifecycle
        self.dependencies = dependencies
        self.presentation = presentation
        _feedOptionActionModel = State(initialValue: feedOptionActionModel)
        _viewModel = State(
            initialValue: attachedViewModel ?? ChatSessionViewModel(
                lifecycle: lifecycle,
                route: route,
                dependencies: dependencies
            )
        )
        self.onShowHistory = onShowHistory
        self.onClose = onClose
    }

    var body: some View {
        // Header and composer are bars rather than stacked rows, so messages
        // scroll beneath both and get the system soft scroll-edge effect.
        ContentDetailSwipeContainer(
            currentIndex: 0,
            contentIds: [],
            surfaceName: "chat_session",
            edgeWidth: DetailDesign.edgeNavigationSwipeWidth,
            allowsNativeInteractivePop: swipeBackPolicy.allowsNativeInteractivePop,
            onDismiss: swipeBackPolicy.usesFallbackDismiss ? closeChat : nil
        ) {
            messageListView
                .safeAreaBar(edge: .top, spacing: 0) {
                    chatHeader
                }
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    bottomDock
                }
                .background(Color.surfacePrimary.ignoresSafeArea())
        }
        .scrollDismissesKeyboard(.interactively)
        .extendsToOpenDisplayEdge()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task(id: route.stableKey) {
            viewModel.handleAppear()
            dependencies.activeSessionManager.stopTracking(sessionId: viewModel.sessionId)
            // A re-hosted attached chat keeps its transcript and any
            // in-flight turn; reloading would race the live send.
            if isAttached, viewModel.hasCompletedInitialLoad {
                viewModel.resumeAttachedPollingIfNeeded()
                return
            }
            await viewModel.loadSession()
            await viewModel.checkAndRefreshVoiceDictation()
            if route.focusComposerOnAppear {
                isInputFocused = true
            }
        }
        .onChange(of: lifecycle.phase) { _, _ in
            viewModel.handleLifecyclePhaseChange()
        }
        .task(id: lifecycle.activation?.generation) {
            await viewModel.resumeAfterActivationIfNeeded()
        }
        .onDisappear {
            guard !isAttached else { return }
            viewModel.handleDisappear()
        }
    }

    private func switchToProvider(_ provider: ChatModelProvider) async {
        guard let currentSession = viewModel.session else { return }

        do {
            let updatedSession = try await dependencies.chatService.updateSessionProvider(
                sessionId: currentSession.id,
                provider: provider
            )

            viewModel.updateSession(updatedSession)
        } catch {
            viewModel.errorMessage = "Failed to switch model: \(error.localizedDescription)"
        }
    }

    private var messageListView: some View {
        ChatMessageList(
            timeline: viewModel.timeline,
            hasMessages: !viewModel.timeline.isEmpty,
            isLoading: viewModel.isLoading,
            loadErrorMessage: viewModel.loadErrorMessage,
            errorMessage: viewModel.errorMessage,
            isSending: viewModel.isSending,
            thinkingStartedAt: viewModel.thinkingStartedAt,
            latestProcessSummary: viewModel.latestProcessSummary,
            hasVisiblePartialResponse: viewModel.hasVisiblePartialResponse,
            session: viewModel.session,
            scrollToBottomRequest: scrollToBottomRequest,
            feedOptionActionModel: feedOptionActionModel,
            onDismissError: dismissError,
            onRetryLoad: retryLoad,
            onRetrySend: retrySend,
            onDigDeeper: digDeeper,
            onShare: presentShareSheet
        )
    }

    private var chatHeader: some View {
        HStack(spacing: 12) {
            if presentation.isAttachedOpenDisplayPane {
                // On the open display, the trailing corner sits under the
                // floating clock, so keep the close control leading there.
                attachedCloseButton
            } else if !isAttached {
                FloatingBackButton(style: .surface) {
                    closeChat()
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                let session = viewModel.session ?? route.session
                let headerTitle = session?.displayTitle ?? "Chat"
                Text(headerTitle)
                    .font(.appHeadline)
                    .foregroundStyle(Color.onSurface)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("chat.header")

                if let subtitle = deduplicatedHeaderSubtitle(for: session, title: headerTitle) {
                    Text(subtitle)
                        .font(.appCaption)
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isAttached && !presentation.isAttachedOpenDisplayPane {
                attachedCloseButton
            }
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.top, isAttached ? 16 : 8)
        .padding(.bottom, 8)
        .background(Color.surfacePrimary)
        .accessibilityElement(children: .contain)
    }

    private func deduplicatedHeaderSubtitle(
        for session: ChatSessionSummary?,
        title: String
    ) -> String? {
        guard let session else { return nil }
        let candidate = (session.displaySubtitle ?? session.providerDisplayName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return nil }
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard candidate.caseInsensitiveCompare(normalizedTitle) != .orderedSame else {
            return nil
        }
        return candidate
    }

    private var attachedCloseButton: some View {
        Button(action: closeChat) {
            Image(systemName: "xmark")
                .font(.appSymbol(size: 17, weight: .medium))
                .foregroundStyle(Color.onSurfaceSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close chat")
        .accessibilityIdentifier("chat.attached.close")
    }

    private func closeChat() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private func presentShareSheet(for content: String) {
        let shareContent = ShareContent(
            messageContent: content,
            articleTitle: viewModel.session?.articleTitle,
            articleUrl: viewModel.session?.articleUrl
        )
        ActivityViewPresenter.presentWhenReady(UIActivityViewController(
            activityItems: [shareContent.shareText],
            applicationActivities: nil
        ))
    }

    private var bottomDock: some View {
        composerDock
        .padding(.top, 6)
        .padding(.bottom, 6)
        .padding(.bottom, persistentBottomChromeInset)
    }

    private var composerDock: some View {
        ChatComposerDock(
            inputText: $viewModel.inputText,
            isInputFocused: $isInputFocused,
            session: viewModel.session,
            isSending: viewModel.isSending,
            isRecording: viewModel.isRecording,
            isTranscribing: viewModel.isTranscribing,
            isVoiceActionInFlight: viewModel.isVoiceActionInFlight,
            voiceDictationAvailable: viewModel.voiceDictationAvailable,
            onShowHistory: onShowHistory,
            onSwitchProvider: switchProvider,
            onToggleVoiceRecording: toggleVoiceRecording,
            onSend: sendMessage
        )
    }

}

private extension ChatSessionContent {
    func switchProvider(_ provider: ChatModelProvider) {
        Task { await switchToProvider(provider) }
    }

    func dismissError() { viewModel.errorMessage = nil }

    func retryLoad() { Task { await viewModel.loadSession() } }

    func retrySend(_ text: String) {
        scrollToBottomRequest += 1
        viewModel.performSendMessage(text: text)
    }

    func digDeeper(into selectedText: String) {
        viewModel.performDigDeeper(into: selectedText)
    }

    func toggleVoiceRecording() { viewModel.performToggleVoiceRecording() }

    func sendMessage() {
        scrollToBottomRequest += 1
        viewModel.performSendMessage()
    }
}
