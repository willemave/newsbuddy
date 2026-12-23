import SwiftUI

struct DetailHeroHeader<ActionBar: View, PodcastControls: View>: View {
    let content: ContentDetail
    let showsPodcastPlaybackControls: Bool
    let trailingInset: CGFloat
    let reservesBackButton: Bool
    @ViewBuilder let actionBar: () -> ActionBar
    @ViewBuilder let podcastPlaybackControls: () -> PodcastControls

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedImageAsset: DetailHeroImageAsset?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if content.contentType != .news, let url = ServerImageURL.resolve(content.imageUrl) {
                imageHero(url, thumbnail: ServerImageURL.resolve(content.thumbnailUrl))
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
        .padding(.top, reservesBackButton ? 60 : 16)
        .background(Color.surfacePrimary)
        .fullScreenCover(item: $selectedImageAsset) { asset in
            FullImageView(imageURL: asset.imageURL, thumbnailURL: asset.thumbnailURL)
        }
    }

    private func imageHero(_ url: URL, thumbnail: URL?) -> some View {
        Button {
            selectedImageAsset = DetailHeroImageAsset(imageURL: url, thumbnailURL: thumbnail)
        } label: {
            Color.surfaceTertiary
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    GeometryReader { proxy in
                        CachedAsyncImage(url: url, thumbnailUrl: thumbnail, targetSize: proxy.size) { image in
                            image.resizable().scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height)
                                .overlay(Color.black.opacity(colorScheme == .dark ? 0.14 : 0))
                        } placeholder: {
                            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: CornerRadius.badge))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("View full image")
    }

    private var metadata: some View {
        let source = content.source
            .map(BriefingStoryRowModel.displayPublisher)
            .flatMap { $0.isEmpty ? nil : $0 }
        let timestamp = ContentTimestampFormatter.detailMetaText(from: content.primaryTimestamp)
        let parts = [source, timestamp].compactMap { $0 }.filter { !$0.isEmpty }
        return Text(parts.joined(separator: " · "))
            .font(.appFootnote)
            .foregroundStyle(Color.onSurfaceSecondary)
            .accessibilityLabel(([content.detailTypeLabel] + parts).joined(separator: ", "))
            .accessibilityIdentifier("content.detail.screen")
    }
}

private struct DetailHeroImageAsset: Identifiable {
    let imageURL: URL
    let thumbnailURL: URL?

    var id: String { imageURL.absoluteString }
}
