//
//  AereTheme+Settings.swift
//  Aere Browser
//
//  (Settings redesign, docs/design/settings-redesign) The colours the Settings window adds to the shared ones: a quieter
//  sidebar, the lines round and between rows, the picture's stage and the colours the small pictures are drawn in.
//

import AppKit

extension AereTheme.Swatch {
    /// The page behind the rows, and the sidebar beside it.
    static let settingsPaper = Self(light: 0xF7F5EF, dark: 0x191918)
    static let settingsSidebar = Self(light: 0xEFECE4, dark: 0x141413)
    /// A group of rows.
    static let settingsCard = Self(light: 0xFFFDF8, dark: 0x222220)
    static let settingsInkSecondary = Self(light: 0x5B5953, dark: 0xB0ADA3)
    /// Lines round a group, between its rows, and round menus and the search field.
    static let settingsLine = Self(light: 0xD6D1C5, dark: 0x3B3935)
    /// The row the picture is about, and whatever the pointer is over.
    static let settingsHover = Self(light: 0xF1EDE3, dark: 0x2B2A27)
    /// A switch that is off, a pressed button, a picture's grey area.
    static let settingsField = Self(light: 0xE9E4D8, dark: 0x34322E)
    /// The icon tiles in the sidebar: Aere itself and the browser, the web, smart help.
    static let settingsTileInk = Self(light: 0x35332E, dark: 0x57544D)
    static let settingsTileBlue = Self(light: 0x23439B, dark: 0x36569E)
    static let settingsTileMoss = Self(light: 0x2C5C3B, dark: 0x3C6A4C)
    /// An icon on a tile.
    static let settingsOnTile = Self(light: 0xFFFFFF, dark: 0xFFFFFF)

    // The pictures.
    static let pictureStage = Self(light: 0xECE8DD, dark: 0x2B2A27)
    /// A line of text on a page.
    static let pictureLine = Self(light: 0xCFCABD, dark: 0x54514B)
    /// Three Spaces' sidebars.
    static let pictureCoral = Self(light: 0xEC9576, dark: 0xA4553C)
    static let pictureBlue = Self(light: 0x8DB2E8, dark: 0x3E619C)
    static let pictureMoss = Self(light: 0x9DC7A4, dark: 0x3E6B4A)
    static let pictureLink = Self(light: 0x23439B, dark: 0x9DB5FF)
    static let pictureHighlight = Self(light: 0xF6E08F, dark: 0x6B5A1C)
    static let pictureAd = Self(light: 0xF3D9A4, dark: 0xC99A3F)
    /// A video, and the lettering on an ad: dark in light and dark alike.
    static let pictureVideo = Self(light: 0x1C1B19, dark: 0x1C1B19)
    static let pictureVideoTrack = Self(light: 0x5B5953, dark: 0x5B5953)
    static let pictureVideoPlay = Self(light: 0xF7F5EF, dark: 0xF7F5EF)
    /// A private window.
    static let picturePrivate = Self(light: 0x8C887D, dark: 0x5A574F)
}
