//
//  AereTheme.swift
//  Aere Browser
//
//  Scribble design tokens for macOS: colours (light + "chalk on slate" dark), Space themes, metrics, type,
//  and stable seeds. Ported from Aere's ScribbleKit (iOS) with NSColor instead of UIColor.
//
//  Rules (from Aere's brand README): black marker ink on warm dot-grid paper, hard 50% checkerboard offset
//  shadows, ONE red accent used like a text cursor. No gradients, no soft/blurred shadows
//  (but for the agents' question card, `AgentPaneQuestionCard`, picked that way).
//

import AppKit
import SwiftUI

nonisolated enum AereTheme {
    // MARK: Colours

    /// A light/dark sRGB hex pair. Resolves for SwiftUI (`color`), AppKit (`nsColor`, dynamic), or a
    /// specific appearance (`cgColor(dark:)`, for CoreGraphics drawing).
    struct Swatch: Hashable, Sendable {
        let light: UInt32
        let dark: UInt32

        var nsColor: NSColor {
            let light = light, dark = dark
            return NSColor(name: nil) { appearance in
                Swatch.isDark(appearance) ? Swatch.make(dark) : Swatch.make(light)
            }
        }

        var color: Color { Color(nsColor: nsColor) }

        func resolved(dark isDark: Bool) -> NSColor { Swatch.make(isDark ? dark : light) }

        func cgColor(dark isDark: Bool) -> CGColor { resolved(dark: isDark).cgColor }

        func hex(dark isDark: Bool) -> UInt32 { isDark ? dark : light }

        static func make(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }

        static func isDark(_ appearance: NSAppearance) -> Bool {
            appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark,
                                        .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]).map {
                $0 == .darkAqua || $0 == .vibrantDark || $0 == .accessibilityHighContrastDarkAqua
            } ?? false
        }

        /// Warm paper (light) / ink-dark paper (dark).
        static let paper = Swatch(light: 0xF7F5EF, dark: 0x141413)
        /// Raised paper: cards, inputs, chips.
        static let card = Swatch(light: 0xFFFDF8, dark: 0x1D1D1B)
        /// Marker ink (chalk in dark). Text, outlines, checker shadows.
        static let ink = Swatch(light: 0x151515, dark: 0xF2F0E8)
        /// Secondary text, ≥ 6:1 on paper.
        static let inkSecondary = Swatch(light: 0x5B5953, dark: 0xA8A59C)
        /// Dividers and "still tangled" threads. Decorative only, never text.
        static let inkFaint = Swatch(light: 0xBDB9AF, dark: 0x4D4B46)
        /// The cursor red, ≥ 5:1 on paper.
        static let accent = Swatch(light: 0xC92A2A, dark: 0xFF6B6B)
        /// Warning text, ≥ 4.5:1.
        static let warningText = Swatch(light: 0xA35400, dark: 0xFFA94D)
        /// Paper dot grid.
        static let dots = Swatch(light: 0xD9D5CB, dark: 0x2E2D2A)
        /// (Question card) A raised row on a card: its face, edge and the lip under it; a picked row; a red tag's tint.
        static let row = Swatch(light: 0xFFFFFF, dark: 0x292926)
        static let rowEdge = Swatch(light: 0xE2DED3, dark: 0x3A3935)
        static let rowLip = Swatch(light: 0xD3CEC1, dark: 0x121211)
        static let rowPicked = Swatch(light: 0xF4F1E8, dark: 0x34332F)
        static let accentTint = Swatch(light: 0xFBECE8, dark: 0x3A2422)
        /// (Roomier project page) A soft field (search, a picked row), a row under the pointer, and the quiet line between parts.
        static let field = Swatch(light: 0xF1EEE5, dark: 0x282825)
        static let hover = Swatch(light: 0xF4F1E8, dark: 0x272724)
        static let rule = Swatch(light: 0xE4E0D5, dark: 0x31302C)
        /// A thread's work waits to be looked at (green), and hasn't been yet (blue).
        static let review = Swatch(light: 0x2C7A45, dark: 0x6CC488)
        static let unread = Swatch(light: 0x23439B, dark: 0x9DB5FF)
        /// Text on a solid ink face.
        static let onInk = Swatch(light: 0xF7F5EF, dark: 0x141413)
    }

    static var paper: Color { Swatch.paper.color }
    static var card: Color { Swatch.card.color }
    static var ink: Color { Swatch.ink.color }
    static var inkSecondary: Color { Swatch.inkSecondary.color }
    static var inkFaint: Color { Swatch.inkFaint.color }
    static var accent: Color { Swatch.accent.color }
    static var warningText: Color { Swatch.warningText.color }

    // MARK: Metrics (points)

    /// Card and control outlines.
    static let line: CGFloat = 1.75
    /// Dividers, faint threads.
    static let hairline: CGFloat = 1.1
    /// Marker strokes: underlines, circles, checks.
    static let marker: CGFloat = 2.6
    /// Hard offset of the checkerboard shadow.
    static let shadowOffset: CGFloat = 4
    /// Compact controls' shadow offset.
    static let compactShadowOffset: CGFloat = 3
    /// One checkerboard cell. 1.5 pt reads as print texture, not grey.
    static let checkerCell: CGFloat = 1.5
    /// Dot-grid tile and dot diameter.
    static let dotSpacing: CGFloat = 18
    static let dotSize: CGFloat = 1.6
    static let cornerRadius: CGFloat = 12
    static let compactCornerRadius: CGFloat = 10
    /// Typical wobble of a hand-drawn edge.
    static let wobble: CGFloat = 0.9

    // MARK: Type

    /// Root font design for chrome: SF Rounded (felt-tip friendly, still crisp).
    static let fontDesign: Font.Design = .rounded

    /// Titles: New York italic, the most "written" system face.
    static func titleFont(_ style: Font.TextStyle = .largeTitle, weight: Font.Weight = .bold) -> Font {
        .system(style, design: .serif, weight: weight).italic()
    }

    static func bodyFont(_ style: Font.TextStyle = .body, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .rounded, weight: weight)
    }

    /// AppKit equivalents for NSView-based chrome.
    /// (Perf, n8) Both are pure in (size, weight) and called on every layout pass, so each built font is kept.
    static func nsBodyFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        cachedFont(FontKey(title: false, size: size, weight: weight.rawValue)) {
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        }
    }

    static func nsTitleFont(size: CGFloat, weight: NSFont.Weight = .bold) -> NSFont {
        cachedFont(FontKey(title: true, size: size, weight: weight.rawValue)) {
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            var descriptor = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
            descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.italic))
            return NSFont(descriptor: descriptor, size: size) ?? base
        }
    }

    private struct FontKey: Hashable {
        var title: Bool, size: CGFloat, weight: CGFloat
    }
    nonisolated(unsafe) private static var fontCache: [FontKey: NSFont] = [:]
    private static let fontCacheLock = NSLock()

    private static func cachedFont(_ key: FontKey, build: () -> NSFont) -> NSFont {
        fontCacheLock.lock()
        let cached = fontCache[key]
        fontCacheLock.unlock()
        if let cached { return cached }
        let font = build()
        fontCacheLock.lock()
        if fontCache.count > 256 { fontCache.removeAll(keepingCapacity: true) }
        fontCache[key] = font
        fontCacheLock.unlock()
        return font
    }

    /// New York upright, for long reading (Reader).
    static func nsReadingFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .regular)
        return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    // MARK: Seeds

    /// FNV-1a: stable across launches (unlike `hashValue`). Use for per-tab/space/card wobble seeds.
    static func seed(for text: String) -> Int {
        var h: UInt64 = 0xCBF29CE484222325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001B3 }
        return Int(truncatingIfNeeded: h & 0x7FFF_FFFF)
    }

    // MARK: Motion

    /// macOS's Reduce Motion (a test sets its own answer: it can't change the Mac's setting).
    @MainActor
    static var systemReducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// True when motion must stop: the system Reduce Motion setting, the `--reduce-motion` launch flag, or
    /// (M8) the "Always reduce motion" setting chosen during onboarding or in Settings.
    @MainActor
    static var reduceMotion: Bool {
        systemReducesMotion() || AereLaunchOptions.current.reduceMotion
            || AereSettings.shared.alwaysReduceMotion
    }
}

