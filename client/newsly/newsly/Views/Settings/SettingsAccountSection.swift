//
//  SettingsAccountSection.swift
//  newsly
//

import SwiftUI

struct SettingsAccountSection: View {
    let authState: AuthState
    let isApprovingCLILink: Bool
    let isDeletingAccount: Bool
    let onLinkCLI: () -> Void
    let onSignOut: () -> Void
    let onDeleteAccount: () -> Void

    var body: some View {
        // Signed out there is nothing to show, so the header goes with it rather
        // than leaving a label hanging over empty space.
        if case .authenticated(let user) = authState {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: "Account", font: .appSubheadline.weight(.semibold))

                VStack(spacing: 0) {
                    AccountCard(user: user)

                    RowDivider(leadingInset: Spacing.appHorizontalMargin)

                    Button(action: onLinkCLI) {
                        SettingsRow(
                            icon: "qrcode.viewfinder",
                            title: "Link CLI"
                        ) {
                            if isApprovingCLILink {
                                ProgressView()
                            } else {
                                NavigationChevron()
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isApprovingCLILink)

                    RowDivider(leadingInset: Spacing.appHorizontalMargin)

                    Button(action: onSignOut) {
                        SettingsRow(
                            icon: "rectangle.portrait.and.arrow.right",
                            iconColor: .statusDestructive,
                            title: "Sign out"
                        ) {
                            EmptyView()
                        }
                    }
                    .buttonStyle(.plain)

                    RowDivider(leadingInset: Spacing.appHorizontalMargin)

                    Button(action: onDeleteAccount) {
                        SettingsRow(
                            icon: "person.crop.circle.badge.minus",
                            iconColor: .statusDestructive,
                            title: "Delete account",
                            subtitle: "Permanently remove your account and data"
                        ) {
                            if isDeletingAccount { ProgressView() } else { EmptyView() }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isDeletingAccount)
                }
                .settingsCard()
            }
        }
    }
}

private struct AccountCard: View {
    let user: User

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(user.fullName ?? user.email)
                .font(.appControl.weight(.medium))
                .foregroundStyle(Color.onSurface)

            if user.fullName != nil {
                Text(user.email)
                    .font(.appSubheadline)
                    .foregroundStyle(Color.onSurfaceSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 13)
        .padding(.horizontal, Spacing.appHorizontalMargin)
    }
}
