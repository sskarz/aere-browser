//
//  NoteTextView.swift
//  Aere Browser
//
//  (M14) The note's text view and the layout manager that draws its list markers. TextKit 1 on purpose (the layout
//  manager hook draws bullets, numbers and checkboxes in the margin of a list paragraph without putting characters
//  in the text). The view takes only what the note model can hold (see NoteText.swift): paste, drag and Services go
//  through `NoteDocument` (never the system's rich-text readers for HTML, never attachments), typing attributes come
//  from `NoteStyle`, and the font panel, colours and rulers are switched off.
//

import AppKit
import SwiftUI
import Foundation

// MARK: - Layout manager

/// Draws the markers of list paragraphs (a dot, "1.", a checkbox) in the left margin of their first line.
@MainActor
final class NoteLayoutManager: NSLayoutManager {
    /// The kind (and checked state) of the empty paragraph at the end of the text: it has no characters to carry it.
    var trailingState: () -> (kind: NoteDocument.Kind, checked: Bool) = { (.body, false) }

    static let markerSide: CGFloat = 15

    private func newlineEnds(_ ns: NSString) -> Bool {
        ns.length > 0 && [10, 13, 0x2028, 0x2029].contains(ns.character(at: ns.length - 1))
    }

    func state(ofParagraphAt start: Int) -> (kind: NoteDocument.Kind, checked: Bool) {
        guard let storage = textStorage, start < storage.length else { return trailingState() }
        let attrs = storage.attributes(at: start, effectiveRange: nil)
        let kind = NoteText.kind(in: attrs)
        return (kind, kind == .check && (attrs[.noteChecked] as? Bool ?? false))
    }

    /// The marker's box in text-container coordinates, for the list paragraph starting at `start`.
    func markerRect(forParagraphAt start: Int) -> NSRect? {
        guard let storage = textStorage, let container = textContainers.first, state(ofParagraphAt: start).kind.isList
        else { return nil }
        let line: NSRect
        if start < storage.length {
            guard numberOfGlyphs > 0 else { return nil }
            line = lineFragmentRect(forGlyphAt: min(glyphIndexForCharacter(at: start), numberOfGlyphs - 1),
                                    effectiveRange: nil)
        } else {
            line = extraLineFragmentRect
            guard line.height > 0 else { return nil }
        }
        let side = Self.markerSide
        return NSRect(x: container.lineFragmentPadding + 4, y: line.minY + max(0, (line.height - 3 - side) / 2),
                      width: side, height: side)
    }

    /// 1-based position of a numbered paragraph in its run of numbered paragraphs.
    private func number(ofParagraphAt start: Int, in ns: NSString) -> Int {
        var count = 1
        var p = start
        while p > 0 {
            let previous = ns.paragraphRange(for: NSRange(location: p - 1, length: 0))
            guard let storage = textStorage, NoteText.kind(in: storage.attributes(at: previous.location, effectiveRange: nil)) == .number
            else { break }
            count += 1
            p = previous.location
        }
        return count
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let ns = storage.string as NSString
        let length = ns.length
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let dark = AereTheme.Swatch.isDark(firstTextView?.effectiveAppearance ?? NSApp.effectiveAppearance)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        var p = ns.paragraphRange(for: NSRange(location: min(charRange.location, length), length: 0)).location
        while p <= min(NSMaxRange(charRange), length) {
            let paragraph = ns.paragraphRange(for: NSRange(location: p, length: 0))
            if let rect = markerRect(forParagraphAt: p) {
                let state = state(ofParagraphAt: p)
                let box = rect.offsetBy(dx: origin.x, dy: origin.y)
                ctx.saveGState()
                ctx.setStrokeColor(ink)
                ctx.setFillColor(ink)
                ctx.setLineWidth(1.5)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                switch state.kind {
                case .bullet:
                    ctx.fillEllipse(in: CGRect(x: box.midX - 2.5, y: box.midY - 2.5, width: 5, height: 5))
                case .number:
                    let label = "\(number(ofParagraphAt: p, in: ns))." as NSString
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: AereTheme.nsBodyFont(size: 13, weight: .medium),
                        .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
                    ]
                    let size = label.size(withAttributes: attrs)
                    label.draw(at: NSPoint(x: box.maxX - size.width + 2, y: box.midY - size.height / 2), withAttributes: attrs)
                case .check:
                    let face = box.insetBy(dx: 1, dy: 1)
                    ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 3, seed: p % 97 + 11, wobble: 0.4, outline: true).cgPath)
                    ctx.strokePath()
                    if state.checked {
                        ctx.move(to: CGPoint(x: face.minX + 3, y: face.midY + 0.5))
                        ctx.addLine(to: CGPoint(x: face.midX - 1, y: face.maxY - 3))
                        ctx.addLine(to: CGPoint(x: face.maxX - 2.5, y: face.minY + 2.5))
                        ctx.setLineWidth(2)
                        ctx.strokePath()
                    }
                default:
                    break
                }
                ctx.restoreGState()
            }
            if paragraph.length == 0 { break }
            if NSMaxRange(paragraph) >= length {
                if newlineEnds(ns) {
                    p = length
                    continue
                }
                break
            }
            p = NSMaxRange(paragraph)
        }
    }
}