// MARK: - Space themes

/// A Space's tactile colour theme (Arc's per-Space colour, in Aere's palette). Faces are the Space bezel /
/// switcher chip fill; `outline` is its ink edge; `label` is text on the face.
nonisolated enum SpaceTheme: String, CaseIterable, Codable, Sendable, Identifiable {
    case paper, ink, red, blue, green

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .paper: "Paper"
        case .ink: "Ink"
        case .red: "Red"
        case .blue: "Blue"
        case .green: "Moss"
        }
    }

    var face: AereTheme.Swatch {
        switch self {
        case .paper: .init(light: 0xFFFDF8, dark: 0x4A4843)
        case .ink: .init(light: 0x1C1B19, dark: 0x0E0E0D)
        case .red: .init(light: 0xC22626, dark: 0x9A2020)
        case .blue: .init(light: 0x23439B, dark: 0x24407F)
        case .green: .init(light: 0x2C5C3B, dark: 0x2A5038)
        }
    }

    var pressed: AereTheme.Swatch {
        switch self {
        case .paper: .init(light: 0xDEDCD6, dark: 0x6A675F)
        case .ink: .init(light: 0x46443F, dark: 0x3A3936)
        case .red: .init(light: 0x951B1B, dark: 0xB93A3A)
        case .blue: .init(light: 0x183073, dark: 0x36569E)
        case .green: .init(light: 0x1D4128, dark: 0x3C6A4C)
        }
    }

    var outline: AereTheme.Swatch {
        switch self {
        case .paper: .init(light: 0x151515, dark: 0xF2F0E8)
        case .ink: .init(light: 0x151515, dark: 0xF2F0E8)
        case .red: .init(light: 0x6E1010, dark: 0xFF9A9A)
        case .blue: .init(light: 0x101F4D, dark: 0x9DB5FF)
        case .green: .init(light: 0x10281A, dark: 0x9FD1B0)
        }
    }

    var label: AereTheme.Swatch {
        switch self {
        case .paper: .init(light: 0x151515, dark: 0xF2F0E8)
        case .ink: .init(light: 0xF7F5EF, dark: 0xF2F0E8)
        case .red, .blue, .green: .init(light: 0xFFFFFF, dark: 0xFFFFFF)
        }
    }
}

// MARK: - SwiftUI font modifiers

extension View {
    /// Serif italic title, pinned against an inherited `.fontDesign(.rounded)` (which would otherwise win).
    func aereTitleFont(_ style: Font.TextStyle = .largeTitle, weight: Font.Weight = .bold) -> some View {
        font(AereTheme.titleFont(style, weight: weight)).fontDesign(.serif)
    }

}
