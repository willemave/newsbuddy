//
//  ContentDetailSwipeOverlay.swift
//  newsly
//

import SwiftUI
import UIKit
import os.log

enum DetailSwipeOrigin: String {
    case leadingEdge
    case trailingEdge
}

enum DetailSwipeAction: Equatable {
    case ignore
    case dismiss
    case next
}

enum DetailSwipePolicy {
    static let horizontalToVerticalRatio: CGFloat = 1.25
    private static let trailingPreviewThreshold: CGFloat = 20
    private static let dismissMinDistanceThreshold: CGFloat = 72
    private static let dismissMaxDistanceThreshold: CGFloat = 100
    private static let dismissWidthFraction: CGFloat = 0.30
    private static let nextDistanceThreshold: CGFloat = 80
    private static let flickVelocityThreshold: CGFloat = 450
    private static let flickMinimumTravel: CGFloat = 24

    static func origin(
        startX: CGFloat,
        viewportWidth: CGFloat,
        edgeWidth: CGFloat,
        canDismiss: Bool,
        canGoNext: Bool
    ) -> DetailSwipeOrigin? {
        guard viewportWidth > 0, startX >= 0, startX <= viewportWidth else { return nil }
        if canDismiss && startX <= edgeWidth {
            return .leadingEdge
        }
        if canGoNext && startX >= viewportWidth - edgeWidth {
            return .trailingEdge
        }
        if canDismiss {
            return .leadingEdge
        }
        return nil
    }

    static func shouldBeginPan(
        origin: DetailSwipeOrigin,
        velocity: CGPoint,
        canDismiss: Bool,
        canGoNext: Bool
    ) -> Bool {
        guard abs(velocity.x) > abs(velocity.y) * horizontalToVerticalRatio else {
            return false
        }
        switch origin {
        case .leadingEdge:
            return canDismiss && velocity.x > 0
        case .trailingEdge:
            return canGoNext && velocity.x < 0
        }
    }

    static func commitDistanceThreshold(
        origin: DetailSwipeOrigin,
        viewportWidth: CGFloat
    ) -> CGFloat {
        switch origin {
        case .leadingEdge:
            return min(
                max(viewportWidth * dismissWidthFraction, dismissMinDistanceThreshold),
                dismissMaxDistanceThreshold
            )
        case .trailingEdge:
            return nextDistanceThreshold
        }
    }

    static func dragOffset(
        origin: DetailSwipeOrigin,
        translationX: CGFloat,
        currentIndex: Int,
        itemCount: Int,
        canDismiss: Bool = true
    ) -> CGFloat? {
        switch origin {
        case .leadingEdge where canDismiss && translationX > 0:
            return translationX
        case .trailingEdge where currentIndex < itemCount - 1 && translationX < -trailingPreviewThreshold:
            return translationX * 0.6
        default:
            return nil
        }
    }

    static func endAction(
        origin: DetailSwipeOrigin,
        translationX: CGFloat,
        velocityX: CGFloat = 0,
        viewportWidth: CGFloat = 390,
        currentIndex: Int,
        itemCount: Int,
        canDismiss: Bool = true,
        cancelled: Bool = false
    ) -> DetailSwipeAction {
        guard !cancelled else { return .ignore }

        let distanceThreshold = commitDistanceThreshold(origin: origin, viewportWidth: viewportWidth)
        switch origin {
        case .leadingEdge where canDismiss:
            let isDistanceCommit = translationX >= distanceThreshold && velocityX >= -flickVelocityThreshold
            let isVelocityCommit = velocityX >= flickVelocityThreshold && translationX >= flickMinimumTravel
            return (isDistanceCommit || isVelocityCommit) ? .dismiss : .ignore
        case .trailingEdge where currentIndex < itemCount - 1:
            let isDistanceCommit = translationX <= -distanceThreshold && velocityX <= flickVelocityThreshold
            let isVelocityCommit = velocityX <= -flickVelocityThreshold && translationX <= -flickMinimumTravel
            return (isDistanceCommit || isVelocityCommit) ? .next : .ignore
        default:
            return .ignore
        }
    }
}

