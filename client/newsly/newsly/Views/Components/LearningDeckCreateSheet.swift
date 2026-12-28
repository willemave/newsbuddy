//
//  LearningDeckCreateSheet.swift
//  newsly
//

import SwiftUI

struct LearningDeckCreateSheet: View {
    let sourceTitle: String?
    let isSubmitting: Bool
    let onCreate: (_ interestsPrompt: String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var focusRecorder: LearningDeckFocusRecorder
    @State private var interestsText = ""

    private var canSubmit: Bool {
        !isSubmitting
    }

    private var normalizedInterestsText: String? {
        nonEmptyTrimmed(interestsText)
    }

    init(
        sourceTitle: String? = nil,
        isSubmitting: Bool,
        focusRecorder: LearningDeckFocusRecorder,
        onCreate: @escaping (_ interestsPrompt: String?) async -> Bool
    ) {
        self.sourceTitle = sourceTitle
        self.isSubmitting = isSubmitting
        self._focusRecorder = State(initialValue: focusRecorder)
        self.onCreate = onCreate
    }

    var body: some View {
        EditorialSheetContainer(fallbackHeight: 290) {
            VStack(alignment: .leading, spacing: 14) {
                Text("New learning deck")
                    .font(.appTitle3)
                    .foregroundStyle(Color.onSurface)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 22)

                VStack(alignment: .leading, spacing: 8) {
                    focusField
                    focusRecordingStatus
                }

                VStack(spacing: 4) {
                    Button {
                        Task {
                            let didCreate = await onCreate(normalizedInterestsText)
                            if didCreate {
                                dismiss()
                            }
                        }
                    } label: {
                        Text(isSubmitting ? "Creating…" : "Create deck")
                            .font(.appControl.weight(.semibold))
                            .foregroundStyle(Color.surfacePrimary)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(
                                Color.brandPrimary,
                                in: RoundedRectangle(
                                    cornerRadius: CornerRadius.control,
                                    style: .continuous
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                    .opacity(canSubmit ? 1 : 0.65)
                    .accessibilityIdentifier("learning_deck.create.submit")

                    Button("Cancel") {
                        dismiss()
                    }
                    .font(.appSubheadline.weight(.medium))
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                    .buttonStyle(.plain)
                    .disabled(isSubmitting)
                    .accessibilityIdentifier("learning_deck.create.cancel")
                }
            }
            .padding(.horizontal, Spacing.appHorizontalMargin)
            .padding(.bottom, 20)
        }
        .disabled(isSubmitting)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(sheetAccessibilityLabel)
        .accessibilityIdentifier("learning_deck.create.sheet")
        .onDisappear {
            focusRecorder.cancelRecording()
        }
    }

    private var sheetAccessibilityLabel: String {
        if let sourceTitle = sourceTitle.flatMap(nonEmptyTrimmed) {
            return "New learning deck for \(sourceTitle)"
        }
        return "New learning deck"
    }

    private var focusField: some View {
        ZStack(alignment: .bottomTrailing) {
            TextField(
                "Focus, optional",
                text: $interestsText,
                prompt: Text("What should it focus on?")
                    .foregroundStyle(Color.onSurfaceTertiary),
                axis: .vertical
            )
            .font(.appControl)
            .foregroundStyle(Color.onSurface)
            .lineLimit(3...6)
            .padding(.leading, 14)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .padding(.trailing, 48)
            .frame(minHeight: 84, alignment: .topLeading)
            .accessibilityLabel("Focus, optional")
            .accessibilityIdentifier("learning_deck.create.focus")

            micButton
                .padding(2)
        }
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                .fill(Color.surfacePrimary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                .stroke(Color.outlineVariant, lineWidth: 1)
        )
    }

    private var micButton: some View {
        let isEnabled = !isSubmitting && !focusRecorder.isTranscribing
        let isBusy = focusRecorder.isVoiceActionInFlight && !focusRecorder.isRecording
        return Button {
            Task {
                await focusRecorder.toggleRecording { transcript in
                    appendInterestsTranscript(transcript)
                }
            }
        } label: {
            Group {
                if focusRecorder.isTranscribing || isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: focusRecorder.isRecording ? "stop.fill" : "mic")
                        .font(.appSymbol(size: 17, weight: .medium))
                        .foregroundStyle(
                            focusRecorder.isRecording
                                ? Color.statusDestructive
                                : Color.onSurfaceSecondary
                        )
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(focusRecorder.isRecording ? "Stop recording focus" : "Record deck focus")
        .accessibilityHint(
            focusRecorder.isRecording
                ? "Tap to stop and add the transcript to the Focus field"
                : "Tap to dictate what this Learning Deck should focus on"
        )
        .accessibilityIdentifier("learning_deck.focus_mic")
        .accessibilityValue(focusRecorder.state.accessibilityValue)
    }

    @ViewBuilder
    private var focusRecordingStatus: some View {
        if focusRecorder.isRecording {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.statusDestructive)
                    .frame(width: 7, height: 7)

                Text("Recording focus...")
                    .font(.appSubheadline)
                    .foregroundStyle(Color.onSurfaceSecondary)
            }
            .accessibilityIdentifier("learning_deck.focus_recording")
        } else if focusRecorder.isTranscribing {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)

                Text("Transcribing focus...")
                    .font(.appSubheadline)
                    .foregroundStyle(Color.onSurfaceSecondary)
            }
            .accessibilityIdentifier("learning_deck.focus_transcribing")
        } else if let errorMessage = focusRecorder.errorMessage {
            Text(errorMessage)
                .font(.appSubheadline)
                .foregroundStyle(Color.statusDestructive)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("learning_deck.focus_recording_error")
        }
    }

    private func appendInterestsTranscript(_ transcript: String) {
        guard let normalizedTranscript = nonEmptyTrimmed(transcript) else { return }
        guard let existingText = nonEmptyTrimmed(interestsText) else {
            interestsText = normalizedTranscript
            return
        }
        interestsText = "\(existingText)\n\(normalizedTranscript)"
    }
}
