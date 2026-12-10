//
//  NoteEditorView.swift
//  Aere Browser
//
//  (M14) A Note in the page card:
//
//    NoteEditorView (aere.noteEditor)
//    ├── tool row: bold, italic, underline, strikethrough | H1, H2 | bullets, numbers, checklist | link | undo, redo
//    │   (aere.note.boldButton … aere.note.redoButton; "on" in the accessibility value while the selection has it)
//    ├── link row (aere.note.linkField, Apply, Remove) while a link is being typed (⌘K or the link button)
//    └── scroll view → NoteTextView (aere.noteText)
//
//  The editor owns the text while it is shown. Edits are saved 0.5 s after typing stops and whenever the note
//  stops being the selection, is closed, or the app quits (`flush`); the sidebar row follows the first line at
//  once (`onTitle`). Undo and redo are the text view's, kept in memory only: they end when the window closes or
//  the note is reloaded from the store.
//

import AppKit
import SwiftUI
import Foundation

/// A tool-row button: a letter, glyph or small drawing, a wash while hovered, and an "on" state.
final class NoteToolButton: ScribbleDrawnButton {
    enum Face {
        case text(String, bold: Bool, italic: Bool, underline: Bool, strike: Bool)
        case glyph(ScribbleGlyph, mirrored: Bool)
        case bullet, number, check
    }

    let face: Face
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            setAccessibilityValue(isOn ? "on" : "off")
            needsDisplay = true
        }
    }
    private var isHovering = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?
    private let seed: Int

    init(identifier: String, label: String, face: Face) {
        self.face = face
        seed = AereTheme.seed(for: identifier)
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(label)
        setAccessibilityValue("off")
        toolTip = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isEnabled: Bool { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 2, dy: 2).offsetBy(dx: isHighlighted ? 1 : 0, dy: isHighlighted ? 1 : 0)
        if (isHovering || isHighlighted || isOn) && isEnabled {
            ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 7, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: isOn ? 0.75 : 0.45)!)
            ctx.fillPath()
        }
        let ink = isEnabled ? AereTheme.Swatch.ink : AereTheme.Swatch.inkFaint
        ctx.setStrokeColor(ink.cgColor(dark: dark))
        ctx.setFillColor(ink.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch face {
        case .text(let text, let bold, let italic, let underline, let strike):
            let base = NSFont.systemFont(ofSize: text.count > 1 ? 12 : 15, weight: bold ? .bold : .semibold)
            var descriptor = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
            if italic { descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.italic)) }
            var attrs: [NSAttributedString.Key: Any] = [.font: NSFont(descriptor: descriptor, size: base.pointSize) ?? base,
                                                        .foregroundColor: ink.resolved(dark: dark)]
            if underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            let string = text as NSString
            let size = string.size(withAttributes: attrs)
            string.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attrs)
        case .glyph(let glyph, let mirrored):
            ctx.saveGState()
            if mirrored {
                ctx.translateBy(x: bounds.width, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }
            ctx.addPath(glyph.path(in: box, seed: seed))
            ctx.strokePath()
            ctx.restoreGState()
        case .bullet:
            ctx.fillEllipse(in: CGRect(x: box.midX - 8, y: box.midY - 2.5, width: 5, height: 5))
            ctx.move(to: CGPoint(x: box.midX - 1, y: box.midY))
            ctx.addLine(to: CGPoint(x: box.midX + 8, y: box.midY))
            ctx.strokePath()
        case .number:
            let attrs: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 11, weight: .semibold),
                                                        .foregroundColor: ink.resolved(dark: dark)]
            ("1." as NSString).draw(at: NSPoint(x: box.midX - 10, y: box.midY - 7), withAttributes: attrs)
            ctx.move(to: CGPoint(x: box.midX + 1, y: box.midY))
            ctx.addLine(to: CGPoint(x: box.midX + 9, y: box.midY))
            ctx.strokePath()
        case .check:
            let square = CGRect(x: box.midX - 8, y: box.midY - 7, width: 14, height: 14)
            ctx.addPath(ScribblePen.roughRoundedRect(square, radius: 3, seed: seed, wobble: 0.4, outline: true).cgPath)
            ctx.strokePath()
            ctx.move(to: CGPoint(x: square.minX + 3, y: square.midY))
            ctx.addLine(to: CGPoint(x: square.midX - 1, y: square.maxY - 3))
            ctx.addLine(to: CGPoint(x: square.maxX + 3, y: square.minY - 1))
            ctx.strokePath()
        }
    }
}

final class NoteEditorView: FlippedDrawnView, NSTextViewDelegate, NSTextFieldDelegate {
    let noteID: UUID
    let textView = NoteTextView.make()
    private let scrollView = NSScrollView()