struct ContentDetailSwipeContainer<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let currentIndex: Int
    let contentIds: [Int]
    let surfaceName: String
    let edgeWidth: CGFloat
    /// False for Open Duo pane roots (including upright Knowledge whose stack
    /// root is the wide-only interstitial) so they use fallback slide-off or
    /// stay fixed instead of revealing an interstitial underneath.
    let allowsNativeInteractivePop: Bool
    /// Nil where the detail has nothing to return to (the open display's
    /// side-by-side pane root), so a leading-edge swipe does nothing there.
    let onDismiss: (() -> Void)?
    let onNext: () -> Void
    let content: Content

    @State private var viewportWidth: CGFloat = 0
    @State private var offsetX: CGFloat = 0
    @State private var isCompletingSwipe = false
    @State private var didTriggerHaptic = false
    @State private var thresholdFeedbackTrigger = 0
    @State private var completionFeedbackTrigger = 0
    @State private var usesNativeInteractivePop = false

    private var canDismiss: Bool { onDismiss != nil }
    private var canGoNext: Bool { currentIndex < contentIds.count - 1 }
    private var handlesFallbackDismiss: Bool { canDismiss && !usesNativeInteractivePop }

    init(
        currentIndex: Int,
        contentIds: [Int],
        surfaceName: String,
        edgeWidth: CGFloat,
        allowsNativeInteractivePop: Bool = true,
        onDismiss: (() -> Void)?,
        onNext: @escaping () -> Void = {},
        @ViewBuilder content: () -> Content
    ) {
        self.currentIndex = currentIndex
        self.contentIds = contentIds
        self.surfaceName = surfaceName
        self.edgeWidth = edgeWidth
        self.allowsNativeInteractivePop = allowsNativeInteractivePop
        self.onDismiss = onDismiss
        self.onNext = onNext
        self.content = content()
    }

    var body: some View {
        // Stationary outer container owns geometry and gesture recognition so
        // `.local` coordinates stay fixed while the inner content slides.
        ZStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.surfacePrimary.ignoresSafeArea())
                .overlay(alignment: .trailing) {
                    if !isCompletingSwipe && offsetX < -30 && canGoNext {
                        nextSwipeIndicator(progress: min(1.0, abs(offsetX) / 100))
                    }
                }
                .shadow(
                    color: Color.black.opacity(offsetX > 0 ? 0.08 : 0),
                    radius: 12,
                    x: -4,
                    y: 0
                )
                .offset(x: offsetX)
                .allowsHitTesting(!isCompletingSwipe)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            NavigationInteractivePopBridge(
                allowsNativePop: canDismiss && allowsNativeInteractivePop,
                onNativePopAvailabilityChange: { isAvailable in
                    if usesNativeInteractivePop != isAvailable {
                        usesNativeInteractivePop = isAvailable
                    }
                }
            )
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            viewportWidth = width
        }
        .gesture(
            DetailEdgePanGesture(
                edgeWidth: edgeWidth,
                viewportWidth: viewportWidth,
                canDismiss: handlesFallbackDismiss && !isCompletingSwipe,
                canGoNext: canGoNext && !isCompletingSwipe,
                onBegan: handleDragBegan,
                onChanged: handleDragChanged,
                onEnded: handleDragEnded
            )
        )
        .onDisappear {
            resetSwipeStateWithoutAnimation()
        }
        .sensoryFeedback(.impact(weight: .light), trigger: thresholdFeedbackTrigger)
        .sensoryFeedback(.impact(weight: .medium), trigger: completionFeedbackTrigger)
    }

    private func handleDragBegan() {
        guard !isCompletingSwipe else { return }
        didTriggerHaptic = false
    }

    private func handleDragChanged(_ origin: DetailSwipeOrigin, translation: CGPoint) {
        guard !isCompletingSwipe else { return }
        let newOffset = DetailSwipePolicy.dragOffset(
            origin: origin,
            translationX: translation.x,
            currentIndex: currentIndex,
            itemCount: contentIds.count,
            canDismiss: handlesFallbackDismiss
        ) ?? 0
        offsetX = newOffset

        let hapticThreshold = DetailSwipePolicy.commitDistanceThreshold(
            origin: origin,
            viewportWidth: effectiveViewportWidth
        )
        if newOffset == 0 {
            didTriggerHaptic = false
        } else if abs(translation.x) >= hapticThreshold && !didTriggerHaptic {
            thresholdFeedbackTrigger += 1
            didTriggerHaptic = true
        }
    }

    private func handleDragEnded(
        _ origin: DetailSwipeOrigin,
        translation: CGPoint,
        velocity: CGPoint,
        cancelled: Bool
    ) {
        guard !isCompletingSwipe else { return }

        let width = effectiveViewportWidth
        let action = DetailSwipePolicy.endAction(
            origin: origin,
            translationX: translation.x,
            velocityX: velocity.x,
            viewportWidth: width,
            currentIndex: currentIndex,
            itemCount: contentIds.count,
            canDismiss: handlesFallbackDismiss,
            cancelled: cancelled
        )

        switch action {
        case .dismiss:
            completeSwipe(
                decision: "dismiss",
                origin: origin,
                translation: translation,
                targetOffset: width,
                resetsAfterCompletion: false
            ) {
                onDismiss?()
            }
        case .next:
            completeSwipe(
                decision: "next",
                origin: origin,
                translation: translation,
                targetOffset: -width,
                resetsAfterCompletion: true
            ) {
                onNext()
            }
        case .ignore:
            if offsetX != 0 {
                logSwipeDecision("snap_back", origin: origin, translation: translation)
            }
            didTriggerHaptic = false
            withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.press)) {
                offsetX = 0
            }
        }
    }

    private var effectiveViewportWidth: CGFloat {
        viewportWidth > 0 ? viewportWidth : 390
    }

    private func completeSwipe(
        decision: String,
        origin: DetailSwipeOrigin,
        translation: CGPoint,
        targetOffset: CGFloat,
        resetsAfterCompletion: Bool,
        action: @escaping () -> Void
    ) {
        logSwipeDecision(decision, origin: origin, translation: translation)
        completionFeedbackTrigger += 1
        isCompletingSwipe = true
        didTriggerHaptic = false

        withAnimation(
            AppMotion.respectingReduceMotion(reduceMotion, AppMotion.subtle),
            completionCriteria: .logicallyComplete
        ) {
            offsetX = targetOffset
        } completion: {
            action()
            if resetsAfterCompletion {
                resetSwipeStateWithoutAnimation()
            }
        }
    }

    private func resetSwipeStateWithoutAnimation() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isCompletingSwipe = false
            offsetX = 0
            didTriggerHaptic = false
        }
    }

    private func logSwipeDecision(
        _ decision: String,
        origin: DetailSwipeOrigin,
        translation: CGPoint
    ) {
        detailSwipeLogger.info(
            "[DetailSwipe] decision=\(decision, privacy: .public) surface=\(surfaceName, privacy: .public) contentId=\(contentIdLogValue, privacy: .public) index=\(currentIndex, privacy: .public) idsCount=\(contentIds.count, privacy: .public) origin=\(origin.rawValue, privacy: .public) translationX=\(Int(translation.x), privacy: .public) translationY=\(Int(translation.y), privacy: .public) edgeWidth=\(Int(edgeWidth), privacy: .public)"
        )
    }

    private var contentIdLogValue: String {
        guard currentIndex >= 0, currentIndex < contentIds.count else {
            return "nil"
        }
        return String(contentIds[currentIndex])
    }

    @ViewBuilder
    private func nextSwipeIndicator(progress: CGFloat) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.appSymbol(size: 24, weight: .semibold))
                    .foregroundColor(Color.surfacePrimary)
                    .frame(width: 44, height: 44)
                    .background(
                        Circle()
                            .fill(Color.brandPrimary.opacity(0.9))
                    )
                    .scaleEffect(0.8 + (progress * 0.4))
                    .opacity(Double(progress))
                    .padding(.horizontal, 8)
            }
            Spacer()
        }
    }
}

