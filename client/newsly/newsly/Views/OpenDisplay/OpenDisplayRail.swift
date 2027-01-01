//
//  OpenDisplayRail.swift
//  newsly
//

import SwiftUI

/// The open display's tight, icon-only navigation rail: Briefing tiers with
/// unread badges and Knowledge at the top; Search, Settings, and the
/// Briefing player pinned at the bottom. It sits at the leading edge, away from the fold. Names are spoken
/// by VoiceOver and shown on long press, never as visible labels.
struct OpenDisplayRail: View {
    struct Item: Identifiable {
        let destination: OpenRailDestination
        let title: String
        let systemImage: String
        let badge: Int
        let accessibilityIdentifier: String

        var id: OpenRailDestination { destination }
    }

    let briefingItems: [Item]
    let knowledgeItem: Item
    let selection: OpenRailDestination?
    let player: PlayerState?
    let onSelect: (OpenRailDestination) -> Void
    var onMarkAllRead: ((String) -> Void)? = nil
    let onSearch: () -> Void
    let onOpenSettings: () -> Void
    let settingsNeedsAttention: Bool

    struct PlayerState {
        let isPreparing: Bool
        let isPlaying: Bool
        let onToggle: () -> Void
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var peekedID: String?
    @State private var peekGeneration = 0

    var body: some View {
        VStack(spacing: 4) {
            ForEach(briefingItems) { item in
                RailDestinationButton(
                    item: item,
                    isSelected: item.destination == selection,
                    backing: .surfaceTertiary,
                    tooltipEdge: .trailing,
                    onSelect: {
                        clearPeek()
                        onSelect(item.destination)
                    },
                    onMarkAllRead: onMarkAllRead,
                    peekedID: $peekedID,
                    peekGeneration: $peekGeneration
                )
            }

            RailDivider()

            RailDestinationButton(
                item: knowledgeItem,
                isSelected: knowledgeItem.destination == selection,
                backing: .surfaceTertiary,
                tooltipEdge: .trailing,
                onSelect: {
                    clearPeek()
                    onSelect(knowledgeItem.destination)
                },
                onMarkAllRead: nil,
                peekedID: $peekedID,
                peekGeneration: $peekGeneration
            )

            Spacer(minLength: 12)

            RailUtilityButton(
                systemImage: "magnifyingglass",
                label: "Search saved knowledge",
                identifier: "open.rail.search",
                backing: .surfaceTertiary,
                action: {
                    clearPeek()
                    onSearch()
                }
            )
            .railPeekTooltip(
                id: "search",
                title: "Search",
                edge: .trailing,
                peekedID: $peekedID,
                peekGeneration: $peekGeneration
            )
            RailUtilityButton(
                systemImage: "gearshape",
                label: "Settings",
                identifier: "open.rail.settings",
                backing: .surfaceTertiary,
                showsAttention: settingsNeedsAttention,
                action: {
                    clearPeek()
                    onOpenSettings()
                }
            )
            .railPeekTooltip(
                id: "settings",
                title: "Settings",
                edge: .trailing,
                peekedID: $peekedID,
                peekGeneration: $peekGeneration
            )
            .padding(.bottom, 8)

            if let player {
                RailPlayerButton(player: player, onBeforeToggle: clearPeek)
                    .railPeekTooltip(
                        id: "player",
                        title: player.peekTitle,
                        edge: .trailing,
                        peekedID: $peekedID,
                        peekGeneration: $peekGeneration
                    )
                    .accessibilityIdentifier("open.rail.player")
            }
        }
        // The display's rounded corner curves through the top of the rail;
        // the first item starts one item lower, clear of it.
        .padding(.top, 56)
        .padding(.bottom, 14)
        .frame(width: OpenDisplayMetrics.railWidth)
        .frame(maxHeight: .infinity)
        .background(Color.surfaceTertiary.ignoresSafeArea())
        .zIndex(2)
        .railPeekAutoDismiss(
            peekedID: $peekedID,
            peekGeneration: peekGeneration,
            reduceMotion: reduceMotion
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Navigation")
        .accessibilityIdentifier("open.rail")
    }

    private func clearPeek() {
        guard peekedID != nil else { return }
        peekedID = nil
    }

}

/// Search and Settings utility button shared by the open-display rail and the
/// closed Duo's status column. Actions are never shown as selected.
struct RailUtilityButton: View {
    let systemImage: String
    let label: String
    let identifier: String
    let backing: Color
    var showsAttention = false
    var attentionIdentifier: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.appSymbol(size: 17))
                .foregroundStyle(Color.onSurfaceSecondary)
                .overlay(alignment: .topTrailing) {
                    if showsAttention {
                        Circle()
                            .fill(Color.statusDestructive)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(backing, lineWidth: 1.5))
                            .offset(x: 3, y: -2)
                            .accessibilityIdentifier(ifPresent: attentionIdentifier)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(showsAttention ? "Needs attention" : "")
        .accessibilityIdentifier(identifier)
    }
}

/// The closed Duo's persistent status-column navigation rail, shared identically
/// across Briefing and Knowledge root screens: Briefing tiers with unread badges
/// and Knowledge at the top; Search, Settings, and the Briefing player at the
/// bottom, matching `OpenDisplayRail`.
struct ClosedDuoStatusRail: View {
    let gutter: SideStatusGutter
    let briefingItems: [OpenDisplayRail.Item]
    let knowledgeItem: OpenDisplayRail.Item
    let selection: OpenRailDestination?
    let player: OpenDisplayRail.PlayerState?
    let onSelect: (OpenRailDestination) -> Void
    var onMarkAllRead: ((String) -> Void)? = nil
    let onSearch: () -> Void
    let onOpenSettings: () -> Void
    let settingsNeedsAttention: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var peekedID: String?
    @State private var peekGeneration = 0

