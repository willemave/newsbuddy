//
//  SettingsRow.swift
//  newsly
//
//  Standard settings row with icon, title, subtitle, and trailing accessory.
//

import SwiftUI

// MARK: - Settings Icon

/// Plain glyph in a fixed-width slot so rows stay aligned.
///
/// Deliberately not the filled iOS Settings tile: there the tiles differ in hue and
/// aid scanning, but every row here carried the same brand color, which turned the
/// screen into a column of identical bright rectangles. `color` stays for rows that
/// carry real semantics — destructive actions in particular.
struct SettingsIcon: View {
    let systemName: String
    var color: Color = .onSurfaceSecondary

    var body: some View {
        Image(systemName: systemName)
            .font(.appSymbol(size: 17, weight: .regular))
            .foregroundStyle(color)
            .frame(width: Spacing.iconSize, height: Spacing.iconSize)
            .accessibilityHidden(true)
    }
}

// MARK: - Settings Row

struct SettingsRow<Accessory: View>: View {
    let icon: String
    let iconColor: Color
    let title: String
    var subtitle: String? = nil
    var subtitleColor: Color = .onSurfaceSecondary
    @ViewBuilder var accessory: () -> Accessory

    init(
        icon: String = "",
        iconColor: Color = .onSurfaceSecondary,
        title: String,
        subtitle: String? = nil,
        subtitleColor: Color = .onSurfaceSecondary,
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.subtitleColor = subtitleColor
        self.accessory = accessory
    }

    private var titleColor: Color {
        iconColor == .statusDestructive ? .statusDestructive : .onSurface
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.appControl)
                    .foregroundStyle(titleColor)

                if let subtitle {
                    Text(subtitle)
                        .font(.appSubheadline)
                        .foregroundStyle(subtitleColor)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            accessory()
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.vertical, 13)
        .frame(minHeight: 46)
        .contentShape(Rectangle())
    }
}

// MARK: - Convenience initializer for navigation rows

extension SettingsRow where Accessory == NavigationChevron {
    init(
        icon: String,
        iconColor: Color = .onSurfaceSecondary,
        title: String,
        subtitle: String? = nil
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.accessory = { NavigationChevron() }
    }
}

// MARK: - Navigation Chevron

struct NavigationChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.appSymbol(size: 12, weight: .semibold))
            .foregroundStyle(Color.onSurfaceSecondary)
            .accessibilityHidden(true)
    }
}

#Preview {
    VStack(spacing: 0) {
        SettingsRow(icon: "books.vertical", title: "Saved")

        RowDivider()

        SettingsRow(icon: "list.bullet.rectangle", title: "Feed Sources", subtitle: "12 sources")

    }
    .background(Color.surfacePrimary)
}
