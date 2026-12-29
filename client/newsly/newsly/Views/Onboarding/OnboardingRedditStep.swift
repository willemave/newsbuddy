//
//  OnboardingRedditStep.swift
//  newsly
//

import SwiftUI

struct OnboardingRedditStep: View {
    let viewModel: OnboardingViewModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    onboardingHeaderBlock(
                        title: "Add subreddits",
                        subtitle: viewModel.subredditSuggestions.isEmpty ? "None matched. You can add them later." : nil,
                        isLeading: true,
                        titleAccessibilityIdentifier: "onboarding.reddit.screen"
                    )

                    if !viewModel.subredditSuggestions.isEmpty {
                        OnboardingSuggestionSection(
                            title: nil,
                            items: viewModel.subredditSuggestions,
                            isSelected: { viewModel.isSuggestionSelected($0) },
                            onToggle: { viewModel.toggleSubreddit($0) }
                        )
                    }
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.top, 20)
                .padding(.bottom, 128)
            }

            footer
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if let error = viewModel.errorMessage {
                onboardingErrorLine(error)
                    .padding(.bottom, 4)
            }

            EditorialSheetPrimaryButton(
                title: "Continue",
                disabled: viewModel.isLoading,
                accessibilityIdentifier: "onboarding.reddit.continue"
            ) {
                viewModel.advanceToNewsFilter()
            }

            Button("Back") {
                viewModel.returnToAggregators()
            }
            .font(.appBody.weight(.medium))
            .foregroundStyle(Color.onSurfaceSecondary)
            .buttonStyle(OnboardingTextButtonStyle())
            .accessibilityIdentifier("onboarding.reddit.back")
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(onboardingFooterBackground)
    }
}