    let boldButton = NoteToolButton(identifier: "aere.note.boldButton", label: "Bold",
                                    face: .text("B", bold: true, italic: false, underline: false, strike: false))
    let italicButton = NoteToolButton(identifier: "aere.note.italicButton", label: "Italic",
                                      face: .text("I", bold: false, italic: true, underline: false, strike: false))
    let underlineButton = NoteToolButton(identifier: "aere.note.underlineButton", label: "Underline",
                                         face: .text("U", bold: false, italic: false, underline: true, strike: false))
    let strikeButton = NoteToolButton(identifier: "aere.note.strikeButton", label: "Strikethrough",
                                      face: .text("S", bold: false, italic: false, underline: false, strike: true))
    let h1Button = NoteToolButton(identifier: "aere.note.h1Button", label: "Heading 1",
                                  face: .text("H1", bold: true, italic: true, underline: false, strike: false))
    let h2Button = NoteToolButton(identifier: "aere.note.h2Button", label: "Heading 2",
                                  face: .text("H2", bold: true, italic: true, underline: false, strike: false))
    let bulletButton = NoteToolButton(identifier: "aere.note.bulletButton", label: "Bulleted List", face: .bullet)
    let numberButton = NoteToolButton(identifier: "aere.note.numberButton", label: "Numbered List", face: .number)
    let checkButton = NoteToolButton(identifier: "aere.note.checkButton", label: "Checklist", face: .check)
    let linkButton = NoteToolButton(identifier: "aere.note.linkButton", label: "Link (⌘K)", face: .glyph(.clip, mirrored: false))
    let undoButton = NoteToolButton(identifier: "aere.note.undoButton",
                                    label: "Undo (kept only while this window is open)", face: .glyph(.undo, mirrored: false))
    let redoButton = NoteToolButton(identifier: "aere.note.redoButton", label: "Redo", face: .glyph(.undo, mirrored: true))
    private var buttons: [NoteToolButton] {
        [boldButton, italicButton, underlineButton, strikeButton, h1Button, h2Button, bulletButton, numberButton,
         checkButton, linkButton, undoButton, redoButton]
    }

    private let linkRow = NSView()
    let linkBox = ScribbleFieldBox(identifier: "aere.note.linkField", placeholder: "Web or mail address — Return to apply")
    let linkApplyButton: ScribbleNSButton
    let linkRemoveButton: ScribbleNSButton
    private let linkNotice = ScribbleLabels.body("", size: 12, swatch: .warningText, weight: .medium)
    private var linkRange = NSRange(location: 0, length: 0)
    private(set) var isEditingLink = false
    /// "This note couldn't be read" while the stored text was damaged and the editor opened empty.
    let unreadableNotice = ScribbleBanner(identifier: "aere.noteUnreadableNotice")

    /// Every committed edit of the text (the Workspace saves it), after the debounce or a flush.
    var onChange: ((NoteDocument) -> Void)?
    /// The first line changed (the row follows at once).
    var onTitle: ((String) -> Void)?
    /// A link in the text was clicked.
    var onOpenLink: ((URL) -> Void)?

    /// Seconds between the last keystroke and the save (tests may shorten it).
    nonisolated(unsafe) static var saveDelay: TimeInterval = 0.5
    private var saveTimer: Timer?
    private(set) var isDirty = false
    private var isLoading = false
    /// The text as last handed to `onChange` (or loaded).
    private(set) var lastSaved: NoteDocument
    /// Saves made (tests: one per debounce, not one per key).
    private(set) var saveCount = 0

