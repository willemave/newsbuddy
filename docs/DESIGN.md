# Newsly Design Principles

This document is the canonical visual, typographic, and layout reference for Newsly (iOS, Share Extension, and Learning Deck DeckKit).

> **Branch status:** These principles capture Willem's approved redesign direction implemented on `art/visual-redesign` (`219991d9`, which merges `vader/redesign-briefing`, `daneel/redesign-interest-score`, and `daneel/redesign-surfaces`). Build all new visual work to this standard. Three existing behavioral laws (`C17`, `C25`, `K15`) have minor discrepancies against `art/visual-redesign` and are tracked below for reconciliation when that branch merges.

## 1. Visual tone and palette

Newsly reads like a crisp modern print edition: neutral ground, high-contrast ink, one restrained editorial accent, and zero decorative clutter.

- **Ground and ink (`ReaderPalette.swift`):** Pure white (`#FFFFFF`) in light mode and deep charcoal-black (`#0D0F12`) in dark mode, with subtle neutral surface steps (`#F7F8FA` / `#15181D`, `#F1F3F6` / `#1B1F25`) and low-contrast hairlines (`#E6E8EC` / `#22262D`). Primary ink is `#14161A` / `#EEF0F3`; long-form body ink is `#23262C` / `#D5D9DF`; secondary and tertiary metadata use semantic roles, never foreground opacity tricks.
- **Single editorial accent:** Ink blue (`#1F3FBF` light / `#8FA8FF` dark) for active controls, unread ages, reading lengths, active links, and Listen affordances.
- **Quiet semantic accents:** Muted crimson (`#8A2F3C` / `#E39AA6`) for Chat and muted emerald (`#1D6B4F` / `#7FCFAE`) for Learning Decks in Knowledge metadata (if icons/tints are also adopted on the detail action bar, treat them as the shared semantic accents for Ask and Deck across surfaces).
- **Swipe fills:** Contrast-verified fills clearing WCAG 4.5:1 under white labels in both appearances (`swipeActionAccent`, `swipeActionNeutralPrimary`, `swipeActionNeutralSecondary`, `swipeActionDestructive`).
- **DeckKit alignment:** Learning Decks (`rust/assets/deckkit/`) share the same crisp white paper, charcoal ink, ink-blue accent, and crimson warning tokens.

## 2. Typography and copy

Two typefaces carry clear, non-overlapping roles (`DesignTokens.swift`):

- **Schibsted Grotesk (sans)** for display mastheads, headlines, story titles, grid tile titles, tabs, buttons, controls, and metadata. Keep native proportional digits inside fixed-width columns (do not enable OpenType `tnum`/`.tf`, which widens Schibsted Grotesk colons and commas).
- **Newsreader (serif)** for calm reading prose, summary decks, quotes, and italic publisher credits across three intentional reading scales:
  - **Full-text reader:** user-adjustable `16–24 pt` (default `18 pt`, `ArticleReaderView`).
  - **Detail summary prose:** `17.5 pt` with `6 pt` line spacing (`editorialReadingBody`).
  - **List summaries:** `14.5 pt` (`editorialCompactDeck`) / `16 pt` (`editorialSummaryDeck`).
- **Sentence case everywhere.** Use sentence case for kickers, section headings, day delimiters (`Today`, `Yesterday`, weekday + date), empty states, and Extra detail sections (promoted as peer sections). Never use tracked all-caps kickers or `sparkles` icons.
- **Flush-left quotes.** Quotes align flush left without legacy 50 pt indentation.

## 3. Chrome, glass, and surfaces

- **Glass only on controls that float over content.** Reserve Liquid Glass and translucent material strictly for floating overlays (`CompactTabBar`, toasts, mini-sheet close buttons, floating podcast player, Open Duo close button, floating deck reader control, article reader bar). Never place glass on content surfaces, Briefing tabs, or Detail page headers. (Existing glass buttons on News Filter and CLI-link surfaces are known exceptions to replace with plain controls.)
- **Plain-text Briefing tabs:** Tiers sit directly on the opaque page color with an underline on the active tier; News categories sit in a quieter row beneath; each row closes with a 1-device-pixel `HairlineRule`. Opaque page-color backing ensures reopened scrolled pages never overprint text through the tabs. Scrolling down carries masthead, tabs, and player off together in one motion; they return only as the reader reaches the top.
- **No top-edge fades or bars.** Briefing, Knowledge, and Detail run cleanly to the screen edges without top gradients or blur bands. Briefing and Knowledge share one short, faint bottom-edge fade confined to the bottom screen edge under floating navigation.
- **Solid Detail top bar and consistent action bar:** Phone and upright Open Duo detail views place navigation glyphs in a solid page-color top bar with a hairline on scroll (no glass circles). Detail screens present one consistent action row beneath the title (`Save`, `Read`/`Listen`, `Ask`, `Deck`, `More`) with no bottom navigation bar.

