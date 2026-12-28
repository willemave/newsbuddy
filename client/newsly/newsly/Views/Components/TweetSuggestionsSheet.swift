//
//  TweetSuggestionsSheet.swift
//  newsly
//
//  Sheet for generating and sharing tweet suggestions.
//

import SwiftUI

struct TweetSuggestionsSheet: View {
    let contentId: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewModel: TweetSuggestionsViewModel

    init(contentId: Int, viewModel: TweetSuggestionsViewModel) {
        self.contentId = contentId
        self._viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        VStack(spacing: 0) {
            MiniSheetHeader(
                title: "Tweet suggestions",
                titleAccessibilityIdentifier: "content.tweet.sheet",
                trailingActionTitle: "Done",
                trailingAction: dismiss.callAsFunction
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if viewModel.isLoading {
                        loadingView
                    } else if let error = viewModel.errorMessage {
                        errorView(message: error)
                    } else {
                        suggestionsSection
                    }
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.bottom, 16)
            }

            bottomControls
        }
        .background(Color.surfacePrimary.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .task {
            await viewModel.initialize(contentId: contentId)
        }
        .onDisappear {
            viewModel.cancelVoiceRecording()
        }
    }

    // MARK: - Suggestions Section

    private var suggestionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(viewModel.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                if index > 0 {
                    HairlineRule()
                }
                TweetSuggestionRow(
                    suggestion: suggestion,
                    onShare: { viewModel.shareToTwitter(suggestion: suggestion) },
                    onCopy: { viewModel.copyToClipboard(suggestion: suggestion) }
                )
            }
        }
    }

    // MARK: - Bottom Controls (Tone + Voice + More suggestions)

    private var bottomControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HairlineRule()

            HStack(spacing: 12) {
                Text("Plain")
                    .font(.appFootnote)
                    .foregroundStyle(Color.onSurfaceSecondary)

                Slider(
                    value: Binding(
                        get: { Double(viewModel.creativity) },
                        set: { newValue in
                            let intValue = Int(newValue)
                            viewModel.creativity = intValue
                            viewModel.creativityChanged(to: intValue)
                        }
                    ),
                    in: 1...10,
                    step: 1
                )
                .tint(Color.brandPrimary)
                .disabled(viewModel.isLoading || viewModel.isRegenerating)
                .accessibilityLabel("Tone")
                .accessibilityValue(viewModel.creativityLabel)

                Text("Bold")
                    .font(.appFootnote)
                    .foregroundStyle(Color.onSurfaceSecondary)

                if viewModel.voiceDictationAvailable {
                    voiceButton
                }
            }

            if viewModel.isTranscribing {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Transcribing…")
                        .font(.appFootnote)
                        .foregroundStyle(Color.onSurfaceSecondary)
                }
            }

            Button {
                Task {
                    await viewModel.regenerate()
                }
            } label: {
                HStack(spacing: 8) {
                    if viewModel.isRegenerating {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(viewModel.isRegenerating ? "Generating…" : "More suggestions")
                        .font(.appControl.weight(.semibold))
                        .foregroundStyle(Color.onSurface)
                }
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                        .fill(Color.surfacePrimary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                        .stroke(Color.outlineVariant, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isLoading || viewModel.isRegenerating)
            .opacity(viewModel.isLoading || viewModel.isRegenerating ? 0.55 : 1)
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.bottom, 20)
        .background(Color.surfacePrimary)
    }

    private var voiceButton: some View {
        Button {
            Task {
                if viewModel.isRecording {
                    await viewModel.stopVoiceRecording()
                } else {
                    await viewModel.startVoiceRecording()
                }
            }
        } label: {
            Group {
                if viewModel.voiceState == .starting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: viewModel.isRecording ? "stop.fill" : "mic")
                        .font(.appSymbol(size: 17, weight: .medium))
                        .foregroundStyle(
                            viewModel.isRecording ? Color.statusDestructive : Color.onSurfaceSecondary
                        )
                        .symbolEffect(.pulse, isActive: viewModel.isRecording && !reduceMotion)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(
            viewModel.voiceState == .starting
                || viewModel.isTranscribing
                || viewModel.isLoading
                || viewModel.isRegenerating
        )
        .accessibilityLabel(viewModel.isRecording ? "Stop tweet adjustment recording" : "Record tweet adjustment")
        .accessibilityIdentifier("content.tweet.voice_mic")
        .accessibilityValue(viewModel.voiceState.accessibilityValue)
    }

    // MARK: - Loading View

    private var loadingView: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Generating tweet suggestions…")
                .font(.appControl)
                .foregroundStyle(Color.onSurfaceSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }

    // MARK: - Error View

    private func errorView(message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(message)
                .font(.appControl)
                .foregroundStyle(Color.onSurfaceSecondary)

            Button(viewModel.hasVoiceError ? "Try voice again" : "Try again") {
                Task {
                    if viewModel.hasVoiceError {
                        await viewModel.retryVoiceRecording()
                    } else {
                        await viewModel.generateSuggestions()
                    }
                }
            }
            .font(.appControl.weight(.semibold))
            .foregroundStyle(Color.brandPrimary)
            .buttonStyle(.plain)
            .frame(minHeight: 44)
            .accessibilityIdentifier(
                viewModel.hasVoiceError
                    ? "content.tweet.voice_retry"
                    : "content.tweet.generate_retry"
            )
        }
        .frame(maxWidth: .infinity, minHeight: 160, alignment: .leading)
    }
}

// MARK: - Tweet Suggestion Row

private struct TweetSuggestionRow: View {
    let suggestion: TweetSuggestion
    let onShare: () -> Void
    let onCopy: () -> Void

    var body: some View {
        let isOverLimit = suggestion.text.count > 280
        VStack(alignment: .leading, spacing: 10) {
            Text(suggestion.text)
                .font(.editorialReadingBody)
                .foregroundStyle(Color.onSurface)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 16) {
                Text("\(suggestion.text.count) / 280")
                    .font(.appFootnote.monospacedDigit())
                    .foregroundStyle(
                        isOverLimit
                            ? Color.statusDestructive
                            : Color.onSurfaceTertiary
                    )

                Spacer(minLength: 0)

                Button("Copy", action: onCopy)
                    .font(.appSubheadline.weight(.medium))
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())

                Button("Post", action: onShare)
                    .font(.appSubheadline.weight(.semibold))
                    .foregroundStyle(isOverLimit ? Color.onSurfaceTertiary : Color.brandPrimary)
                    .buttonStyle(.plain)
                    .disabled(isOverLimit)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
        }
        .padding(.vertical, 14)
    }
}

#Preview {
    EmptyView()
}
