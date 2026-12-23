//
//  LandingView.swift
//  newsly
//

import SwiftUI

struct LandingView: View {
    @Environment(AuthenticationController.self) private var authViewModel
    #if DEBUG && targetEnvironment(simulator)
    @State private var showingDebugMenu = false
    @State private var tapCount = 0
    @State private var lastTapTime: Date?
    #endif

    private var isLoading: Bool {
        if case .loading = authViewModel.authState { return true }
        return false
    }

    var body: some View {
        ZStack {
            Color.surfacePrimary.ignoresSafeArea()

            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 24) {
                        Spacer(minLength: 0)
                        titleSection
                        Spacer(minLength: 0)
                        bottomCard
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: proxy.size.height)
                }
                .scrollIndicators(.hidden)
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        .sheet(isPresented: $showingDebugMenu) {
            DebugMenuView()
                .environment(authViewModel)
        }
        #endif
    }

    // MARK: - Title

    private var titleSection: some View {
        titleContent()
    }

    private func titleContent() -> some View {
        VStack(spacing: 24) {
            InteractiveLogoView()
                .frame(maxWidth: 360)
                .frame(height: 320)
                #if DEBUG && targetEnvironment(simulator)
                .onTapGesture {
                    handleLogoTap()
                }
                #endif
                .accessibilityLabel("Newsbuddy")

            VStack(spacing: 10) {
                Text("Newsbuddy")
                    .font(.appDisplay)
                    .foregroundColor(.onSurface)
                    .accessibilityIdentifier("auth.landing.screen")

                Text("Your quiet news companion.")
                    .font(.appBody)
                    .foregroundColor(.onSurfaceSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }
        }
    }

    // MARK: - Bottom Card

    private var bottomCard: some View {
        VStack(spacing: 16) {
            Button(action: { authViewModel.signInWithApple() }) {
                ZStack {
                    if isLoading {
                        ProgressView()
                            .tint(.onboardingSurface)
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "apple.logo")
                                .font(.appBody.weight(.medium))
                            Text("Continue with Apple")
                                .font(.appBody.weight(.semibold))
                        }
                        .foregroundColor(.onboardingSurface)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Color.onboardingText)
                .clipShape(RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("auth.continue_with_apple")
            .disabled(isLoading)

            if let errorMessage = authViewModel.errorMessage {
                Text(errorMessage)
                    .font(.appCaption)
                    .foregroundColor(.statusDestructive)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(24)
        .background(
            Color.surfaceSecondary,
            in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)
                .strokeBorder(Color.outlineVariant, lineWidth: 1)
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.bottom, 16)
    }

    // MARK: - Debug

    #if DEBUG && targetEnvironment(simulator)
    private func handleLogoTap() {
        let now = Date()
        if let lastTap = lastTapTime, now.timeIntervalSince(lastTap) > 2.0 {
            tapCount = 0
        }
        tapCount += 1
        lastTapTime = now
        if tapCount >= 3 {
            showingDebugMenu = true
            tapCount = 0
            lastTapTime = nil
        }
    }
    #endif
}
