//
//  DesignTokens.swift
//  newsly
//
//  Design system tokens for consistent styling across the app.
//

import SwiftUI
import UIKit

// MARK: - Colors

extension Color {
    // Editorial surface colors - selected reader palette.
    static var surfacePrimary: Color {
        Color(UIColor.appSurfacePrimary)
    }
    static var surfaceSecondary: Color {
        Color(ReaderPalette.selectedUIColor(\.surfaceSecondary))
    }
    static var surfaceTertiary: Color {
        Color(ReaderPalette.selectedUIColor(\.surfaceTertiary))
    }
    static var surfaceContainer: Color {
        Color(ReaderPalette.selectedUIColor(\.surfaceContainer))
    }
    static var surfaceContainerHigh: Color {
        Color(ReaderPalette.selectedUIColor(\.surfaceContainerHigh))
    }
    static var surfaceContainerHighest: Color {
        Color(ReaderPalette.selectedUIColor(\.surfaceContainerHighest))
    }

    // Palette roles.
    // Primary: active controls, date labels, audio/play affordances.
    static var brandPrimary: Color {
        Color(UIColor.appAccent)
    }
    static var brandPrimaryStrong: Color {
        Color(ReaderPalette.selectedUIColor(\.brandPrimaryStrong))
    }
    // Secondary: metadata, sources, categories, informational emphasis.
    static var brandSecondary: Color {
        Color(UIColor.appSecondaryAccent)
    }
    // Tertiary: saved/read states, unread markers, quiet dividers.
    static var brandTertiary: Color {
        Color(UIColor.appTertiaryAccent)
    }
    // Chrome tint — the single brand accent (see UIColor.appChromeAccent).
    static var appChromeAccent: Color {
        Color(UIColor.appChromeAccent)
    }

    // Knowledge semantic type accents (Chat crimson, Deck emerald).
    static var knowledgeChatAccent: Color {
        Color(ReaderPalette.selectedUIColor(\.knowledgeChatAccent))
    }
    static var knowledgeDeckAccent: Color {
        Color(ReaderPalette.selectedUIColor(\.knowledgeDeckAccent))
    }

    // Editorial text colors.
    static var onSurface: Color {
        Color(UIColor.appOnSurface)
    }
    static var readerBodyText: Color {
        Color(UIColor.appReaderBodyText)
    }
    static var onSurfaceSecondary: Color {
        Color(UIColor.appOnSurfaceSecondary)
    }
    static var onSurfaceTertiary: Color {
        Color(UIColor.appOnSurfaceTertiary)
    }

    // Chat-specific colors.
    static var chatUserBubble: Color {
        Color(ReaderPalette.selectedUIColor(\.chatUserBubble))
    }
    static var chatUserBubbleText: Color {
        Color.onSurface
    }
    static var chatAccent: Color {
        Color.brandPrimary
    }

    // Outline - low-contrast linework.
    static var outlineVariant: Color {
        Color(ReaderPalette.selectedUIColor(\.outlineVariant))
    }

    // Border colors
    static var borderSubtle: Color {
        Color(ReaderPalette.selectedUIColor(\.borderSubtle))
    }
    static var borderStrong: Color {
        Color(ReaderPalette.selectedUIColor(\.borderStrong))
    }

    static var faviconDarkRescueSurface: Color {
        Color(ReaderPalette.selectedUIColor(\.faviconDarkRescueSurface))
    }

    // Swipe action button fills (contrast-verified under white labels in light and dark).
    static var swipeActionAccent: Color {
        Color(ReaderPalette.selectedUIColor(\.swipeActionAccent))
    }
    static var swipeActionNeutralPrimary: Color {
        Color(ReaderPalette.selectedUIColor(\.swipeActionNeutralPrimary))
    }
    static var swipeActionNeutralSecondary: Color {
        Color(ReaderPalette.selectedUIColor(\.swipeActionNeutralSecondary))
    }
    static var swipeActionDestructive: Color {
        Color(ReaderPalette.selectedUIColor(\.swipeActionDestructive))
    }

