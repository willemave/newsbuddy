//
//  ToastView.swift
//  newsly
//
//  Toast notification UI component
//

import SwiftUI

struct ToastView: View {
    let toast: ToastMessage

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.type.icon)
                .foregroundColor(toast.type.color)

            Text(toast.message)
                .font(.appSubheadline)
                .foregroundColor(Color.onSurface)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.vertical, Spacing.md)
        // Rounded rectangle, not a capsule: a multi-line toast's half-height
        // corners would cut into its first and last lines.
        .glassEffect(.floatingChrome, in: RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous))
        .padding(.horizontal, Spacing.appHorizontalMargin)
    }
}

struct ToastModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var toastService: ToastService

    init(toastService: ToastService) {
        _toastService = State(initialValue: toastService)
    }

    func body(content: Content) -> some View {
        ZStack(alignment: .top) {
            content

            if let toast = toastService.currentToast {
                ToastView(toast: toast)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .padding(.top, 8)
                    .zIndex(999)
            }
        }
        .animation(
            AppMotion.respectingReduceMotion(reduceMotion, AppMotion.panel),
            value: toastService.currentToast?.id
        )
    }
}

extension View {
    func withToast(service: ToastService) -> some View {
        modifier(ToastModifier(toastService: service))
    }
}
