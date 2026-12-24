//
//  SpaceTheme.swift
//  Aere Browser
//
//  The colours a Space can have without one of its own (`AereTheme.swift` draws with them).
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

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

    /// The sRGB of its face, light and dark.
    var faceHex: (light: UInt32, dark: UInt32) {
        switch self {
        case .paper: (light: 0xFFFDF8, dark: 0x4A4843)
        case .ink: (light: 0x1C1B19, dark: 0x0E0E0D)
        case .red: (light: 0xC22626, dark: 0x9A2020)
        case .blue: (light: 0x23439B, dark: 0x24407F)
        case .green: (light: 0x2C5C3B, dark: 0x2A5038)
        }
    }
}