    var body: some View {
        VStack(spacing: 4) {
            ForEach(briefingItems) { item in
                RailDestinationButton(
                    item: item,
                    isSelected: item.destination == selection,
                    backing: .surfacePrimary,
                    tooltipEdge: .leading,
                    onSelect: {
                        clearPeek()
                        onSelect(item.destination)
                    },
                    onMarkAllRead: onMarkAllRead,
                    peekedID: $peekedID,
                    peekGeneration: $peekGeneration
                )
            }

            RailDivider()

            RailDestinationButton(
                item: knowledgeItem,
                isSelected: knowledgeItem.destination == selection,
                backing: .surfacePrimary,
                tooltipEdge: .leading,
                onSelect: {
                    clearPeek()
                    onSelect(knowledgeItem.destination)
                },
                onMarkAllRead: nil,
                peekedID: $peekedID,
                peekGeneration: $peekGeneration
            )

            Spacer(minLength: 12)

            RailUtilityButton(
                systemImage: "magnifyingglass",
                label: "Search saved knowledge",
                identifier: "knowledge.search",
                backing: .surfacePrimary,
                action: {
                    clearPeek()
                    onSearch()
                }
            )
            .railPeekTooltip(
                id: "search",
                title: "Search",
                edge: .leading,
                peekedID: $peekedID,
                peekGeneration: $peekGeneration
            )
            RailUtilityButton(
                systemImage: "gearshape",
                label: "Settings",
                identifier: "knowledge.settings",
                backing: .surfacePrimary,
                showsAttention: settingsNeedsAttention,
                attentionIdentifier: "knowledge.settings.attention",
                action: {
                    clearPeek()
                    onOpenSettings()
                }
            )
            .railPeekTooltip(
                id: "settings",
                title: "Settings",
                edge: .leading,
                peekedID: $peekedID,
                peekGeneration: $peekGeneration
            )

            if let player {
                RailPlayerButton(player: player, onBeforeToggle: clearPeek)
                    .railPeekTooltip(
                        id: "player",
                        title: player.peekTitle,
                        edge: .leading,
                        peekedID: $peekedID,
                        peekGeneration: $peekGeneration
                    )
                    .padding(.top, 4)
                    .accessibilityIdentifier("briefing.status_column.player")
            }
        }
        .padding(.bottom, 14)
        .frame(maxHeight: .infinity)
        .placedInSideStatusGutter(gutter)
        .railPeekAutoDismiss(
            peekedID: $peekedID,
            peekGeneration: peekGeneration,
            reduceMotion: reduceMotion
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Navigation")
        .accessibilityIdentifier("closed.rail")
    }

    private func clearPeek() {
        guard peekedID != nil else { return }
        peekedID = nil
    }
}

private struct RailDestinationButton: View {
    let item: OpenDisplayRail.Item
    let isSelected: Bool
    let backing: Color
    let tooltipEdge: RailPeekEdge
    let onSelect: () -> Void
    let onMarkAllRead: ((String) -> Void)?
    @Binding var peekedID: String?
    @Binding var peekGeneration: Int

