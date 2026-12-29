//
//  OnboardingLoadingStep.swift
//  newsly
//

import SwiftUI

struct OnboardingLoadingStep: View {
    let viewModel: OnboardingViewModel
    let reduceMotion: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            onboardingHeaderBlock(
                title: "Finding your sources",
                subtitle: headerSubtitle,
                isLeading: true,
                subtitleLineLimit: viewModel.shouldOfferContinueWaiting ? nil : 2,
                titleAccessibilityIdentifier: "onboarding.loading.screen"
            )
            .padding(.top, 24)

            Spacer()

            VStack(spacing: 20) {
                BuddyLoadingIndicator(size: 74)
                    .accessibilityIdentifier("onboarding.loading.buddy")

                if viewModel.discoveryLanes.isEmpty {
                    Text("Preparing search…")
                        .font(.appBody)
                        .foregroundStyle(Color.onSurfaceSecondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(viewModel.discoveryLanes.enumerated()), id: \.element.id) { index, lane in
                            if index > 0 {
                                HairlineRule()
                            }

                            StaggeredLaneRow(
                                lane: lane,
                                index: index,
                                reduceMotion: reduceMotion
                            )
                            .padding(.vertical, 6)
                        }

                        if isFinalizingLanes {
                            HairlineRule()
                            finalizingRow
                                .padding(.vertical, 6)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .animation(
                        AppMotion.respectingReduceMotion(reduceMotion, AppMotion.panel),
                        value: isFinalizingLanes
                    )
                }
            }
            .frame(maxWidth: .infinity)

            Spacer()

            loadingFooter
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
    }

    private var loadingFooter: some View {
        VStack(spacing: 10) {
            if let message = viewModel.discoveryErrorMessage {
                onboardingErrorLine(message)
                    .padding(.bottom, 4)
                    .transition(.opacity)
            }

            if viewModel.shouldOfferContinueWaiting {
                EditorialSheetPrimaryButton(
                    title: "Keep waiting",
                    accessibilityIdentifier: "onboarding.loading.keep_waiting"
                ) {
                    viewModel.continueWaitingForDiscovery()
                }
                .transition(.opacity)
            }

            if viewModel.shouldOfferRetryFromLoading {
                Button("Try again") {
                    viewModel.retryPersonalization()
                }
                .font(.appBody.weight(.medium))
                .foregroundStyle(Color.onSurface)
                .buttonStyle(OnboardingTextButtonStyle())
                .accessibilityIdentifier("onboarding.loading.retry")
                .transition(.opacity)
            }

            Button("Skip for now") {
                viewModel.chooseDefaults()
            }
            .font(.appBody.weight(.medium))
            .foregroundStyle(Color.onSurfaceSecondary)
            .buttonStyle(OnboardingTextButtonStyle())
            .accessibilityIdentifier("onboarding.loading.skip_personalization")
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 12)
        .animation(
            AppMotion.respectingReduceMotion(reduceMotion, AppMotion.emphasized),
            value: viewModel.discoveryErrorMessage
        )
        .animation(
            AppMotion.respectingReduceMotion(reduceMotion, AppMotion.emphasized),
            value: viewModel.shouldOfferContinueWaiting
        )
        .animation(
            AppMotion.respectingReduceMotion(reduceMotion, AppMotion.emphasized),
            value: viewModel.shouldOfferRetryFromLoading
        )
    }

    /// Confirms what was heard, or explains a slow search once polling hits its limit.
    private var headerSubtitle: String? {
        if viewModel.shouldOfferContinueWaiting {
            return "This is taking longer than usual."
        }
        let topics = viewModel.inferredTopics.prefix(3)
        guard !topics.isEmpty else { return nil }
        return topics.joined(separator: " · ")
    }

    private var completedLaneCount: Int {
        viewModel.discoveryLanes.filter { $0.status == "completed" }.count
    }

    private var isFinalizingLanes: Bool {
        !viewModel.discoveryLanes.isEmpty
            && !viewModel.shouldOfferRetryFromLoading
            && completedLaneCount == viewModel.discoveryLanes.count
    }

    private var finalizingRow: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.onboardingSelectionAccent.opacity(0.18))
                    .frame(width: 26, height: 26)

                FinalizingSparkle()
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("Finalizing")
                    .font(.appBody.weight(.medium))
                    .foregroundStyle(Color.onSurface)
                Text("Shaping your first picks")
                    .font(.appCaption)
                    .foregroundStyle(Color.onSurfaceSecondary)
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }
}

private struct StaggeredLaneRow: View {
    let lane: OnboardingDiscoveryLaneStatus
    let index: Int
    let reduceMotion: Bool

    @State private var hasAppeared = false

    var body: some View {
        LaneStatusRow(lane: lane)
            .opacity(hasAppeared || reduceMotion ? 1 : 0)
            .offset(y: hasAppeared || reduceMotion ? 0 : 8)
            .onAppear {
                guard !hasAppeared else { return }
                if reduceMotion {
                    hasAppeared = true
                } else {
                    withAnimation(AppMotion.emphasized.delay(Double(index) * 0.06)) {
                        hasAppeared = true
                    }
                }
            }
    }
}

private struct FinalizingSparkle: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        Circle()
            .fill(Color.onboardingSelectionAccent)
            .frame(width: 7, height: 7)
            .scaleEffect(breathing ? 1.18 : 0.86)
            .opacity(breathing ? 1.0 : 0.55)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(AppMotion.finalizingPulse) {
                    breathing = true
                }
            }
            .onChange(of: reduceMotion) { _, reduceMotion in
                if reduceMotion {
                    breathing = false
                } else {
                    withAnimation(AppMotion.finalizingPulse) {
                        breathing = true
                    }
                }
            }
    }
}
