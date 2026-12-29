//
//  OnboardingSuggestionCard.swift
//  newsly
//
//  Shared onboarding source-suggestion card.
//

import SwiftUI

struct OnboardingSuggestionCard: View {
    let suggestion: OnboardingSuggestion
    let isSelected: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(alignment: .center, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    monogramTile

                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.displayTitle)
                            .font(.appSubheadline.weight(.semibold))
                            .foregroundStyle(Color.onSurface)
                            .lineLimit(1)

                        if let detail = secondaryDetail {
                            Text(detail)
                                .font(.appCaption)
                                .foregroundStyle(Color.onSurfaceSecondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Spacer(minLength: 0)

                OnboardingSelectionDot(isSelected: isSelected)
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(EditorialCardButtonStyle())
        .animation(AppMotion.press, value: isSelected)
        .accessibilityIdentifier("onboarding.suggestion.\(suggestion.stableKey)")
    }

    private var monogramTile: some View {
        RoundedRectangle(cornerRadius: CornerRadius.nestedControl, style: .continuous)
            .fill(Color.surfaceSecondary)
            .frame(width: 34, height: 34)
            .overlay(
                Text(monogram)
                    .font(.appSubheadline.weight(.bold))
                    .foregroundStyle(Color.onSurface)
            )
    }

    private var monogram: String {
        var title = suggestion.displayTitle
        if title.lowercased().hasPrefix("r/") {
            title = String(title.dropFirst(2))
        }
        guard let letter = title.first(where: { $0.isLetter || $0.isNumber }) else {
            return "·"
        }
        return String(letter).uppercased()
    }

    /// Why this source was picked, which is what the review step is for; the host is only a
    /// fallback, since podcast feeds share a handful of hosting domains.
    private var secondaryDetail: String? {
        if let rationale = suggestion.rationale, !rationale.isEmpty {
            return rationale
        }
        if let host = sourceDetail, !host.isEmpty {
            return host
        }
        return nil
    }

    private var sourceDetail: String? {
        if suggestion.suggestionType == "reddit" {
            return nil
        }

        if let siteURL = suggestion.siteURL,
           let host = formattedHost(siteURL)
        {
            return host
        }

        if let feedURL = suggestion.feedURL,
           let host = formattedHost(feedURL)
        {
            return host
        }

        return nil
    }

    private func formattedHost(_ urlString: String) -> String? {
        guard let url = URL(string: urlString), let host = url.host else {
            return nil
        }
        return host.replacingOccurrences(of: "www.", with: "")
    }
}
