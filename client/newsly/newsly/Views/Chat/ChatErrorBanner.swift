//
//  ChatErrorBanner.swift
//  newsly
//

import SwiftUI

struct ChatErrorBanner: View {
    let error: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.appSymbol(size: 15, weight: .semibold))
                .foregroundStyle(Color.statusDestructive)

            Text(error)
                .font(.appCaption)
                .foregroundStyle(Color.onSurface)
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.appSymbol(size: 12, weight: .semibold))
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss error")
            .accessibilityIdentifier("knowledge.chat_error_dismiss")
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .background(Color.statusDestructive.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                .stroke(Color.statusDestructive.opacity(0.22), lineWidth: 1)
        )
        .accessibilityIdentifier("knowledge.chat_error_banner")
    }
}

#if DEBUG
#Preview("Chat Error Banner") {
    ChatErrorBanner(
        error: "The message could not be sent.",
        onDismiss: {}
    )
    .padding(.vertical)
    .background(Color.surfacePrimary)
}
#endif
