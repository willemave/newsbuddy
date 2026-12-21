//
//  SwipeActionRow.swift
//  newsly
//
//  Standard iOS row-button swipe container for ScrollView-backed rows that sit
//  inside a horizontal pager or custom-scrolled list.
//

import Observation
import SwiftUI
import UIKit

enum RowSwipeEdgeSide: Equatable, Sendable {
    case leading
    case trailing
}

struct RowSwipeAction: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    let tint: Color
    var accessibilityIdentifier: String? = nil
    let perform: () -> Void
}

struct RowSwipeEdge {
    /// Outermost-first: index 0 hugs the row edge and is fired by a full swipe.
    let actions: [RowSwipeAction]
    let allowsFullSwipe: Bool

    static let none = RowSwipeEdge(actions: [], allowsFullSwipe: false)

    var isEmpty: Bool { actions.isEmpty }
    var primaryAction: RowSwipeAction? { actions.first }
}

enum RowSwipeRelease: Equatable, Sendable {
    case closed
    case open(RowSwipeEdgeSide)
    case commit(RowSwipeEdgeSide)
}

/// Pure geometry and threshold rules for standard iOS row swipe buttons.
enum RowSwipeGeometry {
    static let regularButtonWidth: CGFloat = 74
    static let compactButtonWidth: CGFloat = 56
    static let openFractionThreshold: CGFloat = 0.42
    static let flickVelocityThreshold: CGFloat = 350
    static let flickMinimumTravel: CGFloat = 24
    static let fullSwipeRowFraction: CGFloat = 0.48
    static let fullSwipeExtraTravel: CGFloat = 44
    static let rubberBandFactor: CGFloat = 0.25

    static func buttonWidth(isCompact: Bool) -> CGFloat {
        isCompact ? compactButtonWidth : regularButtonWidth
    }

    static func trayWidth(actionCount: Int, isCompact: Bool) -> CGFloat {
        guard actionCount > 0 else { return 0 }
        return CGFloat(actionCount) * buttonWidth(isCompact: isCompact)
    }

    static func fullSwipeThreshold(rowWidth: CGFloat, trayWidth: CGFloat) -> CGFloat {
        guard trayWidth > 0 else { return .infinity }
        let proportional = rowWidth > 0 ? rowWidth * fullSwipeRowFraction : 0
        return max(proportional, trayWidth + fullSwipeExtraTravel)
    }

    /// Computes the horizontal row offset during an active pan gesture.
    static func dragOffset(
        startOffset: CGFloat,
        translationX: CGFloat,
        leadingTrayWidth: CGFloat,
        leadingAllowsFullSwipe: Bool,
        trailingTrayWidth: CGFloat,
        trailingAllowsFullSwipe: Bool
    ) -> CGFloat {
        let raw = startOffset + translationX
        if raw > 0 {
            guard leadingTrayWidth > 0 else { return 0 }
            if leadingAllowsFullSwipe || raw <= leadingTrayWidth {
                return raw
            }
            return leadingTrayWidth + (raw - leadingTrayWidth) * rubberBandFactor
        }
        if raw < 0 {
            guard trailingTrayWidth > 0 else { return 0 }
            let magnitude = -raw
            if trailingAllowsFullSwipe || magnitude <= trailingTrayWidth {
                return raw
            }
            return -(trailingTrayWidth + (magnitude - trailingTrayWidth) * rubberBandFactor)
        }
        return 0
    }

    static func isFullSwipeArmed(
        offset: CGFloat,
        rowWidth: CGFloat,
        leadingTrayWidth: CGFloat,
        leadingAllowsFullSwipe: Bool,
        trailingTrayWidth: CGFloat,
        trailingAllowsFullSwipe: Bool
    ) -> Bool {
        if offset > 0, leadingAllowsFullSwipe, leadingTrayWidth > 0 {
            return offset >= fullSwipeThreshold(rowWidth: rowWidth, trayWidth: leadingTrayWidth)
        }
        if offset < 0, trailingAllowsFullSwipe, trailingTrayWidth > 0 {
            return -offset >= fullSwipeThreshold(rowWidth: rowWidth, trayWidth: trailingTrayWidth)
        }
        return false
    }

