//
//  NarrationPlaybackControlRow.swift
//  newsly
//
//  Shared playback vocabulary: one filled play button, a single speed menu,
//  and a scrubber. The briefing player and the podcast detail row compose
//  these so audio looks the same everywhere it appears.
//

import Foundation
import SwiftUI

/// Plain values a playback surface renders from, resolved once from the
/// service for a specific target so views never reach into the service.
struct NarrationPlaybackSnapshot: Equatable {
    var isPlaying = false
    var isPreparing = false
    var canSeek = false
    var progress: Double = 0
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var playbackRate: Float = NarrationPlaybackService.defaultPlaybackRate

    @MainActor
    init(
        playbackService: NarrationPlaybackService,
        target: NarrationTarget?,
        isPreparing: Bool
    ) {
        let isCurrentTarget = target != nil && playbackService.speakingTarget == target
        let isWaiting = isPreparing
            || (isCurrentTarget && playbackService.isSpeaking && playbackService.isBuffering)
        let progressState = playbackService.progress
        self.isPreparing = isWaiting
        self.isPlaying = isCurrentTarget && playbackService.isSpeaking && !isWaiting
        self.canSeek = isCurrentTarget && !isWaiting && progressState.duration > 0
        self.currentTime = isCurrentTarget ? progressState.currentTime : 0
        self.duration = isCurrentTarget ? progressState.duration : 0
        self.progress = canSeek
            ? min(max(progressState.currentTime / progressState.duration, 0), 1)
            : 0
        self.playbackRate = playbackService.playbackRate
    }

    init(
        isPlaying: Bool = false,
        isPreparing: Bool = false,
        canSeek: Bool = false,
        currentTime: TimeInterval = 0,
        duration: TimeInterval = 0,
        playbackRate: Float = NarrationPlaybackService.defaultPlaybackRate
    ) {
        self.isPlaying = isPlaying && !isPreparing
        self.isPreparing = isPreparing
        self.canSeek = canSeek && !isPreparing
        self.currentTime = currentTime
        self.duration = duration
        self.progress = duration > 0 ? min(max(currentTime / duration, 0), 1) : 0
        self.playbackRate = playbackRate
    }

    var remainingTime: TimeInterval {
        canSeek ? max(duration - currentTime, 0) : 0
    }

    var currentTimeLabel: String { narrationTimeLabel(currentTime) }
    var durationLabel: String { narrationTimeLabel(duration) }

    /// Blank while loading until an actual audio duration is known.
    var loadingDurationLabel: String {
        duration > 0 ? durationLabel : ""
    }

    /// "−3:12" while a duration is known; the scrubber shows elapsed on the
    /// other side so both ends of the track are labelled.
    var remainingTimeLabel: String {
        guard canSeek else { return narrationTimeLabel(0) }
        return "−" + narrationTimeLabel(remainingTime)
    }
}

func narrationTimeLabel(_ time: TimeInterval) -> String {
    guard time.isFinite, time > 0 else { return "0:00" }
    let totalSeconds = max(Int(time), 0)
    let minutes = totalSeconds / 60
    let seconds = totalSeconds % 60
    return "\(minutes):\(String(format: "%02d", seconds))"
}

/// Unfilled hairline ring with a turning accent arc and muted pause glyph,
/// shared by the inline detail player and the closed Duo gutter while waiting.
struct NarrationLoadingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let diameter: CGFloat
    var iconSize: CGFloat? = nil

    @State private var isAnimating = false

    private var resolvedIconSize: CGFloat {
        iconSize ?? (diameter * 0.3)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.outlineVariant, lineWidth: 1)

            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(
                    Color.brandPrimary,
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                )
                .rotationEffect(.degrees(reduceMotion ? -90 : (isAnimating ? 270 : -90)))
                .opacity(reduceMotion ? (isAnimating ? 0.35 : 1) : 1)

            Image(systemName: "pause.fill")
                .font(.appSymbol(size: resolvedIconSize, weight: .bold))
                .foregroundStyle(Color.onSurfaceTertiary)
        }
        .frame(width: diameter, height: diameter)
        .onAppear {
            startAnimation()
        }
        .onChange(of: reduceMotion) { _, _ in
            isAnimating = false
            startAnimation()
        }
    }

    private func startAnimation() {
        if reduceMotion {
            withAnimation(AppMotion.chatStatusPulse) {
                isAnimating = true
            }
        } else {
            withAnimation(.linear(duration: 1.05).repeatForever(autoreverses: false)) {
                isAnimating = true
            }
        }
    }
}

