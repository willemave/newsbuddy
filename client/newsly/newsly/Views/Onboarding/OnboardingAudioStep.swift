//
//  OnboardingAudioStep.swift
//  newsly
//

import SwiftUI

struct OnboardingAudioStep: View {
    let viewModel: OnboardingViewModel
    @State private var typedInterests = ""
    @State private var isTyping = false
    @FocusState private var isTypingFieldFocused: Bool

    private var trimmedTypedInterests: String {
        typedInterests.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var headerSubtitle: String? {
        guard !isTyping, viewModel.audioState == .idle else { return nil }
        return "Topics, publications, people."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            onboardingHeaderBlock(
                title: "What do you read?",
                subtitle: headerSubtitle,
                isLeading: true,
                titleAccessibilityIdentifier: "onboarding.audio.screen"
            )
            .padding(.top, 24)

            if isTyping && viewModel.audioState != .transcribing {
                VStack(alignment: .leading, spacing: 16) {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $typedInterests)
                            .font(.appControl)
                            .foregroundStyle(Color.onSurface)
                            .scrollContentBackground(.hidden)
                            .focused($isTypingFieldFocused)
                            .frame(minHeight: 156)
                            .padding(10)
                            .accessibilityLabel("Your interests")
                            .accessibilityIdentifier("onboarding.typed_interests")

                        if typedInterests.isEmpty {
                            Text("Topics, publications, people…")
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

                    EditorialSheetPrimaryButton(
                        title: "Find my sources",
                        disabled: trimmedTypedInterests.isEmpty || viewModel.isLoading,
                        accessibilityIdentifier: "onboarding.typed_interests.submit"
                    ) {
                        isTypingFieldFocused = false
                        Task { await viewModel.discoverTypedInterests(typedInterests) }
                    }
                }
                .padding(.top, 20)
                .onAppear {
                    isTypingFieldFocused = true
                }
            }

            Spacer()

            if viewModel.audioState == .transcribing {
                audioProcessingView
                    .frame(maxWidth: .infinity)
            } else if !isTyping {
                OnboardingMicButton(
                    audioState: viewModel.audioState,
                    durationSeconds: viewModel.audioDurationSeconds,
                    hasErrorMessage: viewModel.errorMessage != nil,
                    onStart: { Task { await viewModel.startAudioCapture() } },
                    onStop: { Task { await viewModel.stopAudioCaptureAndDiscover() } }
                )
                .frame(maxWidth: .infinity)
            }

            Spacer()

            if viewModel.audioState != .transcribing {
                VStack(spacing: 4) {
                    if let error = viewModel.errorMessage {
                        onboardingErrorLine(error, accessibilityIdentifier: "onboarding.audio.error")
                            .padding(.bottom, 8)
                    }

                    Button(isTyping ? "Use voice instead" : "Type instead") {
                        viewModel.resetAudioState()
                        isTyping.toggle()
                        isTypingFieldFocused = isTyping
                    }
                    .font(.appBody.weight(.medium))
                    .foregroundStyle(Color.onSurface)
                    .buttonStyle(OnboardingTextButtonStyle())
                    .accessibilityIdentifier("onboarding.type_instead")

                    Button("Skip for now") {
                        isTypingFieldFocused = false
                        viewModel.chooseDefaults()
                    }
                    .font(.appBody.weight(.medium))
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .buttonStyle(OnboardingTextButtonStyle())
                    .accessibilityIdentifier("onboarding.audio.skip")
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 12)
            }
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
    }

    private var audioProcessingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .scaleEffect(1.15)
                .tint(Color.onSurface)

            Text(processingLine)
                .font(.appBody)
                .foregroundStyle(Color.onSurfaceSecondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("onboarding.audio.state.transcribing")
        }
    }

    private var processingLine: String {
        let topics = viewModel.inferredTopics.prefix(4)
        if !topics.isEmpty {
            return "Finding sources for \(topics.joined(separator: " · "))"
        }
        return "Finding sources…"
    }
}
