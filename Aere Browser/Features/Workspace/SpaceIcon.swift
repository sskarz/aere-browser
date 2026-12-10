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

    /// Draws the icon centred in `rect` in the current (possibly flipped) graphics context.
    static func draw(_ value: String, in rect: CGRect, dark: Bool, emphasis: CGFloat = 1) {
        if let name = symbolName(of: value) {
            guard let image = symbolImage(name, size: rect.height * 0.8, dark: dark) else { return }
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
        tinted[key] = image
        return image
    }
}
