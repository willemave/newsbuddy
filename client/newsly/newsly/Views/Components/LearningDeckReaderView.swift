//
//  LearningDeckReaderView.swift
//  newsly
//

import SwiftUI
import UIKit

private enum LearningDeckReaderLayout {
    static let landscapeHorizontalSafeReserve: CGFloat = 76
    static let portraitPeekBarMinHeight: CGFloat = 84
    static let portraitCanvasWidth: CGFloat = 720
    static let portraitCanvasHeight: CGFloat = 1280
    /// `kit.css` bottom padding on the 720×1280 portrait canvas.
    static let portraitCanvasBottomPadding: CGFloat = 134
}

private struct LearningDeckContainerMetrics: Equatable {
    let fullSize: CGSize
    let safeAreaInsets: EdgeInsets

    static let zero = Self(fullSize: .zero, safeAreaInsets: EdgeInsets())
}

enum LearningDeckChromePlacement: Equatable {
    case sideStatusGutter(SideStatusGutter)
    case topOverlay(
        leadingAndCenterTopPadding: CGFloat,
        trailingTopPadding: CGFloat
    )
}

struct LearningDeckReaderViewportLayout: Equatable {
    let deckInsets: EdgeInsets
    let chromePlacement: LearningDeckChromePlacement
    let maxPortraitChatHeight: CGFloat?

    static func resolve(
        containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        statusGutter: SideStatusGutter?,
        isLandscape: Bool,
        isOpenDisplay: Bool
    ) -> Self {
        let peekReserve = LearningDeckReaderLayout.portraitPeekBarMinHeight + safeAreaInsets.bottom
        let isOpenDisplayUpright = isOpenDisplay && !isLandscape

        // Open Duo upright lays the clock and signal ring horizontally across
        // the top-right edge rather than in a vertical side column, so keep it
        // full-width with split top chrome instead of cutting a trailing bar.
        if let gutter = statusGutter, !isOpenDisplayUpright {
            let bottomInset = isLandscape ? 0 : peekReserve
            return Self(
                deckInsets: EdgeInsets(
                    top: 0,
                    leading: 0,
                    bottom: bottomInset,
                    trailing: gutter.width
                ),
                chromePlacement: .sideStatusGutter(gutter),
                maxPortraitChatHeight: isLandscape
                    ? nil
                    : max(containerSize.height - gutter.statusBottom - 12, 220)
            )
        }

        if isLandscape {
            return Self(
                deckInsets: EdgeInsets(
                    top: 0,
                    leading: max(safeAreaInsets.leading, LearningDeckReaderLayout.landscapeHorizontalSafeReserve),
                    bottom: safeAreaInsets.bottom,
                    trailing: max(safeAreaInsets.trailing, LearningDeckReaderLayout.landscapeHorizontalSafeReserve)
                ),
                chromePlacement: .topOverlay(
                    leadingAndCenterTopPadding: max(safeAreaInsets.top, 12),
                    trailingTopPadding: max(safeAreaInsets.top, 12)
                ),
                maxPortraitChatHeight: nil
            )
        }

        let standardTopPadding = max(safeAreaInsets.top, 50) + 6
        let bottomInset = needsPortraitPeekClearance(
            containerSize: containerSize,
            peekReserve: peekReserve
        ) ? peekReserve : 0

        let chromePlacement: LearningDeckChromePlacement = if isOpenDisplay {
            // Open Duo upright places its status bar horizontally at top-right;
            // keep Close and progress in the clear top band above the slide and
            // drop Slide overview beneath the status bar in the right margin.
            .topOverlay(
                leadingAndCenterTopPadding: 16,
                trailingTopPadding: standardTopPadding
            )
        } else {
            .topOverlay(
                leadingAndCenterTopPadding: standardTopPadding,
                trailingTopPadding: standardTopPadding
            )
        }

        return Self(
            deckInsets: EdgeInsets(top: 0, leading: 0, bottom: bottomInset, trailing: 0),
            chromePlacement: chromePlacement,
            maxPortraitChatHeight: nil
        )
    }

