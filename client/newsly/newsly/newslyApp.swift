//
//  newslyApp.swift
//  newsly
//
//  Created by Willem Ave on 7/8/25.
//

import SwiftUI
import UIKit
import os.log

private let appLogger = Logger(subsystem: "com.newsly", category: "App")

@main
struct newslyApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var runtime: AppRuntime
    @State private var cliLinkAlert: ViewAlert?

    private let dependencyFactory: RootDependencyFactory

    init() {
        KeychainManager.shared.configure(accessGroup: SharedContainer.keychainAccessGroup)
        AppChrome.configure()
        let tokenStore = KeychainManager.shared
        let credentialSession = CredentialSession.makeAppSession(tokenStore: tokenStore)
        let apiClient = APIClient(
            session: .newslyDefault,
            credentialSession: credentialSession
        )
        let authenticationService = AuthenticationService(
            apiClient: apiClient,
            credentialSession: credentialSession
        )
        let onboardingService = OnboardingService(client: apiClient)
        let chatService = ChatService(client: apiClient)
        let contentService = ContentService(client: apiClient)
        let scraperConfigService = ScraperConfigService(client: apiClient)
        let audioEpisodeService = AudioEpisodeService(client: apiClient)
        let learningDeckService = LearningDeckService(client: apiClient)
        let learningDeckStatusRegistry = LearningDeckStatusRegistry(
            statusService: learningDeckService
        )
        let openAIService = OpenAIService(
            apiClient: apiClient,
            credentialSession: credentialSession
        )
        let voiceDictationService = VoiceDictationService(openAIService: openAIService)
        let speechTranscriber = SpeechTranscriberFactory.makeVoiceDictationTranscriber(
            voiceDictationService: voiceDictationService
        )
        let narrationPlaybackService = NarrationPlaybackService(
            nowPlayingController: .shared,
            markPlaybackFinished: { episodeID in
                try await audioEpisodeService.markPlaybackFinished(id: episodeID)
            }
        )
        let dependencyFactory = RootDependencyFactory(
            dependencies: RootDependencyFactory.Dependencies(
                apiClient: apiClient,
                authenticationService: authenticationService,
                tokenStore: tokenStore,
                credentialSession: credentialSession,
                chatService: chatService,
                contentService: contentService,
                scraperConfigService: scraperConfigService,
                toastService: ToastService.shared,
                briefingService: LiveBriefingService(
                    apiClient: apiClient,
                    completeFirstRun: {
                        _ = try await onboardingService.markTutorialComplete()
                    }
                ),
                narrationPlaybackService: narrationPlaybackService,
                audioEpisodeService: audioEpisodeService,
                onboardingService: onboardingService,
                onboardingStateStore: OnboardingStateStore(
                    defaults: SharedContainer.userDefaults
                ),
                learningDeckService: learningDeckService,
                learningDeckStatusRegistry: learningDeckStatusRegistry,
                twitterShareService: TwitterShareService.shared,
                openAIService: openAIService,
                appSettings: AppSettings.shared,
                xIntegrationService: XIntegrationService(apiClient: apiClient),
                feedbackService: FeedbackService(client: apiClient),
                cliLinkService: CLILinkService(client: apiClient),
                localNotificationService: LocalNotificationService.shared,
                sharedDefaults: SharedContainer.userDefaults,
                speechTranscriber: speechTranscriber
            )
        )
        self.dependencyFactory = dependencyFactory
        let authenticationController = dependencyFactory.makeAuthenticationController()
        self._runtime = State(
            initialValue: AppRuntime(
                dependencies: AppRuntime.Dependencies(
                    lifecycle: AppLifecycle(),
                    authenticationController: authenticationController,
                    makeAuthenticatedSession: dependencyFactory.makeAuthenticatedSession
                )
            )
        )
    }

    private var authViewModel: AuthenticationController {
        runtime.authenticationController
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let visualState = E2ETestLaunch.visualState {
                    E2EVisualStateView(
                        state: visualState,
                        authViewModel: authViewModel
                    )
                } else {
                    authenticatedPresentation
                }
                #else
                authenticatedPresentation
                #endif
            }
            .environment(runtime.lifecycle)
            .environment(dependencyFactory)
            .onChange(of: scenePhase, initial: true) { _, newPhase in
                runtime.record(AppLifecycle.Phase(newPhase))
            }
            .onChange(of: authViewModel.authState, initial: true) { _, authState in
                switch authState {
                case .authenticated(let user):
                    runtime.establishSession(for: user)
                case .loading, .signingIn, .unauthenticated:
                    runtime.clearAuthenticatedSession()
                }
            }
            .onOpenURL { url in
                handleIncomingURL(url)
            }
            .alert(
                cliLinkAlert?.title ?? "",
                isPresented: cliLinkAlertIsPresented,
                presenting: cliLinkAlert
            ) { _ in
                Button("OK", role: .cancel) { }
            } message: { alert in
                Text(alert.message)
            }
        }
    }

    @ViewBuilder
    private var authenticatedPresentation: some View {
        switch authViewModel.authState {
        case .authenticated(let user):
            if let session = runtime.authenticatedSession,
               session.user.id == user.id {
                AuthenticatedRootView(session: session)
                    .environment(authViewModel)
            } else {
                LoadingView()
            }
        // One case, so the landing and its 3D logo stay mounted while sign-in runs.
        case .unauthenticated, .signingIn:
            LandingView()
                .environment(authViewModel)
        case .loading:
            LoadingView()
        }
    }

    private var cliLinkAlertIsPresented: Binding<Bool> {
        Binding(
            get: { cliLinkAlert != nil },
            set: { isPresented in
                if !isPresented {
                    cliLinkAlert = nil
                }
            }
        )
    }

    private func handleIncomingURL(_ url: URL) {
#if DEBUG
        if let debugLogin = DebugLoginLink(url: url) {
            let settings = dependencyFactory.appSettings
            settings.serverHost = debugLogin.serverHost
            settings.serverPort = debugLogin.serverPort
            settings.useHTTPS = debugLogin.useHTTPS
            authViewModel.startDebugSession(userID: debugLogin.userID)
            return
        }
#endif

        guard CLILinkScanPayload.canHandle(url) else {
            return
        }

        Task { @MainActor in
            guard case .authenticated = authViewModel.authState else {
                cliLinkAlert = ViewAlert(
                    title: "Sign in to link CLI",
                    message: "Sign in to Newsbuddy, then open the link again."
                )
                return
            }

            do {
                _ = try await dependencyFactory.cliLinkService.approve(
                    scannedCode: url.absoluteString,
                    deviceName: UIDevice.current.name
                )
                dependencyFactory.toastService.show("CLI linked", type: .info, duration: 2)
            } catch where ClientFailure.classify(error) == .cancelled {
                return
            } catch {
                appLogger.error(
                    "CLI link URL approval failed: \(error.localizedDescription, privacy: .public)"
                )
                cliLinkAlert = ViewAlert(
                    title: "Couldn’t link CLI",
                    message: "Check your connection and try again."
                )
            }
        }
    }
}

private extension AppLifecycle.Phase {
    init(_ scenePhase: ScenePhase) {
        switch scenePhase {
        case .active:
            self = .active
        case .inactive:
            self = .inactive
        case .background:
            self = .background
        @unknown default:
            self = .inactive
        }
    }
}