    // Status colors (reader-palette muted)
    static var statusSuccess: Color { Color.brandPrimary }
    static var statusProcessing: Color { Color.brandPrimary }
    static var statusActive: Color { Color.statusSuccess }
    static var statusInactive: Color { Color.onSurfaceTertiary }
    static var statusDestructive: Color {
        Color(UIColor { tc in
            tc.userInterfaceStyle == .dark
                ? UIColor(red: 0.890, green: 0.467, blue: 0.467, alpha: 1.0)  // #e37777
                : UIColor(red: 0.686, green: 0.208, blue: 0.208, alpha: 1.0)  // #af3535
        })
    }

    // Adaptive accent (topic badges, knowledge saves) — neutral metadata, not a hue
    static var topicAccent: Color { Color.onSurfaceSecondary }

    // Day section delimiter text (quiet grey)
    static var sectionDelimiter: Color { Color.onSurfaceTertiary }

    // Onboarding roles. These now resolve straight to the reader palette — onboarding
    // used to hardcode its own copy of the old surfaces, which is why it drifted off-brand
    // when the palette changed.
    static var onboardingSurface: Color { Color.surfacePrimary }
    static var onboardingText: Color { Color.onSurface }
    static var onboardingSelectionAccent: Color {
        Color.brandPrimary
    }
}

// MARK: - Typography

enum AppFontFamily {
    static let sans = "SchibstedGrotesk-Regular"
    static let sansItalic = "SchibstedGrotesk-Italic"
    static let serif = "Newsreader16pt-Regular"
    static let serifItalic = "Newsreader16pt-Italic"

    static func sansPostScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .medium: return "SchibstedGrotesk-Regular_Medium"
        case .semibold: return "SchibstedGrotesk-Regular_SemiBold"
        case .bold, .heavy, .black: return "SchibstedGrotesk-Regular_Bold"
        default: return sans
        }
    }

    static func sansItalicPostScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .medium: return "SchibstedGrotesk-Italic_Medium-Italic"
        case .semibold: return "SchibstedGrotesk-Italic_SemiBold-Italic"
        case .bold, .heavy, .black: return "SchibstedGrotesk-Italic_Bold-Italic"
        default: return sansItalic
        }
    }

    static func serifPostScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .medium: return "NewsreaderRoman-Medium"
        case .semibold: return "NewsreaderRoman-SemiBold"
        case .bold, .heavy, .black: return "NewsreaderRoman-Bold"
        default: return serif
        }
    }

    static func serifItalicPostScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .medium: return "NewsreaderItalic-Medium"
        case .semibold: return "NewsreaderItalic-SemiBold"
        case .bold, .heavy, .black: return "NewsreaderItalic-Bold"
        default: return serifItalic
        }
    }

    static func uiSansPostScriptName(for weight: UIFont.Weight) -> String {
        if weight >= .bold { return "SchibstedGrotesk-Regular_Bold" }
        if weight >= .semibold { return "SchibstedGrotesk-Regular_SemiBold" }
        if weight >= .medium { return "SchibstedGrotesk-Regular_Medium" }
        return sans
    }

    static func uiSerifPostScriptName(for weight: UIFont.Weight) -> String {
        if weight >= .bold { return "NewsreaderRoman-Bold" }
        if weight >= .semibold { return "NewsreaderRoman-SemiBold" }
        if weight >= .medium { return "NewsreaderRoman-Medium" }
        return serif
    }
}

extension Font {
    static func appSans(
        size: CGFloat,
        relativeTo textStyle: Font.TextStyle = .body,
        weight: Font.Weight = .regular
    ) -> Font {
        Font.custom(AppFontFamily.sansPostScriptName(for: weight), size: size, relativeTo: textStyle)
    }

    static func appSansItalic(
        size: CGFloat,
        relativeTo textStyle: Font.TextStyle = .body,
        weight: Font.Weight = .regular
    ) -> Font {
        Font.custom(AppFontFamily.sansItalicPostScriptName(for: weight), size: size, relativeTo: textStyle)
    }

    static func appSerif(
        size: CGFloat,
        relativeTo textStyle: Font.TextStyle = .body,
        weight: Font.Weight = .regular
    ) -> Font {
        Font.custom(AppFontFamily.serifPostScriptName(for: weight), size: size, relativeTo: textStyle)
    }

