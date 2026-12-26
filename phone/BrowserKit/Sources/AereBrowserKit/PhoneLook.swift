//
//  PhoneLook.swift
//  AereBrowserKit
//
//  (iPhone browser) A Space's color and icon in plain numbers, worked out as on the Mac (`SpaceColor`), for SwiftUI to draw.
//

import Foundation

public nonisolated struct PhoneLook: Equatable, Sendable {
    public nonisolated struct Tone: Hashable, Sendable {
        public let red: Double, green: Double, blue: Double
        init(_ rgb: SpaceRGB) { (red, green, blue) = (rgb.r, rgb.g, rgb.b) }
    }

    public nonisolated enum Icon: Equatable, Sendable { case symbol(String), emoji(String) }

    private let theme: SpaceTheme
    private let color: SpaceColor?
    public let icon: Icon?
    /// Dark, whatever the phone is.
    private let isPrivate: Bool

    init(theme: String, color: String?, icon: String?) {
        isPrivate = theme == PhoneSpace.privateTheme
        self.theme = SpaceTheme(rawValue: theme) ?? .paper
        self.color = SpaceColor.decode(color)
        self.icon = isPrivate ? .symbol("theatermasks.fill") : SpaceIcon.clean(icon).map { value in SpaceIcon.symbolName(of: value).map(Icon.symbol) ?? .emoji(value) }
    }

    /// Whether this Space is dark, given what the phone is.
    public func isDark(_ systemDark: Bool) -> Bool { isPrivate || color?.isDark(systemDark: systemDark) ?? systemDark }

    /// Nobody gave it a color: it is the phone's own paper.
    public var isPlain: Bool { color == nil && !isPrivate }

    /// Behind everything: one tone, or two or three from the top to the bottom. Ink stays readable on each.
    public func page(dark: Bool) -> [Tone] {
        if isPrivate { return Self.privateTones }
        if let color { return color.tints(dark: dark).map(Tone.init) }
        return [Tone(dark ? SpaceColor.darkPaper : SpaceColor.lightPaper)]
    }

    private static let privateTones = [SpaceRGB(hex: 0x34322F), SpaceRGB(hex: 0x242321)].map(Tone.init)

    /// Its dot in the row of Spaces.
    public func dot(dark: Bool) -> Tone {
        if isPrivate { return Self.privateTones[0] }
        guard let color, let stop = color.stops.first else { return Tone(SpaceRGB(hex: dark ? theme.faceHex.dark : theme.faceHex.light)) }
        return Tone(color.tint(stop, dark: dark).mixed(with: SpaceColor.dotColor(stop, dark: dark), 0.35))
    }
}

extension PhoneSpace {
    public nonisolated var look: PhoneLook { PhoneLook(theme: theme, color: color, icon: icon) }
}