/// Podcast playback in the detail header: play, scrubber, speed on one line,
/// framed by hairlines instead of a card.
struct NarrationPlaybackControlRow: View {
    private let playbackService: NarrationPlaybackService
    private let isPreparing: Bool
    private let showsTopHairline: Bool

    let target: NarrationTarget?
    let onTogglePlayback: () -> Void

    init(
        playbackService: NarrationPlaybackService,
        target: NarrationTarget?,
        isPreparing: Bool,
        showsTopHairline: Bool = true,
        onTogglePlayback: @escaping () -> Void
    ) {
        self.playbackService = playbackService
        self.isPreparing = isPreparing
        self.showsTopHairline = showsTopHairline
        self.target = target
        self.onTogglePlayback = onTogglePlayback
    }

    var body: some View {
        // Build the snapshot inside `body` so 1 Hz playback progress reads stay
        // scoped to this row instead of subscribing parent views during `init`.
        let snapshot = NarrationPlaybackSnapshot(
            playbackService: playbackService,
            target: target,
            isPreparing: isPreparing
        )
        VStack(spacing: 0) {
            if showsTopHairline {
                HairlineRule()
            }

            HStack(spacing: 12) {
                NarrationPlayButton(
                    snapshot: snapshot,
                    diameter: 40,
                    subject: "audio",
                    allowsCancelWhilePreparing: true,
                    action: onTogglePlayback
                )

                NarrationScrubber(
                    snapshot: snapshot,
                    onSeek: { nextProgress in
                        guard let target else { return }
                        playbackService.seek(to: nextProgress, for: target)
                    }
                )

                NarrationSpeedMenu(playbackRate: snapshot.playbackRate) { rate in
                    playbackService.setPlaybackRate(rate)
                }
            }
            .padding(.vertical, 10)

            HairlineRule()
        }
    }
}

/// Solid accent disc when playing/paused; unfilled hairline ring with a turning
/// accent arc while preparing/buffering.
struct NarrationPlayButton: View {
    let snapshot: NarrationPlaybackSnapshot
    var diameter: CGFloat = 44
    /// Noun for the accessibility label, e.g. "briefing audio".
    var subject = "audio"
    var allowsCancelWhilePreparing = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if snapshot.isPreparing {
                    NarrationLoadingRing(
                        diameter: diameter,
                        iconSize: diameter * 0.3
                    )
                } else {
                    Circle()
                        .fill(Color.brandPrimary)

                    Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.appSymbol(size: diameter * 0.38, weight: .bold))
                        .foregroundStyle(Color.surfacePrimary)
                        .offset(x: snapshot.isPlaying ? 0 : diameter * 0.04)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: diameter, height: diameter)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(snapshot.isPreparing && !allowsCancelWhilePreparing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }

    private var accessibilityLabel: String {
        if snapshot.isPreparing {
            return allowsCancelWhilePreparing ? "Cancel loading \(subject)" : "Loading \(subject)"
        }
        return snapshot.isPlaying ? "Pause \(subject)" : "Play \(subject)"
    }
}

/// One pill showing the current rate; the options live in a menu instead of
/// four side-by-side pills competing with the scrubber for width.
struct NarrationSpeedMenu: View {
    let playbackRate: Float
    let onSelect: (Float) -> Void

