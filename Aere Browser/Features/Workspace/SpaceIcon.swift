//
//  SpaceIcon.swift
//  Aere Browser
//
//  (2026-12-10) A Space's icon: one emoji (typed into the editor's field; the system Character Viewer is ⌃⌘Space) or
//  one of a fixed set of SF Symbols, drawn in ink. Stored as text in `spaces.icon`: the emoji itself or `sf:<name>`.
//  Anything else reads as nil (the coloured dot).
//

import AppKit

enum SpaceIcon {
    /// The symbols the editor offers (and the only names a stored value may hold).
    static let symbols = ["house", "briefcase", "book", "hammer", "paintbrush", "gamecontroller", "music.note", "cart",
                          "airplane", "leaf", "heart", "star", "flame", "graduationcap", "globe", "terminal"]

    static let symbolPrefix = "sf:"
    /// The longest emoji sequence kept (a family with skin tones is 35 bytes).
    nonisolated static let maxBytes = 40

    static func symbolValue(_ name: String) -> String { symbolPrefix + name }

    /// The symbol name of a stored value, if it is one.
    static func symbolName(of value: String) -> String? {
        guard value.hasPrefix(symbolPrefix) else { return nil }
        let name = String(value.dropFirst(symbolPrefix.count))
        return symbols.contains(name) ? name : nil
    }

    /// A value as typed or stored, cleaned like a Space name (control and direction characters dropped, trimmed), then
    /// accepted only if it is a known symbol or exactly one emoji. nil: no icon.
    static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let text = Workspace.cleanedName(raw)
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

    // MARK: Drawing

    private static var tinted: [String: NSImage] = [:]
    /// Icons kept before the cache starts over. A filled icon's key holds the Space's colours, so dragging a colour in
    /// the Space colour picker (an icon Space's dot follows the preview) made a new image per colour and the cache only grew.
    private static let tintedLimit = 256

    private static func remember(_ image: NSImage, for key: String) {
        if tinted.count >= tintedLimit { tinted.removeAll(keepingCapacity: true) }
        tinted[key] = image
    }

    /// (#1408) A Space's look, used to fill a symbol icon: its own colour (1–3 stops, drawn as the same blend as its
    /// dot) or its preset theme's face.
    struct Look: Hashable {
        let color: SpaceColor?
        let theme: SpaceTheme
    }

    /// Draws the icon centred in `rect` in the current (possibly flipped) graphics context. With a `look`, a symbol is
    /// filled with the Space's colour under its ink outline; an emoji keeps its own colours.
    static func draw(_ value: String, in rect: CGRect, dark: Bool, emphasis: CGFloat = 1, look: Look? = nil) {
        if let name = symbolName(of: value) {
            let pointSize = rect.height * 0.8
            let filled = look.flatMap { filledSymbolImage(name, size: pointSize, dark: dark, look: $0) }
            guard let image = filled ?? symbolImage(name, size: pointSize, dark: dark) else { return }
            let size = image.size
            let target = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width,
                                height: size.height)
            image.draw(in: target, from: .zero, operation: .sourceOver, fraction: emphasis, respectFlipped: true, hints: nil)
        } else {
            let font = NSFont.systemFont(ofSize: rect.height * 0.74)
            let text = value as NSString
            let size = text.size(withAttributes: [.font: font])
            text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                      withAttributes: [.font: font])
        }
    }

    /// An ink-coloured copy of the SF Symbol (cached per name, size and appearance).
    static func symbolImage(_ name: String, size: CGFloat, dark: Bool) -> NSImage? {
        let key = "\(name)|\(Int(size.rounded()))|\(dark)"
        if let cached = tinted[key] { return cached }
        let config = NSImage.SymbolConfiguration(pointSize: max(6, size), weight: .medium)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
            return nil
        }
        let color = AereTheme.Swatch.ink.resolved(dark: dark)
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        remember(image, for: key)
        return image
    }

    /// The filled variant of each offered symbol (nil: the symbol is already solid, so it is drawn in colour only).
    static let fillVariants: [String: String?] = [
        "house": "house.fill", "briefcase": "briefcase.fill", "book": "book.fill", "hammer": "hammer.fill",
        "paintbrush": "paintbrush.fill", "gamecontroller": "gamecontroller.fill", "music.note": nil, "cart": "cart.fill",
        "airplane": nil, "leaf": "leaf.fill", "heart": "heart.fill", "star": "star.fill", "flame": "flame.fill",
        "graduationcap": "graduationcap.fill", "globe": "globe.americas.fill", "terminal": "terminal.fill",
    ]

    /// The colours a look fills with: the Space's colours (stronger than its pale chrome), or the preset face. Nil for the ink theme (an ink fill
    /// under an ink outline would be a blot; the plain ink symbol already is that Space's colour).
    static func fillColors(_ look: Look, dark: Bool) -> [SpaceRGB]? {
        if let color = look.color {
            // Mostly the stop's own colour: the chrome's pale tints read as grey in a 16 pt shape.
            return zip(color.tints(dark: dark), color.stops).map { tint, stop in
                tint.mixed(with: SpaceColor.dotColor(stop, dark: dark), 0.75)
            }
        }
        if look.theme == .ink { return nil }
        guard let rgb = look.theme.face.resolved(dark: dark).usingColorSpace(.sRGB) else { return nil }
        return [SpaceRGB(r: rgb.redComponent, g: rgb.greenComponent, b: rgb.blueComponent)]
    }

    /// (#1408) The symbol's solid shape filled with the Space's colour (its blend for 2–3 stops), with the ink outline
    /// on top; cached per name, size, appearance and look.
    static func filledSymbolImage(_ name: String, size: CGFloat, dark: Bool, look: Look) -> NSImage? {
        guard let colors = fillColors(look, dark: dark) else { return nil }
        let key = "fill|\(name)|\(Int(size.rounded()))|\(dark)|\(colors.map(\.hexString).joined(separator: ","))"
        if let cached = tinted[key] { return cached }
        let config = NSImage.SymbolConfiguration(pointSize: max(6, size), weight: .medium)
        let solidName = (fillVariants[name] ?? nil) ?? name
        guard let solid = NSImage(systemSymbolName: solidName, accessibilityDescription: nil)?.withSymbolConfiguration(config)
                ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return nil }
        let outline = (fillVariants[name] ?? nil) == nil ? nil : symbolImage(name, size: size, dark: dark)
        let canvas = NSSize(width: max(solid.size.width, outline?.size.width ?? 0),
                            height: max(solid.size.height, outline?.size.height ?? 0))
        func centred(_ size: NSSize, in rect: NSRect) -> NSRect {
            NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        }
        let image = NSImage(size: canvas, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            solid.draw(in: centred(solid.size, in: rect))
            ctx.saveGState()
            ctx.setBlendMode(.sourceAtop)
            // One colour fills; two or three run corner to corner (top-left → bottom-right) so each shows in a 16 pt icon
            // (the sidebar's soft washes are sized for a whole window and read as one colour here).
            if colors.count == 1 || CGColorSpace(name: CGColorSpace.sRGB) == nil {
                ctx.setFillColor(colors[0].cgColor)
                ctx.fill(rect)
            } else if let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let gradient = CGGradient(colorsSpace: space, colors: colors.map(\.cgColor) as CFArray,
                                                locations: colors.indices.map { CGFloat($0) / CGFloat(colors.count - 1) }) {
                ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            ctx.restoreGState()
            outline?.draw(in: centred(outline!.size, in: rect))
            return true
        }
        remember(image, for: key)
        return image
    }
}
