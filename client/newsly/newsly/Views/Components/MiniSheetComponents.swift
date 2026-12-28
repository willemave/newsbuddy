//
//  MiniSheetComponents.swift
//  newsly
//

import SwiftUI

struct MiniSheetHeader: View {
    private let title: String
    private let titleAccessibilityIdentifier: String

    init(
        title: String,
        titleAccessibilityIdentifier: String
    ) {
        self.title = title
        self.titleAccessibilityIdentifier = titleAccessibilityIdentifier
    }

    var body: some View {
        Text(title)
            .font(.appTitle3)
            .foregroundStyle(Color.onSurface)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(titleAccessibilityIdentifier)
            .padding(.horizontal, Spacing.appHorizontalMargin)
            .padding(.top, 22)
            .padding(.bottom, 10)
    }
}

struct MiniSheetOptionRow: View {
    private let title: String
    private let subtitle: String
    private let badge: String?
    private let isDestructive: Bool
    private let disabled: Bool
    private let accessibilityIdentifier: String?
    private let action: () -> Void

    init(
        title: String,
        subtitle: String,
        badge: String? = nil,
        isDestructive: Bool = false,
        disabled: Bool = false,
        accessibilityIdentifier: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.isDestructive = isDestructive
        self.disabled = disabled
        self.accessibilityIdentifier = accessibilityIdentifier
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.sheetRowTitle)
                        .foregroundStyle(isDestructive ? Color.statusDestructive : Color.onSurface)
                        .multilineTextAlignment(.leading)

                    Text(subtitle)
                        .font(.sheetRowSubtitle)
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)

                if let badge {
                    Text(badge)
                        .font(.appFootnote.weight(.semibold))
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.surfaceTertiary, in: Capsule())
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .accessibilityIdentifier(ifPresent: accessibilityIdentifier)
    }
}

/// Content-fitted compact modal container shared by editorial action sheets.
/// Measures its natural content height so short sheets end cleanly below the
/// last control instead of leaving half a sheet empty, while keeping `.large`
/// available for accessibility text sizes or keyboard expansion. On the closed
/// iPhone Duo, iOS reserves the trailing status/camera column as a container
/// safe-area inset even on short sheets sitting below it; ignoring `.trailing`
/// while not at `.large` lets the sheet run full width without touching the
/// top-right cutout when expanded.
struct EditorialSheetContainer<Content: View>: View {
    private let fallbackHeight: CGFloat
    @ViewBuilder private let content: () -> Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var measuredContentHeight: CGFloat?
    @State private var selectedDetent: PresentationDetent

    init(
        fallbackHeight: CGFloat = 300,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.fallbackHeight = fallbackHeight
        self.content = content
        _selectedDetent = State(initialValue: .height(fallbackHeight))
    }

    private var compactDetent: PresentationDetent {
        .height(ceil(measuredContentHeight ?? fallbackHeight))
    }

    private var detents: Set<PresentationDetent> {
        dynamicTypeSize.isAccessibilitySize ? [.large] : [compactDetent, .large]
    }

    private var ignoresTrailingSafeArea: Bool {
        !dynamicTypeSize.isAccessibilitySize && selectedDetent != .large
    }

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    ceil(proxy.size.height)
                } action: { _, height in
                    guard height > 0, height != measuredContentHeight else { return }
                    let previousCompact = compactDetent
                    measuredContentHeight = height
                    if !dynamicTypeSize.isAccessibilitySize && selectedDetent == previousCompact {
                        selectedDetent = .height(height)
                    }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background(Color.surfacePrimary.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: ignoresTrailingSafeArea ? .trailing : [])
        .presentationDetents(detents, selection: $selectedDetent)
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .onChange(of: dynamicTypeSize.isAccessibilitySize, initial: true) { _, isAccessibility in
            selectedDetent = isAccessibility ? .large : compactDetent
        }
    }
}

/// Compact modal presentation for sheets that do not yet use `EditorialSheetContainer`.
struct EditorialSheetPresentationModifier: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let mediumDetent: PresentationDetent
    @State private var selectedDetent: PresentationDetent

    init(mediumDetent: PresentationDetent = .medium) {
        self.mediumDetent = mediumDetent
        _selectedDetent = State(initialValue: mediumDetent)
    }

    private var detents: Set<PresentationDetent> {
        dynamicTypeSize.isAccessibilitySize ? [.large] : [mediumDetent, .large]
    }

    private var ignoresTrailingSafeArea: Bool {
        !dynamicTypeSize.isAccessibilitySize && selectedDetent != .large
    }

    func body(content: Content) -> some View {
        content
            .ignoresSafeArea(.container, edges: ignoresTrailingSafeArea ? .trailing : [])
            .presentationDetents(detents, selection: $selectedDetent)
            .presentationContentInteraction(.scrolls)
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(24)
            .onChange(of: dynamicTypeSize.isAccessibilitySize) { _, isAccessibility in
                selectedDetent = isAccessibility ? .large : mediumDetent
            }
    }
}

extension View {
    func editorialSheetPresentation(mediumDetent: PresentationDetent = .medium) -> some View {
        modifier(EditorialSheetPresentationModifier(mediumDetent: mediumDetent))
    }
}
