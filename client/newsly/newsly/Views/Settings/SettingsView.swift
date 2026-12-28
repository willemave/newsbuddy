//
//  SettingsView.swift
//  newsly
//

import SwiftUI
import UIKit
import AuthenticationServices
import os.log

private let settingsLogger = Logger(subsystem: "com.newsly", category: "Settings")

private enum SettingsSheetDestination: String, Identifiable {
    #if DEBUG && targetEnvironment(simulator)
    case debugMenu
    #endif
    case cliLinkScanner
    case feedback
    case markAllRead

    var id: String { rawValue }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthenticationController.self) private var authViewModel
    @Environment(BadgeStatsStore.self) private var badgeStatsStore
    @Environment(XConnectionStore.self) private var xConnectionStore
    @Environment(RootDependencyFactory.self) private var dependencyFactory
    private let showsDismissButton: Bool
    @State private var activeAlert: ViewAlert?
    @State private var pendingAlert: ViewAlert?
    @State private var isProcessingMarkAll = false
    @State private var activeSheet: SettingsSheetDestination?
    @State private var isApprovingCLILink = false
    @State private var isDeletingAccount = false
    @State private var showingDeleteAccountConfirmation = false
    @State private var isUpdatingReadingExperience = false

    init(
        showsDismissButton: Bool = false
    ) {
        self.showsDismissButton = showsDismissButton
    }

    private var settings: AppSettings {
        dependencyFactory.appSettings
    }

    var body: some View {
        ScrollView {
            SettingsSectionStack(
                authState: authViewModel.authState,
                isApprovingCLILink: isApprovingCLILink,
                isDeletingAccount: isDeletingAccount,
                isFeedbackVisible: authViewModel.authState.authenticatedUser != nil,
                xConnection: xConnectionStore.connection,
                settings: settings,
                isUpdatingReadingExperience: isUpdatingReadingExperience,
                isProcessingMarkAll: isProcessingMarkAll,
                onSelectReadingExperience: { experience in
                    Task { await updateReadingExperience(experience) }
                },
                onLinkCLI: { activeSheet = .cliLinkScanner },
                onSignOut: authViewModel.logout,
                onDeleteAccount: { showingDeleteAccountConfirmation = true },
                onGiveFeedback: { activeSheet = .feedback },
                onMarkAll: { activeSheet = .markAllRead },
                onOpenDebugMenu: openDebugMenu
            )
            .readingWidth()
        }
        // E2E visual checks on devices UI automation cannot scroll.
        .defaultScrollAnchor(E2ETestLaunch.openScreen == .settingsDisplay ? .center : nil)
        .font(.appControl)
        .background(Color.surfacePrimary.ignoresSafeArea())
        .appNavigationTitle(
            "Settings",
            accessibilityIdentifier: "settings.screen"
        )
        .toolbar {
            if showsDismissButton {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done", action: dismiss.callAsFunction)
                        .font(.appControl.weight(.semibold))
                        .foregroundStyle(Color.brandPrimary)
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close Settings")
                        .accessibilityIdentifier("settings.close")
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .alert(
            activeAlert?.title ?? "",
            isPresented: Binding(
                get: { activeAlert != nil },
                set: { if !$0 { activeAlert = nil } }
            ),
            presenting: activeAlert
        ) { _ in
            Button("OK", role: .cancel) { }
        } message: { alert in
            Text(alert.message)
        }
        .confirmationDialog(
            "Permanently delete your account?",
            isPresented: $showingDeleteAccountConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete account", role: .destructive) {
                Task { await deleteAccount() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("You will confirm with Apple. Newsbuddy will revoke connected services and permanently remove your account, content, conversations, and generated files.")
        }
        .sheet(item: $activeSheet, onDismiss: {
            if let alert = pendingAlert {
                pendingAlert = nil
                activeAlert = alert
            }
        }) { destination in
            switch destination {
            #if DEBUG && targetEnvironment(simulator)
            case .debugMenu:
                DebugMenuView()
                    .environment(authViewModel)
            #endif
            case .cliLinkScanner:
                CLILinkScannerSheet { scannedCode in
                    Task {
                        await approveCLILink(scannedCode: scannedCode)
                    }
                }
            case .feedback:
                SettingsFeedbackSheet { message in
                    try await submitFeedback(message: message)
                }
            case .markAllRead:
                SettingsMarkAllReadSheet { target in
                    activeSheet = nil
                    Task { await markAllContent(for: target) }
                }
            }
        }
        .task {
            await xConnectionStore.refresh()
        }
    }

    private var openDebugMenu: () -> Void {
        #if DEBUG && targetEnvironment(simulator)
        return { activeSheet = .debugMenu }
        #else
        return { }
        #endif
    }

    @MainActor
    private func updateReadingExperience(_ readingExperience: ReadingExperience) async {
        guard !isUpdatingReadingExperience else { return }
        isUpdatingReadingExperience = true
        defer { isUpdatingReadingExperience = false }

        do {
            let updatedUser = try await dependencyFactory.authenticationService.updateReadingExperience(
                readingExperience
            )
            authViewModel.updateUser(updatedUser)
        } catch where ClientFailure.classify(error) == .cancelled {
            return
        } catch {
            settingsLogger.error(
                "Failed to update news layout: \(error.localizedDescription, privacy: .public)"
            )
            activeAlert = ViewAlert(
                title: "Couldn’t update news layout",
                message: "Check your connection and try again."
            )
        }
    }

    @MainActor
    private func deleteAccount() async {
        guard !isDeletingAccount else { return }
        isDeletingAccount = true
        defer { isDeletingAccount = false }
        do {
            try await dependencyFactory.authenticationService.deleteAccount()
            authViewModel.logout()
        } catch let authorizationError as ASAuthorizationError
            where authorizationError.code == .canceled {
            return
        } catch where ClientFailure.classify(error) == .cancelled {
            return
        } catch {
            settingsLogger.error(
                "Account deletion failed: \(error.localizedDescription, privacy: .public)"
            )
            activeAlert = ViewAlert(
                title: "Couldn’t delete account",
                message: "Check your connection and try again."
            )
        }
    }

    @MainActor
    private func approveCLILink(scannedCode: String) async {
        guard !isApprovingCLILink else { return }

        isApprovingCLILink = true
        defer { isApprovingCLILink = false }

        do {
            _ = try await dependencyFactory.cliLinkService.approve(
                scannedCode: scannedCode,
                deviceName: UIDevice.current.name
            )
            activeSheet = nil
        } catch where ClientFailure.classify(error) == .cancelled {
            return
        } catch {
            settingsLogger.error(
                "CLI link approval failed: \(error.localizedDescription, privacy: .public)"
            )
            let failureAlert = ViewAlert(
                title: "Couldn’t link CLI",
                message: "Check your connection and try again."
            )
            if activeSheet != nil {
                pendingAlert = failureAlert
                activeSheet = nil
            } else {
                activeAlert = failureAlert
            }
        }
    }

    @MainActor
    private func submitFeedback(message: String) async throws {
        try await dependencyFactory.feedbackService.submit(message: message)
    }

    @MainActor
    private func markAllContent(for target: MarkAllTarget) async {
        guard !isProcessingMarkAll else { return }

        isProcessingMarkAll = true
        defer { isProcessingMarkAll = false }

        do {
            if let response = try await dependencyFactory.contentService.markAllAsRead(
                contentType: target.rawValue
            ), response.markedCount > 0 {
                await badgeStatsStore.refreshStats()
            }
        } catch where ClientFailure.classify(error) == .cancelled {
            return
        } catch {
            settingsLogger.error(
                "Failed to mark all \(target.rawValue, privacy: .public) as read: \(error.localizedDescription, privacy: .public)"
            )
            activeAlert = ViewAlert(
                title: "Couldn’t mark as read",
                message: "Check your connection and try again."
            )
        }
    }
}

private struct SettingsMarkAllReadSheet: View {
    let onSelect: (MarkAllTarget) -> Void

    var body: some View {
        EditorialSheetContainer(fallbackHeight: 230) {
            VStack(alignment: .leading, spacing: 0) {
                MiniSheetHeader(
                    title: "Mark all as read",
                    titleAccessibilityIdentifier: "settings.mark_all.title"
                )

                VStack(spacing: 0) {
                    ForEach(Array(MarkAllTarget.allCases.enumerated()), id: \.element.id) { index, target in
                        if index > 0 {
                            HairlineRule()
                        }
                        MiniSheetOptionRow(
                            title: target.choiceTitle,
                            accessibilityIdentifier: "settings.mark_all.\(target.rawValue)"
                        ) {
                            onSelect(target)
                        }
                    }
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.bottom, 12)
            }
        }
    }
}
