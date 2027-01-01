//
//  NavigationInteractivePopEnabler.swift
//  newsly
//

import ObjectiveC
import SwiftUI
import UIKit

@MainActor
enum DetailSwipeTouchFilter {
    private static let excludedViews = NSHashTable<UIView>.weakObjects()

    static func registerExcludedView(_ view: UIView) {
        excludedViews.add(view)
    }

    static func unregisterExcludedView(_ view: UIView) {
        excludedViews.remove(view)
    }

    static func shouldIgnoreTouch(_ touch: UITouch) -> Bool {
        if isTouchingActiveTextSelection(touch.view) {
            return true
        }
        return isTouchingExcludedView(touch)
    }

    static func isTouchingActiveTextSelection(_ view: UIView?) -> Bool {
        var current = view
        while let candidate = current {
            if let textView = candidate as? UITextView, textView.selectedRange.length > 0 {
                return true
            }
            current = candidate.superview
        }
        return false
    }

    static func isPointInsideExcludedView(
        _ pointInWindow: CGPoint,
        in window: UIWindow?
    ) -> Bool {
        guard let window else { return false }
        for view in excludedViews.allObjects {
            guard view.window === window,
                  !view.isHidden,
                  view.alpha > 0.01,
                  !view.bounds.isEmpty else {
                continue
            }
            let localPoint = view.convert(pointInWindow, from: window)
            if view.bounds.contains(localPoint) {
                return true
            }
        }
        return false
    }

    private static func isTouchingExcludedView(_ touch: UITouch) -> Bool {
        guard let window = touch.window else { return false }
        return isPointInsideExcludedView(touch.location(in: window), in: window)
    }
}

extension View {
    /// Marks a horizontal interactive control (such as an audio scrubber track)
    /// so full-width detail swipe-back does not intercept drags started on it.
    func excludesDetailSwipeBack() -> some View {
        background { DetailSwipeExclusionAnchor() }
    }
}

private struct DetailSwipeExclusionAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> ExclusionView {
        ExclusionView()
    }

    func updateUIView(_ uiView: ExclusionView, context: Context) {}

    final class ExclusionView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                DetailSwipeTouchFilter.registerExcludedView(self)
            } else {
                DetailSwipeTouchFilter.unregisterExcludedView(self)
            }
        }
    }
}

/// Re-enables UIKit's standard interactive pop gestures (`interactivePopGestureRecognizer`
/// and iOS 26's full-width `interactiveContentPopGestureRecognizer`) for SwiftUI detail
/// views that hide the system navigation bar (`navigationBarBackButtonHidden` /
/// `.toolbar(.hidden, for: .navigationBar)`).
///
/// One coordinator attaches per `UINavigationController` and keys policies by the
/// stack's hosting `UIViewController` so stacked pushes ("More coverage"), cancelled
/// interactive drags, and non-detail screens (such as Briefing's root pager) never
/// leak or chain delegates. When the last detail screen leaves the stack, UIKit's
/// original delegates are restored verbatim.
struct NavigationInteractivePopBridge: UIViewControllerRepresentable {
    let allowsNativePop: Bool
    let onNativePopAvailabilityChange: (Bool) -> Void

    func makeCoordinator() -> Registration {
        Registration(onAvailabilityChange: onNativePopAvailabilityChange)
    }

    func makeUIViewController(context: Context) -> BridgeViewController {
        let controller = BridgeViewController()
        controller.onHierarchyChange = { [weak registration = context.coordinator] vc in
            registration?.sync(from: vc)
        }
        context.coordinator.allowsNativePop = allowsNativePop
        return controller
    }

    func updateUIViewController(_ uiViewController: BridgeViewController, context: Context) {
        context.coordinator.allowsNativePop = allowsNativePop
        context.coordinator.onAvailabilityChange = onNativePopAvailabilityChange
        context.coordinator.sync(from: uiViewController)
    }

    static func dismantleUIViewController(_ uiViewController: BridgeViewController, coordinator: Registration) {
        coordinator.unregister()
    }

    final class BridgeViewController: UIViewController {
        var onHierarchyChange: ((UIViewController) -> Void)?