// MARK: - Text view

@MainActor
final class NoteTextView: NSTextView {
    /// A link was clicked (Option-click places the insertion point instead).
    var onOpenLink: ((URL) -> Void)?
    /// ⌘K.
    var onLinkRequested: (() -> Void)?
    /// The pasteboard paste reads (tests give it a private one; nil = the general pasteboard).
    var pasteboardOverride: NSPasteboard?
    /// Text beyond this many characters is refused (a note is for notes).
    static let maxCharacters = 1_000_000

    var noteLayoutManager: NoteLayoutManager? { layoutManager as? NoteLayoutManager }

    // MARK: Setup

    static func make() -> NoteTextView {
        let storage = NSTextStorage()
        let layoutManager = NoteLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        let view = NoteTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        view.configure()
        layoutManager.trailingState = { [weak view] in view?.trailingState() ?? (.body, false) }
        return view
    }

    private func configure() {
        isRichText = true
        allowsUndo = true
        importsGraphics = false
        allowsImageEditing = false
        usesFontPanel = false
        usesRuler = false
        isRulerVisible = false
        usesFindBar = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isGrammarCheckingEnabled = false
        isContinuousSpellCheckingEnabled = false
        writingToolsBehavior = .none
        allowedWritingToolsResultOptions = [.plainText]
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        drawsBackground = false
        insertionPointColor = AereTheme.Swatch.accent.nsColor
        selectedTextAttributes = [.backgroundColor: AereTheme.Swatch.inkFaint.nsColor.withAlphaComponent(0.55)]
        linkTextAttributes = [.foregroundColor: AereTheme.Swatch.ink.nsColor,
                              .underlineStyle: NSUnderlineStyle.single.rawValue,
                              .cursor: NSCursor.pointingHand]
        textContainerInset = NSSize(width: 36, height: 24)
        typingAttributes = NoteStyle.attributes(kind: .body)
        registerForDraggedTypes([.html, .rtf, .string])
        setAccessibilityIdentifier("aere.noteText")
        setAccessibilityLabel("Note text")
    }

