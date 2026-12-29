//
//  OnboardingNewsFilterStep.swift
//  newsly
//

import SwiftUI

struct OnboardingNewsFilterStep: View {
    let viewModel: OnboardingViewModel

    private static let nearLimitThreshold = 7_500

    private var text: Binding<String> {
        Binding(
            get: { viewModel.newsFilterText ?? "" },
            set: { viewModel.updateNewsFilter(text: $0, enabled: viewModel.newsFilterEnabled) }
        )
    }

    private var enabled: Binding<Bool> {
        Binding(
            get: { viewModel.newsFilterEnabled },
            set: { viewModel.updateNewsFilter(text: viewModel.newsFilterText ?? "", enabled: $0) }
        )
    }

    private var characterCount: Int {
        (viewModel.newsFilterText ?? "").unicodeScalars.count
    }

    private var validationMessage: String? {
        NewsFilterValidation.message(
            text: viewModel.newsFilterText ?? "",
            enabled: viewModel.newsFilterEnabled
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    onboardingHeaderBlock(
                        title: "Filter your News",
                        subtitle: "Only stories that match reach News. Change it in Settings.",
                        isLeading: true,
                        titleAccessibilityIdentifier: "onboarding.news_filter.screen"
                    )

                    HStack(spacing: 12) {
                        Text("Filter News")
                            .font(.appControl)
                            .foregroundStyle(Color.onSurface)
                        Spacer(minLength: 8)
                        Toggle("Filter News", isOn: enabled)
                            .labelsHidden()
                            .tint(Color.brandPrimary)
                            .accessibilityIdentifier("onboarding.news_filter.enabled")
                    }

                    ZStack(alignment: .topLeading) {
                        TextEditor(text: text)
                            .font(.appControl)
                            .foregroundStyle(Color.onSurface)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 156)
                            .padding(10)
                            .accessibilityLabel("News filter instructions")
                            .accessibilityIdentifier("onboarding.news_filter.text")

                        if (viewModel.newsFilterText ?? "").isEmpty {
                            Text("Topics to include or leave out…")
                                .font(.appControl)
                                .foregroundStyle(Color.onSurfaceTertiary)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 18)
                                .allowsHitTesting(false)
                        }
                    }
                    .background(Color.surfaceSecondary)
                    .clipShape(RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                            .strokeBorder(Color.outlineVariant, lineWidth: 1)
                    )
                    .opacity(viewModel.newsFilterEnabled ? 1 : 0.65)

                    if characterCount >= Self.nearLimitThreshold {
                        Text("\(characterCount) / 8,000")
                            .font(.appFootnote)
                            .foregroundStyle(
                                characterCount > 8_000
                                    ? Color.statusDestructive
                                    : Color.onSurfaceSecondary
                            )
                    }
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.top, 20)
                .padding(.bottom, 128)
            }
            .scrollDismissesKeyboard(.interactively)

            footer
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if let message = validationMessage ?? viewModel.errorMessage {
                onboardingErrorLine(message)
                    .padding(.bottom, 4)
            }

            EditorialSheetPrimaryButton(
                title: viewModel.completionPrimaryTitle,
                disabled: viewModel.isLoading || validationMessage != nil,
                accessibilityIdentifier: "onboarding.complete"
            ) {
                Task { await viewModel.completeOnboarding() }
            }

            Button("Back") {
                viewModel.returnFromNewsFilter()
            }
            .font(.appBody.weight(.medium))
            .foregroundStyle(Color.onSurfaceSecondary)
            .buttonStyle(OnboardingTextButtonStyle())
            .accessibilityIdentifier("onboarding.news_filter.back")
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(onboardingFooterBackground)
    }
}
