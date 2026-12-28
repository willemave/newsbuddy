//
//  SettingsFeedbackSheet.swift
//  newsly
//

import SwiftUI
import os.log

private let feedbackLogger = Logger(subsystem: "com.newsly", category: "SettingsFeedback")

struct SettingsFeedbackSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    let onSubmit: (String) async throws -> Void

    private var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        EditorialSheetContainer(fallbackHeight: 300) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Give feedback")
                    .font(.appTitle3)
                    .foregroundStyle(Color.onSurface)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settings.feedback.sheet")
                    .padding(.top, 22)

                TextField(
                    "Feedback",
                    text: $message,
                    prompt: Text("What should we improve?")
                        .foregroundStyle(Color.onSurfaceTertiary),
                    axis: .vertical
                )
                .font(.appControl)
                .foregroundStyle(Color.onSurface)
                .lineLimit(4...8)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minHeight: 112, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                        .fill(Color.surfacePrimary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                        .stroke(Color.outlineVariant, lineWidth: 1)
                )
                .accessibilityLabel("Feedback message")
                .accessibilityIdentifier("settings.feedback.input")

                if let errorMessage {
                    Text(errorMessage)
                        .font(.appSubheadline)
                        .foregroundStyle(Color.statusDestructive)
                }

                VStack(spacing: 4) {
                    EditorialSheetPrimaryButton(
                        title: isSubmitting ? "Sending…" : "Send feedback",
                        disabled: isSubmitting || trimmedMessage.isEmpty,
                        accessibilityIdentifier: "settings.feedback.submit"
                    ) {
                        Task { await submit() }
                    }

                    EditorialSheetCancelButton(
                        disabled: isSubmitting,
                        accessibilityIdentifier: "settings.feedback.cancel"
                    ) {
                        dismiss()
                    }
                }
            }
            .padding(.horizontal, Spacing.appHorizontalMargin)
            .padding(.bottom, 20)
        }
        .disabled(isSubmitting)
        .interactiveDismissDisabled(isSubmitting)
    }

    @MainActor
    private func submit() async {
        let feedbackMessage = trimmedMessage
        guard !isSubmitting, !feedbackMessage.isEmpty else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        errorMessage = nil
        do {
            try await onSubmit(feedbackMessage)
            dismiss()
        } catch where ClientFailure.classify(error) == .cancelled {
            return
        } catch {
            feedbackLogger.error(
                "Feedback submission failed: \(error.localizedDescription, privacy: .public)"
            )
            errorMessage = "Couldn’t send feedback. Check your connection and try again."
        }
    }
}
