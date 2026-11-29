//
//  OpenDisplayLayout.swift
//  newsly
//

import SwiftUI

/// Which root shell the app shows.
enum RootLayout: Equatable {
    /// Every iPhone and the closed iPhone Duo: tabs, floating bar, pushes.
    case compact
    /// The open iPhone Duo: rail and the selected tier.
    case openDisplay

    /// Regular in both directions is the open inner display. A Pro Max in
    /// landscape (regular × compact), iPhone windows on iPad or Mac, and a
    /// compact-width split all keep the compact layout. Never orientation or
    /// idiom.
    static func resolve(
        horizontal: UserInterfaceSizeClass?,
        vertical: UserInterfaceSizeClass?
    ) -> RootLayout {
        horizontal == .regular && vertical == .regular ? .openDisplay : .compact
    }
}

enum OpenDisplayMetrics {
    /// Tight, icon-only rail.
    static let railWidth: CGFloat = 52
    /// Podcasts, Articles, and Knowledge lists: a narrow sidebar, so the
    /// item beside it gets most of the display.
    static let sidebarWidth: CGFloat = 300
    /// News beside a story ends this far before the hinge line.
    static let newsHingeClearance: CGFloat = 40
    /// News with nothing open reads in one column centred in the full view,
    /// this wide with its margins.
    static let newsReadingWidth: CGFloat = 640

    /// The hinge line in content coordinates: the centre of a vertical fold.
    /// Nil for a horizontal fold (upright hold) or no fold at all.
    static func hingeX(foldFrame: CGRect?, contentHeight: CGFloat) -> CGFloat? {
        guard let foldFrame, foldFrame.height >= contentHeight * 0.5 else { return nil }
        return foldFrame.midX
    }

    /// News beside a story or chat: ends 40 pt before the hinge, or uses a
    /// readable share of the width when there is no vertical hinge.
    static func newsLeadingWidth(hingeX: CGFloat?, contentWidth: CGFloat) -> CGFloat {
        if let hingeX { return max(hingeX - newsHingeClearance, sidebarWidth) }
        return min(max(contentWidth * 0.42, sidebarWidth), 420)
    }
}

/// How Briefing lays out its lenses.
enum BriefingLayout: Equatable {
    /// Phones and the closed Duo: masthead, pills, and a horizontal lens pager.
    case pager
    /// The open display: one lens in a column, picked by the rail.
    case column(BriefingColumnLayout)
}

/// One lens on the open display. News (and Start Here) reads in one centred
/// column, or fills the leading column beside an open story; Podcasts and
/// Articles are Knowledge-style rows in the sidebar.
struct BriefingColumnLayout: Equatable {
    /// News with nothing open: the header and passages share this centred
    /// width. Nil fills the slot.
    var readingWidth: CGFloat?
    var presentsCardsAsRows = false
    /// The source open beside the column.
    var selectedSourceKey: String?
}

/// How the open display arranges a Briefing tier.
enum OpenBriefingArrangement: Equatable {
    /// News with nothing open: one column centred in the full view.
    case newsAlone
    /// News in a leading column beside a story or a chat.
    case newsBeside(OpenTrailingPane)
    /// A chat on the leading page beside the open story.
    case chatBesideStory
    /// Podcasts and Articles: the sidebar list beside the trailing pane.
    case listBeside(OpenTrailingPane)

    static func resolve(
        isNewsLike: Bool,
        hasStory: Bool,
        hasChat: Bool
    ) -> OpenBriefingArrangement {
        guard isNewsLike else {
            return .listBeside(hasChat ? .chat : (hasStory ? .detail : .interstitial))
        }
        switch (hasStory, hasChat) {
        case (true, true): return .chatBesideStory
        case (true, false): return .newsBeside(.detail)
        case (false, true): return .newsBeside(.chat)
        case (false, false): return .newsAlone
        }
    }
}

/// What fills the trailing page beside a list or News.
enum OpenTrailingPane: Equatable {
    case detail
    case chat
    case interstitial
}

/// Destinations on the open-display rail. Knowledge is one list, as on the
/// phone: saved items, chats, and decks together.
enum OpenRailDestination: Hashable {
    case startHere
    case news
    case lens(String)
    case knowledge

    /// The rail item that reflects the current root and Briefing selection.
    static func current(
        selectedTab: RootTab,
        isStartHereSelected: Bool,
        isNewsTierSelected: Bool,
        selectedLensKey: String?
    ) -> OpenRailDestination? {
        switch selectedTab {
        case .knowledge:
            return .knowledge
        case .briefing:
            if isStartHereSelected { return .startHere }
            if isNewsTierSelected { return .news }
            return selectedLensKey.map(OpenRailDestination.lens)
        }
    }
}

/// Re-targets a pushed Briefing detail at the item the reader paged to, so
/// the selection carried across a layout change is the one on screen.
func retargetedBriefingSelection(
    _ route: ContentDetailRoute,
    visibleContentId: Int?
) -> ContentDetailRoute {
    guard let visibleContentId, visibleContentId != route.contentId,
          route.allContentIds.contains(visibleContentId) else { return route }
    return ContentDetailRoute(
        contentId: visibleContentId,
        contentType: route.contentType,
        allContentIds: route.allContentIds,
        navigationSurface: route.navigationSurface
    )
}

