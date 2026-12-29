//
//  OnboardingProgressHeader.swift
//  newsly
//

import SwiftUI

struct OnboardingProgressHeader: View {
    let step: OnboardingStep
    let isPersonalized: Bool
    let hasSubreddits: Bool
    let reduceMotion: Bool

    var body: some View {
        // Hairline rules rather than fat capsules — the same 1px vocabulary the reader
        // uses for its section rules and timeline separators.
        HStack(spacing: 6) {
            ForEach(0..<progressStepTotal, id: \.self) { index in
                Rectangle()
                    .fill(index < currentStepInfo.number ? Color.brandPrimary : Color.outlineVariant)
                    .frame(height: index < currentStepInfo.number ? 2 : 1)
            }
        }
        .frame(height: 2)
        .animation(
            AppMotion.respectingReduceMotion(reduceMotion, AppMotion.emphasized),
            value: currentStepInfo.number
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Step \(currentStepInfo.number) of \(progressStepTotal), \(currentStepInfo.label)"
        )
    }

    private var progressStepTotal: Int {
        guard isPersonalized else { return 1 }
        return hasSubreddits ? 5 : 4
    }

    private var currentStepInfo: (number: Int, label: String) {
        if !isPersonalized {
            return (1, "Headline feeds")
        }
        switch step {
        case .intro, .audio:
            return (1, "Your interests")
        case .loading:
            return (1, "Finding feeds")
        case .suggestions:
            return (2, "Your picks")
        case .aggregators:
            return (3, "Headline feeds")
        case .reddit:
            return (4, "Communities")
        case .newsFilter:
            return (hasSubreddits ? 5 : 4, "Filter News")
        }
    }
}