    /// Resolves whether releasing a drag closes the row, snaps an action tray open,
    /// or commits the outermost primary action via full swipe.
    static func resolveRelease(
        offset: CGFloat,
        velocityX: CGFloat,
        rowWidth: CGFloat,
        leadingTrayWidth: CGFloat,
        leadingAllowsFullSwipe: Bool,
        trailingTrayWidth: CGFloat,
        trailingAllowsFullSwipe: Bool
    ) -> RowSwipeRelease {
        if offset > 0, leadingTrayWidth > 0 {
            if leadingAllowsFullSwipe,
               offset >= fullSwipeThreshold(rowWidth: rowWidth, trayWidth: leadingTrayWidth) {
                return .commit(.leading)
            }
            if velocityX <= -flickVelocityThreshold {
                return .closed
            }
            if offset >= leadingTrayWidth * openFractionThreshold
                || (velocityX >= flickVelocityThreshold && offset >= flickMinimumTravel) {
                return .open(.leading)
            }
            return .closed
        }

        if offset < 0, trailingTrayWidth > 0 {
            let magnitude = -offset
            if trailingAllowsFullSwipe,
               magnitude >= fullSwipeThreshold(rowWidth: rowWidth, trayWidth: trailingTrayWidth) {
                return .commit(.trailing)
            }
            if velocityX >= flickVelocityThreshold {
                return .closed
            }
            if magnitude >= trailingTrayWidth * openFractionThreshold
                || (velocityX <= -flickVelocityThreshold && magnitude >= flickMinimumTravel) {
                return .open(.trailing)
            }
            return .closed
        }

        return .closed
    }
}

/// Ensures at most one row's swipe actions stay open at a time inside a list,
/// and closes any open tray when the list scrolls.
@MainActor
@Observable
final class RowSwipeCoordinator {
    private(set) var openRowID: AnyHashable?

    func markOpen(_ id: AnyHashable) {
        if openRowID != id {
            openRowID = id
        }
    }

    func close(_ id: AnyHashable) {
        if openRowID == id {
            openRowID = nil
        }
    }

    func closeAll() {
        if openRowID != nil {
            openRowID = nil
        }
    }
}

private struct RowSwipeCoordinatorKey: EnvironmentKey {
    static let defaultValue: RowSwipeCoordinator? = nil
}

extension EnvironmentValues {
    var rowSwipeCoordinator: RowSwipeCoordinator? {
        get { self[RowSwipeCoordinatorKey.self] }
        set { self[RowSwipeCoordinatorKey.self] = newValue }
    }
}

/// Wraps a list row with standard iOS edge-anchored swipe action buttons.
/// Passes `isSwipeActive` into `content` so rows can hide selection pills while swiped.
struct SwipeActionRow<Content: View>: View {
    let rowID: AnyHashable
    let leading: RowSwipeEdge
    let trailing: RowSwipeEdge
    @ViewBuilder let content: (_ isSwipeActive: Bool) -> Content