    // MARK: Paste, drag and Services (nothing but the model gets in)

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.html, .rtf, .string] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.html, .rtf, .string] }

    override func paste(_ sender: Any?) { _ = insertSanitized(from: pasteboardOverride ?? .general) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }
    override func pasteAsPlainText(_ sender: Any?) {
        let board = pasteboardOverride ?? .general
        if let text = board.string(forType: .string) { insert(document: NoteDocument.fromPlainText(text)) }
    }
    override func pasteFont(_ sender: Any?) {}
    override func pasteRuler(_ sender: Any?) {}
    override func changeFont(_ sender: Any?) {}
    override func changeColor(_ sender: Any?) {}
    override func changeAttributes(_ sender: Any?) {}
    override func changeDocumentBackgroundColor(_ sender: Any?) {}
    override func orderFrontLinkPanel(_ sender: Any?) { onLinkRequested?() }
    override func orderFrontListPanel(_ sender: Any?) {}
    override func orderFrontTablePanel(_ sender: Any?) {}
    override func orderFrontSpacingPanel(_ sender: Any?) {}

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        insertSanitized(from: pboard)
    }

    override func readSelection(from pboard: NSPasteboard) -> Bool { insertSanitized(from: pboard) }

    /// The note document for what a pasteboard holds: HTML through the note's own reader (no web view, no loading),
    /// else RTF reduced to the model, else plain text. Pictures and files are not read at all.
    static func document(from board: NSPasteboard) -> NoteDocument? {
        let limit = 4 * 1024 * 1024
        if let data = board.data(forType: .html), data.count <= limit,
           let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) {
            let document = NoteHTMLImporter.document(from: html)
            if !document.isEmpty { return document }
        }
        if let data = board.data(forType: .rtf), data.count <= limit,
           let attributed = NSAttributedString(rtf: data, documentAttributes: nil) {
            let document = NoteDocument.fromAttributed(attributed)
            if !document.isEmpty { return document }
        }
        if let text = board.string(forType: .string), !text.isEmpty { return NoteDocument.fromPlainText(text) }
        return nil
    }

    @discardableResult
    func insertSanitized(from board: NSPasteboard) -> Bool {
        guard let document = Self.document(from: board) else { return false }
        insert(document: document)
        return true
    }

    /// Puts `document` at the selection: one block merges into the current paragraph (the current kind and
    /// formatting rules apply to it), several blocks make paragraphs of their own kinds after the first.
    func insert(document: NoteDocument) {
        guard let storage = textStorage else { return }
        let range = selectedRange()
        let incoming = NoteText.attributed(document)
        guard storage.length - range.length + incoming.length <= Self.maxCharacters else { return AereSound.beep() }
        let ns = storage.string as NSString
        let current = ns.paragraphRange(for: NSRange(location: min(range.location, ns.length), length: 0))
        let currentState = paragraphState(at: current.location)
        let paragraphIsEmpty = current.length == 0 || (current.length == 1 && ns.character(at: current.location) == 10)
        // The first pasted paragraph joins the current one, so it takes that paragraph's kind (unless the current
        // paragraph is empty body text, which takes the pasted kind).
        let firstEnd = (incoming.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0)).length
        if firstEnd > 0, !(paragraphIsEmpty && currentState.kind == .body) {
            let first = NSRange(location: 0, length: firstEnd)
            incoming.addAttributes([.paragraphStyle: NoteStyle.paragraphStyle(currentState.kind),
                                    .noteKind: currentState.kind.rawValue], range: first)
            if currentState.kind == .check { incoming.addAttribute(.noteChecked, value: currentState.checked, range: first) }
            else { incoming.removeAttribute(.noteChecked, range: first) }
            restyleFonts(in: incoming, range: first, kind: currentState.kind, checked: currentState.checked)
        }
        guard shouldChangeText(in: range, replacementString: incoming.string) else { return }
        storage.replaceCharacters(in: range, with: incoming)
        setSelectedRange(NSRange(location: range.location + incoming.length, length: 0))
        didChangeText()
        scrollRangeToVisible(selectedRange())
    }

    // MARK: Reading the text

    func paragraphState(at location: Int) -> (kind: NoteDocument.Kind, checked: Bool) {
        noteLayoutManager?.state(ofParagraphAt: location) ?? (.body, false)
    }

    /// What typing would make of the empty paragraph at the end of the text.
    func trailingState() -> (kind: NoteDocument.Kind, checked: Bool) {
        let attrs: [NSAttributedString.Key: Any]
        if let storage = textStorage, storage.length > 0, selectedRange().location < storage.length {
            attrs = storage.attributes(at: storage.length - 1, effectiveRange: nil)
        } else {
            attrs = typingAttributes
        }
        let kind = NoteText.kind(in: attrs)
        return (kind, kind == .check && (attrs[.noteChecked] as? Bool ?? false))
    }

    /// The note as a document (everything is read from the text storage).
    func currentDocument() -> NoteDocument {
        guard let storage = textStorage else { return NoteDocument() }
        return NoteText.document(from: storage, trailing: trailingState())
    }

    func load(_ document: NoteDocument) {
        guard let storage = textStorage else { return }
        undoManager?.removeAllActions()
        storage.setAttributedString(NoteText.attributed(document))
        typingAttributes = NoteText.typingAttributes(for: document.blocks.last)
        setSelectedRange(NSRange(location: storage.length, length: 0))
        needsDisplay = true
    }

    // MARK: Formatting

    /// The range of whole paragraphs the selection touches (empty at the trailing empty paragraph).
    private func selectedParagraphs() -> NSRange {
        let ns = string as NSString
        let selection = selectedRange()
        return ns.paragraphRange(for: NSRange(location: min(selection.location, ns.length), length: selection.length))
    }

    private func edit(_ range: NSRange, _ body: (NSTextStorage) -> Void) {
        guard let storage = textStorage, range.length > 0, shouldChangeText(in: range, replacementString: nil) else { return }
        storage.beginEditing()
        body(storage)
        storage.endEditing()
        didChangeText()
    }

    private func restyleFonts(in text: NSMutableAttributedString, range: NSRange, kind: NoteDocument.Kind, checked: Bool) {
        var runs: [(NSRange, Bool, Bool)] = []
        text.enumerateAttributes(in: range, options: []) { attrs, r, _ in
            runs.append((r, attrs[.noteBold] != nil, attrs[.noteItalic] != nil))
        }
        for (r, bold, italic) in runs {
            text.addAttributes([.font: NoteStyle.font(kind: kind, bold: bold, italic: italic),
                                .foregroundColor: kind == .check && checked ? NoteStyle.faded : NoteStyle.ink], range: r)
        }
    }

    /// Gives the paragraphs in `range` this kind (fonts, spacing, colour follow; run flags stay).
    private func restyle(_ range: NSRange, kind: NoteDocument.Kind, checked: Bool = false) {
        edit(range) { storage in
            storage.addAttributes([.paragraphStyle: NoteStyle.paragraphStyle(kind), .noteKind: kind.rawValue], range: range)
            if kind == .check { storage.addAttribute(.noteChecked, value: checked, range: range) }
            else { storage.removeAttribute(.noteChecked, range: range) }
            var runs: [(NSRange, Bool, Bool)] = []
            storage.enumerateAttributes(in: range, options: []) { attrs, r, _ in
                runs.append((r, attrs[.noteBold] != nil, attrs[.noteItalic] != nil))
            }
            for (r, bold, italic) in runs {
                storage.addAttributes([.font: NoteStyle.font(kind: kind, bold: bold, italic: italic),
                                       .foregroundColor: kind == .check && checked ? NoteStyle.faded : NoteStyle.ink], range: r)
            }
        }
    }

    /// Makes the paragraphs of the selection `kind`; when they all are already, back to body text.
    func setBlockKind(_ kind: NoteDocument.Kind) {
        let range = selectedParagraphs()
        if range.length == 0 {
            // The empty paragraph at the end: what typing makes.
            let now = NoteText.kind(in: typingAttributes)
            typingAttributes = NoteStyle.attributes(kind: now == kind ? .body : kind)
            needsDisplay = true
            didChangeText()
            return
        }
        let ns = string as NSString
        var allAlready = true
        var location = range.location
        while location < NSMaxRange(range) {
            let paragraph = ns.paragraphRange(for: NSRange(location: location, length: 0))
            if paragraphState(at: paragraph.location).kind != kind { allAlready = false; break }
            location = NSMaxRange(paragraph)
        }
        restyle(range, kind: allAlready ? .body : kind)
    }

    /// Flips a checklist item's box (an undoable edit).
    func toggleCheck(atParagraph start: Int) {
        let ns = string as NSString
        guard start < ns.length else { return }
        let state = paragraphState(at: start)
        guard state.kind == .check else { return }
        restyle(ns.paragraphRange(for: NSRange(location: start, length: 0)), kind: .check, checked: !state.checked)
    }

    enum Flag { case bold, italic, underline, strike }

    func toggle(_ flag: Flag) {
        let range = selectedRange()
        guard let storage = textStorage else { return }
        func has(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
            switch flag {
            case .bold: attrs[.noteBold] != nil
            case .italic: attrs[.noteItalic] != nil
            case .underline: (attrs[.underlineStyle] as? Int ?? 0) != 0
            case .strike: (attrs[.strikethroughStyle] as? Int ?? 0) != 0
            }
        }
        if range.length == 0 {
            var attrs = typingAttributes
            let on = !has(attrs)
            apply(flag, on, to: &attrs)
            typingAttributes = attrs
            didChangeSelectionForToolbar()
            return
        }
        var allOn = true
        storage.enumerateAttributes(in: range, options: []) { attrs, _, stop in
            if !has(attrs) { allOn = false; stop.pointee = true }
        }
        let turnOn = !allOn
        edit(range) { storage in
            var runs: [(NSRange, [NSAttributedString.Key: Any])] = []
            storage.enumerateAttributes(in: range, options: []) { attrs, r, _ in runs.append((r, attrs)) }
            for (r, attrs) in runs {
                var updated = attrs
                self.apply(flag, turnOn, to: &updated)
                switch flag {
                case .bold, .italic:
                    storage.addAttribute(.font, value: updated[.font] as Any, range: r)
                    if flag == .bold {
                        if turnOn { storage.addAttribute(.noteBold, value: true, range: r) } else { storage.removeAttribute(.noteBold, range: r) }
                    } else {
                        if turnOn { storage.addAttribute(.noteItalic, value: true, range: r) } else { storage.removeAttribute(.noteItalic, range: r) }
                    }
                case .underline:
                    if turnOn { storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
                    else { storage.removeAttribute(.underlineStyle, range: r) }
                case .strike:
                    if turnOn { storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
                    else { storage.removeAttribute(.strikethroughStyle, range: r) }
                }
            }
        }
    }

    private func apply(_ flag: Flag, _ on: Bool, to attrs: inout [NSAttributedString.Key: Any]) {
        let kind = NoteText.kind(in: attrs)
        switch flag {
        case .bold:
            if on { attrs[.noteBold] = true } else { attrs[.noteBold] = nil }
        case .italic:
            if on { attrs[.noteItalic] = true } else { attrs[.noteItalic] = nil }
        case .underline:
            attrs[.underlineStyle] = on ? NSUnderlineStyle.single.rawValue : nil
        case .strike:
            attrs[.strikethroughStyle] = on ? NSUnderlineStyle.single.rawValue : nil
        }
        attrs[.font] = NoteStyle.font(kind: kind, bold: attrs[.noteBold] != nil, italic: attrs[.noteItalic] != nil)
    }

    /// The format of the selection (its first character, or what typing would make): the toolbar shows it.
    struct FormatState: Equatable {
        var bold = false, italic = false, underline = false, strike = false
        var kind = NoteDocument.Kind.body
        var link: URL?
    }

    func formatState() -> FormatState {
        let range = selectedRange()
        let attrs: [NSAttributedString.Key: Any]
        if range.length > 0, let storage = textStorage { attrs = storage.attributes(at: range.location, effectiveRange: nil) }
        else if range.location < (textStorage?.length ?? 0), let storage = textStorage,
                (storage.attribute(.link, at: range.location, effectiveRange: nil)) != nil {
            attrs = storage.attributes(at: range.location, effectiveRange: nil)
        } else { attrs = typingAttributes }
        return FormatState(bold: attrs[.noteBold] != nil, italic: attrs[.noteItalic] != nil,
                           underline: (attrs[.underlineStyle] as? Int ?? 0) != 0,
                           strike: (attrs[.strikethroughStyle] as? Int ?? 0) != 0,
                           kind: NoteText.kind(in: attrs), link: attrs[.link] as? URL)
    }

    /// Sets (or, with nil, removes) the link of `range`; with an empty range the address is inserted as linked text.
    func setLink(_ url: URL?, in range: NSRange) {
        guard let storage = textStorage else { return }
        if range.length == 0 {
            guard let url else { return }
            let kind = paragraphState(at: min(range.location, storage.length)).kind
            let text = NSAttributedString(string: url.absoluteString,
                                          attributes: NoteStyle.attributes(kind: kind, link: url))
            guard shouldChangeText(in: range, replacementString: text.string) else { return }
            storage.replaceCharacters(in: range, with: text)
            setSelectedRange(NSRange(location: range.location + text.length, length: 0))
            didChangeText()
            return
        }
        edit(range) { storage in
            if let url { storage.addAttribute(.link, value: url, range: range) } else { storage.removeAttribute(.link, range: range) }
        }
    }

    /// The link under a point (the character must really be under it), if any.
    func link(at point: NSPoint) -> (url: URL, range: NSRange)? {
        guard let manager = layoutManager, let container = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        var fraction: CGFloat = 0
        let glyph = manager.glyphIndex(for: local, in: container, fractionOfDistanceThroughGlyph: &fraction)
        guard glyph < manager.numberOfGlyphs else { return nil }
        let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard box.contains(local) else { return nil }
        let index = manager.characterIndexForGlyph(at: glyph)
        var effective = NSRange()
        guard index < storage.length, let url = storage.attribute(.link, at: index, effectiveRange: &effective) as? URL else { return nil }
        return (url, effective)
    }

    /// The checkbox under a point: the paragraph it belongs to.
    func checkboxParagraph(at point: NSPoint) -> Int? {
        guard let manager = noteLayoutManager, let storage = textStorage else { return nil }
        let origin = textContainerOrigin
        let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let ns = storage.string as NSString
        guard local.x < 60 else { return nil }
        guard let container = textContainer else { return nil }
        var fraction: CGFloat = 0
        let glyph = manager.glyphIndex(for: NSPoint(x: max(local.x, 60), y: local.y), in: container,
                                       fractionOfDistanceThroughGlyph: &fraction)
        guard glyph < manager.numberOfGlyphs, storage.length > 0 else { return nil }
        let start = ns.paragraphRange(for: NSRange(location: manager.characterIndexForGlyph(at: glyph), length: 0)).location
        guard manager.state(ofParagraphAt: start).kind == .check, let rect = manager.markerRect(forParagraphAt: start),
              rect.insetBy(dx: -4, dy: -4).contains(local) else { return nil }
        return start
    }

    /// Where a list paragraph's marker is, in this view's coordinates (tests click it).
    func markerRect(forParagraphAt start: Int) -> NSRect? {
        guard let rect = noteLayoutManager?.markerRect(forParagraphAt: start) else { return nil }
        let origin = textContainerOrigin
        return rect.offsetBy(dx: origin.x, dy: origin.y)
    }

    // MARK: Events

    /// A click on a box or a link works the first time, even when the window isn't the key one.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1, let start = checkboxParagraph(at: point) {
            window?.makeFirstResponder(self)
            toggleCheck(atParagraph: start)
            return
        }
        if event.clickCount == 1, !event.modifierFlags.contains(.option), let link = link(at: point) {
            window?.makeFirstResponder(self)
            if let url = NoteLink.sanitized(link.url.absoluteString) { onOpenLink?(url) }
            return
        }
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command {
            switch key {
            case "b": toggle(.bold); return true
            case "i": toggle(.italic); return true
            case "u": toggle(.underline); return true
            case "k": onLinkRequested?(); return true
            default: break
            }
        } else if flags == [.command, .shift], key == "x" {
            toggle(.strike)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        let selection = selectedRange()
        let ns = string as NSString
        let paragraph = ns.paragraphRange(for: NSRange(location: min(selection.location, ns.length), length: 0))
        let state = paragraphState(at: paragraph.location)
        let isEmpty = paragraph.length == 0 || (paragraph.length == 1 && ns.character(at: paragraph.location) == 10)
        if state.kind.isList, isEmpty, selection.length == 0 {
            // Return on an empty list item ends the list.
            setBlockKind(.body)
            return
        }
        super.insertNewline(sender)
        // The paragraph after the new line: headings are followed by body text, a checklist starts unchecked.
        let next = selectedRange().location
        if state.kind.isHeading { restyleParagraph(at: next, kind: .body) }
        else if state.kind == .check { restyleParagraph(at: next, kind: .check, checked: false) }
        else if state.kind != .body { restyleParagraph(at: next, kind: state.kind) }
    }

    private func restyleParagraph(at location: Int, kind: NoteDocument.Kind, checked: Bool = false) {
        let ns = string as NSString
        let paragraph = ns.paragraphRange(for: NSRange(location: min(location, ns.length), length: 0))
        if paragraph.length == 0 {
            typingAttributes = NoteStyle.attributes(kind: kind, checked: checked)
            needsDisplay = true
        } else {
            restyle(paragraph, kind: kind, checked: checked)
        }
    }

    override func insertLineBreak(_ sender: Any?) { insertNewline(sender) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { insertNewline(sender) }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        let ns = string as NSString
        if selection.length == 0 {
            let paragraph = ns.paragraphRange(for: NSRange(location: min(selection.location, ns.length), length: 0))
            if selection.location == paragraph.location, paragraphState(at: paragraph.location).kind != .body,
               paragraph.length > 0 || selection.location == ns.length {
                // At the start of a list item or heading, Delete first makes it body text.
                setBlockKind(paragraphState(at: paragraph.location).kind)
                return
            }
        }
        super.deleteBackward(sender)
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if let replacementString, (textStorage?.length ?? 0) - affectedCharRange.length + (replacementString as NSString).length
            > Self.maxCharacters {
            AereSound.beep()
            return false
        }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        if !stillSelectingFlag { didChangeSelectionForToolbar() }
        // The trailing empty paragraph's marker follows what typing would make there.
        if noteLayoutManager?.extraLineFragmentRect.height ?? 0 > 0 { needsDisplay = true }
    }

    /// Set by the editor: the toolbar's state follows the selection.
    var onSelectionFormatChange: (() -> Void)?
    fileprivate func didChangeSelectionForToolbar() { onSelectionFormatChange?() }
}

