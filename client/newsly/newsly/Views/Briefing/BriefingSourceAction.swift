import SwiftUI

enum BriefingSourceAction: String, CaseIterable, Identifiable {
    case addToKnowledge
    case chat
    case createDeck

    var id: String { rawValue }

    var title: String {
        switch self {
        case .addToKnowledge: "Add to Knowledge"
        case .chat: "Chat"
        case .createDeck: "Create Deck"
        }
    }

    var systemImage: String {
        switch self {
        case .addToKnowledge: "bookmark"
        case .chat: "message"
        case .createDeck: "rectangle.on.rectangle"
        }
    }
}

extension View {
    func briefingSourceMenu(
        sourceKey: String?,
        onAction: ((String, BriefingSourceAction) -> Void)?,
        onMarkRead: (() -> Void)? = nil
    ) -> some View {
        contextMenu {
            if let onMarkRead {
                Button(action: onMarkRead) {
                    Label("Mark as Read", systemImage: "checkmark.circle")
                }
                .accessibilityIdentifier("briefing.source_action.markRead")
            }
            if let sourceKey, let onAction {
                ForEach(BriefingSourceAction.allCases) { action in
                    Button {
                        onAction(sourceKey, action)
                    } label: {
                        Label(action.title, systemImage: action.systemImage)
                    }
                    .accessibilityIdentifier("briefing.source_action.\(action.rawValue)")
                }
            }
        }
    }
}

/// Shared leading and trailing swipe action trays for Briefing row layouts
/// (`BriefingStoryRowView` and `BriefingSourceListRow`). Cards keep `BriefingCardSwipe`.
enum BriefingRowSwipeActions {
    /// Leading (swipe right): Chat (accent, full-swipe) + Deck (neutral A).
    static func leading(
        segmentID: Int,
        sourceKey: String,
        onSourceAction: ((String, BriefingSourceAction) -> Void)?
    ) -> RowSwipeEdge {
        guard let onSourceAction else { return .none }
        return RowSwipeEdge(
            actions: [
                RowSwipeAction(
                    id: "chat",
                    title: "Chat",
                    systemImage: BriefingSourceAction.chat.systemImage,
                    tint: .swipeActionAccent,
                    accessibilityIdentifier: "briefing.row.\(segmentID).swipe.chat"
                ) {
                    onSourceAction(sourceKey, .chat)
                },
                RowSwipeAction(
                    id: "deck",
                    title: "Deck",
                    systemImage: BriefingSourceAction.createDeck.systemImage,
                    tint: .swipeActionNeutralPrimary,
                    accessibilityIdentifier: "briefing.row.\(segmentID).swipe.deck"
                ) {
                    onSourceAction(sourceKey, .createDeck)
                },
            ],
            allowsFullSwipe: true
        )
    }

    /// Trailing (swipe left): Read (accent, full-swipe) + Save (neutral A).
    /// Briefing read (B11) and session saves (B18) are one-way, so once read the
    /// Read button drops and full swipe disables to prevent accidental saves;
    /// once saved (or saving) the Save button drops so no disabled buttons appear.
    static func trailing(
        segmentID: Int,
        isRead: Bool,
        isSaved: Bool,
        isSaving: Bool,
        onMarkRead: @escaping () -> Void,
        onSave: (() -> Void)?
    ) -> RowSwipeEdge {
        var actions: [RowSwipeAction] = []
        if !isRead {
            actions.append(
                RowSwipeAction(
                    id: "read",
                    title: "Read",
                    systemImage: "checkmark.circle",
                    tint: .swipeActionAccent,
                    accessibilityIdentifier: "briefing.row.\(segmentID).swipe.read",
                    perform: onMarkRead
                )
            )
        }
        if !isSaved, !isSaving, let onSave {
            actions.append(
                RowSwipeAction(
                    id: "save",
                    title: "Save",
                    systemImage: "books.vertical",
                    tint: .swipeActionNeutralPrimary,
                    accessibilityIdentifier: "briefing.row.\(segmentID).swipe.save",
                    perform: onSave
                )
            )
        }
        return RowSwipeEdge(
            actions: actions,
            allowsFullSwipe: !isRead
        )
    }
}
