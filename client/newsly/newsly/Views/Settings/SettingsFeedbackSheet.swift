//
//  SettingsFeedbackSheet.swift
//  newsly
//

import SwiftUI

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
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $message)
                        .scrollContentBackground(.hidden)
                        .font(.appControl)
                        .foregroundStyle(Color.onSurface)
                        .frame(minHeight: 180)
                        .accessibilityLabel("Feedback message")
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            Color.surfaceSecondary,
                            in: RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                                .strokeBorder(Color.outlineVariant, lineWidth: 1)
                        }

                    if message.isEmpty {
                        Text("What should we improve?")
                            .font(.appControl)
                            .foregroundStyle(Color.onSurfaceSecondary)
                            // Aligns placeholder with UIKit TextEditor's built-in 5 pt textContainer inset.
                            .padding(.horizontal, Spacing.md + 5)
                            .padding(.vertical, Spacing.lg + 2)
                            .allowsHitTesting(false)
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.appSubheadline)
                        .foregroundStyle(Color.statusDestructive)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.appHorizontalMargin)
            .padding(.top, 20)
            .background(Color.surfacePrimary.ignoresSafeArea())
            .navigationTitle("Give Feedback")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit() }
                    } label: {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text("Submit")
                        }
                    }
                    .disabled(isSubmitting || trimmedMessage.isEmpty)
                }
            }
        }
    }

    @MainActor
    private func submit() async {
        let feedbackMessage = trimmedMessage
        guard !isSubmitting, !feedbackMessage.isEmpty else { return }
        isSubmitting = true
        errorMessage = nil
        do {
            try await onSubmit(feedbackMessage)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        isSubmitting = false
    }
}
