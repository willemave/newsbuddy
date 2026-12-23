//
//  SettingsTwitterSection.swift
//  newsly
//

import SwiftUI

struct SettingsTwitterSection: View {
    let authState: AuthState
    let xConnection: APIXConnectionResponse?

    var body: some View {
        if case .authenticated = authState {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: "Connections", font: .appSubheadline.weight(.semibold))

                NavigationLink {
                    TwitterSettingsView()
                } label: {
                    SettingsRow(
                        icon: "at",
                        title: "X / Twitter",
                        subtitle: xConnection?.settingsSubtitle ?? "Not connected",
                        subtitleColor: needsAttention ? .statusDestructive : .onSurfaceSecondary
                    ) {
                        HStack(spacing: 8) {
                            if needsAttention {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .font(.appSymbol(size: 17))
                                    .foregroundStyle(Color.statusDestructive)
                                    .accessibilityHidden(true)
                            }
                            NavigationChevron()
                        }
                    }
                }
                .buttonStyle(.plain)
                .settingsCard()
                .accessibilityIdentifier("settings.x")
            }
        }
    }

    private var needsAttention: Bool {
        xConnection?.needsAttention == true
    }
}

/// Sits at the top of Settings because the Connections section is below the fold.
/// Only rendered while the X connection needs attention; there is nothing to dismiss.
struct XConnectionAttentionBanner: View {
    let connection: APIXConnectionResponse

    var body: some View {
        NavigationLink {
            TwitterSettingsView()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.appSymbol(size: 15))
                    .foregroundStyle(Color.statusDestructive)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("X bookmark sync paused")
                        .font(.appControl.weight(.semibold))
                        .foregroundStyle(Color.onSurface)

                    Text(message)
                        .font(.appSubheadline)
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("\(connection.connectActionTitle) ›")
                        .font(.appSubheadline.weight(.semibold))
                        .foregroundStyle(Color.brandPrimary)
                        .padding(.top, 2)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.rowHorizontal)
            .padding(.vertical, Spacing.rowVertical)
            .background(
                Color.statusDestructive.opacity(0.08),
                in: RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                    .strokeBorder(Color.statusDestructive.opacity(0.35), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.xAttention")
    }

    private var message: String {
        let action = "Reconnect X to bring in new bookmarks."
        guard let lastSyncedAt = connection.lastSyncedAt,
              let lastSynced = ContentTimestampFormatter.detailMetaText(from: lastSyncedAt) else {
            return action
        }
        return "Last synced \(lastSynced). \(action)"
    }
}
