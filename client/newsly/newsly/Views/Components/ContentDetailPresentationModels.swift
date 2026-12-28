//
//  ContentDetailPresentationModels.swift
//  newsly
//

import SwiftUI

enum DetailSheetDestination: String, Identifiable {
    case share
    case download
    case tweet
    case learningDeckCreate

    var id: String { rawValue }
}

struct BrowserDestination: Identifiable {
    let url: URL

    var id: String { url.absoluteString }
}

struct ViewAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

enum ContentDetailAlert: Identifiable {
    case notice(title: String, message: String)
    case retryAudio(ContentDetail)
    case retryDeckLookup(ContentDetail)

    var id: String {
        switch self {
        case .notice(let title, let message):
            "notice:\(title):\(message)"
        case .retryAudio(let content):
            "retryAudio:\(content.id)"
        case .retryDeckLookup(let content):
            "retryDeckLookup:\(content.id)"
        }
    }

    var title: String {
        switch self {
        case .notice(let title, _):
            title
        case .retryAudio:
            "Couldn’t load audio"
        case .retryDeckLookup:
            "Couldn’t open deck"
        }
    }

    var message: String {
        switch self {
        case .notice(_, let message):
            message
        case .retryAudio, .retryDeckLookup:
            "Check your connection and try again."
        }
    }
}

enum DetailDesign {
    static let horizontalPadding: CGFloat = Spacing.appHorizontalMargin
    static let sectionSpacing: CGFloat = 20
    static let floatingBackButtonSize: CGFloat = 44
    static let textOnlyBackButtonTopPadding: CGFloat = 8
    static let edgeNavigationSwipeWidth: CGFloat = 32
}