    static func appSerifItalic(
        size: CGFloat,
        relativeTo textStyle: Font.TextStyle = .body,
        weight: Font.Weight = .regular
    ) -> Font {
        Font.custom(AppFontFamily.serifItalicPostScriptName(for: weight), size: size, relativeTo: textStyle)
    }

    static func appSymbol(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        Font.system(size: size, weight: weight)
    }

    // Unified role-based type scale: Schibsted Grotesk for display, headlines, controls,
    // and tabular metadata; Newsreader for calm long-form reading prose, summary decks,
    // quotes, and italic publisher credits.
    static let appMasthead = Font.appSans(size: 34, relativeTo: .largeTitle, weight: .bold)
    static let appDisplay = Font.appSans(size: 34, relativeTo: .largeTitle, weight: .bold)
    static let appLargeTitle = Font.appSans(size: 30, relativeTo: .largeTitle, weight: .bold)
    static let appTitle = Font.appSans(size: 27, relativeTo: .title, weight: .bold)
    static let appTitle2 = Font.appSans(size: 23, relativeTo: .title2, weight: .bold)
    static let appTitle3 = Font.appSans(size: 19, relativeTo: .title3, weight: .bold)
    static let appHeadline = Font.appSans(size: 16.5, relativeTo: .headline, weight: .semibold)

    // Dedicated editorial surface roles (avoids inline size literals outside token files).
    static let editorialStoryTitle = Font.appSans(size: 16.5, relativeTo: .headline, weight: .semibold)
    static let editorialDetailSectionHeading = Font.appSans(size: 21, relativeTo: .title3, weight: .bold)
    static let editorialKeyPointLabel = Font.appSans(size: 16, relativeTo: .body, weight: .semibold)
    static let sheetRowTitle = Font.appSans(size: 15.5, relativeTo: .body, weight: .semibold)
    static let sheetRowSubtitle = Font.appSans(size: 13.5, relativeTo: .subheadline)
    static let editorialGridWideTitle = Font.appSans(size: 19, relativeTo: .title3, weight: .bold)
    static let editorialGridTileTitle = Font.appSans(size: 15, relativeTo: .subheadline, weight: .semibold)
    static let editorialReadingBody = Font.appSerif(size: 17.5, relativeTo: .body, weight: .regular)
    static let editorialReadingBodyItalic = Font.appSerifItalic(size: 17, relativeTo: .body, weight: .regular)
    static let editorialSummaryDeck = Font.appSerif(size: 16, relativeTo: .callout, weight: .regular)
    static let editorialCompactDeck = Font.appSerif(size: 14.5, relativeTo: .subheadline, weight: .regular)
    static let editorialRelatedPublisher = Font.appSerifItalic(size: 13, relativeTo: .footnote, weight: .regular)
    // Schibsted Grotesk's OpenType `tnum` (.tf) table substitutes wide monospaced
    // colons (`colon.tf`), commas (`comma.tf`), and serifed `one.tf`, so keep
    // native proportional Schibsted Grotesk digits inside fixed-width columns.
    static let editorialTimeColumn = Font.appSans(size: 12.5, relativeTo: .caption, weight: .medium)
    static let editorialActionLabel = Font.appSans(size: 14, relativeTo: .subheadline, weight: .medium)
    static let briefingTierTab = Font.appSans(size: 17, relativeTo: .headline, weight: .medium)
    static let briefingTierTabSelected = Font.appSans(size: 17, relativeTo: .headline, weight: .bold)
    static let briefingCategoryTab = Font.appSans(size: 16, relativeTo: .body, weight: .medium)
    static let briefingCategoryTabSelected = Font.appSans(size: 16, relativeTo: .body, weight: .semibold)
    static let briefingCategoryTabCount = Font.appSans(size: 12, relativeTo: .caption, weight: .regular)

