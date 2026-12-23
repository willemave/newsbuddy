//
//  ContentDetailPresentationModels.swift
//  newsly
//

import SwiftUI

enum DetailSheetDestination: String, Identifiable {
    case share
    case download
    case tweet
    case knowledgeActions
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

enum DetailDesign {
    static let horizontalPadding: CGFloat = Spacing.appHorizontalMargin
    static let sectionSpacing: CGFloat = 20
    static let floatingBackButtonSize: CGFloat = 44
    static let textOnlyBackButtonTopPadding: CGFloat = 8
    static let edgeNavigationSwipeWidth: CGFloat = 44
    static let edgeNavigationTopExclusionHeight: CGFloat = 120
}
