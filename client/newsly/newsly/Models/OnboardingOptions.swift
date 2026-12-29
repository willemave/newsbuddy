//
//  OnboardingOptions.swift
//  newsly
//

import Foundation

enum OnboardingStepDirection: Equatable {
    case forward
    case backward
}

enum OnboardingStep: Int, Codable {
    case intro = 0
    case audio = 2
    case loading = 3
    case suggestions = 4
    case aggregators = 6
    case reddit = 7
    case newsFilter = 8

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(Int.self)
        if rawValue == 1 {
            self = .intro
        } else if rawValue == 5 {
            self = .aggregators
        } else if let step = Self(rawValue: rawValue) {
            self = step
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown onboarding step \(rawValue)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct OnboardingTopicOption: Hashable, Identifiable {
    /// Wire value sent to the server in `topics`.
    let value: String
    let label: String

    var id: String { value }
}

struct OnboardingAggregatorOption: Hashable, Identifiable {
    let key: String
    let title: String
    let subtitle: String
    let icon: String
    /// Per-user topic filters the aggregator supports; empty when it has none.
    var topics: [OnboardingTopicOption] = []

    var id: String { key }
}

let onboardingAggregatorOptions: [OnboardingAggregatorOption] = [
    OnboardingAggregatorOption(
        key: "hackernews",
        title: "Hacker News",
        subtitle: "Tech, startups, engineering discussion",
        icon: "terminal"
    ),
    OnboardingAggregatorOption(
        key: "techmeme",
        title: "Techmeme",
        subtitle: "Top tech industry headlines, clustered",
        icon: "newspaper"
    ),
    OnboardingAggregatorOption(
        key: "mediagazer",
        title: "Mediagazer",
        subtitle: "Media industry news and coverage",
        icon: "tv"
    ),
    OnboardingAggregatorOption(
        key: "memeorandum",
        title: "Memeorandum",
        subtitle: "US politics, policy, punditry",
        icon: "building.columns"
    ),
    OnboardingAggregatorOption(
        key: "sciurls",
        title: "SciURLs",
        subtitle: "Science news across disciplines",
        icon: "atom"
    ),
    OnboardingAggregatorOption(
        key: "finurls",
        title: "FinURLs",
        subtitle: "Finance, markets, and economics",
        icon: "chart.line.uptrend.xyaxis"
    ),
    OnboardingAggregatorOption(
        key: "brutalist",
        title: "Brutalist Report",
        subtitle: "Headlines by topic — pick your beats",
        icon: "rectangle.grid.2x2",
        topics: [
            OnboardingTopicOption(value: "science", label: "Science"),
            OnboardingTopicOption(value: "business", label: "Business"),
            OnboardingTopicOption(value: "politics", label: "Politics"),
            OnboardingTopicOption(value: "sports", label: "Sports"),
        ]
    ),
    OnboardingAggregatorOption(
        key: "arxiv",
        title: "arXiv",
        subtitle: "New AI & ML research, by category",
        icon: "doc.text.magnifyingglass",
        topics: [
            OnboardingTopicOption(value: "cs.AI", label: "AI"),
            OnboardingTopicOption(value: "cs.LG", label: "Machine learning"),
            OnboardingTopicOption(value: "cs.CL", label: "Language"),
            OnboardingTopicOption(value: "cs.CV", label: "Vision"),
            OnboardingTopicOption(value: "stat.ML", label: "Statistical ML"),
        ]
    ),
    OnboardingAggregatorOption(
        key: "hfpapers",
        title: "Hugging Face Papers",
        subtitle: "Trending AI papers, community-upvoted",
        icon: "flame"
    ),
]

/// Default topic selection: every topic of every aggregator that has topics.
let onboardingDefaultAggregatorTopics: [String: Set<String>] = Dictionary(
    uniqueKeysWithValues: onboardingAggregatorOptions
        .filter { !$0.topics.isEmpty }
        .map { ($0.key, Set($0.topics.map(\.value))) }
)

enum OnboardingAudioState: Equatable {
    case idle
    case starting
    case recording
    case transcribing
    case failed

    var accessibilityIdentifier: String {
        switch self {
        case .idle: "idle"
        case .starting: "starting"
        case .recording: "recording"
        case .transcribing: "transcribing"
        case .failed: "failed"
        }
    }
}