        override func loadView() {
            let emptyView = UIView()
            emptyView.isUserInteractionEnabled = false
            emptyView.backgroundColor = .clear
            view = emptyView
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            onHierarchyChange?(self)
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            onHierarchyChange?(self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onHierarchyChange?(self)
        }
    }

    @MainActor
    final class Registration {
        var allowsNativePop = false
        var onAvailabilityChange: (Bool) -> Void
        private weak var coordinator: NavigationInteractivePopCoordinator?
        private weak var registeredHost: UIViewController?
        private let token = UUID()
        private var lastAllowsNativePop: Bool?
        private var lastReportedAvailability: Bool?

        init(onAvailabilityChange: @escaping (Bool) -> Void) {
            self.onAvailabilityChange = onAvailabilityChange
        }

        func sync(from viewController: UIViewController) {
            guard let nav = viewController.navigationController,
                  let host = Self.stackViewController(for: viewController, in: nav) else {
                unregister()
                reportAvailability(false)
                return
            }

            let allows = self.allowsNativePop
            let canPopNatively = allows && nav.viewControllers.count > 1
            if registeredHost === host,
               let coordinator,
               lastAllowsNativePop == allows,
               lastReportedAvailability == canPopNatively {
                // Re-assert delegates in case UIKit/SwiftUI reset them across
                // appear or cancelled-transition lifecycles.
                coordinator.ensureDelegatesInstalled()
                return
            }

            let navCoordinator = NavigationInteractivePopCoordinator.attach(to: nav)
            if registeredHost !== host || coordinator !== navCoordinator {
                unregister()
                registeredHost = host
                coordinator = navCoordinator
            }
            lastAllowsNativePop = allows
            navCoordinator.setPolicy(allows, for: host, token: token)
            reportAvailability(canPopNatively)
        }

        func unregister() {
            if let coordinator {
                if let host = registeredHost {
                    coordinator.clearPolicy(for: host, token: token)
                } else {
                    // The popped host may have deallocated before dismantle ran.
                    coordinator.restoreDelegatesIfEmpty()
                }
            }
            registeredHost = nil
            coordinator = nil
            lastAllowsNativePop = nil
        }

        private func reportAvailability(_ available: Bool) {
            guard lastReportedAvailability != available else { return }
            lastReportedAvailability = available
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastReportedAvailability == available else { return }
                self.onAvailabilityChange(available)
            }
        }

        private static func stackViewController(
            for viewController: UIViewController,
            in navigationController: UINavigationController
        ) -> UIViewController? {
            var current: UIViewController? = viewController
            while let candidate = current {
                if candidate.parent === navigationController {
                    return candidate
                }
                current = candidate.parent
            }
            return nil
        }
    }
}

@MainActor
final class NavigationInteractivePopCoordinator: NSObject, UIGestureRecognizerDelegate {
    private static var associatedObjectKey: UInt8 = 0

    private final class PolicyEntry {
        let token: UUID
        let allowsNativePop: Bool

        init(token: UUID, allowsNativePop: Bool) {
            self.token = token
            self.allowsNativePop = allowsNativePop
        }
    }

    private weak var navigationController: UINavigationController?
    private weak var originalEdgeDelegate: (any UIGestureRecognizerDelegate)?
    private weak var originalContentDelegate: (any UIGestureRecognizerDelegate)?
    private let policies = NSMapTable<UIViewController, PolicyEntry>.weakToStrongObjects()

    private init(navigationController: UINavigationController) {
        self.navigationController = navigationController
        super.init()
        installDelegates(on: navigationController)
    }

