//
//  SettingsBrandHeader.swift
//  newsly
//

import SwiftUI

struct SettingsBrandHeader: View {
    /// Matches the iOS home-screen icon mask ratio on the 96 pt app icon.
    private static let appIconCornerRadius: CGFloat = 21.5

    var body: some View {
        VStack(spacing: Spacing.md) {
            // The app icon itself, in the rounded-rect mask iOS gives it on the home screen.
            Image("AppMark")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: Self.appIconCornerRadius, style: .continuous))
                // The dark icon tile nearly matches the sheet surface; a hairline keeps its edge legible.
                .overlay {
                    RoundedRectangle(cornerRadius: Self.appIconCornerRadius, style: .continuous)
                        .strokeBorder(Color.borderSubtle, lineWidth: 1)
                }
                .accessibilityLabel("Newsbuddy app icon")

            VStack(spacing: 2) {
                Text("Newsbuddy")
                    .font(.appTitle2.weight(.semibold))
                    .foregroundStyle(Color.onSurface)
                Text(appVersionLabel)
                    .font(.appFootnote)
                    .foregroundStyle(Color.onSurfaceSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background { accentGlow }
    }

    /// A soft wash of the single brand accent behind the icon. It gives the
    /// glass cards something to refract as they scroll up past the header.
    private var accentGlow: some View {
        Circle()
            .fill(Color.brandPrimary.opacity(0.22))
            .frame(width: 280, height: 280)
            .blur(radius: 72)
            .offset(y: 40)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var appVersionLabel: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "Version \(version) (\(build))"
    }
}
