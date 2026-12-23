//
//  OpenDisplayPaneControls.swift
//  newsly
//

import SwiftUI

/// Back and list actions for a detail that fills an upright open-display
/// page. The shell provides them; the detail at the root of the pane draws
/// them, so they appear however that item was opened.
struct UprightPaneActions {
    let back: () -> Void
    let showList: () -> Void
}

/// A glass disc over a pane, with a full 44 pt target.
struct OpenDisplayPaneButton: View {
    let systemImage: String
    let label: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.appSymbol(size: 15, weight: .semibold))
                .foregroundStyle(Color.onSurface)
                .frame(width: 36, height: 36)
                .glassEffect(.regular.interactive(), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// Back to the list, and the list sliding in over the item, rendered as plain
/// glyphs in the detail view's solid top bar.
struct UprightPaneControls: View {
    let actions: UprightPaneActions

    var body: some View {
        HStack(spacing: 4) {
            plainButton(
                systemImage: "chevron.backward",
                label: "Back to list",
                identifier: "open.upright.back",
                action: actions.back
            )
            plainButton(
                systemImage: "sidebar.leading",
                label: "Show list",
                identifier: "open.upright.list",
                action: actions.showList
            )
        }
    }

    private func plainButton(
        systemImage: String,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.appSymbol(size: 18, weight: .semibold))
                .foregroundStyle(Color.onSurface)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
