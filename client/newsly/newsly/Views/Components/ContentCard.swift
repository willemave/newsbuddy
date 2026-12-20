//
//  ContentCard.swift
//  newsly
//
//  Created by Assistant on 7/8/25.
//

import SwiftUI

struct ContentCard: View {
    let content: ContentSummary
    let dimReadState: Bool
    let reservesThumbnailSpace: Bool

    init(
        content: ContentSummary,
        dimReadState: Bool = true,
        reservesThumbnailSpace: Bool = false
    ) {
        self.content = content
        self.dimReadState = dimReadState
        self.reservesThumbnailSpace = reservesThumbnailSpace
    }

    private let thumbnailSize: CGFloat = RowMetrics.thumbnailSize

    private var hasImage: Bool {
        let displayUrl = content.thumbnailUrl ?? content.imageUrl
        guard let urlString = displayUrl,
              urlString.count > 1
        else { return false }
        return ServerImageURL.resolve(urlString) != nil
    }

    private var titleWeight: Font.Weight {
        dimReadState && content.isRead ? .regular : .semibold
    }

    private var titleColor: Color {
        dimReadState && content.isRead ? .onSurfaceSecondary : .onSurface
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if hasImage || reservesThumbnailSpace {
                thumbnailView
            }

            // Main content
            VStack(alignment: .leading, spacing: 6) {
                // Title
                Text(content.displayTitle)
                    .font(.appBody)
                    .fontWeight(titleWeight)
                    .foregroundColor(titleColor)
                    .lineLimit(3)
                    .truncationMode(.tail)

                // Platform icon + Source + Date
                HStack(spacing: 6) {
                    PlatformIcon(platform: content.platform)
                        .opacity(content.platform == nil ? 0 : 1)
                    if let source = content.source {
                        Text(source)
                            .font(.appFootnote)
                            .foregroundColor(Color.onSurfaceSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    if let processedDate = content.processedDateDisplay {
                        Text(processedDate)
                            .font(.appFootnote)
                            .foregroundColor(Color.onSurfaceSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .appRow(.regular)
    }

    @ViewBuilder
    private var thumbnailView: some View {
        // Prefer thumbnail URL for faster loading, fall back to full image
        let displayUrl = content.thumbnailUrl ?? content.imageUrl
        if let imageUrlString = displayUrl,
           let imageUrl = ServerImageURL.resolve(imageUrlString) {
            CachedAsyncImage(
                url: imageUrl,
                targetSize: CGSize(width: thumbnailSize, height: thumbnailSize)
            ) { image in
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: thumbnailSize, height: thumbnailSize)
                    .clipShape(RoundedRectangle(cornerRadius: CornerRadius.nestedControl))
            } placeholder: {
                ProgressView()
                    .frame(width: thumbnailSize, height: thumbnailSize)
            }
        } else {
            thumbnailPlaceholder
        }
    }

    private var thumbnailPlaceholder: some View {
        RoundedRectangle(cornerRadius: CornerRadius.nestedControl)
            .fill(Color.outlineVariant.opacity(0.15))
            .frame(width: thumbnailSize, height: thumbnailSize)
            .overlay(
                Image(systemName: contentTypeIcon)
                    .font(.appSymbol(size: 20))
                    .foregroundColor(Color.onSurfaceTertiary)
            )
    }

    private var contentTypeIcon: String {
        switch content.contentType {
        case .article:
            return "doc.text"
        case .podcast:
            return "headphones"
        case .news:
            return "newspaper"
        default:
            return "doc"
        }
    }

}
