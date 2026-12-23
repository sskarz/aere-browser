//
//  ArtifactCommentOverlay.swift
//  Aere Browser
//
//  (Agent experience PR D) What commenting draws over an artifact (mockup 13): the dashed outline under the pointer, the
//  selected words, the numbered red pins and the note being written. All native views over the web view: the page can't
//  see them, and while the person comments every click lands here, so none of the page's own links or buttons run.
//

import AppKit

@MainActor
final class ArtifactCommentOverlay: FlippedDrawnView {
    /// Every click and movement is a comment's (false: only the pins and the note take clicks).
    var isCommenting = false {
        didSet {
            guard isCommenting != oldValue else { return }
            (outline, lines) = (nil, [])
            updateTrackingAreas()
            window?.invalidateCursorRects(for: self)
        }
    }
    /// The element under the pointer, or the one a note is being written on.
    var outline: NSRect? { didSet { if outline != oldValue { needsDisplay = true } } }
    /// The selected words.
    var lines: [NSRect] = [] { didSet { if lines != oldValue { needsDisplay = true } } }
    private(set) var pins: [ArtifactPinView] = []
    private(set) var note: ArtifactCommentNoteView?
    /// Where the note's pin is (the note keeps beside it).
    private var noteAnchor = NSRect.zero

    var onHover: ((NSPoint?) -> Void)?
    var onClick: ((NSPoint) -> Void)?
    /// From, to, and whether the button was released.
    var onSelect: ((NSPoint, NSPoint, Bool) -> Void)?
    var onEscape: (() -> Bool)?
    /// The web view scrolling goes on to.
    var scrolled: (() -> NSView?)?

    private var tracking: NSTrackingArea?
    private var pressed: NSPoint?
    private var isSelecting = false

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        ScribbleLabels.identify(self, "aere.artifact.comments.overlay", label: "Comments on the artifact")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { isCommenting }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self && !isCommenting ? nil : hit
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = nil
        guard isCommenting else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() { if isCommenting { addCursorRect(bounds, cursor: .crosshair) } }
    override func cursorUpdate(with event: NSEvent) { if isCommenting { NSCursor.crosshair.set() } else { super.cursorUpdate(with: event) } }

    // MARK: The pointer

    private func point(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }

    override func mouseMoved(with event: NSEvent) {
        let at = point(event)
        onHover?(isOnPage(at) ? at : nil)
    }

    private func isOnPage(_ at: NSPoint) -> Bool {
        bounds.contains(at) && !(note?.frame.contains(at) ?? false) && !pins.contains { !$0.isHidden && $0.frame.contains(at) }
    }

    override func mouseExited(with event: NSEvent) { onHover?(nil) }

