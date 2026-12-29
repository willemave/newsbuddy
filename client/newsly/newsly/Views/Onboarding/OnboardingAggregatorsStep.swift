//
//  OnboardingAggregatorsStep.swift
//  newsly
//

import SwiftUI

struct OnboardingAggregatorsStep: View {
    let viewModel: OnboardingViewModel
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    onboardingHeaderBlock(
                        title: "Add headline feeds",
                        subtitle: nil,
                        isLeading: true,
                        titleAccessibilityIdentifier: "onboarding.aggregators.screen"
                    )

                    OnboardingAggregatorSection(
                        selectedAggregators: viewModel.selectedAggregators,
                        selectedAggregatorTopics: viewModel.selectedAggregatorTopics,
                        reduceMotion: reduceMotion,
                        onToggleAggregator: viewModel.toggleAggregator,
                        onToggleAggregatorTopic: viewModel.toggleAggregatorTopic
                    )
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

            if viewModel.isPersonalized {
                Text("\(viewModel.selectedAggregators.count) selected")
                    .font(.appCaption.weight(.semibold))
                    .foregroundStyle(Color.onSurfaceSecondary)

                EditorialSheetPrimaryButton(
                    title: "Continue",
                    disabled: viewModel.isLoading,
                    accessibilityIdentifier: "onboarding.aggregators.continue"
                ) {
                    viewModel.advanceFromAggregators()
                }
            } else {
                EditorialSheetPrimaryButton(
                    title: viewModel.completionPrimaryTitle,
                    disabled: viewModel.isLoading,
                    accessibilityIdentifier: "onboarding.complete"
                ) {
                    Task { await viewModel.completeOnboarding() }
                }
            }

            Button("Back") {
                viewModel.returnFromAggregators()
            }
            .font(.appBody.weight(.medium))
            .foregroundStyle(Color.onSurfaceSecondary)
            .buttonStyle(OnboardingTextButtonStyle())
            .accessibilityIdentifier("onboarding.aggregators.back")
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(onboardingFooterBackground)
    }
}

private struct OnboardingAggregatorSection: View {
    let selectedAggregators: Set<String>
    let selectedAggregatorTopics: [String: Set<String>]
    let reduceMotion: Bool
    let onToggleAggregator: (OnboardingAggregatorOption) -> Void
    let onToggleAggregatorTopic: (_ topic: String, _ aggregatorKey: String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(onboardingAggregatorOptions.enumerated()), id: \.element.id) { index, option in
                if index > 0 {
                    HairlineRule(leadingInset: 36)
                }
                aggregatorRow(option: option)
            }
        }
    }

    private func aggregatorRow(option: OnboardingAggregatorOption) -> some View {
        let isSelected = selectedAggregators.contains(option.key)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                onToggleAggregator(option)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: option.icon)
                        .font(.appSymbol(size: 16, weight: .medium))
                        .foregroundStyle(isSelected ? Color.onSurface : Color.onSurfaceSecondary)
                        .frame(width: 24, alignment: .center)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.title)
                            .font(.appSubheadline.weight(.semibold))
                            .foregroundStyle(Color.onSurface)
                        Text(option.subtitle)
                            .font(.appCaption)
                            .foregroundStyle(Color.onSurfaceSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    OnboardingSelectionDot(isSelected: isSelected)
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(OnboardingTextButtonStyle())
            .accessibilityIdentifier("onboarding.fastnews.aggregator.\(option.key)")

            if isSelected && !option.topics.isEmpty {
                topicChips(for: option)
                    .padding(.leading, 36)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
        .animation(
            AppMotion.respectingReduceMotion(reduceMotion, AppMotion.subtle),
            value: isSelected
        )
    }

    private func topicChips(for option: OnboardingAggregatorOption) -> some View {
        let selectedTopics = selectedAggregatorTopics[option.key] ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Text("Topics")
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.onSurfaceTertiary)

            FlowLayout(spacing: 6) {
                ForEach(option.topics) { topic in
                    let isOn = selectedTopics.contains(topic.value)
                    Button {
                        onToggleAggregatorTopic(topic.value, option.key)
                    } label: {
                        Text(topic.label)
                            .font(.appCaption.weight(.semibold))
                            .foregroundStyle(
                                isOn
                                    ? Color.onSurface
                                    : Color.onSurfaceSecondary
                            )
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(
                                        isOn
                                            ? Color.brandPrimary.opacity(0.16)
                                            : Color.clear
                                    )
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(
                                                isOn
                                                    ? Color.brandPrimary.opacity(0.45)
                                                    : Color.outlineVariant,
                                                lineWidth: 1
                                            )
                                    )
                            )
                    }
                    .buttonStyle(OnboardingTextButtonStyle())
                    .accessibilityIdentifier("onboarding.fastnews.\(option.key).topic.\(topic.value)")
                }
            }
        }
    }
}
