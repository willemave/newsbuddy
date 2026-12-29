//
//  MiniSheetComponents.swift
//  newsly
//

import SwiftUI

struct MiniSheetHeader: View {
    private let title: String
    private let titleAccessibilityIdentifier: String
    private let trailingActionTitle: String?
    private let trailingAction: (() -> Void)?

    init(
        title: String,
        titleAccessibilityIdentifier: String,
        trailingActionTitle: String? = nil,
        trailingAction: (() -> Void)? = nil
    ) {
        self.title = title
        self.titleAccessibilityIdentifier = titleAccessibilityIdentifier
        self.trailingActionTitle = trailingActionTitle
        self.trailingAction = trailingAction
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.appTitle3)
                .foregroundStyle(Color.onSurface)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(titleAccessibilityIdentifier)

            if let trailingActionTitle, let trailingAction {
                Button(trailingActionTitle, action: trailingAction)
                    .font(.appControl.weight(.semibold))
                    .foregroundStyle(Color.brandPrimary)
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, Spacing.appHorizontalMargin)
        .padding(.top, 22)
        .padding(.bottom, 10)
    }
}

struct MiniSheetOptionRow: View {
    private let title: String
    private let subtitle: String?
    private let isSelected: Bool
    private let isDestructive: Bool
    private let disabled: Bool
    private let accessibilityIdentifier: String?
    private let action: () -> Void

    init(
        title: String,
        subtitle: String? = nil,
        isSelected: Bool = false,
        isDestructive: Bool = false,
        disabled: Bool = false,
        accessibilityIdentifier: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.isSelected = isSelected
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

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.sheetRowSubtitle)
                            .foregroundStyle(Color.onSurfaceSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                }

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.appSymbol(size: 13, weight: .semibold))
                        .foregroundStyle(Color.brandPrimary)
                        .accessibilityHidden(true)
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

struct EditorialSheetPrimaryButton: View {
    let title: String
    var disabled: Bool = false
    var accessibilityIdentifier: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.appControl.weight(.semibold))
                .foregroundStyle(disabled ? Color.onSurfaceTertiary : Color.surfacePrimary)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(
                    disabled ? Color.surfaceTertiary : Color.brandPrimary,
                    in: RoundedRectangle(
                        cornerRadius: CornerRadius.control,
                        style: .continuous
                    )
                )
                .contentShape(
                    RoundedRectangle(
                        cornerRadius: CornerRadius.control,
                        style: .continuous
                    )
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityIdentifier(ifPresent: accessibilityIdentifier)
    }
}

struct EditorialSheetCancelButton: View {
    var title: String = "Cancel"
    var disabled: Bool = false
    var accessibilityIdentifier: String? = nil
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .font(.appSubheadline.weight(.medium))
            .foregroundStyle(Color.onSurfaceSecondary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .disabled(disabled)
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
    private let maxCompactHeight: CGFloat
    @ViewBuilder private let content: () -> Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var measuredContentHeight: CGFloat?
    @State private var selectedDetent: PresentationDetent

    init(
        fallbackHeight: CGFloat = 300,
        maxCompactHeight: CGFloat = 520,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.fallbackHeight = fallbackHeight
        self.maxCompactHeight = maxCompactHeight
        self.content = content
        _selectedDetent = State(initialValue: .height(fallbackHeight))
    }

    private var compactDetent: PresentationDetent {
        .height(min(ceil(measuredContentHeight ?? fallbackHeight), maxCompactHeight))
    }

    private var detents: Set<PresentationDetent> {
        dynamicTypeSize.isAccessibilitySize ? [.large] : [compactDetent, .large]
    }

    private var ignoresTrailingSafeArea: Bool {
        verticalSizeClass != .compact
            && !dynamicTypeSize.isAccessibilitySize
            && selectedDetent != .large
    }

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    ceil(proxy.size.height)
                } action: { _, height in
                    guard height > 0 else { return }
                    let clamped = min(height, maxCompactHeight)
                    guard clamped != measuredContentHeight else { return }
                    let previousCompact = compactDetent
                    measuredContentHeight = clamped
                    if !dynamicTypeSize.isAccessibilitySize && selectedDetent == previousCompact {
                        selectedDetent = .height(clamped)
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