    static func attach(to navigationController: UINavigationController) -> NavigationInteractivePopCoordinator {
        if let existing = objc_getAssociatedObject(
            navigationController,
            &Self.associatedObjectKey
        ) as? NavigationInteractivePopCoordinator {
            existing.installDelegates(on: navigationController)
            return existing
        }
        let coordinator = NavigationInteractivePopCoordinator(navigationController: navigationController)
        objc_setAssociatedObject(
            navigationController,
            &Self.associatedObjectKey,
            coordinator,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        return coordinator
    }

    func setPolicy(_ allowsNativePop: Bool, for host: UIViewController, token: UUID) {
        policies.setObject(PolicyEntry(token: token, allowsNativePop: allowsNativePop), forKey: host)
        ensureDelegatesInstalled()
    }

    func clearPolicy(for host: UIViewController, token: UUID) {
        guard policies.object(forKey: host)?.token == token else { return }
        policies.removeObject(forKey: host)
        restoreDelegatesIfEmpty()
    }

    func ensureDelegatesInstalled() {
        guard let navigationController else { return }
        installDelegates(on: navigationController)
    }

    func restoreDelegatesIfEmpty() {
        guard policies.keyEnumerator().nextObject() == nil,
              let navigationController else {
            return
        }
        restoreDelegates(on: navigationController)
    }

    private func installDelegates(on navigationController: UINavigationController) {
        if let edge = navigationController.interactivePopGestureRecognizer {
            if edge.delegate !== self {
                originalEdgeDelegate = edge.delegate
                edge.delegate = self
            }
            if !edge.isEnabled {
                edge.isEnabled = true
            }
        }
        if let content = navigationController.interactiveContentPopGestureRecognizer {
            if content.delegate !== self {
                originalContentDelegate = content.delegate
                content.delegate = self
            }
            if !content.isEnabled {
                content.isEnabled = true
            }
        }
    }

    private func restoreDelegates(on navigationController: UINavigationController) {
        if let edge = navigationController.interactivePopGestureRecognizer, edge.delegate === self {
            edge.delegate = originalEdgeDelegate
        }
        if let content = navigationController.interactiveContentPopGestureRecognizer, content.delegate === self {
            content.delegate = originalContentDelegate
        }
    }

    private func activePolicy() -> Bool? {
        guard let top = navigationController?.topViewController else { return nil }
        return policies.object(forKey: top)?.allowsNativePop
    }

    private func originalDelegate(
        for gestureRecognizer: UIGestureRecognizer
    ) -> (any UIGestureRecognizerDelegate)? {
        if gestureRecognizer === navigationController?.interactivePopGestureRecognizer {
            return originalEdgeDelegate
        }
        if gestureRecognizer === navigationController?.interactiveContentPopGestureRecognizer {
            return originalContentDelegate
        }
        return nil
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        guard let policy = activePolicy() else {
            return originalDelegate(for: gestureRecognizer)?
                .gestureRecognizer?(gestureRecognizer, shouldReceive: touch) ?? true
        }
        guard policy,
              let nav = navigationController,
              nav.viewControllers.count > 1,
              nav.transitionCoordinator == nil else {
            return false
        }
        return !DetailSwipeTouchFilter.shouldIgnoreTouch(touch)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let policy = activePolicy() else {
            return originalDelegate(for: gestureRecognizer)?
                .gestureRecognizerShouldBegin?(gestureRecognizer) ?? true
        }
        guard policy,
              let nav = navigationController,
              nav.viewControllers.count > 1,
              nav.transitionCoordinator == nil else {
            return false
        }
        if let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view {
            let velocity = pan.velocity(in: view)
            if velocity != .zero {
                return velocity.x > 0
                    && abs(velocity.x) > abs(velocity.y) * DetailSwipePolicy.horizontalToVerticalRatio
            }
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard activePolicy() != nil else {
            return originalDelegate(for: gestureRecognizer)?
                .gestureRecognizer?(
                    gestureRecognizer,
                    shouldRecognizeSimultaneouslyWith: otherGestureRecognizer
                ) ?? false
        }
        return false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard activePolicy() != nil else {
            return originalDelegate(for: gestureRecognizer)?
                .gestureRecognizer?(
                    gestureRecognizer,
                    shouldRequireFailureOf: otherGestureRecognizer
                ) ?? false
        }
        return false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let policy = activePolicy() else {
            return originalDelegate(for: gestureRecognizer)?
                .gestureRecognizer?(
                    gestureRecognizer,
                    shouldBeRequiredToFailBy: otherGestureRecognizer
                ) ?? false
        }
        guard policy,
              otherGestureRecognizer is UIPanGestureRecognizer,
              let scrollView = otherGestureRecognizer.view as? UIScrollView else {
            return false
        }
        return scrollView.contentOffset.x <= -scrollView.adjustedContentInset.left + 1
    }
}
