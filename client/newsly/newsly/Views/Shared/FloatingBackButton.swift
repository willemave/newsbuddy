//
//  FloatingBackButton.swift
//  newsly
//

import SwiftUI

struct FloatingBackButton: View {
    enum Style {
        case imageOverlay
        case surface
    }

    let style: Style
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.appSymbol(size: 19, weight: .semibold))
                .foregroundStyle(foregroundStyle)
                .frame(width: DetailDesign.floatingBackButtonSize, height: DetailDesign.floatingBackButtonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textSelection(.disabled)
        .accessibilityLabel("Back")
        .accessibilityIdentifier("navigation.back")
    }

    private var foregroundStyle: Color {
        switch style {
        case .imageOverlay:
            .white
        case .surface:
            .onSurface
        }
    }
}