    override func mouseDown(with event: NSEvent) {
        guard isCommenting else { return }
        pressed = point(event)
        isSelecting = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let at = point(event)
        if !isSelecting, hypot(at.x - pressed.x, at.y - pressed.y) < 5 { return }
        isSelecting = true
        onSelect?(pressed, at, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard let from = pressed else { return }
        pressed = nil
        if isSelecting { onSelect?(from, point(event), true) } else { onClick?(from) }
        isSelecting = false
    }

    override func rightMouseDown(with event: NSEvent) { if !isCommenting { super.rightMouseDown(with: event) } }
    override func scrollWheel(with event: NSEvent) {
        if isCommenting { onHover?(nil) }
        scrolled?()?.scrollWheel(with: event)
    }
    override func magnify(with event: NSEvent) { scrolled?()?.magnify(with: event) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, onEscape?() == true { return }
        super.keyDown(with: event)
    }

    // MARK: Pins and the note

    struct Pin: Equatable {
        var id: UUID
        var number: Int
        var isSent: Bool
        var spoken: String
    }

    /// Shows these pins; a pin kept keeps its place.
    func setPins(_ list: [Pin], onPress: @escaping (UUID) -> Void) {
        let old = Dictionary(uniqueKeysWithValues: pins.map { ($0.pin.id, $0) })
        for view in pins where !list.contains(where: { $0.id == view.pin.id }) { view.removeFromSuperview() }
        pins = list.map { pin in
            let view = old[pin.id] ?? ArtifactPinView(pin)
            view.pin = pin
            view.onPress = { onPress(pin.id) }
            if view.superview !== self { addSubview(view, positioned: .below, relativeTo: note) }
            return view
        }
    }

    /// Puts a pin at the top right corner of `rect`, or on it when it is a place without a size (nil: not on this page).
    func place(_ id: UUID, at rect: NSRect?) {
        guard let view = pins.first(where: { $0.pin.id == id }) else { return }
        guard let rect, rect.maxX > -2, rect.minX < bounds.width + 2, rect.maxY > -2, rect.minY < bounds.height + 2 else {
            view.isHidden = true
            return
        }
        let side = ArtifactPinView.side
        let isSpot = rect.width < 1 && rect.height < 1
        let corner = isSpot ? NSPoint(x: rect.minX, y: rect.minY - side) : NSPoint(x: rect.maxX - side / 2, y: rect.minY - side / 2)
        view.isHidden = false
        view.setFrameOrigin(NSPoint(x: min(max(0, corner.x), max(0, bounds.width - side)).rounded(), y: min(max(0, corner.y), max(0, bounds.height - side)).rounded()))
    }

    func show(note view: ArtifactCommentNoteView?) {
        guard note !== view else { return }
        note?.removeFromSuperview()
        note = view
        if let view { addSubview(view) }
    }

    func placeNote(at rect: NSRect?) {
        if let rect { noteAnchor = rect }
        guard let note else { return }
        let size = note.frame.size
        var y = noteAnchor.maxY + 8
        if y + size.height > bounds.height - 6 { y = noteAnchor.minY - size.height - 8 }
        let x = noteAnchor.width < 1 ? noteAnchor.minX + 8 : noteAnchor.maxX - size.width + ArtifactPinView.side / 2
        note.setFrameOrigin(NSPoint(x: min(max(6, x), max(6, bounds.width - size.width - 6)).rounded(),
                                    y: min(max(6, y), max(6, bounds.height - size.height - 6)).rounded()))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, outline != nil || !lines.isEmpty else { return }
        let red = AereTheme.Swatch.accent.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance))
        if !lines.isEmpty {
            ctx.setFillColor(red.copy(alpha: 0.22) ?? red)
            for line in lines { ctx.fill(line) }
        }
        guard let outline, outline.width >= 1 || outline.height >= 1 else { return }
        ctx.addPath(CGPath(roundedRect: outline.insetBy(dx: -4, dy: -4), cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.setStrokeColor(red)
        ctx.setLineWidth(1.75)
        ctx.setLineDash(phase: 0, lengths: [5, 4])
        ctx.strokePath()
    }
}

/// A numbered pin: red while its comment waits to be sent, outlined once it is sent.
@MainActor
final class ArtifactPinView: FlippedDrawnView {
    static let side: CGFloat = 26
    var pin: ArtifactCommentOverlay.Pin { didSet { if pin != oldValue { refresh() } } }
    var onPress: (() -> Void)?

    init(_ pin: ArtifactCommentOverlay.Pin) {
        self.pin = pin
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func refresh() {
        ScribbleLabels.identify(self, "aere.artifact.comments.pin.\(pin.number)", label: pin.spoken)
        toolTip = pin.spoken
        needsDisplay = true
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Self.draw(pin.number, isSent: pin.isSent, in: bounds.insetBy(dx: 1.5, dy: 1.5), hasTail: true, ctx: ctx,
                  dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    /// The number in its red circle (`hasTail`: with the corner that points at the element).
    static func draw(_ number: Int, isSent: Bool, in rect: NSRect, hasTail: Bool, ctx: CGContext, dark: Bool) {
        let red = AereTheme.Swatch.accent.cgColor(dark: dark), paper = AereTheme.Swatch.card
        let shape = CGMutablePath()
        shape.addEllipse(in: rect)
        if hasTail { shape.addRect(CGRect(x: rect.minX, y: rect.midY, width: rect.width / 2, height: rect.height / 2)) }
        let body = shape.normalized(using: .winding)
        ctx.addPath(body)
        ctx.setFillColor(isSent ? paper.cgColor(dark: dark) : red)
        ctx.fillPath()
        ctx.addPath(body)
        ctx.setStrokeColor(isSent ? red : paper.cgColor(dark: dark))
        ctx.setLineWidth(1.25)
        ctx.strokePath()
        let ink = isSent ? AereTheme.Swatch.accent : AereTheme.Swatch.card
        let text = NSAttributedString(string: "\(number)", attributes: [
            .font: AereTheme.nsBodyFont(size: rect.width < 20 ? 10 : 12, weight: .bold), .foregroundColor: ink.resolved(dark: dark)])
        let size = text.size()
        text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}

/// The note of one pin: what it is on, the field, and Save. Return saves; Esc leaves it as it was.
@MainActor
final class ArtifactCommentNoteView: FlippedDrawnView, NSTextFieldDelegate {
    let placeLabel: NSTextField
    let field = NSTextField(string: "")
    let saveButton: ScribbleNSButton
    let otherButton: ScribbleNSButton
    var onSave: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var onRemove: (() -> Void)?
    /// More was typed or pasted than a comment holds.
    var onFull: (() -> Void)?
    private let isNew: Bool
    static let fieldIdentifier = "aere.artifact.comments.note.field"

    init(place: String, text: String, isNew: Bool, isSent: Bool) {
        self.isNew = isNew
        placeLabel = ScribbleLabels.body(place, size: 12)
        saveButton = .make("Save", identifier: "aere.artifact.comments.note.save", style: .primary, target: nil, action: nil)
        otherButton = .make(isNew ? "Cancel" : "Remove", identifier: "aere.artifact.comments.note.\(isNew ? "cancel" : "remove")", target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 284, height: 142))
        ScribbleLabels.identify(self, "aere.artifact.comments.note", label: "Note: \(place)")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        placeLabel.toolTip = place
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 13), multiline: true, placeholder: "What should change?")
        ScribbleLabels.identify(field, Self.fieldIdentifier, label: "Comment")
        field.stringValue = text
        field.isEditable = !isSent
        field.delegate = self
        saveButton.target = self
        saveButton.action = #selector(savePressed)
        saveButton.isHidden = isSent
        otherButton.target = self
        otherButton.action = #selector(otherPressed)
        [placeLabel, field, saveButton, otherButton].forEach(addSubview)
        // All of it, however many lines: these are the page's words that go out with the note.
        placeLabel.lineBreakMode = .byWordWrapping
        placeLabel.maximumNumberOfLines = 0
        placeLabel.cell?.wraps = true
        placeLabel.preferredMaxLayoutWidth = 252
        let lines = max(17, ceil(placeLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 252, height: 10_000)).height ?? 17))
        placeLabel.frame = NSRect(x: 14, y: 11, width: 252, height: lines)
        let below = lines - 17
        setFrameSize(NSSize(width: 284, height: 142 + below))
        field.frame = NSRect(x: 12, y: 33 + below, width: 256, height: 56)
        let height = 28 + AereTheme.compactShadowOffset
        saveButton.frame = NSRect(x: 196, y: 99 + below, width: 72, height: height)
        otherButton.frame = NSRect(x: isSent ? 188 : 108, y: 99 + below, width: 80, height: height)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    @objc private func savePressed() { onSave?(field.stringValue) }
    @objc private func otherPressed() { if isNew { onCancel?() } else { onRemove?() } }

