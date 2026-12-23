//
//  SettingsCardModifier.swift
//  newsly
//
//  Shared settings-section card styling.
//

import SwiftUI

enum SettingsCardShape {
    static let cornerRadius: CGFloat = CornerRadius.card
    static let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
}

extension View {
    func settingsCard() -> some View {
        self
            .background(Color.surfaceSecondary)
            .clipShape(SettingsCardShape.shape)
            .overlay {
                SettingsCardShape.shape.strokeBorder(Color.outlineVariant, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, Spacing.appHorizontalMargin)
    }
}
