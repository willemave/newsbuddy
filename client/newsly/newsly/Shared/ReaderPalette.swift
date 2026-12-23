//
//  ReaderPalette.swift
//  newsly
//
//  The single, opinionated reader palette shared by SwiftUI tokens and UIKit chrome.
//  Crisp neutral paper/ink surfaces with one ink-blue editorial accent and muted
//  semantic type colors for Knowledge entries.
//

import SwiftUI
import UIKit

struct AdaptivePaletteColor {
    let light: UIColor
    let dark: UIColor

    func uiColor(for traitCollection: UITraitCollection) -> UIColor {
        traitCollection.userInterfaceStyle == .dark ? dark : light
    }
}

struct ReaderPaletteColors {
    let surfacePrimary: AdaptivePaletteColor
    let surfaceSecondary: AdaptivePaletteColor
    let surfaceTertiary: AdaptivePaletteColor
    let surfaceContainer: AdaptivePaletteColor
    let surfaceContainerHigh: AdaptivePaletteColor
    let surfaceContainerHighest: AdaptivePaletteColor
    let brandPrimary: AdaptivePaletteColor
    let brandPrimaryStrong: AdaptivePaletteColor
    let brandSecondary: AdaptivePaletteColor
    let brandTertiary: AdaptivePaletteColor
    let knowledgeChatAccent: AdaptivePaletteColor
    let knowledgeDeckAccent: AdaptivePaletteColor
    let onSurface: AdaptivePaletteColor
    let onSurfaceSecondary: AdaptivePaletteColor
    let onSurfaceTertiary: AdaptivePaletteColor
    let readerBodyText: AdaptivePaletteColor
    let chatUserBubble: AdaptivePaletteColor
    let outlineVariant: AdaptivePaletteColor
    let borderSubtle: AdaptivePaletteColor
    let borderStrong: AdaptivePaletteColor
    /// Contrast-verified fills for white-label row swipe action buttons.
    let swipeActionAccent: AdaptivePaletteColor
    let swipeActionNeutralPrimary: AdaptivePaletteColor
    let swipeActionNeutralSecondary: AdaptivePaletteColor
    let swipeActionDestructive: AdaptivePaletteColor
    /// Clean paper micro-backing behind transparent dark-ink favicons in dark mode.
    let faviconDarkRescueSurface: AdaptivePaletteColor
}

/// The app's one fixed palette. All color tokens (see DesignTokens) read from here.
enum ReaderPalette {
    static let colors = ReaderPaletteColors(
        // Crisp neutral ground: pure white by day, deep charcoal-black at night.
        surfacePrimary: adaptive(light: 0xffffff, dark: 0x0d0f12),
        surfaceSecondary: adaptive(light: 0xf7f8fa, dark: 0x15181d),
        surfaceTertiary: adaptive(light: 0xf1f3f6, dark: 0x1b1f25),
        surfaceContainer: adaptive(light: 0xe9ecf0, dark: 0x1b1f25),
        surfaceContainerHigh: adaptive(light: 0xdfe3e9, dark: 0x242933),
        surfaceContainerHighest: adaptive(light: 0xd3d8e0, dark: 0x2e3440),
        // Editorial ink-blue accent: unread ages, reading lengths, active links, Listen.
        brandPrimary: adaptive(light: 0x1f3fbf, dark: 0x8fa8ff),
        brandPrimaryStrong: adaptive(light: 0x18329c, dark: 0xa7bcff),
        brandSecondary: adaptive(light: 0x59606b, dark: 0x9aa1ab),
        brandTertiary: adaptive(light: 0x686f7a, dark: 0x828a96),
        // Quiet semantic labels for Knowledge timeline types (Chat crimson, Deck emerald).
        knowledgeChatAccent: adaptive(light: 0x8a2f3c, dark: 0xe39aa6),
        knowledgeDeckAccent: adaptive(light: 0x1d6b4f, dark: 0x7fcfae),
        onSurface: adaptive(light: 0x14161a, dark: 0xeef0f3),
        onSurfaceSecondary: adaptive(light: 0x59606b, dark: 0x9aa1ab),
        onSurfaceTertiary: adaptive(light: 0x686f7a, dark: 0x828a96),
        readerBodyText: adaptive(light: 0x23262c, dark: 0xd5d9df),
        chatUserBubble: adaptive(light: 0xf1f3f6, dark: 0x1e232c),
        outlineVariant: adaptive(light: 0xe6e8ec, dark: 0x22262d),
        borderSubtle: adaptive(light: 0xeef0f3, dark: 0x1b1f25),
        borderStrong: adaptive(light: 0x14161a, dark: 0x3a4049),
        // Swipe action fills clear 4.5:1 WCAG contrast under white labels in light and dark.
        swipeActionAccent: adaptive(light: 0x1f3fbf, dark: 0x3b59d6),
        swipeActionNeutralPrimary: adaptive(light: 0x474d57, dark: 0x535a66),
        swipeActionNeutralSecondary: adaptive(light: 0x59606b, dark: 0x686f7a),
        swipeActionDestructive: adaptive(light: 0xb33030, dark: 0xb33030),
        faviconDarkRescueSurface: adaptive(light: 0xffffff, dark: 0xeef0f3)
    )

    /// Trait-aware UIColor for a palette slot. Resolves light/dark at draw time.
    static func selectedUIColor(_ keyPath: KeyPath<ReaderPaletteColors, AdaptivePaletteColor>) -> UIColor {
        UIColor { traitCollection in
            colors[keyPath: keyPath].uiColor(for: traitCollection)
        }
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> AdaptivePaletteColor {
        AdaptivePaletteColor(light: UIColor(hex: light), dark: UIColor(hex: dark))
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xff) / 255.0,
            green: CGFloat((hex >> 8) & 0xff) / 255.0,
            blue: CGFloat(hex & 0xff) / 255.0,
            alpha: 1.0
        )
    }
}
