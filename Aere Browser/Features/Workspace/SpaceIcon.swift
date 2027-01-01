//
//  SpaceIcon.swift
//  Aere Browser
//
//  (2026-12-10; 2026-12-31 a20 v3) A Space's icon: one emoji (typed into the editor's quiet Emoji field) or
//  one of 47 cohesive hand-drawn ink icons (plus "dot" = 48 choices across 3 paged rows of 16).
//  Stored as text in `spaces.icon`: the emoji itself or `sf:<name>`. Existing saved/synced legacy SF Symbol names
//  stay valid and map to their hand-drawn ink equivalent when drawn.
//  Anything else reads as nil (the coloured dot). Drawn in `SpaceIcon+Drawing.swift` (Mac) and via `PenDrawing` (iPhone).
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

nonisolated enum SpaceIcon {
    /// The token representing the plain coloured dot (no icon) in the paged picker grid.
    static let dotToken = "dot"
    static let perPage = 16

    /// The 47 cohesive hand-drawn ink icons offered across 3 pages (+ `dotToken` as slot 0 of page 1 = 48 total).
    static let symbols = [
        // Page 1: Everyday & Work (15 + dot = 16)
        "house", "briefcase", "book", "paintbrush", "terminal",
        "leaf", "star", "flame", "globe", "bolt",
        "sparkle", "rocket", "coffee", "code", "folder",
        // Page 2: Life, Craft & Play (16)
        "music", "heart", "airplane", "camera", "compass",
        "moon", "sun", "wrench", "gamepad", "film",
        "gradcap", "bag", "headphones", "mountain", "pencil", "telescope",
        // Page 3: Focus & More (16)
        "calendar", "clock", "bookmark", "key", "lock",
        "shield", "bell", "chat", "paw", "bike",
        "palette", "lab", "pin", "mail", "layers", "paperplane",
    ]

    /// All 48 grid items (plain dot + 47 hand-drawn ink icons).
    static let gridItems: [String] = [dotToken] + symbols

    /// 3 paged rows of 16 items (`1/3`, `2/3`, `3/3`).
    static let pages: [[String]] = stride(from: 0, to: gridItems.count, by: perPage).map { start in
        Array(gridItems[start..<min(start + perPage, gridItems.count)])
    }

    static var pageCount: Int { pages.count }

    /// Backwards-compatibility map from earlier SF Symbol names to their hand-drawn ink ID.
    static let legacyAliases: [String: String] = [
        "hammer": "wrench",
        "gamecontroller": "gamepad",
        "music.note": "music",
        "cart": "bag",
        "graduationcap": "gradcap",
    ]

    /// Hand-drawn ink SVG path data (24 × 24 viewBox, absolute M/L/H/V/C/A/Z commands only).
    static let svgPaths: [String: String] = [
        // Page 1: Everyday & Work
        "house": "M3.8 11.4C7 8.4 9.6 6.2 12.1 4.4C14.8 6.4 17.4 8.6 20.2 11.2M6.4 9.8C6.2 13.4 6.5 16.4 6.6 19.4C10.2 19.2 13.8 19.5 17.5 19.3C17.6 16.2 17.4 13.1 17.6 9.8M10.4 19.2V14.5C11.4 14.3 12.6 14.3 13.6 14.6V19.2",
        "briefcase": "M4.2 8.6C9.4 8.2 14.8 8.4 19.8 8.7C20 12.2 19.7 15.6 19.9 18.8C14.6 19.1 9.4 18.8 4.1 19C4.3 15.4 4 12 4.2 8.6ZM8.9 8.4C8.8 6.6 9.2 5 10.6 4.8C11.8 4.6 13.2 4.7 14.4 5C15.1 5.5 15.2 7 15 8.4M4.3 13.1C9.5 13.6 14.5 13.5 19.7 12.9",
        "book": "M4.4 5.8C6.8 4.9 9.5 5.1 12 6.7C14.6 5 17.3 4.9 19.6 5.7C19.4 10.1 19.7 14.3 19.5 18.5C17.1 17.7 14.6 17.8 12 19.4C9.4 17.8 6.9 17.7 4.5 18.6C4.7 14.4 4.3 10.1 4.4 5.8ZM12 6.7C11.8 11 12.1 15.1 12 19.4",
        "paintbrush": "M18.6 4.3C19.4 4.9 19.7 5.6 19.3 6.2C16.8 8.8 14.2 11.4 11.5 13.7C10.9 13.1 10.3 12.5 9.8 12C12.5 9.3 15.6 6.6 18.6 4.3ZM10.4 12.6C7.8 12.7 6.8 14.5 6.5 16.5C6.2 18 4.4 18.7 4.4 18.7C7.5 19.9 11.6 18.6 12.1 15.2",
        "terminal": "M3.8 5.6C9.3 5.2 14.8 5.4 20.2 5.7C20.4 10.1 20.1 14.4 20.3 18.4C14.7 18.7 9.2 18.4 3.7 18.6C3.9 14.2 3.6 9.9 3.8 5.6ZM7.4 9.4C8.6 10.3 9.7 11.2 10.7 12.1C9.5 13 8.5 13.9 7.3 14.7M12.4 14.7C14 14.5 15.5 14.6 16.8 14.5",
        "leaf": "M5 19.1C5.1 11.4 10.4 5.4 19.2 4.9C18.6 13.6 13.1 19.2 5 19.1ZM5 19.1C7.9 16.1 10.7 13.2 13.6 10.6",
        "star": "M12.1 3.7C13 5.6 13.9 7.4 14.7 9.1C16.7 9.3 18.5 9.5 20.3 9.8C18.8 11.2 17.5 12.4 16.1 13.7C16.5 15.6 16.9 17.4 17.2 19.3C15.4 18.3 13.8 17.4 12 16.4C10.3 17.4 8.6 18.3 6.8 19.2C7.2 17.3 7.6 15.5 7.9 13.6C6.5 12.3 5.1 11.1 3.7 9.7C5.6 9.4 7.4 9.2 9.4 8.9C10.2 7.2 11.2 5.4 12.1 3.7Z",
        "flame": "M12.5 3.6C15.1 7.1 18.5 9.8 18.4 14.1C18.3 17.8 15.4 20.4 11.9 20.4C8.3 20.4 5.6 17.8 5.6 14.1C5.6 11.3 7.2 9.2 8.6 8C8.5 10.1 9.8 11.1 10.8 11.1C10.2 8.6 11.1 5.6 12.5 3.6Z",
        "globe": "M12 3.6C16.8 3.5 20.4 7.3 20.4 12C20.4 16.8 16.7 20.5 11.9 20.4C7.2 20.3 3.6 16.7 3.6 11.9C3.6 7.2 7.3 3.7 12 3.6ZM4 12.1C9.2 11.7 14.8 12.3 20 11.9M12 3.7C14.6 6.2 15.5 9 15.5 12C15.5 15.1 14.5 17.9 12 20.3C9.4 17.9 8.5 15.1 8.5 12C8.5 8.9 9.5 6.1 12 3.7Z",
        "bolt": "M13.6 3.5C10.9 7.1 8.2 10.4 5.8 13.3C8.2 13.2 10.3 13.1 12.1 13.2C11.4 15.7 10.8 18.1 10.3 20.5C13.1 16.9 15.8 13.6 18.2 10.7C15.9 10.8 13.8 10.9 12 10.8C12.6 8.3 13.1 5.9 13.6 3.5Z",
        "sparkle": "M12 3.6C12.6 7.8 14.2 11.2 20.2 12C14.3 12.7 12.6 16.1 12 20.4C11.3 16.2 9.7 12.8 3.8 12C9.8 11.3 11.4 7.9 12 3.6Z",
        "rocket": "M14.2 14.2C17.4 11.4 19.2 7.8 19.4 4.5C16.1 4.7 12.5 6.5 9.7 9.7L6.2 10.3L4.4 13.4L8.2 13.8L10.2 15.8L10.6 19.6L13.7 17.8ZM14.5 9.5A1.3 1.3 0 1 0 14.6 9.5M6.2 17.8C5.3 18.6 4.7 19.3 4.3 19.8",
        "coffee": "M5 9.5C9.2 9.2 13.2 9.3 16.5 9.5C16.4 13.8 15.4 18.2 10.8 18.4C6.2 18.3 5.1 13.9 5 9.5ZM16.5 10.8C18.8 10.6 19.9 11.8 19.8 13.4C19.7 14.9 18.4 15.8 16.1 15.7M8.5 6.6C8.1 5.5 8.8 4.6 8.5 3.6M12.5 6.6C12.1 5.5 12.8 4.6 12.5 3.6",
        "code": "M8.6 7.5C6.8 9.2 5.4 10.6 4 12.1C5.5 13.5 7 15 8.7 16.5M15.4 7.5C17.2 9.2 18.6 10.6 20 12.1C18.5 13.5 17 15 15.3 16.5M13.4 5.4C12.5 9.8 11.5 14.2 10.6 18.6",
        "folder": "M3.8 6.8C3.9 5.9 4.5 5.4 5.5 5.4H9.6L11.4 7.6H18.8C19.7 7.6 20.2 8.2 20.2 9.1C20.1 12.3 20.3 15.2 20.1 17.8C20 18.7 19.4 19.1 18.4 19.1C13.6 18.9 8.9 19.2 5.2 19C4.2 18.9 3.8 18.3 3.8 17.4Z",
        // Page 2: Life, Craft & Play
        "music": "M8.8 17.8A2.5 2.5 0 1 1 8.8 12.8A2.5 2.5 0 0 1 8.8 17.8ZM17.8 15.8A2.5 2.5 0 1 1 17.8 10.8A2.5 2.5 0 0 1 17.8 15.8ZM11.2 15.2C11.1 12 11.3 8.9 11.2 6.1C14.4 5.4 17.4 4.8 20.3 4.4C20.2 7.3 20.4 10.2 20.2 13.2",
        "heart": "M12 19.3C7.4 15.9 4.1 12.8 4.2 9.1C4.3 6.3 6.7 4.7 9.1 5.1C10.5 5.4 11.5 6.3 12 7.4C12.6 6.3 13.6 5.4 15 5.1C17.4 4.7 19.8 6.3 19.8 9.1C19.9 12.8 16.6 15.9 12 19.3Z",
        "airplane": "M20.1 4.9C16.7 7.9 13.3 10.8 10 13.6M20.1 4.9C18.1 9.8 16 14.8 13.9 19.6C12.5 17.5 11.2 15.5 10 13.6C8.1 12.5 6.2 11.5 4.3 10.5C9.5 8.5 14.8 6.7 20.1 4.9Z",
        "camera": "M4 8.4C5.4 8.2 6.8 8.3 8.1 8.2L9.4 5.8H14.6L15.9 8.2C17.3 8.3 18.7 8.2 20 8.5C20.2 12 20 15.4 20.1 18.4C14.7 18.7 9.3 18.5 3.9 18.5C4.1 15.1 3.9 11.7 4 8.4ZM12 10.4A3.1 3.1 0 1 0 12.1 10.4Z",
        "compass": "M12 3.7A8.3 8.3 0 1 0 12.1 3.7ZM15.4 8.6C14.5 10.8 13.6 12.6 12.8 13.4C11.9 14.2 10.1 15 8.6 15.4C9.5 13.2 10.4 11.4 11.2 10.6C12.1 9.8 13.9 9 15.4 8.6Z",
        "moon": "M14.6 4.1C9.5 3.9 5.3 7.7 5.3 12.6C5.3 17.3 9.2 20.4 13.8 20.3C16.6 20.2 19 18.9 20.2 16.7C14.9 17.7 10.4 13.7 11.4 8.7C11.8 6.9 12.9 5.2 14.6 4.1Z",
        "sun": "M12 7.4A4.6 4.6 0 1 0 12.1 7.4ZM12 2.8V4.6M12 19.4V21.2M2.8 12H4.6M19.4 12H21.2M5.5 5.5L6.9 6.9M17.1 17.1L18.5 18.5M18.5 5.5L17.1 6.9M6.9 17.1L5.5 18.5",
        "wrench": "M14.8 5.2C12.8 5.6 11.5 7.5 12 9.6L5.2 16.4C4.4 17.2 4.5 18.4 5.3 19.1C6.1 19.8 7.3 19.7 8 18.9L14.8 12.1C16.9 12.6 18.8 11.3 19.2 9.3L16.8 10.6L14.2 8Z",
        "gamepad": "M6.5 8.5C9.8 8.2 14.2 8.2 17.5 8.5C19.6 8.9 20.6 12.1 20.2 15.8C20 17.6 18.5 18.2 17.3 17.2L15.1 15.1H8.9L6.7 17.2C5.5 18.2 4 17.6 3.8 15.8C3.4 12.1 4.4 8.9 6.5 8.5ZM8.5 10.7V13.7M7 12.2H10M15.4 11.4H15.5M17.1 12.9H17.2",
        "film": "M4 5.5H20V18.5H4ZM8 5.5V18.5M16 5.5V18.5M4 9.8H8M4 14.2H8M16 9.8H20M16 14.2H20",
        "gradcap": "M2.8 9.8L12 5.4L21.2 9.8L12 14.2ZM6.4 11.6V16.4C8.4 18 15.6 18 17.6 16.4V11.6M20.4 10.5V16.5",
        "bag": "M5.5 8.5H18.5L19.4 19.2H4.6ZM8.8 8.4V6.8C8.8 4.9 10.2 3.8 12 3.8C13.8 3.8 15.2 4.9 15.2 6.8V8.4",
        "headphones": "M4.5 14.2V12C4.5 7.7 7.8 4.5 12 4.5C16.2 4.5 19.5 7.7 19.5 12V14.2M4.5 13.8H7.2V18.8H5.4C4.7 18.8 4.5 18.1 4.5 17.2ZM19.5 13.8H16.8V18.8H18.6C19.3 18.8 19.5 18.1 19.5 17.2Z",
        "mountain": "M3 18.8C5.4 14.1 7.6 9.8 9.8 6C11.5 9.1 13.1 12.1 14.7 15.1M11.6 12.2C13 10.5 14.1 9.2 15.2 7.8C17.1 11.3 19.1 15.1 21 18.8H3",
        "pencil": "M15.4 4.6L19.4 8.6L8.8 19.2L4.2 19.8L4.8 15.2ZM13.4 6.6L17.4 10.6",
        "telescope": "M4.5 13.2L17.8 6.4L19.8 10.4L6.4 16.4ZM11.8 13.8L8.4 19.6M12.6 13.5L15.8 19.6M12.2 13.6V19.4",
        // Page 3: Focus & More
        "calendar": "M4.2 6.6H19.8V19.2H4.2ZM4.2 10.8H19.8M8.4 4V7.4M15.6 4V7.4M8.5 14.5H10.5",
        "clock": "M12 3.8A8.2 8.2 0 1 0 12.1 3.8ZM12 7.5V12.2L15.4 14.2",
        "bookmark": "M6.5 4.4H17.5V19.6L12 15.4L6.5 19.6Z",
        "key": "M8.8 14.2A4.2 4.2 0 1 1 8.8 5.8A4.2 4.2 0 0 1 8.8 14.2ZM12.8 10H20.4M17.2 10V13.4M19.8 10V12.6",
        "lock": "M5.5 10.6H18.5V19.4H5.5ZM8.4 10.5V7.8C8.4 5.5 10 4.2 12 4.2C14 4.2 15.6 5.5 15.6 7.8V10.5M12 14V16.4",
        "shield": "M12 3.8C15.2 5.2 17.6 5.6 19.4 5.9C19.5 12.6 16.9 17.2 12 20.2C7.1 17.2 4.5 12.6 4.6 5.9C6.4 5.6 8.8 5.2 12 3.8Z",
        "bell": "M6 16.4C7.5 14.4 6.5 11.9 7.2 9.4C8 6 16 6 16.8 9.4C17.5 11.9 16.5 14.4 18 16.4ZM10 19.4C11 20.6 13 20.6 14 19.4",
        "chat": "M4.5 5.8H19.5V15.4H10.4L6.4 19V15.4H4.5Z",
        // Oval toe pads written with cubic Béziers so both Mac CGPath and iPhone circular-arc PenDrawing match identically.
        "paw": "M12 12.8C9.2 12.8 7.5 15.1 7.8 17.3C8.1 19 10.2 18.8 12 18.4C13.8 18.8 15.9 19 16.2 17.3C16.5 15.1 14.8 12.8 12 12.8ZM7.2 8.6C8 8.6 8.6 9.4 8.6 10.4C8.6 11.4 8 12.2 7.2 12.2C6.4 12.2 5.8 11.4 5.8 10.4C5.8 9.4 6.4 8.6 7.2 8.6ZM10.4 6.3C11.2 6.3 11.8 7.2 11.8 8.2C11.8 9.2 11.2 10.1 10.4 10.1C9.6 10.1 9 9.2 9 8.2C9 7.2 9.6 6.3 10.4 6.3ZM13.8 6.3C14.6 6.3 15.2 7.2 15.2 8.2C15.2 9.2 14.6 10.1 13.8 10.1C13 10.1 12.4 9.2 12.4 8.2C12.4 7.2 13 6.3 13.8 6.3ZM17 8.6C17.8 8.6 18.4 9.4 18.4 10.4C18.4 11.4 17.8 12.2 17 12.2C16.2 12.2 15.6 11.4 15.6 10.4C15.6 9.4 16.2 8.6 17 8.6Z",
        "bike": "M6.5 18.2A3.2 3.2 0 1 1 6.5 11.8A3.2 3.2 0 0 1 6.5 18.2ZM17.5 18.2A3.2 3.2 0 1 1 17.5 11.8A3.2 3.2 0 0 1 17.5 18.2ZM6.5 15L10.4 9.2H15.2L17.5 15M10.4 9.2L12.6 15H6.5M14.2 6.8H16.8",
        // Clean cubic Bézier painter's palette (no degenerate/zero-length arcs on either renderer).
        "palette": "M12 3.8C7.4 3.8 3.8 7.4 3.8 12C3.8 16.6 7.4 20.2 12 20.2C13.5 20.2 14.3 19.3 14.3 18.2C14.3 17.1 15.1 16.3 16.4 16.3H17.8C19.3 16.3 20.2 15.1 20.2 13.4C20.2 7.8 16.7 3.8 12 3.8ZM8.4 10H8.5M11.8 7.8H11.9M15.4 10H15.5",
        "lab": "M9.2 4.5H14.8M10.5 4.5V9.6L5.6 17.6C5 18.5 5.6 19.4 6.8 19.4H17.2C18.4 19.4 19 18.5 18.4 17.6L13.5 9.6V4.5M8.2 14.5H15.8",
        "pin": "M12 20.2C12 20.2 17.6 14.8 17.6 10.2A5.62 5.62 0 1 0 6.4 10.2C6.4 14.8 12 20.2 12 20.2ZM12 8.6A1.7 1.7 0 1 0 12.1 8.6Z",
        "mail": "M4 6.4H20V17.6H4ZM4.4 7L12 13L19.6 7",
        "layers": "M12 4.5L20 8.8L12 13.1L4 8.8ZM4 12.6L12 16.9L20 12.6M4 16.2L12 20.4L20 16.2",
        "paperplane": "M3.8 11.4L20.2 4.8L16.4 19.4L11.2 14.6ZM11.2 14.6L20.2 4.8",
    ]

    /// VoiceOver / tooltip labels for every icon (plus `dot`).
    static let displayNames: [String: String] = [
        "dot": "Dot",
        "house": "House",
        "briefcase": "Briefcase",
        "book": "Book",
        "paintbrush": "Paintbrush",
        "terminal": "Terminal",
        "leaf": "Leaf",
        "star": "Star",
        "flame": "Flame",
        "globe": "Globe",
        "bolt": "Bolt",
        "sparkle": "Sparkle",
        "rocket": "Rocket",
        "coffee": "Coffee",
        "code": "Code",
        "folder": "Folder",
        "music": "Music",
        "heart": "Heart",
        "airplane": "Airplane",
        "camera": "Camera",
        "compass": "Compass",
        "moon": "Moon",
        "sun": "Sun",
        "wrench": "Wrench",
        "gamepad": "Gamepad",
        "film": "Film",
        "gradcap": "School",
        "bag": "Bag",
        "headphones": "Headphones",
        "mountain": "Mountain",
        "pencil": "Pencil",
        "telescope": "Telescope",
        "calendar": "Calendar",
        "clock": "Clock",
        "bookmark": "Bookmark",
        "key": "Key",
        "lock": "Lock",
        "shield": "Shield",
        "bell": "Bell",
        "chat": "Chat",
        "paw": "Paw",
        "bike": "Bike",
        "palette": "Palette",
        "lab": "Lab",
        "pin": "Pin",
        "mail": "Mail",
        "layers": "Layers",
        "paperplane": "Paper Plane",
    ]

    static let symbolPrefix = "sf:"
    /// The longest emoji sequence kept (a family with skin tones is 35 bytes).
    static let maxBytes = 40

    static func symbolValue(_ name: String) -> String { symbolPrefix + name }

    /// The recognized symbol name of a stored value (canonical or legacy SF Symbol alias), if it is one.
    static func symbolName(of value: String) -> String? {
        guard value.hasPrefix(symbolPrefix) else { return nil }
        let name = String(value.dropFirst(symbolPrefix.count))
        return symbols.contains(name) || legacyAliases[name] != nil ? name : nil
    }

    /// Maps a stored or legacy symbol name to its canonical hand-drawn ink ID.
    static func inkID(for name: String) -> String? {
        if symbols.contains(name) { return name }
        if let mapped = legacyAliases[name] { return mapped }
        return nil
    }

    /// The hand-drawn ink SVG path (24 × 24 viewBox) for a canonical or legacy symbol name.
    static func inkPath(for name: String) -> String? {
        inkID(for: name).flatMap { svgPaths[$0] }
    }

    /// Human-readable name for VoiceOver and tooltips.
    static func displayName(for name: String) -> String {
        let key = inkID(for: name) ?? name
        return displayNames[key] ?? key.capitalized
    }

    /// The 0-based icon page (`0..<pageCount`) containing `symbolName` (or 0 for nil / `dot`).
    static func page(containing symbolName: String?) -> Int {
        guard let symbolName, let id = inkID(for: symbolName) else { return 0 }
        return pages.firstIndex { $0.contains(id) } ?? 0
    }

    /// A value as typed or stored, cleaned like a Space name (control and direction characters dropped, trimmed), then
    /// accepted only if it is a known symbol (including legacy SF Symbol aliases) or exactly one emoji. nil: no icon.
    static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let text = SharedSpaceText.cleaned(raw)
        guard !text.isEmpty, text.utf8.count <= maxBytes else { return nil }
        if text.hasPrefix(symbolPrefix) { return symbolName(of: text) == nil ? nil : text }
        return isSingleEmoji(text) ? text : nil
    }

    /// Exactly one grapheme cluster made only of emoji scalars (plus joiners, variation selectors, keycap marks, tag
    /// characters), shown as an emoji: a letter, a digit alone, "©" without its emoji selector and two emoji fail.
    static func isSingleEmoji(_ text: String) -> Bool {
        guard text.count == 1, let character = text.first else { return false }
        let scalars = Array(character.unicodeScalars)
        var presented = false
        var hasEmoji = false
        for scalar in scalars {
            switch scalar.value {
            case 0x200D, 0x20E3, 0xE0020...0xE007F: continue
            case 0xFE0F: presented = true
            default:
                guard scalar.properties.isEmoji else { return false }
                hasEmoji = true
                if scalar.properties.isEmojiPresentation { presented = true }
            }
        }
        guard hasEmoji, presented else { return false }
        // A bare ASCII digit, # or * with a variation selector is not an icon; the keycap sequence is.
        if scalars[0].isASCII { return scalars.contains { $0.value == 0x20E3 } }
        return true
    }
}
