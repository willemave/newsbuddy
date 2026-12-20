//
//  LoadingOverlay.swift
//  newsly
//
//  Extracted from OnboardingFlowView for reuse.
//

import SwiftUI

struct LoadingOverlay: View {
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            BuddyLoadingIndicator(size: 44)
            Text(message)
                .font(.appBody)
                .foregroundColor(.onSurfaceSecondary)
        }
        .padding(20)
        .glassCard(cornerRadius: CornerRadius.control)
        .appShadow(.floating)
    }
}