    @Environment(\.listRowDensity) private var rowDensity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.rowSwipeCoordinator) private var coordinator

    @State private var rowWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var dragStartOffset: CGFloat = 0
    @State private var openSide: RowSwipeEdgeSide?
    /// Tracks which edge's tray stays mounted through the close spring animation so
    /// neither the tray nor a selected row's pill pops on frame 0 of closing.
    @State private var activeSide: RowSwipeEdgeSide?
    @State private var isDragging = false
    @State private var isFullSwipeArmed = false
    @State private var fullSwipeHapticTrigger = 0

    private var isCompact: Bool { rowDensity == .compact }
    private var isSwipeActive: Bool { isDragging || openSide != nil || activeSide != nil || abs(offset) > 0.5 }
    private var leadingTrayWidth: CGFloat {
        RowSwipeGeometry.trayWidth(actionCount: leading.actions.count, isCompact: isCompact)
    }
    private var trailingTrayWidth: CGFloat {
        RowSwipeGeometry.trayWidth(actionCount: trailing.actions.count, isCompact: isCompact)
    }

    var body: some View {
        content(isSwipeActive)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surfacePrimary)
            .accessibilityHidden(openSide != nil && !isDragging)
            .overlay {
                if openSide != nil && !isDragging {
                    Button(action: closeAnimated) {
                        Color.clear
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close actions")
                }
            }
            .offset(x: offset)
            .background {
                if activeSide == .leading, !leading.isEmpty {
                    RowSwipeActionTray(
                        side: .leading,
                        actions: leading.actions,
                        revealedWidth: max(offset, 0),
                        isCompact: isCompact,
                        isFullSwipeArmed: isFullSwipeArmed,
                        onTrigger: trigger
                    )
                } else if activeSide == .trailing, !trailing.isEmpty {
                    RowSwipeActionTray(
                        side: .trailing,
                        actions: trailing.actions,
                        revealedWidth: max(-offset, 0),
                        isCompact: isCompact,
                        isFullSwipeArmed: isFullSwipeArmed,
                        onTrigger: trigger
                    )
                }
            }
            .gesture(
                RowSwipePanGesture(
                    hasLeading: !leading.isEmpty,
                    hasTrailing: !trailing.isEmpty,
                    isOpen: openSide != nil,
                    onBegan: handleDragBegan,
                    onChanged: handleDragChanged,
                    onEnded: handleDragEnded
                )
            )
            .clipped()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                rowWidth = width
            }
            .onChange(of: coordinator?.openRowID) { _, currentOpenID in
                guard currentOpenID != rowID,
                      openSide != nil || (!isDragging && (offset != 0 || activeSide != nil)) else {
                    return
                }
                closeAnimated()
            }
            .onChange(of: isCompact) { _, _ in
                guard !isDragging, let side = openSide else { return }
                let count = side == .leading ? leading.actions.count : trailing.actions.count
                reconcileOpenTray(actionCount: count, side: side)
            }
            .onChange(of: trailing.actions.map(\.id)) { _, ids in
                if !isDragging, openSide == .trailing {
                    reconcileOpenTray(actionCount: ids.count, side: .trailing)
                }
            }
            .onChange(of: leading.actions.map(\.id)) { _, ids in
                if !isDragging, openSide == .leading {
                    reconcileOpenTray(actionCount: ids.count, side: .leading)
                }
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: fullSwipeHapticTrigger)
    }

    private func handleDragBegan() {
        isDragging = true
        dragStartOffset = offset
        coordinator?.markOpen(rowID)
    }

    private func handleDragChanged(_ translationX: CGFloat) {
        let nextOffset = RowSwipeGeometry.dragOffset(
            startOffset: dragStartOffset,
            translationX: translationX,
            leadingTrayWidth: leadingTrayWidth,
            leadingAllowsFullSwipe: leading.allowsFullSwipe,
            trailingTrayWidth: trailingTrayWidth,
            trailingAllowsFullSwipe: trailing.allowsFullSwipe
        )
        if nextOffset > 0.5 {
            activeSide = .leading
        } else if nextOffset < -0.5 {
            activeSide = .trailing
        }
        let armed = RowSwipeGeometry.isFullSwipeArmed(
            offset: nextOffset,
            rowWidth: rowWidth,
            leadingTrayWidth: leadingTrayWidth,
            leadingAllowsFullSwipe: leading.allowsFullSwipe,
            trailingTrayWidth: trailingTrayWidth,
            trailingAllowsFullSwipe: trailing.allowsFullSwipe
        )
        if armed && !isFullSwipeArmed {
            fullSwipeHapticTrigger += 1
        }
        if armed != isFullSwipeArmed {
            withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.press)) {
                isFullSwipeArmed = armed
            }
        }
        offset = nextOffset
    }

    private func handleDragEnded(_ translationX: CGFloat, velocityX: CGFloat, cancelled: Bool) {
        isDragging = false
        let outcome: RowSwipeRelease
        if cancelled {
            outcome = .closed
        } else {
            let finalOffset = RowSwipeGeometry.dragOffset(
                startOffset: dragStartOffset,
                translationX: translationX,
                leadingTrayWidth: leadingTrayWidth,
                leadingAllowsFullSwipe: leading.allowsFullSwipe,
                trailingTrayWidth: trailingTrayWidth,
                trailingAllowsFullSwipe: trailing.allowsFullSwipe
            )
            outcome = RowSwipeGeometry.resolveRelease(
                offset: finalOffset,
                velocityX: velocityX,
                rowWidth: rowWidth,
                leadingTrayWidth: leadingTrayWidth,
                leadingAllowsFullSwipe: leading.allowsFullSwipe,
                trailingTrayWidth: trailingTrayWidth,
                trailingAllowsFullSwipe: trailing.allowsFullSwipe
            )
        }

        switch outcome {
        case .commit(let side):
            let primary = side == .leading ? leading.primaryAction : trailing.primaryAction
            closeAnimated()
            primary?.perform()
        case .open(let side):
            let target = side == .leading ? leadingTrayWidth : -trailingTrayWidth
            coordinator?.markOpen(rowID)
            activeSide = side
            withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.press)) {
                openSide = side
                isFullSwipeArmed = false
                offset = target
            }
        case .closed:
            closeAnimated()
        }
    }

    private func trigger(_ action: RowSwipeAction) {
        closeAnimated()
        action.perform()
    }

    private func closeAnimated() {
        coordinator?.close(rowID)
        withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.press)) {
            openSide = nil
            isFullSwipeArmed = false
            offset = 0
        } completion: {
            if !isDragging && openSide == nil && abs(offset) < 0.5 {
                activeSide = nil
            }
        }
    }

    private func reconcileOpenTray(actionCount: Int, side: RowSwipeEdgeSide) {
        guard actionCount > 0 else {
            closeAnimated()
            return
        }
        let targetWidth = RowSwipeGeometry.trayWidth(actionCount: actionCount, isCompact: isCompact)
        let targetOffset = side == .leading ? targetWidth : -targetWidth
        withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.press)) {
            offset = targetOffset
        }
    }
}