    static let appControl = Font.appSans(size: 16, relativeTo: .body, weight: .medium)
    static let appBody = Font.appSans(size: 16, relativeTo: .body)
    static let appBodyItalic = Font.appSansItalic(size: 16, relativeTo: .body)
    static let appSubheadline = Font.appSans(size: 15, relativeTo: .subheadline)
    static let appSubheadlineItalic = Font.appSansItalic(size: 15, relativeTo: .subheadline)
    static let appBodyCompact = Font.appSans(size: 14, relativeTo: .subheadline)
    static let appFootnote = Font.appSans(size: 13, relativeTo: .footnote)
    static let appCaption = Font.appSans(size: 12.5, relativeTo: .caption)
    static let appCaption2 = Font.appSans(size: 11.5, relativeTo: .caption2)
    static let appKicker = Font.appSans(size: 12, relativeTo: .caption, weight: .medium)
    static let appMicro = Font.appSans(size: 10.5, relativeTo: .caption2, weight: .semibold)

    // UIKit-bridged reading/chat body fonts (paired with UIFont.chatBody and UIFont.appReaderBody).
    static let chatBody = Font.appSans(size: 14, relativeTo: .callout)
    static let readerBody = Font.appSerif(size: ReaderContentStyle.bodyFontSize, relativeTo: .body, weight: ReaderContentStyle.bodyFontWeight)
}

extension UIFont {
    static var chatBody: UIFont { appSans(size: 14) }

    static func appSerif(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        let name = AppFontFamily.uiSerifPostScriptName(for: weight)
        if let font = UIFont(name: name, size: size) {
            return font
        }
        return UIFont.systemFont(ofSize: size, weight: weight)
    }

    static func appSans(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        let name = AppFontFamily.uiSansPostScriptName(for: weight)
        if let font = UIFont(name: name, size: size) {
            return font
        }
        return UIFont.systemFont(ofSize: size, weight: weight)
    }

    static var appReaderBody: UIFont {
        UIFont.appSerif(
            size: ReaderContentStyle.bodyFontSize,
            weight: ReaderContentStyle.uiBodyFontWeight
        )
    }

}

enum ReaderContentStyle {
    static let bodyFontWeight: Font.Weight = .regular
    static let uiBodyFontWeight: UIFont.Weight = .regular
    static let bodyFontSize: CGFloat = 17
}

// MARK: - Corner Radius

enum CornerRadius {
    /// Cards and top-level containers.
    static let card: CGFloat = 14
    /// Standalone controls, banners, inputs, and toasts sitting on a screen surface.
    static let control: CGFloat = 10
    /// Thumbnails, chips, and controls nested inside a card or bar.
    static let nestedControl: CGFloat = 6
    /// Compact marks, editorial grid imagery, and placeholder bars.
    static let badge: CGFloat = 4
}

// MARK: - Text Size

enum AppTextSize: Int, CaseIterable {
    case small = 0
    case standard = 1
    case large = 2
    case extraLarge = 3

    var label: String {
        switch self {
        case .small: return "Small"
        case .standard: return "Standard"
        case .large: return "Large"
        case .extraLarge: return "Extra Large"
        }
    }

    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .small: return .small
        case .standard: return .large
        case .large: return .xLarge
        case .extraLarge: return .xxLarge
        }
    }

    init(index: Int) {
        self = AppTextSize(rawValue: index) ?? .standard
    }
}

enum ContentTextSize: Int, CaseIterable {
    case small = 0
    case standard = 1
    case medium = 2
    case large = 3
    case extraLarge = 4

    var label: String {
        switch self {
        case .small: return "Small"
        case .standard: return "Standard"
        case .medium: return "Medium"
        case .large: return "Large"
        case .extraLarge: return "Extra Large"
        }
    }

    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .small: return .small
        case .standard: return .large
        case .medium: return .xLarge
        case .large: return .xxLarge
        case .extraLarge: return .xxxLarge
        }
    }

    init(index: Int) {
        self = ContentTextSize(rawValue: index) ?? .medium
    }
}

// MARK: - Spacing

enum Spacing {
    /// Canonical 4 pt spacing scale.
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32

    /// Single horizontal content margin used for screen-level gutters.
    static let appHorizontalMargin: CGFloat = 20
    /// Horizontal content inset inside editorial cards and top-level panels.
    static let cardInset: CGFloat = 20
    static let rowHorizontal: CGFloat = md
    static let rowVertical: CGFloat = md
    static let sectionTop: CGFloat = xl
    static let sectionBottom: CGFloat = sm
    static let iconSize: CGFloat = 28