/// The closed iPhone Duo puts the status bar and camera in a column at the
/// top of the trailing edge. The system reports it as an occlusion region
/// (iOS 27.1+), not a safe-area inset. Floating chrome such as the detail
/// back button sits in that column, below the status items.
struct SideStatusGutter: Equatable {
    let width: CGFloat
    /// The bottom of the status column.
    let statusBottom: CGFloat

    /// A region that starts at the top, reaches the trailing edge, and is at
    /// least a button wide and tall. A phone's island (top centre, or a side
    /// in landscape, away from the top) never qualifies.
    static func resolve(occlusions: [CGRect], containerWidth: CGFloat) -> SideStatusGutter? {
        let column = occlusions.first { frame in
            frame.minY < 1 && frame.maxX >= containerWidth - 1
                && frame.width >= 44 && frame.height >= 60
        }
        return column.map { SideStatusGutter(width: $0.width, statusBottom: $0.maxY) }
    }

    static func occlusions(in proxy: GeometryProxy) -> [CGRect] {
        guard #available(iOS 27.1, *) else { return [] }
        return proxy.reservedRegions(kind: .occlusion, options: .includeInactive).map(\.frame)
    }
}

/// One gutter reading and the container width it was taken at.
struct SideStatusGutterReading: Equatable {
    let width: CGFloat
    let gutter: SideStatusGutter?

    /// Some layout passes report no regions, so an empty reading keeps the
    /// column found at the same width. A new width (rotation) starts over;
    /// height alone (the keyboard) does not.
    static func next(after previous: SideStatusGutterReading?, reading: SideStatusGutterReading) -> SideStatusGutterReading {
        guard let previous, previous.width == reading.width else { return reading }
        return SideStatusGutterReading(width: reading.width, gutter: reading.gutter ?? previous.gutter)
    }
}

private struct DetailPaneRootKey: EnvironmentKey {
    static let defaultValue = false
}

private struct DetailVisibleContentChangeKey: EnvironmentKey {
    static let defaultValue: (@MainActor (Int) -> Void)? = nil
}

private struct InOpenDisplayPaneKey: EnvironmentKey {
    static let defaultValue = false
}

private struct UprightPaneActionsKey: EnvironmentKey {
    static let defaultValue: UprightPaneActions? = nil
}

extension EnvironmentValues {
    /// True when a detail is the root of the open-display detail pane: it has
    /// no back button and list selection replaces paging.
    var isDetailPaneRoot: Bool {
        get { self[DetailPaneRootKey.self] }
        set { self[DetailPaneRootKey.self] = newValue }
    }

    /// True for screens shown in an open-display pane. They run to the
    /// trailing screen edge under the floating status bar and camera; a
    /// navigation stack's UIKit host would otherwise re-reserve that column.
    var isInOpenDisplayPane: Bool {
        get { self[InOpenDisplayPaneKey.self] }
        set { self[InOpenDisplayPaneKey.self] = newValue }
    }

    /// Set while a pane fills an upright open-display page; the detail at the
    /// pane's root draws them in place of a back button.
    var uprightPaneActions: UprightPaneActions? {
        get { self[UprightPaneActionsKey.self] }
        set { self[UprightPaneActionsKey.self] = newValue }
    }

    /// Reports the item a pushed detail is showing after the reader pages.
    var onDetailVisibleContentChange: (@MainActor (Int) -> Void)? {
        get { self[DetailVisibleContentChangeKey.self] }
        set { self[DetailVisibleContentChangeKey.self] = newValue }
    }
}

extension View {
    /// Reports the closed Duo's status column into `gutter`, nil elsewhere.
    /// Apply to a full-screen overlay; it extends that overlay to the
    /// trailing screen edge, where the column sits.
    func readsSideStatusGutter(_ gutter: Binding<SideStatusGutter?>) -> some View {
        modifier(SideStatusGutterReader(gutter: gutter))
    }

    /// Centres this view in the status column, below the status items. Use
    /// inside an overlay that reads the gutter.
    func placedInSideStatusGutter(_ gutter: SideStatusGutter) -> some View {
        frame(width: gutter.width)
            .padding(.top, gutter.statusBottom + 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    /// Runs this pane screen to the trailing screen edge on the open display,
    /// where the status bar and camera float over content. No-op elsewhere.
    func extendsToOpenDisplayEdge() -> some View {
        modifier(OpenDisplayEdgeExtension())
    }
}

private struct OpenDisplayEdgeExtension: ViewModifier {
    @Environment(\.isInOpenDisplayPane) private var isInOpenDisplayPane

    func body(content: Content) -> some View {
        content.ignoresSafeArea(.container, edges: isInOpenDisplayPane ? .trailing : [])
    }
}

private struct SideStatusGutterReader: ViewModifier {
    @Binding var gutter: SideStatusGutter?
    @Environment(\.isInOpenDisplayPane) private var isInOpenDisplayPane
    @State private var latest: SideStatusGutterReading?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: SideStatusGutterReading.self) { proxy in
                SideStatusGutterReading(
                    width: proxy.size.width,
                    gutter: SideStatusGutter.resolve(
                        occlusions: SideStatusGutter.occlusions(in: proxy),
                        containerWidth: proxy.size.width
                    )
                )
            } action: { reading in
                // Open-display panes never sit in the closed Duo's column.
                guard !isInOpenDisplayPane else { return }
                let next = SideStatusGutterReading.next(after: latest, reading: reading)
                latest = next
                gutter = next.gutter
            }
            .ignoresSafeArea(.container, edges: .trailing)
    }
}
