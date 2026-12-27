//
//  NoteStyle.swift
//  Aere Browser
//
//  (M14) What the note kinds look like on the Mac.
//

import AppKit
import Foundation

/// Fonts and paragraph styles of the note kinds (Scribble: New York for the text, italic headings).
@MainActor
enum NoteStyle {
    static let bodySize: CGFloat = 15
    static let h1Size: CGFloat = 27
    static let h2Size: CGFloat = 20
    /// Room left of a list item's text for its marker.
    static let listIndent: CGFloat = 28

    private static var fontCache: [String: NSFont] = [:]

    static func font(kind: NoteDocument.Kind, bold: Bool, italic: Bool) -> NSFont {
        let key = "\(kind.rawValue)\(bold ? "b" : "")\(italic ? "i" : "")"
        if let cached = fontCache[key] { return cached }
        let size: CGFloat = kind == .h1 ? h1Size : kind == .h2 ? h2Size : bodySize
        let weight: NSFont.Weight = kind.isHeading ? (bold ? .black : .semibold) : (bold ? .bold : .regular)
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        var descriptor = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
        // Headings are written in italics; an italic run in a heading reads upright (the usual reversal).
        if kind.isHeading != italic { descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.italic)) }
        let font = NSFont(descriptor: descriptor, size: size) ?? base
        fontCache[key] = font
        return font
    }

    static func paragraphStyle(_ kind: NoteDocument.Kind) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = kind.isHeading ? 2 : 3
        style.paragraphSpacing = kind.isList ? 2 : kind.isHeading ? 6 : 5
        style.paragraphSpacingBefore = kind == .h1 ? 10 : kind == .h2 ? 6 : 0
        if kind.isList {
            style.firstLineHeadIndent = listIndent
            style.headIndent = listIndent
        }
        return style
    }

    static var ink: NSColor { AereTheme.Swatch.ink.nsColor }
    static var faded: NSColor { AereTheme.Swatch.inkSecondary.nsColor }

    /// Every attribute a character of `kind` carries (the run flags are added by the caller).
    static func attributes(kind: NoteDocument.Kind, checked: Bool = false, bold: Bool = false, italic: Bool = false,
                           underline: Bool = false, strike: Bool = false, link: URL? = nil) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font(kind: kind, bold: bold, italic: italic),
            .paragraphStyle: paragraphStyle(kind),
            .foregroundColor: kind == .check && checked ? faded : ink,
            .noteKind: kind.rawValue,
        ]
        if kind == .check { attrs[.noteChecked] = checked }
        if bold { attrs[.noteBold] = true }
        if italic { attrs[.noteItalic] = true }
        if underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link { attrs[.link] = link }
        return attrs
    }
}
