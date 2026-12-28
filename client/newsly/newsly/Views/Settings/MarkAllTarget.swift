//
//  MarkAllTarget.swift
//  newsly
//

enum MarkAllTarget: String, CaseIterable, Identifiable {
    case article
    case podcast
    case news

    var id: String { rawValue }

    var choiceTitle: String {
        switch self {
        case .article: return "Articles"
        case .podcast: return "Podcasts"
        case .news: return "News"
        }
    }
}
