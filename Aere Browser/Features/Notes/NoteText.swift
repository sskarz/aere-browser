//
//  NoteText.swift
//  Aere Browser
//
//  (M14) The editor's text model: how a `NoteDocument` looks as an attributed string and back. The text storage
//  carries only what the model has a place for:
//
//    aere.note.kind     the paragraph's block kind (on every character of the paragraph, its newline too)
//    aere.note.checked  a checklist item's state (same range)
//    aere.note.bold / aere.note.italic   the run flags (fonts are derived from them, never read back)
//    underline / strikethrough / link    standard attributes
//
//  Fonts, paragraph styles and colours are derived from those (`NoteStyle`), so nothing pasted, dropped or typed
//  can carry a colour, a background, an attachment or a font into a note: `NoteText.document(from:)` reads only the
//  attributes above, and the paste / drop code (NoteEditorView.swift) rebuilds everything it takes in through
//  `NoteDocument` first.
//

import AppKit
import Foundation

extension NSAttributedString.Key {
    static let noteKind = NSAttributedString.Key("aere.note.kind")
    static let noteChecked = NSAttributedString.Key("aere.note.checked")
    static let noteBold = NSAttributedString.Key("aere.note.bold")
    static let noteItalic = NSAttributedString.Key("aere.note.italic")
}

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

@MainActor
enum NoteText {
    /// The attributed text of a document: one paragraph per block, each ended by a newline except the last.
    static func attributed(_ document: NoteDocument) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in document.blocks.enumerated() {
            for run in block.runs where !run.text.isEmpty {
                result.append(NSAttributedString(string: run.text, attributes: NoteStyle.attributes(
                    kind: block.kind, checked: block.checked, bold: run.bold, italic: run.italic, underline: run.underline,
                    strike: run.strike, link: run.link.flatMap { NoteLink.sanitized($0) })))
            }
            if index < document.blocks.count - 1 {
                result.append(NSAttributedString(string: "\n",
                                                 attributes: NoteStyle.attributes(kind: block.kind, checked: block.checked)))
            }
        }
        return result
    }

    /// The typing attributes for an empty paragraph of `block`'s kind at the end of a document.
    static func typingAttributes(for block: NoteDocument.Block?) -> [NSAttributedString.Key: Any] {
        NoteStyle.attributes(kind: block?.kind ?? .body, checked: block?.checked ?? false)
    }

    static func kind(in attrs: [NSAttributedString.Key: Any]) -> NoteDocument.Kind {
        (attrs[.noteKind] as? String).flatMap(NoteDocument.Kind.init(rawValue:)) ?? .body
    }

    /// The document of an attributed string. `trailing` is the kind (and state) of an empty paragraph after a final
    /// newline (its characters don't exist, so the caller says what the text view would type there).
    static func document(from text: NSAttributedString, trailing: (kind: NoteDocument.Kind, checked: Bool) = (.body, false))
        -> NoteDocument {
        let ns = text.string as NSString
        var blocks: [NoteDocument.Block] = []
        let length = ns.length

        func block(for paragraph: NSRange) -> NoteDocument.Block {
            var content = paragraph
            // The newline (or CRLF) is not part of the block's text.
            while content.length > 0, [10, 13, 0x2028, 0x2029].contains(ns.character(at: NSMaxRange(content) - 1)) {
                content.length -= 1
            }
            let kind: NoteDocument.Kind
            var checked = false
            if paragraph.length > 0 {
                let attrs = text.attributes(at: paragraph.location, effectiveRange: nil)
                kind = Self.kind(in: attrs)
                checked = kind == .check && (attrs[.noteChecked] as? Bool ?? false)
            } else {
                (kind, checked) = trailing
            }
            var runs: [NoteDocument.Run] = []
            if content.length > 0 {
                text.enumerateAttributes(in: content, options: []) { attrs, range, _ in
                    let piece = NoteDocument.cleaned(ns.substring(with: range))
                    guard !piece.isEmpty else { return }
                    let link = (attrs[.link] as? URL).flatMap { NoteLink.sanitized($0.absoluteString)?.absoluteString }
                    runs.append(.init(text: piece, bold: attrs[.noteBold] != nil, italic: attrs[.noteItalic] != nil,
                                      underline: (attrs[.underlineStyle] as? Int ?? 0) != 0,
                                      strike: (attrs[.strikethroughStyle] as? Int ?? 0) != 0, link: link))
                }
            }
            return NoteDocument.Block(kind: kind, checked: checked, runs: runs).normalized()
        }

        var location = 0
        while true {
            let paragraph = ns.paragraphRange(for: NSRange(location: location, length: 0))
            blocks.append(block(for: paragraph))
            location = NSMaxRange(paragraph)
            if location >= length {
                // A final newline leaves one more, empty paragraph (it has no characters to carry its kind).
                if paragraph.length > 0, endsWithNewline(ns) { blocks.append(block(for: NSRange(location: length, length: 0))) }
                break
            }
        }
        return NoteDocument(blocks: blocks)
    }

    private static func endsWithNewline(_ ns: NSString) -> Bool {
        guard ns.length > 0 else { return false }
        return [10, 13, 0x2028, 0x2029].contains(ns.character(at: ns.length - 1))
    }

    /// The sidebar title of the text as it stands (the first line with something written in it), without making a
    /// document: cheap enough for every keystroke.
    static func title(of text: String) -> String {
        for candidate in text.prefix(2000).split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            if let line = NoteDocument.titleLine(String(candidate)) { return line }
        }
        return NoteDocument.untitled
    }
}