## 4. List rows and the Articles & Podcasts contents grid

- **Unified list row structure (News, Knowledge, Open Duo sidebars):** No leading time column and no distinct lead-story size split. Left column holds heading-aligned title (at most 2 lines regular; up to 3 lines in the 300 pt Open Duo sidebar) and optional Newsreader summary preview; optional **64 pt** trailing thumbnail sits top-right and collapses cleanly with zero placeholder when absent; one quiet sentence-case footer line carries outlet favicon/monogram, publisher, age/time, source/comment counts, or trailing K19 Knowledge shortcut buttons (44 pt tap targets).
- **Articles & Podcasts varied Contents Grid (phones & closed foldables):** Full-width features, even and uneven pairs, and compact text rows with **76 pt** trailing thumbnails (`BriefingEditorialGridView`). Feed order never changes; only tile prominence varies deterministically from artwork, length, summary substance, optional editorial `interest_score` (1–5, unscored = 3), and FNV-1a jitter. Works without artwork stay text rows—never empty image boxes. At accessibility text sizes the grid collapses to one column. Grid tiles have no swipe (long press and VoiceOver carry all actions); Open Duo Articles and Podcasts rows do swipe.
- **Row swipe grammar:** Where rows support swipe (News story rows, Knowledge rows, Open Duo list rows), trailing changes item state (`Read` accent full-swipe while unread + `Save` neutral while unsaved; `Remove`/`Delete` destructive in Knowledge) and leading acts on the item (`Chat` accent full-swipe + `Deck` neutral, plus `Listen` in Knowledge). Regular rows use `60×40 pt` capsules with captions; 300 pt compact sidebar rows use `44 pt` icon-only circles and hide the selection pill while swiped.
- **Read dimming:** Read rows and tiles dim via `ReadStateStyle` (`dimOpacity = 0.58`, `thumbnailSaturation = 0.2`) without resizing, moving, or adding separate unread dots.

## 5. Form-factor postures

- **Reading width:** One canonical `LayoutMetrics.readingWidth` (`640 pt`) governs centered reading columns, story lists, chat timelines, and settings stacks on wide viewports.
- **Phone:** Floating glass `CompactTabBar` (condenses to icons while scrolling down, restores on scroll up or near top), plain-text Briefing tabs, solid Detail top bar.
- **Closed foldable (trailing status/camera column):** Briefing tiers with unread badges, Knowledge, and Play sit in the trailing edge column; Knowledge puts Briefing, Search, and Settings there; Detail stacks its back button and content actions in that column.
- **Open foldable held wide:** Leading icon-only rail replaces floating navigation, tier tabs, and masthead search/settings/play; News opens centered at 640 pt and shifts into the 300 pt compact sidebar beside an open story; Articles, Podcasts, and Knowledge share the same 300 pt compact sidebar flush against the detail pane; an attached chat opens as its own pane beside the source, never as an overlay.
- **Open foldable held upright:** Never split list and item side by side. An open item fills the page with back and slide-over list controls; an attached chat fills the page and returns to its source on close.

## 6. Brand mark, artwork, and motion

- **Buddy brand mark:** The matte 3D slate ring and Buddy sculpture appears only on the signed-out landing and onboarding welcome (docking to the small upper-left guide during onboarding); never put the app icon's square field inside ordinary chrome.
- **Editorial artwork:** Keep the single focal subject centered in the upper-middle frame so 16:9 detail heroes and square thumbnails crop cleanly without text, watermarks, or UI chrome.
- **Motion and accessibility:** Use shared `AppMotion` and `appShadow` tokens, `.sensoryFeedback` named by user event, Dynamic Type scaling across `AppTextSize` (chrome) and `ContentTextSize` (reading), and full `accessibilityReduceMotion` parity (static settled mark, no ambient/inertial motion).

## Pending law reconciliations with `art/visual-redesign`

Track and settle these when `art/visual-redesign` merges to `main`:
1. **`C25` (closed-foldable hero art):** `C25` says hero art runs under the trailing status column, while `art/visual-redesign`'s `DetailHeroHeader` pads the whole header clear of it. Pick one and update the other.
2. **`C17` + `image_generation/prompt.rs` (lower-35% overlay reserve):** The redesigned detail header no longer overlays the title on the hero image; keep the centered subject rule for square/16:9 crops and drop the lower-35% overlay constraint once the redesign ships.
3. **`K15` (Learning Deck placeholder artwork):** `K15` calls for stable placeholder artwork when a deck has no thumbnail, whereas `K5` and the redesigned uniform row collapse cleanly with no placeholder.

*For SwiftUI implementation patterns (`@Observable`, `TaskBag`, `LoadPhase`, token enforcement), see [`docs/coding-guidelines-ios.md`](coding-guidelines-ios.md).*