    var body: some View {
        let markAllKey = item.markAllReadLensKey(using: onMarkAllRead)
        let base = Button(action: onSelect) {
            RailIconTile(item: item, isSelected: isSelected, backing: backing)
        }
        .buttonStyle(.plain)
        .railItemAccessibility(item, isSelected: isSelected)

        if let markAllKey, let onMarkAllRead {
            base
                .contextMenu {
                    Section(item.title) {
                        Button {
                            onMarkAllRead(markAllKey)
                        } label: {
                            Label("Mark all as read", systemImage: "checkmark.circle")
                        }
                    }
                }
                .accessibilityAction(named: "Mark All as Read") {
                    onMarkAllRead(markAllKey)
                }
        } else {
            base
                .railPeekTooltip(
                    id: item.accessibilityIdentifier,
                    title: item.title,
                    edge: tooltipEdge,
                    peekedID: $peekedID,
                    peekGeneration: $peekGeneration
                )
        }
    }
}

extension OpenDisplayRail.Item {
    func markAllReadLensKey(using handler: ((String) -> Void)?) -> String? {
        guard handler != nil, badge > 0, case .lens(let key) = destination else {
            return nil
        }
        return key
    }
}

private extension OpenDisplayRail.PlayerState {
    var peekTitle: String {
        if isPreparing { return "Preparing audio" }
        return isPlaying ? "Pause briefing" : "Play briefing"
    }
}

private enum RailPeekEdge {
    case leading
    case trailing
}

private struct RailPeekTooltipModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let id: String
    let title: String
    let edge: RailPeekEdge
    @Binding var peekedID: String?
    @Binding var peekGeneration: Int

    func body(content: Content) -> some View {
        content
            // High-priority long press cancels the button's tap action on
            // finger lift once recognized, matching BriefingStripTab.
            .highPriorityGesture(
                LongPressGesture(minimumDuration: 0.4, maximumDistance: 12).onEnded { _ in
                    withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.subtle)) {
                        peekedID = id
                    }
                    peekGeneration += 1
                }
            )
            .overlay(alignment: edge == .trailing ? .leading : .trailing) {
                if peekedID == id {
                    Text(title)
                        .font(.appCaption.weight(.semibold))
                        .foregroundStyle(Color.surfacePrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.onSurface))
                        .fixedSize()
                        .offset(x: edge == .trailing ? 44 : -44)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private extension View {
    func railPeekTooltip(
        id: String,
        title: String,
        edge: RailPeekEdge,
        peekedID: Binding<String?>,
        peekGeneration: Binding<Int>
    ) -> some View {
        modifier(
            RailPeekTooltipModifier(
                id: id,
                title: title,
                edge: edge,
                peekedID: peekedID,
                peekGeneration: peekGeneration
            )
        )
    }

    func railPeekAutoDismiss(
        peekedID: Binding<String?>,
        peekGeneration: Int,
        reduceMotion: Bool
    ) -> some View {
        task(id: peekGeneration) {
            guard peekedID.wrappedValue != nil else { return }
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.subtle)) {
                peekedID.wrappedValue = nil
            }
        }
    }
}

/// A rail destination's icon tile with its unread badge, inside a 44 pt
/// target. Shared by the open-display rail and the closed Duo's status
/// column. `backing` is the surface behind it, which rims the badge.
struct RailIconTile: View {
    let item: OpenDisplayRail.Item
    let isSelected: Bool
    let backing: Color

