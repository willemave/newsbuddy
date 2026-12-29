//
//  OnboardingSharedComponents.swift
//  newsly
//

import SwiftUI

struct OnboardingSuggestionSection: View {
    let title: String?
    let items: [OnboardingSuggestion]
    let isSelected: (OnboardingSuggestion) -> Bool
    let onToggle: (OnboardingSuggestion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title, !title.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.appFootnote.weight(.semibold))
                        .foregroundStyle(Color.onSurfaceTertiary)

                    Spacer()

                    Text("\(items.count)")
                        .font(.appCaption)
                        .foregroundStyle(Color.onSurfaceTertiary)
                }
                .padding(.top, 12)
                .padding(.bottom, 2)
            }

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.stableKey) { index, suggestion in
                    if index > 0 {
                        HairlineRule(leadingInset: 46)
                    }

                    OnboardingSuggestionCard(
                        suggestion: suggestion,
                        isSelected: isSelected(suggestion),
                        onToggle: { onToggle(suggestion) }
                    )
                }
            }
        }
    }
}

func onboardingHeaderBlock(
    title: String,
    subtitle: String? = nil,
    isLeading: Bool = true,
    subtitleLineLimit: Int? = nil,
    titleAccessibilityIdentifier: String? = nil
) -> some View {
    let horizontalAlignment: HorizontalAlignment = isLeading ? .leading : .center
    let textAlignment: TextAlignment = isLeading ? .leading : .center
    let frameAlignment: Alignment = isLeading ? .leading : .center

    return VStack(alignment: horizontalAlignment, spacing: 8) {
        Text(title)
            .accessibilityIdentifier(ifPresent: titleAccessibilityIdentifier)
            .font(.appTitle)
            .foregroundStyle(Color.onSurface)
            .multilineTextAlignment(textAlignment)

        if let subtitle, !subtitle.isEmpty {
            Text(subtitle)
                .font(.appBody)
                .foregroundStyle(Color.onSurfaceSecondary)
                .multilineTextAlignment(textAlignment)
                .lineSpacing(3)
                .lineLimit(subtitleLineLimit)
                .truncationMode(.tail)
        }
    }
    .frame(maxWidth: .infinity, alignment: frameAlignment)
}

func onboardingErrorLine(
    _ message: String,
    accessibilityIdentifier: String? = nil
) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: "exclamationmark.circle")
            .font(.appSymbol(size: 14, weight: .medium))
            .foregroundStyle(Color.statusDestructive)
            .accessibilityHidden(true)

        Text(message)
            .font(.appSubheadline)
            .foregroundStyle(Color.statusDestructive)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityIdentifier(ifPresent: accessibilityIdentifier)
}

var onboardingFooterBackground: some View {
    ZStack(alignment: .top) {
        Rectangle().fill(Color.surfacePrimary)
        HairlineRule()
    }
    .ignoresSafeArea(edges: .bottom)
}

struct OnboardingTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .animation(AppMotion.press, value: configuration.isPressed)
    }
}

struct OnboardingSelectionDot: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    isSelected
                        ? Color.onboardingSelectionAccent
                        : Color.clear
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isSelected
                                ? Color.clear
                                : Color.onboardingText.opacity(0.25),
                            lineWidth: 1.2
                        )
                )
                .frame(width: 24, height: 24)

            if isSelected {
                Image(systemName: "checkmark")
                    .font(.appSymbol(size: 11, weight: .bold))
                    .foregroundStyle(Color.surfacePrimary)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .animation(AppMotion.press, value: isSelected)
    }
}
