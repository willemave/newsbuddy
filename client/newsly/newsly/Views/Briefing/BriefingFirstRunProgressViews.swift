//
//  BriefingFirstRunProgressViews.swift
//  newsly
//

import SwiftUI

enum BriefingFirstRunCopy {
    static func unitSingular(for tier: String) -> String {
        tier == "audio" ? "show" : "source"
    }

    static func unitPlural(for tier: String) -> String {
        tier == "audio" ? "shows" : "sources"
    }

    static func unit(_ count: Int, for tier: String) -> String {
        count == 1 ? unitSingular(for: tier) : unitPlural(for: tier)
    }

    static func itemSingular(for tier: String) -> String {
        tier == "audio" ? "episode" : "article"
    }

    static func itemPlural(for tier: String) -> String {
        tier == "audio" ? "episodes" : "articles"
    }

    static func item(_ count: Int, for tier: String) -> String {
        count == 1 ? itemSingular(for: tier) : itemPlural(for: tier)
    }

    static func checkedTitle(for progress: APIBriefingFirstRunTierProgress) -> String {
        let checked = max(0, progress.sourceCount - progress.pendingSources)
        let noun = unit(progress.sourceCount, for: progress.tier)
        return "\(checked) of \(progress.sourceCount) \(noun) checked"
    }

    static func workingSubtitle(for progress: APIBriefingFirstRunTierProgress) -> String {
        var parts: [String] = []
        if progress.processing > 0 {
            if progress.ready > 0 {
                parts.append("Preparing \(progress.processing) more")
            } else {
                let noun = item(progress.processing, for: progress.tier)
                parts.append("Preparing \(progress.processing) \(noun)")
            }
        }
        if progress.failed > 0 {
            parts.append("\(progress.failed) couldn’t be prepared")
        }
        if parts.isEmpty {
            return "Checking for new \(itemPlural(for: progress.tier))…"
        }
        return parts.joined(separator: " · ")
    }
}

/// Rotating `EnsoRing` around a still, upright `BuddyMark`.
/// Stops turning when `isSpinning` is false or Reduce Motion is enabled.
struct BriefingSpinningLogoView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let size: CGFloat
    let isSpinning: Bool

    private var shouldAnimate: Bool {
        isSpinning && !reduceMotion
    }

    var body: some View {
        TimelineView(.animation(paused: !shouldAnimate)) { timeline in
            let angle = shouldAnimate
                ? (timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4) * 360
                : 0
            ZStack {
                Image("EnsoRing")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .rotationEffect(.degrees(angle))

                Image("BuddyMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.5, height: size * 0.5)
                    .offset(y: size * 0.05)
            }
            .frame(width: size, height: size)
        }
        .accessibilityHidden(true)
    }
}

struct BriefingFirstRunTopRow: View {
    let title: String
    let subtitle: String?
    let isSpinning: Bool
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: compact ? 10 : 14) {
                BriefingSpinningLogoView(
                    size: compact ? 28 : 44,
                    isSpinning: isSpinning
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(compact ? .appBodyCompact : .appHeadline)
                        .foregroundStyle(compact ? Color.onSurfaceSecondary : Color.onSurface)
                        .fixedSize(horizontal: false, vertical: true)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.appBodyCompact)
                            .foregroundStyle(Color.onSurfaceSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.appHorizontalMargin)
            .padding(.top, compact ? 10 : 18)
            .padding(.bottom, compact ? 10 : 16)

            HairlineRule()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("briefing.first_run.inline_status")
    }
}

struct BriefingFirstRunNewsStatusRow: View {
    var body: some View {
        BriefingFirstRunTopRow(
            title: "Sorting stories into topics…",
            subtitle: nil,
            isSpinning: true,
            compact: true
        )
    }
}

struct BriefingFirstRunTierStatusRow: View {
    let progress: APIBriefingFirstRunTierProgress

    var body: some View {
        BriefingFirstRunTopRow(
            title: BriefingFirstRunCopy.checkedTitle(for: progress),
            subtitle: BriefingFirstRunCopy.workingSubtitle(for: progress),
            isSpinning: true
        )
    }
}

struct BriefingFirstRunNewsWaitingView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BriefingFirstRunTopRow(
                title: "Getting your news ready",
                subtitle: "Checking sources…",
                isSpinning: true
            )
            BriefingFirstRunGridPlaceholders(presentsCardsAsRows: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("briefing.tier_progress.news")
    }
}