    var body: some View {
        Image(systemName: item.systemImage)
            .font(.appSymbol(size: 17, weight: isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Color.onSurface : Color.onSurfaceSecondary)
            .frame(width: 36, height: 36)
            .background {
                RoundedRectangle(cornerRadius: CornerRadius.nestedControl, style: .continuous)
                    .fill(isSelected ? Color.surfaceContainer : Color.clear)
            }
            .overlay(alignment: .topTrailing) {
                if item.badge > 0 {
                    Text(item.badge > 99 ? "99+" : "\(item.badge)")
                        .font(.appMicro)
                        .foregroundStyle(Color.onSurfaceTertiary)
                        .offset(x: 4, y: -3)
                        .accessibilityHidden(true)
                }
            }
            // A full 44 pt target around the 36 pt tile.
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

/// The Briefing play button on the rail and in the closed Duo's status column.
struct RailPlayerButton: View {
    let player: OpenDisplayRail.PlayerState
    var onBeforeToggle: (() -> Void)? = nil

    var body: some View {
        Button {
            onBeforeToggle?()
            player.onToggle()
        } label: {
            ZStack {
                Circle().fill(Color.appChromeAccent)
                if player.isPreparing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.surfacePrimary)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.appSymbol(size: 13, weight: .semibold))
                        .foregroundStyle(Color.surfacePrimary)
                        .offset(x: player.isPlaying ? 0 : 1)
                }
            }
            .frame(width: 34, height: 34)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            player.isPreparing ? "Preparing briefing audio"
                : (player.isPlaying ? "Pause briefing audio" : "Play briefing audio")
        )
    }
}

extension View {
    func railItemAccessibility(_ item: OpenDisplayRail.Item, isSelected: Bool) -> some View {
        accessibilityLabel(item.badge > 0 ? "\(item.title), \(item.badge) unread" : item.title)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier(item.accessibilityIdentifier)
    }
}

extension BriefingViewModel {
    /// Briefing's tiers as rail destinations, with unread badges.
    var railItems: [OpenDisplayRail.Item] {
        var items: [OpenDisplayRail.Item] = []
        items.append(
            OpenDisplayRail.Item(
                destination: .news,
                title: "News",
                systemImage: "newspaper",
                badge: newsUnreadSourceCount,
                accessibilityIdentifier: "open.rail.news"
            )
        )
        for lens in fixedLenses {
            items.append(
                OpenDisplayRail.Item(
                    destination: .lens(lens.key),
                    title: lens.title,
                    systemImage: lens.tier == .audio ? "waveform" : "text.book.closed",
                    badge: lens.unreadSourceCount,
                    accessibilityIdentifier: "open.rail.lens.\(lens.key)"
                )
            )
        }
        return items
    }

    /// The rail destination for the current Briefing selection.
    var railSelection: OpenRailDestination? {
        OpenRailDestination.current(
            selectedTab: .briefing,
            isNewsTierSelected: isNewsTierSelected,
            selectedLensKey: selectedLensKey
        )
    }

    /// Play state for the selected lens; nil before a lens is picked.
    var railPlayerState: OpenDisplayRail.PlayerState? {
        guard let lensKey = selectedLensKey else { return nil }
        let narration = narrationController
        return OpenDisplayRail.PlayerState(
            isPreparing: narration.session(for: lensKey).isPreparing,
            isPlaying: narration.isPlaying(lensKey: lensKey),
            onToggle: { Task { await narration.togglePlayback(for: lensKey) } }
        )
    }
}

/// Separates Briefing's tiers from Knowledge on the rail and in the closed
/// Duo's status column.
struct RailDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.borderStrong.opacity(0.6))
            .frame(width: 20, height: 1)
            .padding(.vertical, 6)
            .accessibilityHidden(true)
    }
}

extension OpenDisplayRail.Item {
    static let knowledge = OpenDisplayRail.Item(
        destination: .knowledge,
        title: "Knowledge",
        systemImage: "books.vertical",
        badge: 0,
        accessibilityIdentifier: "open.rail.knowledge"
    )
}
