//
//  TwitterSettingsView.swift
//  newsly
//

import SwiftUI
import os.log

private let twitterSettingsLogger = Logger(subsystem: "com.newsly", category: "TwitterSettings")

struct TwitterSettingsView: View {
    @Environment(AuthenticationController.self) private var authViewModel
    @Environment(RootDependencyFactory.self) private var dependencyFactory
    @Environment(XConnectionStore.self) private var xConnectionStore
    @State private var activeAlert: ViewAlert?
    @State private var isUpdatingXConnection = false
    @State private var showingConnectDisclosure = false
    @State private var showingDisconnectConfirmation = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                accountHeader

                if let xConnection, xConnection.needsAttention {
                    connectionIssueCard(connection: xConnection)
                }

                syncSection
                connectionSection
            }
            .padding(.bottom, 40)
        }
        .font(.appControl)
        .background(Color.surfacePrimary)
        .navigationTitle("X / Twitter")
        .navigationBarTitleDisplayMode(.inline)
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
            "Disconnect X?",
            isPresented: $showingDisconnectConfirmation,
            titleVisibility: .visible
        ) {
            Button("Disconnect", role: .destructive) {
                Task { await disconnectX() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("New bookmarks stop syncing. Posts already in your feed stay there.")
        }
        .alert("Connect X bookmark sync?", isPresented: $showingConnectDisclosure) {
            Button("Cancel", role: .cancel) { }
            Button("Continue to X") {
                Task { await connectX() }
            }
        } message: {
            Text("Newsbuddy will securely store your X authorization and import your bookmarks in the background about every 15 minutes. You can disconnect and revoke access here at any time.")
        }
        .task {
            await xConnectionStore.refresh()
        }
    }

    /// The account is the subject of this screen, so it leads instead of hiding in
    /// the subtitle of a destructive button.
    private var accountHeader: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(isXConnected ? Color.onSurface : Color.surfaceTertiary)
                    .frame(width: 64, height: 64)

                Text("𝕏")
                    .font(.appSymbol(size: 28, weight: .semibold))
                    .foregroundStyle(isXConnected ? Color.surfacePrimary : Color.onSurfaceSecondary)
            }
            .accessibilityHidden(true)

            VStack(spacing: 4) {
                Text(accountTitle)
                    .font(.appTitle3.weight(.semibold))
                    .foregroundStyle(Color.onSurface)

                statusPill
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)

            Text(statusLabel)
                .font(.appSubheadline)
                .foregroundStyle(Color.onSurfaceSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.surfaceSecondary, in: Capsule())
    }

    private var syncSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Bookmark Sync", font: .appSubheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 0) {
                Text("Posts you bookmark on X are pulled in and read alongside the rest of your long-form feed.")
                    .font(.appSubheadline)
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Spacing.rowHorizontal)
                    .padding(.vertical, Spacing.rowVertical)

                if isXConnected {
                    RowDivider(leadingInset: Spacing.rowHorizontal)

                    HStack(spacing: 12) {
                        Text("Last synced")
                            .font(.appControl)
                            .foregroundStyle(Color.onSurface)

                        Spacer(minLength: 8)

                        Text(lastSyncedLabel)
                            .font(.appSubheadline)
                            .foregroundStyle(Color.onSurfaceSecondary)
                    }
                    .appRow(.compact)
                }
            }
            .settingsCard()
        }
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Connection", font: .appSubheadline.weight(.semibold))

            Group {
                if isXConnected {
                    Button {
                        showingDisconnectConfirmation = true
                    } label: {
                        // `link.badge.minus` does not exist in SF Symbols, so this
                        // row rendered with an empty icon slot.
                        SettingsRow(
                            icon: "at.badge.minus",
                            iconColor: .statusDestructive,
                            title: "Disconnect X"
                        ) {
                            if isUpdatingXConnection {
                                ProgressView()
                            } else {
                                EmptyView()
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isUpdatingXConnection)
                } else {
                    Button {
                        showingConnectDisclosure = true
                    } label: {
                        SettingsRow(
                            icon: "link.badge.plus",
                            title: xConnection?.connectActionTitle ?? "Connect X",
                            subtitle: xConnection?.connectActionSubtitle
                                ?? "Authorize bookmark sync from your X account"
                        ) {
                            if isUpdatingXConnection {
                                ProgressView()
                            } else {
                                EmptyView()
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isUpdatingXConnection)
                }
            }
            .settingsCard()
        }
    }

    private var xConnection: APIXConnectionResponse? {
        xConnectionStore.connection
    }

    private var isXConnected: Bool {
        xConnection?.connected == true
    }

    private var accountTitle: String {
        if let username = xConnection?.providerUsername, !username.isEmpty {
            return "@\(username)"
        }
        return "X / Twitter"
    }

    private var statusLabel: String {
        if let xConnection, xConnection.needsAttention {
            return xConnection.issueSummary
        }
        return isXConnected ? "Connected" : "Not connected"
    }

    private var statusColor: Color {
        if let xConnection, xConnection.needsAttention {
            return .statusDestructive
        }
        return isXConnected ? .statusSuccess : .statusInactive
    }

    private var lastSyncedLabel: String {
        xConnection?.lastSyncedAt.flatMap {
            ContentTimestampFormatter.detailMetaText(from: $0)
        } ?? "Not yet"
    }

    private func connectionIssueCard(connection: APIXConnectionResponse) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.appSymbol(size: 15))
                .foregroundStyle(Color.statusDestructive)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text(connection.issueTitle)
                    .font(.appControl.weight(.semibold))
                    .foregroundStyle(Color.onSurface)
                    .fixedSize(horizontal: false, vertical: true)

                Text(connection.issueMessage)
                    .font(.appSubheadline)
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let details = connection.issueDetails {
                    Text(details)
                        .font(.appFootnote)
                        .foregroundStyle(Color.statusDestructive)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Bookmarks already synced stay in Knowledge.")
                    .font(.appSubheadline)
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.rowHorizontal)
        .padding(.vertical, Spacing.rowVertical)
        .background(
            Color.statusDestructive.opacity(0.1),
            in: RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
        )
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.top, Spacing.sectionTop)
    }

    @MainActor
    private func connectX() async {
        guard !isUpdatingXConnection else { return }
        isUpdatingXConnection = true
        defer { isUpdatingXConnection = false }

        do {
            _ = try await dependencyFactory.xIntegrationService.connectViaOAuth()
            let user = try await dependencyFactory.authenticationService.getCurrentUser()
            authViewModel.updateUser(user)
            await xConnectionStore.refresh()
        } catch where ClientFailure.classify(error) == .cancelled {
            return
        } catch {
            twitterSettingsLogger.error(
                "X connect failed: \(error.localizedDescription, privacy: .public)"
            )
            activeAlert = ViewAlert(
                title: "Couldn’t connect X",
                message: "Check your connection and try again."
            )
        }
    }

    @MainActor
    private func disconnectX() async {
        guard !isUpdatingXConnection else { return }
        isUpdatingXConnection = true
        defer { isUpdatingXConnection = false }

        do {
            try await dependencyFactory.xIntegrationService.disconnect()
            let user = try await dependencyFactory.authenticationService.getCurrentUser()
            authViewModel.updateUser(user)
            await xConnectionStore.refresh()
        } catch where ClientFailure.classify(error) == .cancelled {
            return
        } catch {
            twitterSettingsLogger.error(
                "X disconnect failed: \(error.localizedDescription, privacy: .public)"
            )
            activeAlert = ViewAlert(
                title: "Couldn’t disconnect X",
                message: "Check your connection and try again."
            )
        }
    }
}