struct BriefingTierProgressView: View {
    private static let maxVisibleSourceNames = 5

    let progress: APIBriefingFirstRunTierProgress
    var presentsCardsAsRows: Bool = false
    var onOpenSettings: (() -> Void)? = nil

    private var tier: String { progress.tier }
    private var lowerTitle: String { tier == "audio" ? "podcasts" : "articles" }

    private var isWorking: Bool {
        progress.sourceCount > 0 && (progress.processing > 0 || progress.pendingSources > 0)
    }

    private var isAllFailed: Bool {
        progress.sourceCount > 0
            && !isWorking
            && progress.ready == 0
            && (progress.failed > 0 || progress.unavailableSources > 0)
    }

    private var rowTitle: String {
        if progress.sourceCount == 0 {
            return "No \(lowerTitle) yet"
        }
        if isWorking {
            return BriefingFirstRunCopy.checkedTitle(for: progress)
        }
        if isAllFailed {
            return "Couldn’t prepare your \(lowerTitle)"
        }
        return "No new \(lowerTitle) yet"
    }

    private var rowSubtitle: String {
        if progress.sourceCount == 0 {
            return tier == "audio"
                ? "Add a show and I’ll bring its episodes here."
                : "Add a source and I’ll bring its articles here."
        }
        if isWorking {
            return BriefingFirstRunCopy.workingSubtitle(for: progress)
        }
        if isAllFailed {
            return "Pull down to try again."
        }
        let itemPlural = BriefingFirstRunCopy.itemPlural(for: tier)
        return "New \(itemPlural) appear here when they’re published."
    }

    private var addActionTitle: String {
        tier == "audio" ? "Add a podcast" : "Add a source"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BriefingFirstRunTopRow(
                title: rowTitle,
                subtitle: rowSubtitle,
                isSpinning: isWorking
            )

            if isWorking {
                BriefingFirstRunGridPlaceholders(presentsCardsAsRows: presentsCardsAsRows)
            } else if progress.sourceCount == 0 {
                EditorialSheetPrimaryButton(
                    title: addActionTitle,
                    accessibilityIdentifier: "briefing.tier_progress.add_source"
                ) {
                    onOpenSettings?()
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.top, 18)
            } else if !progress.sourceNames.isEmpty {
                sourceList
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("briefing.tier_progress.\(progress.tier)")
    }

    private var sourceList: some View {
        let visibleSourceNames = Array(progress.sourceNames.prefix(Self.maxVisibleSourceNames))
        let overflowCount = progress.sourceNames.count - visibleSourceNames.count

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(visibleSourceNames.enumerated()), id: \.offset) { index, name in
                if index > 0 {
                    HairlineRule()
                }
                Text(name)
                    .font(.appBody)
                    .foregroundStyle(Color.onSurface)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 13)
            }

            if overflowCount > 0 {
                HairlineRule()
                Text("and \(overflowCount) more")
                    .font(.appBody)
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 13)
            }
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.top, 4)
    }
}

/// Editorial grid held places (Option C): two side-by-side card shapes above
/// one wide row shape, or stacked row shapes in narrow row-only sidebars.
struct BriefingFirstRunGridPlaceholders: View {
    var presentsCardsAsRows: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if presentsCardsAsRows {
                VStack(alignment: .leading, spacing: 22) {
                    wideRowPlaceholder
                    wideRowPlaceholder
                    wideRowPlaceholder
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    tilePlaceholder
                    tilePlaceholder
                }

                wideRowPlaceholder
                    .padding(.top, 26)
            }
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.top, 24)
        .accessibilityHidden(true)
    }

    private var tilePlaceholder: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                .fill(Color.surfaceSecondary)
                .frame(height: 124)

            placeholderLine(fraction: 1.0)
                .padding(.top, 10)

            placeholderLine(fraction: 0.55)
                .padding(.top, 7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var wideRowPlaceholder: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                placeholderLine(fraction: 1.0)
                placeholderLine(fraction: 0.55)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            RoundedRectangle(cornerRadius: CornerRadius.nestedControl, style: .continuous)
                .fill(Color.surfaceSecondary)
                .frame(width: 72, height: 72)
        }
    }

    private func placeholderLine(fraction: CGFloat) -> some View {
        GeometryReader { proxy in
            RoundedRectangle(cornerRadius: CornerRadius.badge, style: .continuous)
                .fill(Color.surfaceSecondary)
                .frame(width: proxy.size.width * fraction, height: 11)
        }
        .frame(height: 11)
    }
}
