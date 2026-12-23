//
//  LayoutTokens.swift
//  newsly
//
//  Shared reading-column width, list-row density metrics, and read-state styling.
//

import SwiftUI

// MARK: - Reading Column

enum LayoutMetrics {
    /// Single maximum width (including horizontal margins) for all reading
    /// columns, story lists, cards, chat timelines, and settings stacks.
    static let readingWidth: CGFloat = 640
    /// Shared leading column for compact ages, durations, and key-point indices.
    static let timeColumnWidth: CGFloat = 38
    /// Gutter between the leading time/index column and body content.
    static let timeColumnGap: CGFloat = 12
}

extension View {
    /// Constrains content to the canonical 640 pt reading column and centers it
    /// inside wider viewports (landscape phones and wide open-display panes).
    /// Passing `nil` lets the content fill its parent (e.g. a 300 pt sidebar).
    func readingWidth(
        _ maxWidth: CGFloat? = LayoutMetrics.readingWidth,
        alignment: Alignment = .leading
    ) -> some View {
        frame(maxWidth: maxWidth ?? .infinity, alignment: alignment)
            .frame(maxWidth: .infinity, alignment: .center)
    }
}

// MARK: - List Row Density

enum ListRowDensity: Equatable, Sendable {
    case regular
    case compact
}

struct ListRowMetrics: Equatable, Sendable {
    let rowSpacing: CGFloat
    let verticalPadding: CGFloat
    let selectionHorizontalOutset: CGFloat
    let eyebrowSpacing: CGFloat
    let usesCompactEyebrow: Bool
    let usesCompactSourceMark: Bool
    let leadSpacing: CGFloat
    let titleFontSize: CGFloat
    let titleLineSpacing: CGFloat
    let summaryFontSize: CGFloat
    let summaryLineSpacing: CGFloat
    let relatedRowSpacing: CGFloat
    let relatedTitleFontSize: CGFloat
    let relatedPublisherFontSize: CGFloat

    static let regular = ListRowMetrics(
        rowSpacing: 7,
        verticalPadding: 14,
        selectionHorizontalOutset: 10,
        eyebrowSpacing: 6,
        usesCompactEyebrow: false,
        usesCompactSourceMark: false,
        leadSpacing: 6,
        titleFontSize: 16.5,
        titleLineSpacing: 1.5,
        summaryFontSize: 16,
        summaryLineSpacing: 3,
        relatedRowSpacing: 6,
        relatedTitleFontSize: 13.5,
        relatedPublisherFontSize: 13
    )

    static let compact = ListRowMetrics(
        rowSpacing: 5,
        verticalPadding: 10,
        selectionHorizontalOutset: Spacing.appHorizontalMargin - 6,
        eyebrowSpacing: 5,
        usesCompactEyebrow: true,
        usesCompactSourceMark: true,
        leadSpacing: 4,
        titleFontSize: 15,
        titleLineSpacing: 1.2,
        summaryFontSize: 13.5,
        summaryLineSpacing: 2,
        relatedRowSpacing: 5,
        relatedTitleFontSize: 12.5,
        relatedPublisherFontSize: 12
    )

    static func forDensity(_ density: ListRowDensity) -> ListRowMetrics {
        switch density {
        case .regular: return .regular
        case .compact: return .compact
        }
    }

    var titleFont: Font {
        .appSans(size: titleFontSize, relativeTo: .headline, weight: .semibold)
    }

    var summaryFont: Font {
        .appSerif(
            size: summaryFontSize,
            relativeTo: usesCompactEyebrow ? .subheadline : .callout,
            weight: .regular
        )
    }

    var relatedTitleFont: Font {
        .appSans(
            size: relatedTitleFontSize,
            relativeTo: usesCompactEyebrow ? .caption : .footnote,
            weight: .regular
        )
    }

    var relatedPublisherFont: Font {
        .appSerifItalic(
            size: relatedPublisherFontSize,
            relativeTo: usesCompactEyebrow ? .caption : .footnote,
            weight: .regular
        )
    }

    var eyebrowColor: Color {
        usesCompactEyebrow ? .onSurfaceTertiary : .onSurfaceSecondary
    }
}

private struct ListRowDensityKey: EnvironmentKey {
    static let defaultValue: ListRowDensity = .regular
}

extension EnvironmentValues {
    /// Controls row typography and spacing for list rows (`regular` on phones
    /// and centered reading columns; `compact` inside the 300 pt open-display sidebar).
    var listRowDensity: ListRowDensity {
        get { self[ListRowDensityKey.self] }
        set { self[ListRowDensityKey.self] = newValue }
    }
}

// MARK: - Read State Styling

enum ReadStateStyle {
    /// Shared opacity for read rows, passages, and card bodies.
    static let dimOpacity: Double = 0.58
    /// Artwork desaturation for read cards and thumbnails (distinct from opacity).
    static let thumbnailSaturation: Double = 0.2
}