    /// Returns true when the 720×1280 portrait Reveal canvas would reach under
    /// the bottom chat peek bar without reserving space above it (for example
    /// on shorter/wider foldable viewports such as the open Duo upright).
    private static func needsPortraitPeekClearance(
        containerSize: CGSize,
        peekReserve: CGFloat
    ) -> Bool {
        guard containerSize.width > 0, containerSize.height > 0 else { return false }
        let scale = min(
            containerSize.width / LearningDeckReaderLayout.portraitCanvasWidth,
            containerSize.height / LearningDeckReaderLayout.portraitCanvasHeight
        )
        let renderedSlideHeight = LearningDeckReaderLayout.portraitCanvasHeight * scale
        let verticalLetterbox = max(0, (containerSize.height - renderedSlideHeight) / 2)
        let naturalBottomClearance = verticalLetterbox
            + LearningDeckReaderLayout.portraitCanvasBottomPadding * scale
        return naturalBottomClearance < peekReserve
    }
}

struct LearningDeckReaderView: View {
    @Environment(AppLifecycle.self) private var lifecycle
    @Environment(ActiveChatSessionManager.self) private var activeSessionManager
    @Environment(RootDependencyFactory.self) private var dependencyFactory

    private let deck: LearningDeck
    private let viewerURL: URL?
    private let onClose: (() -> Void)?

    @MainActor
    init(
        deck: LearningDeck,
        viewerURL: URL?,
        onClose: (() -> Void)? = nil
    ) {
        self.deck = deck
        self.viewerURL = viewerURL
        self.onClose = onClose
    }

    var body: some View {
        LearningDeckReaderContent(
            deck: deck,
            viewerURL: viewerURL,
            lifecycle: lifecycle,
            activeSessionManager: activeSessionManager,
            dependencyFactory: dependencyFactory,
            onClose: onClose
        )
    }
}