    func controlTextDidChange(_ notification: Notification) {
        let most = ArtifactComment.bodyCharacters
        guard let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText(), editor.string.utf16.count > most, editor.string.count > most else { return }
        editor.string = String(editor.string.prefix(most))
        onFull?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): savePressed()
        case #selector(NSResponder.cancelOperation(_:)): onCancel?()
        default: return false
        }
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), off = AereTheme.compactShadowOffset
        let face = CGRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3)
        ScribbleTexture.fillChecker(ctx, area: CGPath(roundedRect: face.offsetBy(dx: off, dy: off), cornerWidth: 10, cornerHeight: 10, transform: nil),
                                    color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        let body = CGPath(roundedRect: face, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.addPath(body)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(body)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.strokePath()
    }
}

/// "Comment" in the viewer's toolbar: a red-tinted pill with a pin; only the pin where the toolbar is narrow.
@MainActor
final class ArtifactCommentButton: ScribbleDrawnButton {
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            needsDisplay = true
            setAccessibilityValue(isOn ? "on" : "off")
        }
    }
    var isCompact = false { didSet { if isCompact != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var hoverArea: NSTrackingArea?
    private static let font = AereTheme.nsBodyFont(size: 13, weight: .semibold)

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, "aere.artifact.comment", label: "Comment")
        setAccessibilityValue("off")
        toolTip = "Comment on the artifact"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var intrinsicContentSize: NSSize {
        isCompact ? NSSize(width: 28, height: 28) : NSSize(width: ceil(("Comment" as NSString).size(withAttributes: [.font: Self.font]).width) + 42, height: 28)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&hoverArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let red = AereTheme.Swatch.accent.cgColor(dark: dark)
        let pill = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 8, cornerHeight: 8, transform: nil)
        if isOn || !isCompact || isHovering {
            ctx.addPath(pill)
            ctx.setFillColor(isOn ? red : red.copy(alpha: isHovering || isHighlighted ? 0.18 : 0.08) ?? red)
            ctx.fillPath()
            ctx.addPath(pill)
            ctx.setStrokeColor(red)
            ctx.setLineWidth(1.25)
            ctx.strokePath()
        }
        let ink = isOn ? AereTheme.Swatch.card : isCompact ? AereTheme.Swatch.ink : AereTheme.Swatch.accent
        let glyph = CGRect(x: isCompact ? 6 : 9, y: 6, width: 16, height: 16)
        ctx.addPath(ScribbleGlyph.pin.path(in: glyph, seed: 7))
        ctx.setStrokeColor(ink.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        guard !isCompact else { return }
        let text = NSAttributedString(string: "Comment", attributes: [.font: Self.font, .foregroundColor: ink.resolved(dark: dark)])
        text.draw(at: NSPoint(x: 30, y: (bounds.height - text.size().height) / 2))
    }
}