    /// Leading inset for row dividers (aligns with text after icon + spacing).
    static let rowDividerInset: CGFloat = rowHorizontal + iconSize + md
}

// MARK: - Row Metrics

/// Two row families: compact (settings/menus) and regular (content cards).
enum RowMetrics {
    /// Compact rows: settings, menu items, simple navigation (44pt).
    static let compactHeight: CGFloat = 44
    /// Regular rows: content cards, rich list items (76pt).
    static let regularHeight: CGFloat = 76
    /// Thumbnail size for regular rows.
    static let thumbnailSize: CGFloat = 60
    /// Small thumbnail/icon container for compact rows.
    static let smallThumbnailSize: CGFloat = 40
}

// MARK: - Motion

enum AppMotion {
    static let press = Animation.spring(response: 0.28, dampingFraction: 0.82)
    static let panel = Animation.spring(duration: 0.3, bounce: 0)
    static let subtle = Animation.easeOut(duration: 0.2)
    static let readDim = Animation.easeInOut(duration: 0.28)
    static let emphasized = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let reduced = Animation.linear(duration: 0.01)

    static let recordingPulse = Animation.easeInOut(duration: 1.2).repeatForever(autoreverses: true)
    static let finalizingPulse = Animation.easeInOut(duration: 1.3).repeatForever(autoreverses: true)
    static let voiceLevelPulse = Animation.easeInOut(duration: 0.8).repeatForever(autoreverses: true)
    static let typingDotPulse = Animation.easeInOut(duration: 0.4).repeatForever(autoreverses: true)
    static let chatStatusPulse = Animation.easeInOut(duration: 1.5).repeatForever(autoreverses: true)
    static let lanePulse = Animation.easeOut(duration: 1.4).repeatForever(autoreverses: false)
    static let skeletonPulse = Animation.easeInOut(duration: 1.4).repeatForever(autoreverses: true)

    static func respectingReduceMotion(_ reduceMotion: Bool, _ animation: Animation) -> Animation {
        reduceMotion ? reduced : animation
    }
}

// MARK: - Shadows

struct ShadowLayer {
    let color: Color
    let radius: CGFloat
    let x: CGFloat
    let y: CGFloat
}

struct ShadowStyle {
    let primary: ShadowLayer
    let secondary: ShadowLayer?

    init(
        color: Color,
        radius: CGFloat,
        x: CGFloat = 0,
        y: CGFloat = 0,
        secondary: ShadowLayer? = nil
    ) {
        primary = ShadowLayer(color: color, radius: radius, x: x, y: y)
        self.secondary = secondary
    }

    init(primary: ShadowLayer, secondary: ShadowLayer? = nil) {
        self.primary = primary
        self.secondary = secondary
    }

    static let subtle = ShadowStyle(color: .black.opacity(0.04), radius: 8, x: 0, y: 2)
    static let card = ShadowStyle(color: .black.opacity(0.05), radius: 16, x: 0, y: 10)
    static let floating = ShadowStyle(color: .black.opacity(0.15), radius: 8, x: 0, y: 4)
    static let none = ShadowStyle(color: .clear, radius: 0)
    static let overlayText = ShadowStyle(color: .black.opacity(0.4), radius: 3, x: 0, y: 1)
    static let strongOverlayText = ShadowStyle(color: .black.opacity(0.5), radius: 4, x: 0, y: 1)

    static let onboardingMic = ShadowStyle(
        primary: ShadowLayer(color: Color.onboardingText.opacity(0.14), radius: 12, x: 10, y: 10),
        // Specular counter-light: visible in light mode, faint on dark charcoal.
        secondary: ShadowLayer(
            color: Color(UIColor { tc in
                UIColor.white.withAlphaComponent(tc.userInterfaceStyle == .dark ? 0.06 : 0.35)
            }),
            radius: 16, x: -8, y: -8
        )
    )