/// Square-cornered full-height swipe action tray behind a swiped row.
/// Leading lays actions outermost-first (left-to-right); trailing mirrors them
/// so index 0 always hugs the screen or pane edge.
struct RowSwipeActionTray: View {
    let side: RowSwipeEdgeSide
    let actions: [RowSwipeAction]
    let revealedWidth: CGFloat
    let isCompact: Bool
    let isFullSwipeArmed: Bool
    let onTrigger: (RowSwipeAction) -> Void

    private var orderedActions: [RowSwipeAction] {
        side == .leading ? actions : Array(actions.reversed())
    }

    var body: some View {
        HStack(spacing: 0) {
            if side == .trailing {
                Spacer(minLength: 0)
            }

            HStack(spacing: 0) {
                ForEach(orderedActions) { action in
                    let isPrimary = action.id == actions.first?.id
                    let width = buttonWidth(isPrimary: isPrimary)
                    let isVisible = width > 1
                    Button {
                        onTrigger(action)
                    } label: {
                        buttonLabel(for: action)
                            .frame(width: width)
                            .frame(maxHeight: .infinity)
                            .background(action.tint)
                            .clipped()
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(isVisible ? 1 : 0)
                    .allowsHitTesting(isVisible)
                    .accessibilityHidden(!isVisible)
                    .accessibilityLabel(action.title)
                    .accessibilityIdentifier(ifPresent: action.accessibilityIdentifier)
                }
            }
            .frame(width: max(revealedWidth, 0), alignment: side == .leading ? .leading : .trailing)
            .clipped()

            if side == .leading {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func buttonWidth(isPrimary: Bool) -> CGFloat {
        let clamped = max(revealedWidth, 0)
        guard !actions.isEmpty else { return 0 }
        if isFullSwipeArmed {
            return isPrimary ? clamped : 0
        }
        return clamped / CGFloat(actions.count)
    }

    @ViewBuilder
    private func buttonLabel(for action: RowSwipeAction) -> some View {
        if isCompact {
            Image(systemName: action.systemImage)
                .font(.appSymbol(size: 17, weight: .medium))
                .foregroundStyle(Color.white)
        } else {
            VStack(spacing: Spacing.xs) {
                Image(systemName: action.systemImage)
                    .font(.appSymbol(size: 17, weight: .medium))
                Text(action.title)
                    .font(.appFootnote.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, Spacing.xs)
        }
    }
}

/// Horizontal pan recognizer for row swipe trays. Always yields to vertical
/// scrolling, ignores closed drags toward an edge without actions, and wins over
/// a parent paging ScrollView (TabView `.page`) when an active swipe begins.
private struct RowSwipePanGesture: UIGestureRecognizerRepresentable {
    let hasLeading: Bool
    let hasTrailing: Bool
    let isOpen: Bool
    let onBegan: () -> Void
    let onChanged: (_ translationX: CGFloat) -> Void
    let onEnded: (_ translationX: CGFloat, _ velocityX: CGFloat, _ cancelled: Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(hasLeading: hasLeading, hasTrailing: hasTrailing, isOpen: isOpen)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.hasLeading = hasLeading
        context.coordinator.hasTrailing = hasTrailing
        context.coordinator.isOpen = isOpen
    }

    func handleUIGestureRecognizerAction(
        _ recognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        let translationX = recognizer.translation(in: recognizer.view).x
        let velocityX = recognizer.velocity(in: recognizer.view).x
        switch recognizer.state {
        case .began:
            onBegan()
            onChanged(translationX)
        case .changed:
            onChanged(translationX)
        case .ended:
            onEnded(translationX, velocityX, false)
        case .cancelled, .failed:
            onEnded(translationX, velocityX, true)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var hasLeading: Bool
        var hasTrailing: Bool
        var isOpen: Bool

        init(hasLeading: Bool, hasTrailing: Bool, isOpen: Bool) {
            self.hasLeading = hasLeading
            self.hasTrailing = hasTrailing
            self.isOpen = isOpen
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            guard abs(velocity.x) > abs(velocity.y) * 1.25 else { return false }
            if isOpen { return true }
            if velocity.x > 0 { return hasLeading }
            if velocity.x < 0 { return hasTrailing }
            return false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            (otherGestureRecognizer.view as? UIScrollView)?.isPagingEnabled == true
        }
    }
}
