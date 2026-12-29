//
//  OnboardingSuggestionsStep.swift
//  newsly
//

import SwiftUI

struct OnboardingSuggestionsStep: View {
    let viewModel: OnboardingViewModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    onboardingHeaderBlock(
                        title: "Your picks",
                        subtitle: subtitle,
                        isLeading: true,
                        titleAccessibilityIdentifier: "onboarding.suggestions.screen"
                    )

                    if !viewModel.substackSuggestions.isEmpty {
                        OnboardingSuggestionSection(
                            title: "Newsletters",
                            items: viewModel.substackSuggestions,
                            isSelected: { viewModel.isSuggestionSelected($0) },
                            onToggle: { viewModel.toggleSource($0) }
                        )
                    }

                    if !viewModel.podcastSuggestions.isEmpty {
                        OnboardingSuggestionSection(
                            title: "Podcasts",
                            items: viewModel.podcastSuggestions,
                            isSelected: { viewModel.isSuggestionSelected($0) },
                            onToggle: { viewModel.toggleSource($0) }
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
                accessibilityIdentifier: "onboarding.suggestions.continue"
            ) {
                viewModel.advanceToAggregators()
            }

            if viewModel.shouldOfferRetryFromSuggestions {
                Button("Try again") {
                    viewModel.retryPersonalization()
                }
                .font(.appBody.weight(.medium))
                .foregroundStyle(Color.onSurfaceSecondary)
                .buttonStyle(OnboardingTextButtonStyle())
                .accessibilityIdentifier("onboarding.suggestions.retry")
            }
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(onboardingFooterBackground)
    }

    private var hasPicks: Bool {
        !viewModel.substackSuggestions.isEmpty || !viewModel.podcastSuggestions.isEmpty
    }

    private var subtitle: String? {
        hasPicks ? "Tap any you don’t want." : "Nothing matched. Try again, or add sources later."
    }
}