// MARK: - RTF reader

extension NoteDocument {
    /// RTF (or any attributed text) reduced to the model: bold, italic, underline, strikethrough and links with an
    /// allowed scheme; one body block per paragraph. Colours, fonts, sizes and attachments are not read.
    @MainActor
    static func fromAttributed(_ text: NSAttributedString, limit: Int = 500_000) -> NoteDocument {
        let ns = text.string as NSString
        guard ns.length > 0 else { return NoteDocument() }
        let clipped = NSRange(location: 0, length: min(ns.length, limit))
        var blocks: [Block] = []
        var location = clipped.location
        while location < NSMaxRange(clipped) {
            let paragraph = ns.paragraphRange(for: NSRange(location: location, length: 0))
            var content = NSIntersectionRange(paragraph, clipped)
            while content.length > 0, [10, 13, 0x2028, 0x2029].contains(ns.character(at: NSMaxRange(content) - 1)) {
                content.length -= 1
            }
            var runs: [Run] = []
            if content.length > 0 {
                text.enumerateAttributes(in: content, options: []) { attrs, range, _ in
                    let piece = cleaned(ns.substring(with: range))
                    guard !piece.isEmpty else { return }
                    let traits = (attrs[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
                    let link: String?
                    if let url = attrs[.link] as? URL { link = NoteLink.sanitized(url.absoluteString)?.absoluteString }
                    else if let string = attrs[.link] as? String { link = NoteLink.sanitized(string)?.absoluteString }
                    else { link = nil }
                    runs.append(.init(text: piece, bold: traits.contains(.bold), italic: traits.contains(.italic),
                                      underline: (attrs[.underlineStyle] as? Int ?? 0) != 0,
                                      strike: (attrs[.strikethroughStyle] as? Int ?? 0) != 0, link: link))
                }
            }
            blocks.append(Block(kind: .body, runs: runs).normalized())
            location = NSMaxRange(paragraph)
        }
        return NoteDocument(blocks: blocks)
    }
}
