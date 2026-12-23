//
//  DetailActionBar.swift
//  newsly
//

import SwiftUI

struct DetailActionBar: View {
    let content: ContentDetail
    let externalURL: URL?
    let canShowReader: Bool
    let isLoadingReaderBody: Bool
    let isConverting: Bool
    let supportsPodcastAudio: Bool
    let isPodcastAudioLoading: Bool
    let isPodcastAudioActive: Bool
    let podcastAudioAccessibilityLabel: String
    let onShare: () -> Void
    let readerTransitionNamespace: Namespace.ID?
    let onOpenReader: () -> Void
    let onDownloadMore: () -> Void
    let onConvertLinkedArticle: () -> Void
    let onToggleKnowledgeSave: () -> Void
    let isLookingUpDeck: Bool
    let onDeck: () -> Void
    let onPodcastAudio: () -> Void
    let onPodcastAudioSpeed: (NarrationPlaybackSpeedOption) -> Void
    let onOpenKnowledgeActions: () -> Void
    /// A row under the title, or a column in the closed Duo's status column.
    var axis: Axis = .horizontal

    var body: some View {
        Group {
            if axis == .vertical {
                VStack(spacing: 6) {
                    primaryActions
                    more
                }
                .background(Color.surfacePrimary)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        primaryActions
                        Spacer(minLength: 0)
                        more
                    }
                    FlowLayout(spacing: 8) {
                        primaryActions
                        more
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .font(.editorialActionLabel)
        .foregroundStyle(Color.onSurface)
        .textSelection(.disabled)
    }

    @ViewBuilder
    private var primaryActions: some View {
        let isNews = content.contentType == .news
        let isSaved = !isNews && content.isSavedToKnowledge
        Button(action: isNews ? onConvertLinkedArticle : onToggleKnowledgeSave) {
            label(isSaved ? "Saved" : "Save", icon: isSaved ? "bookmark.fill" : "bookmark", loading: isConverting)
                .foregroundStyle(isSaved ? Color.brandPrimary : Color.onSurface)
        }
        .disabled(isConverting)
        .accessibilityIdentifier(isNews ? "content.action.convert" : "content.action.knowledge")
        .accessibilityLabel(isNews ? "Save linked article to Knowledge" :
            (isSaved ? "Remove from Knowledge" : "Save to Knowledge"))

        if content.contentType == .podcast {
            audio
        } else if hasReader {
            Button(action: onOpenReader) {
                label("Read", icon: "doc.richtext", loading: isLoadingReaderBody)
            }
            .matchedContentZoomSource(id: content.id, namespace: readerTransitionNamespace)
            .accessibilityIdentifier("content.action.reader")
            .accessibilityLabel(canShowReader ? readerAccessibilityLabel : "Open original")
        }
        ask
        if isNews || canDownloadMore {
            deck
        }
    }

    private var hasReader: Bool { canShowReader || externalURL != nil }

    private var canDownloadMore: Bool {
        content.contentType == .article || content.contentType == .podcast
    }

    private var more: some View {
        Menu {
            if content.contentType == .podcast && hasReader {
                Button(canShowReader ? "Transcript" : "Open original", action: onOpenReader)
                    .accessibilityIdentifier("content.action.reader")
                    .accessibilityLabel(canShowReader ? readerAccessibilityLabel : "Open original")
            }
            if content.contentType != .podcast && supportsPodcastAudio {
                Button(isPodcastAudioActive ? "Pause" : "Listen", action: onPodcastAudio)
                    .disabled(isPodcastAudioLoading)
                    .accessibilityLabel(podcastAudioAccessibilityLabel)
                    .accessibilityIdentifier("content.action.podcast_audio")
                Menu("Playback speed") {
                    ForEach(NarrationPlaybackSpeedOption.standardOptions) { option in
                        Button(option.title) { onPodcastAudioSpeed(option) }
                    }
                }
                .disabled(isPodcastAudioLoading)
            }
            Button("Share", action: onShare)
                .accessibilityIdentifier("content.action.share")
            if canDownloadMore {
                Button("Download more from this series", action: onDownloadMore)
                    .accessibilityIdentifier("content.action.download_more")
            }
        } label: {
            label("More", icon: "ellipsis")
        }
        .menuStyle(.button)
        .accessibilityIdentifier("content.action.more")
        .matchedContentZoomSource(
            id: content.id,
            namespace: content.contentType == .podcast ? readerTransitionNamespace : nil
        )
    }

    private var readerAccessibilityLabel: String {
        content.contentType == .podcast ? "Read transcript" : "Read full article"
    }

    private var ask: some View {
        Button(action: onOpenKnowledgeActions) {
            label("Ask", icon: "bubble.left.and.bubble.right")
        }
        .accessibilityIdentifier("content.action.knowledge_actions")
        .accessibilityLabel("Knowledge actions")
    }

    private var deck: some View {
        Button(action: onDeck) {
            label("Deck", icon: "rectangle.on.rectangle", loading: isLookingUpDeck)
        }
        .disabled(isLookingUpDeck)
        .accessibilityIdentifier("content.action.deck")
        .accessibilityLabel(content.contentType == .news ? "Create Learning Deck" : "Learning Deck")
    }

    @ViewBuilder
    private var audio: some View {
        if supportsPodcastAudio {
            NarrationPressButton(
                isDisabled: isPodcastAudioLoading,
                accessibilityLabel: podcastAudioAccessibilityLabel,
                onTap: onPodcastAudio,
                onSelectPlaybackSpeed: onPodcastAudioSpeed
            ) {
                label(isPodcastAudioActive ? "Pause" : "Listen",
                      icon: isPodcastAudioActive ? "pause.fill" : "play.fill",
                      loading: isPodcastAudioLoading)
                    .foregroundStyle(isPodcastAudioActive ? Color.brandPrimary : Color.onSurface)
            }
            .accessibilityIdentifier("content.action.podcast_audio")
        }
    }

    private func label(_ title: String, icon: String, loading: Bool = false) -> some View {
        Group {
            if loading {
                ProgressView().controlSize(.small)
            } else if axis == .vertical {
                Image(systemName: icon).font(.appSymbol(size: 19))
            } else {
                Text(title).fixedSize()
            }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
}