/// Horizontal pan recognizer for trailing-edge next-item paging and fallback
/// dismiss on standalone detail hosts without a `NavigationStack` (Open Duo
/// upright beside the leading rail, `ArticleReaderView`).
///
/// Converts touches into this container's `.local` coordinate space, ignores
/// active text-selection handles and excluded horizontal controls (such as
/// audio scrubbers) in `shouldReceive`, yields to vertical scrolling, and wins
/// over child `UIScrollView`s once a horizontal swipe begins.
private struct DetailEdgePanGesture: UIGestureRecognizerRepresentable {
    let edgeWidth: CGFloat
    let viewportWidth: CGFloat
    let canDismiss: Bool
    let canGoNext: Bool
    let onBegan: () -> Void
    let onChanged: (_ origin: DetailSwipeOrigin, _ translation: CGPoint) -> Void
    let onEnded: (
        _ origin: DetailSwipeOrigin,
        _ translation: CGPoint,
        _ velocity: CGPoint,
        _ cancelled: Bool
    ) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(
            converter: converter,
            edgeWidth: edgeWidth,
            viewportWidth: viewportWidth,
            canDismiss: canDismiss,
            canGoNext: canGoNext
        )
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.isEnabled = canDismiss || canGoNext
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = canDismiss || canGoNext
        context.coordinator.converter = context.converter
        context.coordinator.edgeWidth = edgeWidth
        context.coordinator.viewportWidth = viewportWidth
        context.coordinator.canDismiss = canDismiss
        context.coordinator.canGoNext = canGoNext
    }

    func handleUIGestureRecognizerAction(
        _ recognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        guard let origin = context.coordinator.activeOrigin else { return }
        let translation = context.converter.localTranslation ?? recognizer.translation(in: recognizer.view)
        let velocity = context.converter.localVelocity ?? recognizer.velocity(in: recognizer.view)

        switch recognizer.state {
        case .began:
            onBegan()
            onChanged(origin, translation)
        case .changed:
            onChanged(origin, translation)
        case .ended:
            context.coordinator.activeOrigin = nil
            onEnded(origin, translation, velocity, false)
        case .cancelled, .failed:
            context.coordinator.activeOrigin = nil
            onEnded(origin, translation, velocity, true)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var converter: CoordinateSpaceConverter
        var edgeWidth: CGFloat
        var viewportWidth: CGFloat
        var canDismiss: Bool
        var canGoNext: Bool
        var activeOrigin: DetailSwipeOrigin?

        init(
            converter: CoordinateSpaceConverter,
            edgeWidth: CGFloat,
            viewportWidth: CGFloat,
            canDismiss: Bool,
            canGoNext: Bool
        ) {
            self.converter = converter
            self.edgeWidth = edgeWidth
            self.viewportWidth = viewportWidth
            self.canDismiss = canDismiss
            self.canGoNext = canGoNext
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldReceive touch: UITouch
        ) -> Bool {
            // Never clobber an active drag if a second finger or palm touches the screen.
            guard gestureRecognizer.state == .possible,
                  gestureRecognizer.numberOfTouches == 0 else {
                return false
            }
            if DetailSwipeTouchFilter.shouldIgnoreTouch(touch) {
                activeOrigin = nil
                return false
            }
            guard let view = gestureRecognizer.view else {
                activeOrigin = nil
                return false
            }
            let globalPoint = touch.location(in: view.window)
            let localPoint = converter.convert(globalPoint: globalPoint, to: .local)
            let width = viewportWidth > 0 ? viewportWidth : view.bounds.width
            let origin = DetailSwipePolicy.origin(
                startX: localPoint.x,
                viewportWidth: width,
                edgeWidth: edgeWidth,
                canDismiss: canDismiss,
                canGoNext: canGoNext
            )
            activeOrigin = origin
            return origin != nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let origin = activeOrigin else {
                return false
            }
            let velocity = converter.localVelocity ?? pan.velocity(in: pan.view)
            let allowed = DetailSwipePolicy.shouldBeginPan(
                origin: origin,
                velocity: velocity,
                canDismiss: canDismiss,
                canGoNext: canGoNext
            )
            if !allowed {
                activeOrigin = nil
            }
            return allowed
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard otherGestureRecognizer is UIPanGestureRecognizer,
                  let scrollView = otherGestureRecognizer.view as? UIScrollView else {
                return false
            }
            return scrollView.contentOffset.x <= -scrollView.adjustedContentInset.left + 1
        }
    }
}

private let detailSwipeLogger = Logger(subsystem: "com.newsly", category: "ContentDetailView")