    var body: some View {
        Menu {
            ForEach(NarrationPlaybackSpeedOption.standardOptions) { option in
                Button {
                    onSelect(option.rate)
                } label: {
                    if isSelected(option) {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            Text(NarrationPlaybackSpeedOption.title(for: playbackRate))
                .font(.appCaption.weight(.bold).monospacedDigit())
                .foregroundStyle(Color.onSurface)
                .lineLimit(1)
                .frame(minWidth: 44, minHeight: 32)
                .padding(.horizontal, 4)
                .background(
                    Capsule().stroke(Color.outlineVariant.opacity(0.9), lineWidth: 1)
                )
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .accessibilityLabel("Playback speed")
        .accessibilityValue(NarrationPlaybackSpeedOption.title(for: playbackRate))
    }

    private func isSelected(_ option: NarrationPlaybackSpeedOption) -> Bool {
        abs(playbackRate - option.rate) < 0.001
    }
}

/// Draggable track with elapsed and remaining time at either end.
struct NarrationScrubber: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let snapshot: NarrationPlaybackSnapshot
    let onSeek: (Double) -> Void

    @GestureState private var dragProgress: Double?

    private var displayedProgress: Double {
        dragProgress ?? snapshot.progress
    }

    var body: some View {
        VStack(spacing: 4) {
            if snapshot.isPreparing {
                Capsule()
                    .fill(Color.outlineVariant.opacity(0.7))
                    .frame(height: 3)
                    .frame(height: 24)

                HStack {
                    Text("Loading audio…")
                        .font(.appFootnote)
                        .foregroundStyle(Color.onSurfaceSecondary)
                    Spacer(minLength: 6)
                    if !snapshot.loadingDurationLabel.isEmpty {
                        Text(snapshot.loadingDurationLabel)
                            .font(.appFootnote.monospacedDigit())
                            .foregroundStyle(Color.onSurfaceTertiary)
                    }
                }
            } else {
                GeometryReader { geometry in
                    let width = max(geometry.size.width, 1)
                    let thumbX = width * displayedProgress
                    let thumbDiameter: CGFloat = dragProgress == nil ? 12 : 16
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.outlineVariant.opacity(0.7))
                            .frame(height: 4)

                        Capsule()
                            .fill(Color.brandPrimary)
                            .frame(width: max(thumbX, 0), height: 4)

                        Circle()
                            .fill(snapshot.canSeek ? Color.brandPrimary : Color.onSurfaceTertiary)
                            .frame(width: thumbDiameter, height: thumbDiameter)
                            .offset(x: thumbX - thumbDiameter / 2)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($dragProgress) { value, state, _ in
                                guard snapshot.canSeek else {
                                    state = nil
                                    return
                                }
                                state = min(max(value.location.x / width, 0), 1)
                            }
                            .onChanged { value in
                                guard snapshot.canSeek else { return }
                                let nextProgress = min(max(value.location.x / width, 0), 1)
                                onSeek(nextProgress)
                            }
                    )
                }
                .frame(height: 24)
                .excludesDetailSwipeBack()
                .animation(
                    AppMotion.respectingReduceMotion(reduceMotion, .easeOut(duration: 0.12)),
                    value: dragProgress == nil
                )

                HStack {
                    Text(snapshot.currentTimeLabel)
                    Spacer(minLength: 6)
                    Text(snapshot.remainingTimeLabel)
                }
                .font(.appCaption2.weight(.medium).monospacedDigit())
                .foregroundStyle(Color.onSurfaceTertiary)
            }
        }
        .opacity(snapshot.isPreparing || snapshot.canSeek ? 1 : 0.6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback progress")
        .accessibilityValue(
            snapshot.isPreparing
                ? "Loading audio"
                : "\(snapshot.currentTimeLabel) of \(snapshot.durationLabel)"
        )
        .accessibilityAdjustableAction { direction in
            guard snapshot.canSeek, snapshot.duration > 0 else { return }
            let step = 15 / snapshot.duration
            switch direction {
            case .increment: onSeek(min(snapshot.progress + step, 1))
            case .decrement: onSeek(max(snapshot.progress - step, 0))
            @unknown default: break
            }
        }
    }
}
