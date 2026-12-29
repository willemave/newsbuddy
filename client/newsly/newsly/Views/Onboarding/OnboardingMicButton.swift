//
//  OnboardingMicButton.swift
//  newsly
//

import SwiftUI

struct OnboardingMicButton: View {
    let audioState: OnboardingAudioState
    let durationSeconds: Int
    var hasErrorMessage: Bool = false
    let onStart: () -> Void
    let onStop: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseScale: CGFloat = 1.0

    var body: some View {
        VStack(spacing: 24) {
            micButton
            statusLabel
        }
    }

    private var micButton: some View {
        Button(action: handleTap) {
            ZStack {
                if audioState == .recording {
                    Circle()
                        .stroke(Color.brandPrimary.opacity(0.45), lineWidth: 2)
                        .frame(width: 144, height: 144)
                        .scaleEffect(reduceMotion ? 1.0 : pulseScale)
                        .opacity(reduceMotion ? 0.78 : 2.0 - Double(pulseScale))
                        .onAppear {
                            guard !reduceMotion else { return }
                            withAnimation(AppMotion.recordingPulse) {
                                pulseScale = 1.15
                            }
                        }
                        .onDisappear { pulseScale = 1.0 }
                        .onChange(of: reduceMotion) { _, reduceMotion in
                            if reduceMotion {
                                pulseScale = 1.0
                            } else {
                                withAnimation(AppMotion.recordingPulse) {
                                    pulseScale = 1.15
                                }
                            }
                        }
                }

                Circle()
                    .fill(Color.surfaceSecondary)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                audioState == .recording ? Color.brandPrimary : Color.outlineVariant,
                                lineWidth: audioState == .recording ? 2 : 1
                            )
                    )
                    .frame(width: 128, height: 128)

                iconStack
            }
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(audioState == .starting || audioState == .transcribing)
        .accessibilityIdentifier("onboarding.audio.mic")
        .accessibilityLabel(accessibilityText)
    }

    private var iconStack: some View {
        ZStack {
            Image(systemName: "mic.fill")
                .font(.appSymbol(size: 34, weight: .medium))
                .foregroundStyle(Color.onSurface)
                .opacity(audioState == .idle || audioState == .failed ? 1 : 0)
                .scaleEffect(audioState == .idle || audioState == .failed ? 1 : 0.25)

            Image(systemName: "stop.fill")
                .font(.appSymbol(size: 28, weight: .medium))
                .foregroundStyle(Color.brandPrimary)
                .opacity(audioState == .recording ? 1 : 0)
                .scaleEffect(audioState == .recording ? 1 : 0.25)

            ProgressView()
                .tint(Color.onSurface)
                .opacity(audioState == .starting || audioState == .transcribing ? 1 : 0)
                .scaleEffect(audioState == .starting || audioState == .transcribing ? 1 : 0.25)
        }
        .animation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.panel), value: audioState)
    }

    private var statusLabel: some View {
        VStack(spacing: 6) {
            if audioState == .recording {
                Text(formattedDuration)
                    .font(.appTitle3)
                    .foregroundStyle(Color.onSurface)
            }

            Text(statusText)
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.onSurfaceSecondary)
                .accessibilityIdentifier(
                    "onboarding.audio.state.\(audioState.accessibilityIdentifier)"
                )
        }
    }

    private var statusText: String {
        switch audioState {
        case .idle: return "Tap to speak"
        case .starting: return "Starting…"
        case .recording: return "Tap to finish"
        case .transcribing: return "Finding sources…"
        case .failed:
            return hasErrorMessage ? "Tap to try again" : "I missed that. Tap to try again."
        }
    }

    private var accessibilityText: String {
        switch audioState {
        case .idle: return "Tap to start recording"
        case .starting: return "Starting microphone"
        case .recording: return "Recording. Tap to stop."
        case .transcribing: return "Finding sources"
        case .failed: return "Tap to retry recording"
        }
    }

    private var formattedDuration: String {
        let minutes = durationSeconds / 60
        let seconds = durationSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    private func handleTap() {
        switch audioState {
        case .idle, .failed:
            onStart()
        case .recording:
            onStop()
        case .starting, .transcribing:
            break
        }
    }
}
