import SwiftUI

struct DetailHeroHeader<ActionBar: View, PodcastControls: View>: View {
    let content: ContentDetail
    let showsPodcastPlaybackControls: Bool
    let trailingInset: CGFloat
    let topPadding: CGFloat
    @ViewBuilder let actionBar: () -> ActionBar
    @ViewBuilder let podcastPlaybackControls: () -> PodcastControls

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedImageAsset: DetailHeroImageAsset?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if content.contentType != .news, let url = ServerImageURL.resolve(content.imageUrl) {
                imageHero(
                    original: url,
                    medium: ServerImageURL.resolve(content.mediumImageUrl),
                    thumbnail: ServerImageURL.resolve(content.thumbnailUrl)
                )
            }

            Text(content.displayTitle)
                .font(.appTitle2)
                .foregroundStyle(Color.onSurface)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("content.detail.title.\(content.id)")

            metadata
            if trailingInset == 0 {
                VStack(spacing: 0) {
                    HairlineRule()
                    actionBar()
                    HairlineRule()
                }
            }
            if showsPodcastPlaybackControls {
                podcastPlaybackControls()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .readingWidth()
        .padding(.trailing, trailingInset)
        .padding(.top, topPadding)
        .background(Color.surfacePrimary)
        .fullScreenCover(item: $selectedImageAsset) { asset in
            FullImageView(imageURL: asset.imageURL, thumbnailURL: asset.previewURL)
        }
    }

    private func imageHero(original: URL, medium: URL?, thumbnail: URL?) -> some View {
        Button {
            selectedImageAsset = DetailHeroImageAsset(imageURL: original, previewURL: medium ?? thumbnail)
        } label: {
            Color.surfaceTertiary
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    GeometryReader { proxy in
                        CachedAsyncImage(
                            url: medium ?? original,
                            thumbnailUrl: thumbnail,
                            targetSize: proxy.size
                        ) { image in
                            image.resizable().scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height)
                                .overlay(Color.black.opacity(colorScheme == .dark ? 0.14 : 0))
                        } placeholder: {
                            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("View full image")
    }

    @ViewBuilder
    private var metadata: some View {
        let parts = Self.metadataParts(for: content)
        let accessibilityParts = Self.accessibilityMetadataParts(for: content)
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(.appFootnote)
                .foregroundStyle(Color.onSurfaceSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(([content.detailTypeLabel] + accessibilityParts).joined(separator: ", "))
                .accessibilityIdentifier("content.detail.screen")
        } else {
            Color.clear
                .frame(height: 0)
                .accessibilityElement()
                .accessibilityLabel(content.detailTypeLabel)
                .accessibilityIdentifier("content.detail.screen")
        }
    }

    static func metadataParts(
        for content: ContentDetail,
        now: Date = AppClock.now,
        calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> [String] {
        let source = content.source
            .map(BriefingStoryRowModel.displayPublisher)
            .flatMap { $0.isEmpty ? nil : $0 }
        let publishedDate = content.resolvedPublishedDate(now: now).flatMap {
            ContentTimestampFormatter.publishedDateLabel(
                from: $0,
                now: now,
                calendar: calendar,
                locale: locale
            )
        }
        return [source, publishedDate].compactMap { $0 }.filter { !$0.isEmpty }
    }

    static func accessibilityMetadataParts(
        for content: ContentDetail,
        now: Date = AppClock.now,
        calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> [String] {
        let source = content.source
            .map(BriefingStoryRowModel.displayPublisher)
            .flatMap { $0.isEmpty ? nil : $0 }
        let publishedDate = content.resolvedPublishedDate(now: now).flatMap {
            ContentTimestampFormatter.publishedDateAccessibilityLabel(
                from: $0,
                now: now,
                calendar: calendar,
                locale: locale
            )
        }
        return [source, publishedDate].compactMap { $0 }.filter { !$0.isEmpty }
    }
}

private struct DetailHeroImageAsset: Identifiable {
    let imageURL: URL
    let previewURL: URL?

    var id: String { imageURL.absoluteString }
}