private struct LearningDeckReaderContent: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// The reader's size and safe-area insets with the keyboard ignored, so
    /// focusing deck chat never flips layout and fold/rotation updates insets
    /// reactively.
    @State private var containerMetrics: LearningDeckContainerMetrics = .zero
    @State private var statusGutter: SideStatusGutter?

    private let lifecycle: AppLifecycle
    private let deck: LearningDeck
    private let viewerURL: URL?
    private let onClose: (() -> Void)?
    private let serverHost: String

    @State private var viewModel: LearningDeckReaderViewModel
    @State private var feedOptionActionModel: AssistantFeedOptionActionModel
    @State private var webController = LearningDeckReaderWebController()
    @State private var portraitChatPresentation: LearningDeckChatPresentation = .peek
    @State private var showLandscapeChat = false

    @MainActor
    init(
        deck: LearningDeck,
        viewerURL: URL?,
        lifecycle: AppLifecycle,
        activeSessionManager: ActiveChatSessionManager,
        dependencyFactory: RootDependencyFactory,
        onClose: (() -> Void)? = nil
    ) {
        self.deck = deck
        self.viewerURL = viewerURL
        self.lifecycle = lifecycle
        self.onClose = onClose
        self.serverHost = dependencyFactory.appSettings.serverHost
        _viewModel = State(
            initialValue: dependencyFactory.makeLearningDeckReaderViewModel(
                deck: deck,
                lifecycle: lifecycle,
                activeSessionManager: activeSessionManager
            )
        )
        _feedOptionActionModel = State(
            initialValue: dependencyFactory.makeAssistantFeedOptionActionModel()
        )
    }

    var body: some View {
        let isOpenDisplay = RootLayout.resolve(
            horizontal: horizontalSizeClass,
            vertical: verticalSizeClass
        ) == .openDisplay

        GeometryReader { geometry in
            let fullSize = containerMetrics.fullSize.width > 0
                ? containerMetrics.fullSize
                : geometry.size
            let isLandscape = learningDeckUsesLandscapeLayout(
                horizontal: horizontalSizeClass,
                vertical: verticalSizeClass,
                keyboardIndependentSize: fullSize
            )
            let layout = LearningDeckReaderViewportLayout.resolve(
                containerSize: fullSize,
                safeAreaInsets: containerMetrics.safeAreaInsets,
                statusGutter: statusGutter,
                isLandscape: isLandscape,
                isOpenDisplay: isOpenDisplay
            )

            Group {
                if let url = viewModel.resolvedViewerURL {
                    readerContent(
                        url: url,
                        geometry: geometry,
                        isLandscape: isLandscape,
                        layout: layout
                    )
                } else {
                    generatingContent(layout: layout)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surfacePrimary.ignoresSafeArea())
            .overlay {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .readsSideStatusGutter($statusGutter)
            }
        }
        .ignoresSafeArea(.container)
        .background {
            Color.clear
                .ignoresSafeArea(.keyboard)
                .onGeometryChange(for: LearningDeckContainerMetrics.self) { proxy in
                    let insets = proxy.safeAreaInsets
                    return LearningDeckContainerMetrics(
                        fullSize: CGSize(
                            width: proxy.size.width + insets.leading + insets.trailing,
                            height: proxy.size.height + insets.top + insets.bottom
                        ),
                        safeAreaInsets: insets
                    )
                } action: { metrics in
                    containerMetrics = metrics
                }
        }
        .task {
            viewModel.handleAppear()
            viewModel.prepareViewer(initialURL: viewerURL)
        }
        .onChange(of: lifecycle.phase) { _, _ in
            viewModel.handleLifecyclePhaseChange(initialViewerURL: viewerURL)
        }
        .task(id: lifecycle.activation?.generation) {
            viewModel.resumeAfterActivationIfNeeded(initialViewerURL: viewerURL)
        }
        .onDisappear {
            viewModel.handleDisappear()
        }
        .sheet(isPresented: $showLandscapeChat) {
            LearningDeckChatPanel(
                viewModel: viewModel,
                feedOptionActionModel: feedOptionActionModel
            )
            .presentationDetents([.medium, .fraction(0.75), .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(Color.surfacePrimary)
        }
    }

    // MARK: - Reader content (viewer available)

    private func readerContent(
        url: URL,
        geometry: GeometryProxy,
        isLandscape: Bool,
        layout: LearningDeckReaderViewportLayout
    ) -> some View {
        ZStack(alignment: .bottom) {
            deckRegion(url: url, isLandscape: isLandscape, layout: layout)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.keyboard, edges: .bottom)

            if !isLandscape {
                portraitChatFlyover(geometry: geometry, layout: layout)
            }
        }
        .animation(AppMotion.subtle, value: portraitChatPresentation)
        .animation(AppMotion.subtle, value: isLandscape)
    }

    private func portraitChatFlyover(
        geometry: GeometryProxy,
        layout: LearningDeckReaderViewportLayout
    ) -> some View {
        let bottomInset = containerMetrics.safeAreaInsets.bottom
        let keyboardIsPresented = (containerMetrics.fullSize.height - geometry.size.height) > 80
            || geometry.safeAreaInsets.bottom > bottomInset
        let sheetShape = UnevenRoundedRectangle(
            topLeadingRadius: CornerRadius.card,
            topTrailingRadius: CornerRadius.card,
            style: .continuous
        )

        // A full-width sheet attached to the bottom edge: content stays above the
        // home indicator while the surface runs through it.
        return LearningDeckChatFlyover(
            viewModel: viewModel,
            feedOptionActionModel: feedOptionActionModel,
            presentation: $portraitChatPresentation
        )
        .frame(
            height: LearningDeckChatHeightPolicy.height(
                for: portraitChatPresentation,
                size: geometry.size,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                maximumHeight: layout.maxPortraitChatHeight
            )
        )
        .padding(.bottom, keyboardIsPresented ? 0 : bottomInset)
        .background {
            sheetShape
                .fill(Color.surfacePrimary)
                .shadow(color: .black.opacity(0.08), radius: 18, x: 0, y: -4)
                .ignoresSafeArea(edges: .bottom)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func deckRegion(
        url: URL,
        isLandscape: Bool,
        layout: LearningDeckReaderViewportLayout
    ) -> some View {
        ZStack {
            deckWebView(url: url)
                .overlay { loadOverlay }
                .padding(layout.deckInsets)

            readerChrome(isLandscape: isLandscape, placement: layout.chromePlacement)
        }
    }

    private func deckWebView(url: URL) -> some View {
        LearningDeckWebView(
            url: url.newslyBrowserCompatibleLocalURL(serverHost: serverHost),
            controller: webController,
            slideContext: $viewModel.currentSlideContext
        )
        .background(Color.surfacePrimary)
        .accessibilityElement(children: .contain)
        .accessibilityValue(slideAccessibilityValue)
        .accessibilityIdentifier("learning_deck.reader.webview")
    }

    @ViewBuilder
    private var loadOverlay: some View {
        switch webController.phase {
        case .loading:
            VStack(spacing: 12) {
                ProgressView()
                    .tint(Color.brandPrimary)
                Text("Getting your deck ready…")
                    .font(.appCaption)
                    .foregroundStyle(Color.onSurfaceSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surfacePrimary)
            .accessibilityIdentifier("learning_deck.reader.loading")
        case .failed:
            webLoadErrorCard
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.surfacePrimary)
        case .loaded:
            EmptyView()
        }
    }

    private var webLoadErrorCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.appSymbol(size: 26, weight: .regular))
                .foregroundStyle(Color.onSurfaceSecondary)
            Text(deck.displayTitle)
                .font(.appHeadline)
                .foregroundStyle(Color.onSurface)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text("This deck didn't load. Want to try again?")
                .font(.appCaption)
                .foregroundStyle(Color.onSurfaceSecondary)
                .multilineTextAlignment(.center)
            pillButton(
                "Reload",
                accessibilityIdentifier: "learning_deck.reader.reload_viewer"
            ) {
                webController.reload()
            }
                .padding(.top, 4)
        }
        .padding(.horizontal, 32)
        .accessibilityIdentifier("learning_deck.reader.load_error")
    }

    // MARK: - Generating content (viewer not yet available)

    private func generatingContent(layout: LearningDeckReaderViewportLayout) -> some View {
        VStack(spacing: 14) {
            if viewModel.viewerResolutionFailed {
                Image(systemName: "exclamationmark.triangle")
                    .font(.appSymbol(size: 26, weight: .regular))
                    .foregroundStyle(Color.onSurfaceSecondary)
                Text(deck.displayTitle)
                    .font(.appHeadline)
                    .foregroundStyle(Color.onSurface)
                    .lineLimit(2)
                Text(viewModel.generationNote ?? "That deck didn't come together.")
                    .font(.appCaption)
                    .foregroundStyle(Color.onSurfaceSecondary)
                pillButton(
                    viewModel.viewerFailureActionTitle,
                    isEnabled: !viewModel.isRetryingGeneration,
                    accessibilityIdentifier: viewModel.canRetryGeneration
                        ? "learning_deck.reader.retry_generation"
                        : "learning_deck.reader.reconnect"
                ) {
                    viewModel.retryAfterViewerFailure()
                }
                    .padding(.top, 4)
            } else {
                if viewModel.isResolvingViewer {
                    ProgressView()
                        .controlSize(.large)
                        .tint(Color.brandPrimary)
                        .accessibilityIdentifier("learning_deck.reader.generating")
                }
                Text(deck.displayTitle)
                    .font(.appHeadline)
                    .foregroundStyle(Color.onSurface)
                    .lineLimit(2)
                Text(viewModel.generationStatusLabel)
                    .font(.appBodyCompact.weight(.semibold))
                    .foregroundStyle(Color.onSurface)
                if let note = viewModel.generationNote {
                    Text(note)
                        .font(.appCaption)
                        .foregroundStyle(Color.onSurfaceSecondary)
                }
                if viewModel.isStatusObservationPaused {
                    pillButton(
                        "Refresh status",
                        accessibilityIdentifier: "learning_deck.reader.refresh_status"
                    ) {
                        viewModel.retryViewerResolution()
                    }
                        .padding(.top, 4)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .padding(.trailing, layout.deckInsets.trailing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            switch layout.chromePlacement {
            case .sideStatusGutter(let gutter):
                closeButton
                    .placedInSideStatusGutter(gutter)
            case .topOverlay(let topPadding, _):
                closeButton
                    .padding(.leading, Spacing.appHorizontalMargin)
                    .padding(.top, topPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    // MARK: - Chrome

    @ViewBuilder
    private func readerChrome(
        isLandscape: Bool,
        placement: LearningDeckChromePlacement
    ) -> some View {
        switch placement {
        case .sideStatusGutter(let gutter):
            sideStatusGutterChrome(gutter: gutter, isLandscape: isLandscape)
        case .topOverlay(let leadingAndCenterTopPadding, let trailingTopPadding):
            topOverlayChrome(
                isLandscape: isLandscape,
                leadingAndCenterTopPadding: leadingAndCenterTopPadding,
                trailingTopPadding: trailingTopPadding
            )
        }
    }

    private func sideStatusGutterChrome(
        gutter: SideStatusGutter,
        isLandscape: Bool
    ) -> some View {
        VStack(spacing: 12) {
            closeButton
            if webController.phase == .loaded {
                gutterActionButton("square.grid.2x2", label: "Slide overview") {
                    webController.toggleOverview()
                }
            }
            if isLandscape {
                gutterActionButton("bubble.left.and.text.bubble.right", label: "Open chat") {
                    showLandscapeChat = true
                }
            }
            if let progress = slideProgress {
                gutterProgressPill(progress)
            }
        }
        .placedInSideStatusGutter(gutter)
    }

    private func topOverlayChrome(
        isLandscape: Bool,
        leadingAndCenterTopPadding: CGFloat,
        trailingTopPadding: CGFloat
    ) -> some View {
        let horizontalInset = isLandscape
            ? max(
                containerMetrics.safeAreaInsets.leading,
                LearningDeckReaderLayout.landscapeHorizontalSafeReserve
            ) + Spacing.appHorizontalMargin
            : Spacing.appHorizontalMargin

        return ZStack(alignment: .top) {
            if let progress = slideProgress {
                progressPill(progress)
                    .padding(.top, leadingAndCenterTopPadding + 6)
            }

            HStack(alignment: .top, spacing: 8) {
                closeButton
                    .padding(.top, leadingAndCenterTopPadding)
                Spacer(minLength: 8)
                if webController.phase == .loaded || isLandscape {
                    actionCluster(isLandscape: isLandscape)
                        .padding(.top, trailingTopPadding + 2)
                }
            }
            .padding(.horizontal, horizontalInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func gutterActionButton(
        _ systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        actionButton(systemName, label: label, action: action)
    }

    /// Compact slide count for the narrow status column.
    private func gutterProgressPill(_ progress: (current: Int, total: Int, fraction: Double)) -> some View {
        Text("\(progress.current)/\(progress.total)")
            .font(.editorialTimeColumn)
            .foregroundStyle(Color.onSurfaceSecondary)
            .animation(AppMotion.subtle, value: progress.current)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Slide \(progress.current) of \(progress.total)")
    }

    private var closeButton: some View {
        Button {
            if let onClose {
                onClose()
            } else {
                dismiss()
            }
        } label: {
            Image(systemName: "xmark")
                .font(.appSymbol(size: 17, weight: .semibold))
                .foregroundStyle(Color.onSurface)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("learning_deck.reader.close")
    }

    private func actionCluster(isLandscape: Bool) -> some View {
        HStack(spacing: 4) {
            if webController.phase == .loaded {
                actionButton("square.grid.2x2", label: "Slide overview") {
                    webController.toggleOverview()
                }
            }
            if isLandscape {
                actionButton("bubble.left.and.text.bubble.right", label: "Open chat") {
                    showLandscapeChat = true
                }
            }
        }
    }

    private func actionButton(
        _ systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.appSymbol(size: 16, weight: .medium))
                .foregroundStyle(Color.onSurface)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func progressPill(_ progress: (current: Int, total: Int, fraction: Double)) -> some View {
        Text("\(progress.current) / \(progress.total)")
            .font(.editorialTimeColumn)
            .foregroundStyle(Color.onSurfaceSecondary)
            .animation(AppMotion.subtle, value: progress.current)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Slide \(progress.current) of \(progress.total)")
    }

    private func pillButton(
        _ title: String,
        isEnabled: Bool = true,
        accessibilityIdentifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.appBodyCompact.weight(.semibold))
                .foregroundStyle(Color.onSurface)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .learningDeckReaderCapsuleSurface(tint: Color.surfacePrimary, isEnabled: true)
                .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.6)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    // MARK: - Derived state

    private var slideProgress: (current: Int, total: Int, fraction: Double)? {
        let context = viewModel.currentSlideContext
        guard let total = context.totalSlides, total > 0 else { return nil }
        let current = min((context.horizontalIndex ?? 0) + 1, total)
        return (current, total, Double(current) / Double(total))
    }

    private var slideAccessibilityValue: String {
        let context = viewModel.currentSlideContext
        guard context.horizontalIndex != nil || context.verticalIndex != nil else { return "" }
        let horizontal = (context.horizontalIndex ?? 0) + 1
        var label = "Slide \(horizontal)"
        if let vertical = context.verticalIndex, vertical > 0 {
            label += ".\(vertical + 1)"
        }
        if let total = context.totalSlides, total > 0 {
            label += " of \(total)"
        }
        if let title = context.title, !title.isEmpty {
            label += ", \(title)"
        }
        return label
    }
}

/// Phones decide by size class: compact height is landscape, and the keyboard
/// never changes that. The open iPhone Duo display is regular in both
/// directions whichever way it is held, so there the reader's own shape
/// decides, measured with the keyboard ignored.
func learningDeckUsesLandscapeLayout(
    horizontal: UserInterfaceSizeClass?,
    vertical: UserInterfaceSizeClass?,
    keyboardIndependentSize: CGSize
) -> Bool {
    if vertical == .compact { return true }
    guard horizontal == .regular, vertical == .regular,
          keyboardIndependentSize.width > 0, keyboardIndependentSize.height > 0 else { return false }
    return keyboardIndependentSize.width > keyboardIndependentSize.height
}
