//
//  SettingsCardModifier.swift
//  newsly
//
//  Shared settings-section card styling.
//

import SwiftUI

extension View {
    /// Plain editorial group on the primary surface, framed by subtle hairlines.
    func settingsCard() -> some View {
        VStack(spacing: 0) {
            HairlineRule(
                leadingInset: Spacing.appHorizontalMargin,
                trailingInset: Spacing.appHorizontalMargin
            )
            self
            HairlineRule(
                leadingInset: Spacing.appHorizontalMargin,
                trailingInset: Spacing.appHorizontalMargin
            )
        }
    }
}
