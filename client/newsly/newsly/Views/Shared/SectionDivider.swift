//
//  SectionDivider.swift
//  newsly
//
//  Shared 1-device-pixel hairline rule and inset row divider.
//

import SwiftUI

/// Single 1-device-pixel horizontal rule used across lists, cards, and headers.
struct HairlineRule: View {
    @Environment(\.displayScale) private var displayScale

    var color: Color = .outlineVariant
    var leadingInset: CGFloat = 0
    var trailingInset: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 1 / max(displayScale, 1))
            .padding(.leading, leadingInset)
            .padding(.trailing, trailingInset)
            .accessibilityHidden(true)
    }
}

struct RowDivider: View {
    var leadingInset: CGFloat = Spacing.rowDividerInset

    var body: some View {
        HairlineRule(leadingInset: leadingInset)
    }
}

#Preview {
    VStack(spacing: 0) {
        Text("Row 1")
            .padding()
        RowDivider()
        Text("Row 2")
            .padding()
    }
}
