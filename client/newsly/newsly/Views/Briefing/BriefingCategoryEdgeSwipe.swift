import SwiftUI
import UIKit

enum BriefingCategoryEdgeSwipeDirection: Equatable, Sendable {
    case previous
    case next
}

enum BriefingCategoryEdgeSwipePolicy {
    static let edgeZoneWidth: CGFloat = RowSwipeGeometry.categoryEdgeSwipeZoneWidth
    static let commitDistance: CGFloat = 56
    static let commitVelocity: CGFloat = 320

    /// Returns the adjacent News category key for an edge swipe, or `nil` when
    /// already at the first or last topic (never wraps and never crosses into
    /// Podcasts or Articles).
    static func targetLensKey(
        currentKey: String?,
        newsLensKeys: [String],
        direction: BriefingCategoryEdgeSwipeDirection
    ) -> String? {
        guard let currentKey,
              let index = newsLensKeys.firstIndex(of: currentKey) else {
            return nil
        }
        switch direction {
        case .previous:
            return index > 0 ? newsLensKeys[index - 1] : nil
        case .next:
            return index + 1 < newsLensKeys.count ? newsLensKeys[index + 1] : nil
        }
    }

    static func shouldBlockPagerEdgeDrag(
        startX: CGFloat,
        width: CGFloat,
        velocityX: CGFloat,
        velocityY: CGFloat,
        currentKey: String?,
        newsLensKeys: [String],
        edgeWidth: CGFloat = edgeZoneWidth
    ) -> Bool {
        guard abs(velocityX) > abs(velocityY) * 1.25,
              RowSwipeGeometry.isInEdgeZone(startX: startX, width: width, edgeWidth: edgeWidth) else {
            return false
        }
        let direction: BriefingCategoryEdgeSwipeDirection = velocityX > 0 ? .previous : .next
        return targetLensKey(
            currentKey: currentKey,
            newsLensKeys: newsLensKeys,
            direction: direction
        ) == nil
    }

    static func resolvedDirectSelectTarget(
        translationX: CGFloat,
        velocityX: CGFloat,
        currentKey: String?,
        newsLensKeys: [String]
    ) -> String? {
        let direction: BriefingCategoryEdgeSwipeDirection
        if translationX >= commitDistance || velocityX >= commitVelocity {
            direction = .previous
        } else if translationX <= -commitDistance || velocityX <= -commitVelocity {
            direction = .next
        } else {
            return nil
        }
        return targetLensKey(
            currentKey: currentKey,
            newsLensKeys: newsLensKeys,
            direction: direction
        )
    }
}

enum BriefingNewsEdgeSwipeMode {
    /// Inside `TabView(.page)`, edge drags with a neighboring News topic fall
    /// straight through to the native pager while boundary drags (first/last
    /// topic) are consumed here so they never wrap or slide into Podcasts.
    case pagerBoundaryBlock
    /// In column layouts without a pager (Open Duo), edge drags step directly
    /// to the adjacent News topic with the panel animation.
    case directSelect((String) -> Void)
}

extension View {
    func briefingNewsEdgeSwipe(
        isEnabled: Bool,
        mode: BriefingNewsEdgeSwipeMode,
        currentKey: String?,
        newsLensKeys: [String]
    ) -> some View {
        modifier(
            BriefingNewsEdgeSwipeModifier(
                isEnabled: isEnabled,
                mode: mode,
                currentKey: currentKey,
                newsLensKeys: newsLensKeys
            )
        )
    }
}

private struct BriefingNewsEdgeSwipeModifier: ViewModifier {
    let isEnabled: Bool
    let mode: BriefingNewsEdgeSwipeMode
    let currentKey: String?
    let newsLensKeys: [String]

    @State private var containerWidth: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                containerWidth = width
            }
            .gesture(
                BriefingNewsEdgeSwipeGesture(
                    isEnabled: isEnabled,
                    mode: mode,
                    containerWidth: containerWidth,
                    currentKey: currentKey,
                    newsLensKeys: newsLensKeys
                )
            )
    }
}

private struct BriefingNewsEdgeSwipeGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let mode: BriefingNewsEdgeSwipeMode
    let containerWidth: CGFloat
    let currentKey: String?
    let newsLensKeys: [String]

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(
            converter: converter,
            isEnabled: isEnabled,
            mode: mode,
            containerWidth: containerWidth,
            currentKey: currentKey,
            newsLensKeys: newsLensKeys
        )
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.converter = context.converter
        context.coordinator.isEnabled = isEnabled
        context.coordinator.mode = mode
        context.coordinator.containerWidth = containerWidth
        context.coordinator.currentKey = currentKey
        context.coordinator.newsLensKeys = newsLensKeys
    }

    func handleUIGestureRecognizerAction(
        _ recognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        guard recognizer.state == .ended else { return }
        guard case .directSelect(let onSelect) = context.coordinator.mode else { return }
        let translationX = recognizer.translation(in: recognizer.view).x
        let velocityX = recognizer.velocity(in: recognizer.view).x
        if let targetKey = BriefingCategoryEdgeSwipePolicy.resolvedDirectSelectTarget(
            translationX: translationX,
            velocityX: velocityX,
            currentKey: context.coordinator.currentKey,
            newsLensKeys: context.coordinator.newsLensKeys
        ) {
            onSelect(targetKey)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var converter: CoordinateSpaceConverter
        var isEnabled: Bool
        var mode: BriefingNewsEdgeSwipeMode
        var containerWidth: CGFloat
        var currentKey: String?
        var newsLensKeys: [String]
        private var touchStartX: CGFloat?

        init(
            converter: CoordinateSpaceConverter,
            isEnabled: Bool,
            mode: BriefingNewsEdgeSwipeMode,
            containerWidth: CGFloat,
            currentKey: String?,
            newsLensKeys: [String]
        ) {
            self.converter = converter
            self.isEnabled = isEnabled
            self.mode = mode
            self.containerWidth = containerWidth
            self.currentKey = currentKey
            self.newsLensKeys = newsLensKeys
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldReceive touch: UITouch
        ) -> Bool {
            guard isEnabled else {
                touchStartX = nil
                return false
            }
            touchStartX = converter.convert(globalPoint: touch.location(in: nil), to: .local).x
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled,
                  containerWidth > 0,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else {
                return false
            }
            let velocity = pan.velocity(in: view)
            let startX = touchStartX
                ?? (converter.localLocation.x - (converter.localTranslation?.x ?? 0))
            switch mode {
            case .pagerBoundaryBlock:
                return BriefingCategoryEdgeSwipePolicy.shouldBlockPagerEdgeDrag(
                    startX: startX,
                    width: containerWidth,
                    velocityX: velocity.x,
                    velocityY: velocity.y,
                    currentKey: currentKey,
                    newsLensKeys: newsLensKeys
                )
            case .directSelect:
                return abs(velocity.x) > abs(velocity.y) * 1.25
                    && RowSwipeGeometry.isInEdgeZone(
                        startX: startX,
                        width: containerWidth,
                        edgeWidth: BriefingCategoryEdgeSwipePolicy.edgeZoneWidth
                    )
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            isEnabled && (otherGestureRecognizer.view as? UIScrollView)?.isPagingEnabled == true
        }
    }
}