    static func voiceControl(tint: Color, isActive: Bool) -> ShadowStyle {
        ShadowStyle(
            color: tint.opacity(isActive ? 0.22 : 0.12),
            radius: isActive ? 12 : 8,
            y: 6
        )
    }
}

// MARK: - Row Family

enum AppRowFamily {
    case compact
    case regular
}

// MARK: - Kicker Labels

extension Text {
    /// Shared quiet metadata style: sentence-case labels, dates, and day dividers.
    func kicker(color: Color = .onSurfaceSecondary) -> some View {
        font(.appKicker)
            .foregroundStyle(color)
    }
}

// MARK: - View Modifiers

extension View {
    @ViewBuilder
    func accessibilityIdentifier(ifPresent identifier: String?) -> some View {
        if let identifier {
            accessibilityIdentifier(identifier)
        } else {
            self
        }
    }

    /// Apply standard row padding and minimum height for a given row family.
    func appRow(_ family: AppRowFamily = .regular) -> some View {
        self
            .padding(.horizontal, Spacing.rowHorizontal)
            .padding(.vertical, Spacing.rowVertical)
            .frame(
                minHeight: family == .compact
                    ? RowMetrics.compactHeight
                    : RowMetrics.regularHeight,
                alignment: .center
            )
            .contentShape(Rectangle())
    }

    /// Standard List row configuration: zero insets (let the row handle padding),
    /// hidden separators, and clear background.
    func appListRow() -> some View {
        self
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    /// Apply a named shadow preset from the app design tokens.
    func appShadow(_ style: ShadowStyle) -> some View {
        modifier(AppShadowModifier(style: style))
    }

    /// Apply standard screen-level background.
    func screenContainer() -> some View {
        self.background(Color.surfacePrimary)
    }

    /// Uses the app's serif title treatment even when SwiftUI's navigation-bar
    /// appearance proxy has not yet been applied to a newly-created stack.
    func appNavigationTitle(
        _ title: String,
        accessibilityIdentifier: String? = nil
    ) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .accessibilityIdentifier(ifPresent: accessibilityIdentifier)
                        .font(.appHeadline)
                        .foregroundStyle(Color.onSurface)
                }
            }
    }
}

private struct AppShadowModifier: ViewModifier {
    let style: ShadowStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        if let secondary = style.secondary {
            content
                .shadow(
                    color: style.primary.color,
                    radius: style.primary.radius,
                    x: style.primary.x,
                    y: style.primary.y
                )
                .shadow(
                    color: secondary.color,
                    radius: secondary.radius,
                    x: secondary.x,
                    y: secondary.y
                )
        } else {
            content.shadow(
                color: style.primary.color,
                radius: style.primary.radius,
                x: style.primary.x,
                y: style.primary.y
            )
        }
    }
}

// MARK: - UIColor Design Tokens (for UIKit appearance APIs)

extension UIColor {
    static var appChromeAccent: UIColor {
        // Chrome shares the single brand accent. The old "palette-independent neutral"
        // rationale dated from the multi-palette era; with one palette, tinting chrome
        // .secondaryLabel just painted every control a cool system grey.
        ReaderPalette.selectedUIColor(\.brandPrimary)
    }
    static var appAccent: UIColor {
        ReaderPalette.selectedUIColor(\.brandPrimary)
    }
    static var appSecondaryAccent: UIColor {
        ReaderPalette.selectedUIColor(\.brandSecondary)
    }
    static var appTertiaryAccent: UIColor {
        ReaderPalette.selectedUIColor(\.brandTertiary)
    }
    static var appOnSurface: UIColor {
        ReaderPalette.selectedUIColor(\.onSurface)
    }
    static var appReaderBodyText: UIColor {
        ReaderPalette.selectedUIColor(\.readerBodyText)
    }
    static var appOnSurfaceSecondary: UIColor {
        ReaderPalette.selectedUIColor(\.onSurfaceSecondary)
    }
    static var appOnSurfaceTertiary: UIColor {
        ReaderPalette.selectedUIColor(\.onSurfaceTertiary)
    }
    static var appSurfacePrimary: UIColor {
        ReaderPalette.selectedUIColor(\.surfacePrimary)
    }
}
