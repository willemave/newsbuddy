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
    var isStartingChat: Bool = false
    let onStartChat: () -> Void
    /// A row under the title, or a column in the closed Duo's status column.
    var axis: Axis = .horizontal

    var body: some View {
        Group {
            if axis == .vertical {
                VStack(spacing: 6) {
                    primaryActions(iconGap: 0, showsTitle: false)
                    more
                }
                .background(Color.surfacePrimary)
            } else {
                // Tighten gaps before dropping words; never wrap onto two lines.
                ViewThatFits(in: .horizontal) {
                    horizontalRow(itemSpacing: 16, iconGap: 6, showsTitle: true)
                    horizontalRow(itemSpacing: 10, iconGap: 5, showsTitle: true)
                    horizontalRow(itemSpacing: 6, iconGap: 4, showsTitle: true)
                    horizontalRow(itemSpacing: 4, iconGap: 3, showsTitle: true)
                    horizontalRow(itemSpacing: 8, iconGap: 0, showsTitle: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .font(.editorialActionLabel)
        .foregroundStyle(Color.onSurface)
        .textSelection(.disabled)
    }

    private func horizontalRow(
        itemSpacing: CGFloat,
        iconGap: CGFloat,
        showsTitle: Bool
    ) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: itemSpacing) {
                primaryActions(iconGap: iconGap, showsTitle: showsTitle)
            }
            Spacer(minLength: itemSpacing)
            more
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func primaryActions(iconGap: CGFloat, showsTitle: Bool) -> some View {
        let isNews = content.contentType == .news
        let isSaved = !isNews && content.isSavedToKnowledge
        Button(action: isNews ? onConvertLinkedArticle : onToggleKnowledgeSave) {
            actionLabel(
                isSaved ? "Saved" : "Save",
                icon: isSaved ? "bookmark.fill" : "bookmark",
                loading: isConverting,
                iconGap: iconGap,
                showsTitle: showsTitle
            )
            .foregroundStyle(axis == .vertical && isSaved ? Color.brandPrimary : Color.onSurface)
        }
        .disabled(isConverting)
        .accessibilityIdentifier(isNews ? "content.action.convert" : "content.action.knowledge")
        .accessibilityLabel(isNews ? "Save linked article to Knowledge" :
            (isSaved ? "Remove from Knowledge" : "Save to Knowledge"))

        if content.contentType == .podcast {
            audio(iconGap: iconGap, showsTitle: showsTitle)
        } else if hasReader {
            Button(action: onOpenReader) {
                actionLabel(
                    "Read",
                    icon: "doc.richtext",
                    loading: isLoadingReaderBody,
                    iconGap: iconGap,
                    showsTitle: showsTitle
                )
            }
            .matchedContentZoomSource(id: content.id, namespace: readerTransitionNamespace)
            .accessibilityIdentifier("content.action.reader")
            .accessibilityLabel(canShowReader ? readerAccessibilityLabel : "Open original")
        }
        ask(iconGap: iconGap, showsTitle: showsTitle)
        if isNews || canDownloadMore {
            deck(iconGap: iconGap, showsTitle: showsTitle)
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
            Image(systemName: "ellipsis")
                .font(.appSymbol(size: axis == .vertical ? 19 : 18))
                .foregroundStyle(Color.onSurface)
                .frame(
                    minWidth: 44,
                    minHeight: 44,
                    alignment: axis == .vertical ? .center : .trailing
                )
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .accessibilityIdentifier("content.action.more")
        .accessibilityLabel("More")
        .matchedContentZoomSource(
            id: content.id,
            namespace: content.contentType == .podcast ? readerTransitionNamespace : nil
        )
    }

    private var readerAccessibilityLabel: String {
        content.contentType == .podcast ? "Read transcript" : "Read full article"
    }

    private func ask(iconGap: CGFloat, showsTitle: Bool) -> some View {
        Button(action: onStartChat) {
            actionLabel(
                "Ask",
                icon: "bubble.left.and.bubble.right",
                glyphColor: .knowledgeChatAccent,
                loading: isStartingChat,
                iconGap: iconGap,
                showsTitle: showsTitle
            )
        }
        .disabled(isStartingChat)
        .accessibilityIdentifier("content.action.knowledge_actions")
        .accessibilityLabel("Ask")
    }

    private func deck(iconGap: CGFloat, showsTitle: Bool) -> some View {
        Button(action: onDeck) {
            actionLabel(
                "Deck",
                icon: "rectangle.on.rectangle",
                glyphColor: .knowledgeDeckAccent,
                loading: isLookingUpDeck,
                iconGap: iconGap,
                showsTitle: showsTitle
            )
        }
        .disabled(isLookingUpDeck)
        .accessibilityIdentifier("content.action.deck")
        .accessibilityLabel(content.contentType == .news ? "Create Learning Deck" : "Learning Deck")
    }

    @ViewBuilder
    private func audio(iconGap: CGFloat, showsTitle: Bool) -> some View {
        if supportsPodcastAudio {
            NarrationPressButton(
                isDisabled: false,
                accessibilityLabel: podcastAudioAccessibilityLabel,
                onTap: onPodcastAudio,
                onSelectPlaybackSpeed: onPodcastAudioSpeed
            ) {
                audioActionLabel(iconGap: iconGap, showsTitle: showsTitle)
            }
            .accessibilityIdentifier("content.action.podcast_audio")
        }
    }

    @ViewBuilder
    private func audioActionLabel(iconGap: CGFloat, showsTitle: Bool) -> some View {
        if isPodcastAudioLoading {
            if axis == .vertical {
                NarrationLoadingRing(diameter: 34, iconSize: 10.5)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                actionLabel(
                    "Listen",
                    icon: "play.fill",
                    glyphColor: .onSurfaceTertiary,
                    loading: false,
                    iconGap: iconGap,
                    showsTitle: showsTitle
                )
            }
        } else {
            actionLabel(
                isPodcastAudioActive ? "Pause" : "Listen",
                icon: isPodcastAudioActive ? "pause.fill" : "play.fill",
                glyphColor: isPodcastAudioActive ? .brandPrimary : .onSurface,
                loading: false,
                iconGap: iconGap,
                showsTitle: showsTitle
            )
            .foregroundStyle(axis == .vertical && isPodcastAudioActive ? Color.brandPrimary : Color.onSurface)
        }
    }

    private func actionLabel(
        _ title: String,
        icon: String,
        glyphColor: Color = .onSurface,
        loading: Bool = false,
        iconGap: CGFloat,
        showsTitle: Bool
    ) -> some View {
        Group {
            if axis == .vertical {
                if loading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon)
                        .font(.appSymbol(size: 19))
                }
            } else if showsTitle {
                HStack(spacing: iconGap) {
                    actionGlyph(icon, color: glyphColor, loading: loading)
                    Text(title)
                        .foregroundStyle(Color.onSurface)
                        .fixedSize()
                }
            } else {
                actionGlyph(icon, color: glyphColor, loading: loading)
            }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }

    private func actionGlyph(_ icon: String, color: Color, loading: Bool) -> some View {
        Image(systemName: icon)
            .font(.appSymbol(size: 18))
            .foregroundStyle(color)
            .opacity(loading ? 0 : 1)
            .overlay {
                if loading {
                    ProgressView().controlSize(.small)
                }
            }
    }
}
