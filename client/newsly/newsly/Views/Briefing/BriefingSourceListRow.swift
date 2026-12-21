import SwiftUI

/// An Articles or Podcasts source as a Knowledge-style row, for the
/// open-display sidebar beside the detail pane. It keeps the card actions:
/// tap to open, the same swipe (mark read, chat, deck), and the source menu
/// (Add to Knowledge, Chat, Create Deck) plus Mark as Read. Read rows dim;
/// there is no separate unread dot or save button.
struct BriefingSourceListRow: View {
    let model: BriefingSegmentRenderModel
    let card: BriefingSourceCard
    let isSelected: Bool
    var savedSources: BriefingSavedSources?
    var contentTransitionNamespace: Namespace.ID? = nil
    let onOpenSource: (String) -> Void
    var onSourceAction: ((String, BriefingSourceAction) -> Void)?
    let onMarkRead: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var markReadFeedbackTrigger = 0

    private var isRead: Bool { model.allSourcesRead }
    private var isSaved: Bool { savedSources?.isSaved(card.sourceKey) ?? false }
    private var isSaving: Bool { savedSources?.isPending(card.sourceKey) ?? false }

    var body: some View {
        SwipeActionRow(
            rowID: model.segment.id,
            leading: BriefingRowSwipeActions.leading(
                segmentID: model.segment.id,
                sourceKey: card.sourceKey,
                onSourceAction: onSourceAction
            ),
            trailing: BriefingRowSwipeActions.trailing(
                segmentID: model.segment.id,
                isRead: isRead,
                isSaved: isSaved,
                isSaving: isSaving,
                onMarkRead: markRead,
                onSave: onSourceAction == nil ? nil : save
            )
        ) { isSwipeActive in
            rowBody(isSwipeActive: isSwipeActive)
        }
        .matchedContentZoomSource(id: card.contentId, namespace: contentTransitionNamespace)
        .sensoryFeedback(.impact(weight: .light), trigger: markReadFeedbackTrigger)
        .sensoryFeedback(.success, trigger: isSaved) { wasSaved, saved in !wasSaved && saved }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("briefing.segment.\(model.segment.id)")
    }

    private func rowBody(isSwipeActive: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                onOpenSource(card.sourceKey)
            } label: {
                KnowledgeTimelineRow(
                    icon: card.kind == .podcast ? "waveform" : "doc.text",
                    imageURL: card.thumbnailURL ?? card.imageURL,
                    title: card.title,
                    subtitle: Self.summaryLine(model.segment.narrationText),
                    kicker: kicker,
                    wrapsLongTitle: true
                ) {
                    EmptyView()
                }
                .saturation(isRead && !isSelected ? ReadStateStyle.thumbnailSaturation : 1)
                .opacity(isRead && !isSelected ? ReadStateStyle.dimOpacity : 1)
            }
            .buttonStyle(.plain)
            .briefingSourceMenu(
                sourceKey: card.sourceKey,
                onAction: onSourceAction,
                onMarkRead: isRead ? nil : markRead
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(card.accessibilityLabel)
            .accessibilityValue(
                [isRead ? "Read" : "Unread", isSaved ? "Saved to Knowledge" : nil]
                    .compactMap { $0 }
                    .joined(separator: ", ")
            )
            .accessibilityHint("Opens beside the list")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityActions {
                if !isRead { Button("Mark as read", action: markRead) }
                if !isSaved { Button("Save to Knowledge", action: save) }
                Button(BriefingSourceAction.chat.title) { onSourceAction?(card.sourceKey, .chat) }
                Button(BriefingSourceAction.createDeck.title) { onSourceAction?(card.sourceKey, .createDeck) }
            }
        }
        .background {
            if isSelected && !isSwipeActive {
                RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                    .fill(Color.surfaceContainer)
                    .padding(.horizontal, 6)
            }
        }
        .animation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.readDim), value: isRead)
    }

    /// Publisher (the work's attribution), length, and publication date;
    /// the kind fills in for a missing publisher or date.
    private var kicker: String {
        [card.publisher ?? card.kind.label, card.length, card.publicationDate]
            .compactMap { $0 }
            .joined(separator: " · ")
            .uppercased()
    }

    /// The composed summary's first sentence, so the row still carries the
    /// briefing's voice while the pane beside it holds the full detail.
    static func summaryLine(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let end = trimmed.firstIndex(where: { ".!?".contains($0) }) {
            return String(trimmed[...end])
        }
        return trimmed
    }

    private func markRead() {
        guard !isRead else { return }
        markReadFeedbackTrigger += 1
        onMarkRead()
    }

    private func save() {
        guard !isSaving else { return }
        onSourceAction?(card.sourceKey, .addToKnowledge)
    }
}