    init(noteID: UUID, document: NoteDocument, isUnreadable: Bool = false) {
        self.noteID = noteID
        lastSaved = document
        linkApplyButton = ScribbleNSButton.make("Apply", identifier: "aere.note.linkApplyButton", target: nil, action: nil)
        linkRemoveButton = ScribbleNSButton.make("Remove", identifier: "aere.note.linkRemoveButton", target: nil, action: nil)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.noteEditor", label: "Note")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.setAccessibilityIdentifier("aere.noteScroll")
        textView.delegate = self
        textView.onOpenLink = { [weak self] url in self?.onOpenLink?(url) }
        textView.onLinkRequested = { [weak self] in self?.beginLinkEdit() }
        textView.onSelectionFormatChange = { [weak self] in self?.updateToolbar() }
        load(document)

        let actions: [(NoteToolButton, Selector)] = [
            (boldButton, #selector(boldClicked)), (italicButton, #selector(italicClicked)),
            (underlineButton, #selector(underlineClicked)), (strikeButton, #selector(strikeClicked)),
            (h1Button, #selector(h1Clicked)), (h2Button, #selector(h2Clicked)), (bulletButton, #selector(bulletClicked)),
            (numberButton, #selector(numberClicked)), (checkButton, #selector(checkClicked)),
            (linkButton, #selector(linkClicked)), (undoButton, #selector(undoClicked)), (redoButton, #selector(redoClicked)),
        ]
        for (button, action) in actions {
            button.target = self
            button.action = action
            addSubview(button)
        }
        linkApplyButton.target = self
        linkApplyButton.action = #selector(applyLinkClicked)
        linkRemoveButton.target = self
        linkRemoveButton.action = #selector(removeLinkClicked)
        linkBox.field.delegate = self
        ScribbleLabels.identify(linkNotice, "aere.note.linkNotice", label: "Link problem")
        [linkBox, linkApplyButton, linkRemoveButton, linkNotice].forEach(linkRow.addSubview)
        linkRow.isHidden = true
        unreadableNotice.message = isUnreadable
            ? "This note couldn't be read, so it opened empty. The damaged text is kept until you change something." : nil
        [linkRow, unreadableNotice, scrollView].forEach(addSubview)
        updateToolbar()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func becomeFirstResponder() -> Bool {
        window?.makeFirstResponder(textView)
        return true
    }

    func focusText() { window?.makeFirstResponder(textView) }

    // MARK: Text

    /// Puts `document` in the text view without counting it as an edit (and clears undo: it belongs to the old text).
    private func load(_ document: NoteDocument) {
        isLoading = true
        textView.load(document)
        isLoading = false
        lastSaved = document
        isDirty = false
        saveTimer?.invalidate()
        saveTimer = nil
    }

    /// The note changed elsewhere (another window saved it): show the saved text unless this editor has unsaved edits.
    func reloadIfStale(_ document: NoteDocument) {
        guard !isDirty, document != lastSaved else { return }
        load(document)
        updateToolbar()
    }

    var document: NoteDocument { textView.currentDocument() }

    /// The text as it stands in the view (tests and the title).
    var plainText: String { textView.string }

    func textDidChange(_ notification: Notification) {
        guard !isLoading else { return }
        isDirty = true
        onTitle?(NoteText.title(of: textView.string))
        scheduleSave()
        updateToolbar()
    }

    func textViewDidChangeSelection(_ notification: Notification) { updateToolbar() }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        // The text view's own mouse handling opens links; anything reaching here is refused.
        true
    }

    private func scheduleSave() {
        saveTimer?.invalidate()
        let timer = Timer(timeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        RunLoop.main.add(timer, forMode: .common)
        saveTimer = timer
    }

    /// Hands pending edits to `onChange` now (the note is leaving the screen, closing, or the app quits).
    func flush() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard isDirty else { return }
        isDirty = false
        let document = textView.currentDocument()
        lastSaved = document
        saveCount += 1
        onChange?(document)
    }

    // MARK: Toolbar

    private func updateToolbar() {
        let state = textView.formatState()
        boldButton.isOn = state.bold
        italicButton.isOn = state.italic
        underlineButton.isOn = state.underline
        strikeButton.isOn = state.strike
        h1Button.isOn = state.kind == .h1
        h2Button.isOn = state.kind == .h2
        bulletButton.isOn = state.kind == .bullet
        numberButton.isOn = state.kind == .number
        checkButton.isOn = state.kind == .check
        linkButton.isOn = state.link != nil
        undoButton.isEnabled = textView.undoManager?.canUndo ?? false
        redoButton.isEnabled = textView.undoManager?.canRedo ?? false
    }

    private func format(_ body: () -> Void) {
        focusText()
        body()
        updateToolbar()
    }

    @objc private func boldClicked() { format { textView.toggle(.bold) } }
    @objc private func italicClicked() { format { textView.toggle(.italic) } }
    @objc private func underlineClicked() { format { textView.toggle(.underline) } }
    @objc private func strikeClicked() { format { textView.toggle(.strike) } }
    @objc private func h1Clicked() { format { textView.setBlockKind(.h1) } }
    @objc private func h2Clicked() { format { textView.setBlockKind(.h2) } }
    @objc private func bulletClicked() { format { textView.setBlockKind(.bullet) } }
    @objc private func numberClicked() { format { textView.setBlockKind(.number) } }
    @objc private func checkClicked() { format { textView.setBlockKind(.check) } }
    @objc private func linkClicked() { beginLinkEdit() }
    @objc private func undoClicked() { format { textView.undoManager?.undo() } }
    @objc private func redoClicked() { format { textView.undoManager?.redo() } }

    // MARK: Links

    /// Opens the link row for the selection (⌘K, the link button): the field starts with the selection's link.
    func beginLinkEdit() {
        linkRange = textView.selectedRange()
        isEditingLink = true
        linkNotice.stringValue = ""
        linkBox.field.stringValue = textView.formatState().link?.absoluteString ?? ""
        linkRow.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(linkBox.field)
    }

    func endLinkEdit() {
        guard isEditingLink else { return }
        isEditingLink = false
        linkRow.isHidden = true
        needsLayout = true
        focusText()
    }

    /// Applies the field's address to the selection: nothing selected inserts the address as linked text; an empty
    /// field removes the selection's link; only web and mail addresses are accepted.
    func commitLink() {
        let text = linkBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var range = linkRange
        let length = (textView.string as NSString).length
        range.location = min(range.location, length)
        range.length = min(range.length, length - range.location)
        if text.isEmpty {
            // Remove the link of the selection (or of the link the insertion point is in).
            let target = range.length > 0 ? range : (textView.link(atCharacter: range.location)?.range ?? range)
            textView.setLink(nil, in: target)
            endLinkEdit()
            return
        }
        guard let url = NoteLink.sanitized(text) else {
            linkNotice.stringValue = "Only web (http, https) and mail addresses can be linked."
            needsLayout = true
            return
        }
        textView.setLink(url, in: range)
        endLinkEdit()
    }

    @objc private func applyLinkClicked() { commitLink() }
    @objc private func removeLinkClicked() {
        linkBox.field.stringValue = ""
        commitLink()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            commitLink()
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            endLinkEdit()
            return true
        }
        return false
    }

    // MARK: Layout

    static let toolRowHeight: CGFloat = 46

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.move(to: CGPoint(x: 0, y: Self.toolRowHeight - 0.5))
        ctx.addLine(to: CGPoint(x: bounds.width, y: Self.toolRowHeight - 0.5))
        ctx.strokePath()
    }

    override func layout() {
        super.layout()
        // The text column: at most 720 pt wide, centred; the tools sit over its left edge.
        let column: CGFloat = 720
        let inset = max(28, (bounds.width - column) / 2)
        // The tools shrink together (spacing and button width) when the card is too narrow for all twelve (#565).
        let groups = [4, 2, 3, 1, 2]
        let fullPitch: CGFloat = 32, fullGap: CGFloat = 10
        let needed = CGFloat(groups.reduce(0, +)) * fullPitch + CGFloat(groups.count - 1) * fullGap
        var x = min(inset - 8, 6 + max(0, (bounds.width - 12 - needed) / 2))
        let scale = min(1, max(0.1, (bounds.width - 2 * x - 4) / needed))
        let pitch = max(20, (fullPitch * scale).rounded(.down)), gap = max(2, (fullGap * scale).rounded(.down))
        func place(_ group: [NoteToolButton]) {
            for button in group {
                button.frame = NSRect(x: x, y: 8, width: min(30, pitch), height: 30)
                x += pitch
            }
            x += gap
        }
        place([boldButton, italicButton, underlineButton, strikeButton])
        place([h1Button, h2Button])
        place([bulletButton, numberButton, checkButton])
        place([linkButton])
        place([undoButton, redoButton])
        var top = Self.toolRowHeight
        if !linkRow.isHidden {
            let rowHeight: CGFloat = linkNotice.stringValue.isEmpty ? 46 : 66
            linkRow.frame = NSRect(x: inset, y: top, width: min(column, bounds.width - 2 * inset), height: rowHeight)
            let apply = linkApplyButton.intrinsicContentSize, remove = linkRemoveButton.intrinsicContentSize
            linkRemoveButton.frame = NSRect(x: linkRow.bounds.width - remove.width, y: 6, width: remove.width, height: remove.height)
            linkApplyButton.frame = NSRect(x: linkRemoveButton.frame.minX - apply.width - 6, y: 6, width: apply.width,
                                           height: apply.height)
            linkBox.frame = NSRect(x: 0, y: 6, width: max(80, linkApplyButton.frame.minX - 10), height: 34)
            let noticeHeight = linkNotice.fittingSize.height
            linkNotice.frame = NSRect(x: 2, y: 44, width: linkRow.bounds.width, height: noticeHeight)
            top += rowHeight
        } else {
            linkRow.frame = .zero
        }
        let noticeWidth = max(0, bounds.width - 2 * inset)
        let noticeHeight = unreadableNotice.height(forWidth: noticeWidth)
        unreadableNotice.frame = NSRect(x: inset, y: top, width: noticeWidth, height: noticeHeight)
        top += noticeHeight > 0 ? noticeHeight + 4 : 0
        scrollView.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        let horizontal = max(28, (bounds.width - column) / 2)
        if textView.textContainerInset.width != horizontal {
            textView.textContainerInset = NSSize(width: horizontal, height: 24)
        }
    }
}

extension NoteTextView {
    /// The link at a character index (and its extent), if any.
    func link(atCharacter index: Int) -> (url: URL, range: NSRange)? {
        guard let storage = textStorage, index < storage.length else { return nil }
        var effective = NSRange()
        guard let url = storage.attribute(.link, at: index, effectiveRange: &effective) as? URL else { return nil }
        return (url, effective)
    }
}
