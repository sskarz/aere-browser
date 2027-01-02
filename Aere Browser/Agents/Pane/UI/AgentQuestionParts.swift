//
//  AgentQuestionParts.swift
//  Aere Browser
//
//  (Question card, 2026-12-22) What a question's card is made of, in the pane (`AgentPaneQuestionCard`) and in the
//  coordinator chat (`AgentPaneCardRow`): a raised row per choice with its number and what the agent said about it, a row
//  for the person's own words, and the quiet Skip.
//

import AereAgentKit
import AppKit
import SwiftUI

/// The raised face both kinds of row share.
enum AgentQuestionFace {
    static let radius: CGFloat = 13
    static let keySide: CGFloat = 26
    static let minHeight: CGFloat = 46
    /// Room in a row's frame above its face (it rises under the pointer) and below it (its lip and shadow). Rows stand
    /// right under each other: this is also the gap between them.
    static let above: CGFloat = 3
    static let below: CGFloat = 6
    /// From the face's edge to the key, and from the key to the words.
    static let inset: CGFloat = 10
    static let gap: CGFloat = 11
    static var textX: CGFloat { 1 + inset + keySide + gap }

    static func rect(in bounds: NSRect) -> NSRect {
        NSRect(x: 1, y: above, width: max(1, bounds.width - 2), height: max(1, bounds.height - above - below))
    }

    enum State { case still, raised, pressed }

    /// Draws the face and returns where it stands now.
    static func draw(_ ctx: CGContext, in bounds: NSRect, state: State, isPicked: Bool, inkEdge: Bool, dark: Bool) -> NSRect {
        let rest = rect(in: bounds)
        let face = rest.offsetBy(dx: 0, dy: state == .raised ? -2 : state == .pressed ? 2 : 0)
        func shape(_ rect: NSRect) -> CGPath { CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil) }
        if state != .pressed {
            // The lip under it.
            ctx.addPath(shape(rest.offsetBy(dx: 0, dy: 2)))
            ctx.setFillColor(AereTheme.Swatch.rowLip.cgColor(dark: dark))
            ctx.fillPath()
        }
        ctx.addPath(shape(face))
        ctx.setFillColor((isPicked ? AereTheme.Swatch.rowPicked : .row).cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(shape(face.insetBy(dx: 0.5, dy: 0.5)))
        ctx.setStrokeColor((inkEdge ? AereTheme.Swatch.ink : .rowEdge).cgColor(dark: dark))
        ctx.setLineWidth(inkEdge ? 1.25 : 1)
        ctx.strokePath()
        return face
    }

    /// The key cap at the left of `face`.
    static func drawKey(_ ctx: CGContext, in face: NSRect, filled: Bool, dark: Bool) -> NSRect {
        let key = NSRect(x: face.minX + inset, y: face.midY - keySide / 2, width: keySide, height: keySide)
        let shape = CGPath(roundedRect: key.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(shape)
        ctx.setFillColor((filled ? AereTheme.Swatch.ink : .card).cgColor(dark: dark))
        ctx.fillPath()
        if !filled {
            // A key's front edge.
            ctx.saveGState()
            ctx.addPath(shape)
            ctx.clip()
            ctx.setFillColor(AereTheme.Swatch.rowEdge.cgColor(dark: dark))
            ctx.fill(NSRect(x: key.minX, y: key.maxY - 3, width: key.width, height: 3))
            ctx.restoreGState()
        }
        ctx.addPath(shape)
        ctx.setStrokeColor((filled ? AereTheme.Swatch.ink : .inkFaint).cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.strokePath()
        return key
    }
}

// MARK: - A choice

/// One choice: its key (a number, or a box to tick when several may be picked), its label, "Recommended", and the
/// agent's words about it. `title` is the label as shown; the card answers with the whole label.
final class AgentQuestionChoiceButton: ScribbleNSButton {
    enum Key: Equatable { case number(Int), box }

    let key: Key
    let detail: String
    let isRecommended: Bool
    var isPicked = false {
        didSet {
            guard isPicked != oldValue else { return }
            sayWhetherPicked()
            needsDisplay = true
        }
    }
    /// The least height of its face (a permission card's rows are lower than a question's).
    var minHeight = AgentQuestionFace.minHeight
    /// The arrow keys or its number are on it: Return picks it.
    var isMarked = false { didSet { if isMarked != oldValue { needsDisplay = true } } }

    /// How big the chat is drawn: the words grow, the key stays.
    var scale: CGFloat = 1 { didSet { if scale != oldValue { needsDisplay = true } } }
    private var labelFont: NSFont { AereTheme.nsBodyFont(size: 13.5 * scale, weight: .semibold) }
    private var detailFont: NSFont { AereTheme.nsBodyFont(size: 12 * scale) }
    private var tagFont: NSFont { AereTheme.nsBodyFont(size: 10.5 * scale, weight: .semibold) }
    private static let tag = "Recommended"
    private var tagHeight: CGFloat { (17 * scale).rounded() }
    private var tagWidth: CGFloat { ceil((Self.tag as NSString).size(withAttributes: [.font: tagFont]).width) + 14 }

    init(_ choice: AgentChatQuestion.Choice, key: Key, identifier: String) {
        self.key = key
        detail = AgentAttentionCaption.withoutMarks(AgentAttentionCaption.singleLine(choice.detail ?? "", limit: 400))
        isRecommended = choice.isRecommended
        super.init(frame: .zero)
        title = AgentAttentionCaption.withoutMarks(AgentAttentionCaption.singleLine(choice.shownLabel, limit: 200))
        seed = AereTheme.seed(for: identifier)
        ScribbleLabels.identify(self, identifier, label: [title, isRecommended ? "recommended" : "", detail]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        refusesFirstResponder = true
        if key == .box { setAccessibilityRole(.checkBox) }
        sayWhetherPicked()
    }

    private func sayWhetherPicked() {
        if key == .box { setAccessibilityValue(NSNumber(value: isPicked ? 1 : 0)) } else { setAccessibilityValue(isPicked ? "picked" : nil) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Size

    private struct Words {
        var label: NSRect
        var tag: NSRect?
        var detail: NSRect?
        var height: CGFloat
    }

    private func styledText(_ text: String, font: NSFont, swatch: AereTheme.Swatch) -> NSAttributedString {
        var paneStyle = AgentPaneStyle.side
        paneStyle.scale = scale
        return AgentPaneMarkdownStyle.inline(text, font: font, color: swatch, style: paneStyle)
    }

    /// Where the words stand from (0, 0) in a row `width` wide.
    private func words(width: CGFloat) -> Words {
        // At the right: the arrow of a choice one press picks.
        let room = max(40, width - AgentQuestionFace.textX - (key == .box ? 12 : 34))
        func size(_ attr: NSAttributedString) -> NSSize {
            let found = attr.boundingRect(with: NSSize(width: room, height: 2_000),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading])
            return NSSize(width: min(room, ceil(found.width) + 1), height: ceil(found.height))
        }
        let labelAttr = styledText(title, font: labelFont, swatch: .ink)
        let tagWidth = tagWidth, tagHeight = tagHeight
        let label = size(labelAttr)
        var words = Words(label: NSRect(origin: .zero, size: label), height: label.height)
        if isRecommended {
            // Beside a one-line label when it fits, else under it.
            let oneLine = ceil(labelAttr.size().width) + 1
            if oneLine + 8 + tagWidth <= room {
                words.tag = NSRect(x: oneLine + 7, y: floor((label.height - tagHeight) / 2), width: tagWidth, height: tagHeight)
            } else {
                words.tag = NSRect(x: 0, y: label.height + 2, width: min(room, tagWidth), height: tagHeight)
                words.height += tagHeight + 4
            }
        }
        if !detail.isEmpty {
            let below = size(styledText(detail, font: detailFont, swatch: .inkSecondary))
            words.detail = NSRect(x: 0, y: words.height + 1, width: room, height: below.height)
            words.height += below.height + 1
        }
        return words
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        max(minHeight, words(width: width).height + 18) + AgentQuestionFace.above + AgentQuestionFace.below
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    /// As wide as its label on one line, or `maxWidth` with the label wrapped.
    override func fittingSize(maxWidth: CGFloat) -> NSSize {
        let label = ceil((title as NSString).size(withAttributes: [.font: labelFont]).width) + 2
        let width = min(maxWidth, AgentQuestionFace.textX + label + 34)
        return NSSize(width: width, height: height(forWidth: width))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let isLit = isEnabled && (isHovering || isMarked || showsKeyboardFocus)
        let face = AgentQuestionFace.draw(ctx, in: bounds, state: isHighlighted ? .pressed : isLit ? .raised : .still, isPicked: isPicked,
                                          inkEdge: isLit || isPicked || isHighlighted, dark: dark)
        drawKeyCap(ctx, in: face, isLit: isLit || isHighlighted, dark: dark)

        let labelFont = labelFont, detailFont = detailFont, tagFont = tagFont
        let words = self.words(width: bounds.width)
        let origin = NSPoint(x: AgentQuestionFace.textX, y: floor(face.midY - words.height / 2))
        func write(_ text: String, _ font: NSFont, _ swatch: AereTheme.Swatch, in rect: NSRect) {
            (text as NSString).draw(with: rect.offsetBy(dx: origin.x, dy: origin.y), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                    attributes: [.font: font, .foregroundColor: swatch.resolved(dark: dark)])
        }
        func writeMarkdown(_ text: String, _ font: NSFont, _ swatch: AereTheme.Swatch, in rect: NSRect) {
            styledText(text, font: font, swatch: swatch).draw(with: rect.offsetBy(dx: origin.x, dy: origin.y),
                                                              options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        writeMarkdown(title, labelFont, .ink, in: words.label)
        if let rect = words.detail { writeMarkdown(detail, detailFont, .inkSecondary, in: rect) }
        if let rect = words.tag {
            let pill = rect.offsetBy(dx: origin.x, dy: origin.y)
            ctx.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.accentTint.cgColor(dark: dark))
            ctx.fillPath()
            write(Self.tag, tagFont, .accent, in: rect.insetBy(dx: 7, dy: 2))
        }
        if key != .box, isLit || isHighlighted {
            let x = face.maxX - 26
            ctx.addPath(ScribblePen.arrow(from: CGPoint(x: x, y: face.midY), to: CGPoint(x: x + 14, y: face.midY), bend: 0.6, head: 5,
                                          seed: seed).cgPath)
            stroke(ctx, .ink, width: 1.6, dark: dark)
        }
    }

    private func drawKeyCap(_ ctx: CGContext, in face: NSRect, isLit: Bool, dark: Bool) {
        switch key {
        case .number(let number):
            let filled = isLit || isPicked
            let cap = AgentQuestionFace.drawKey(ctx, in: face, filled: filled, dark: dark)
            let text = "\(number)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: AereTheme.nsBodyFont(size: 12.5, weight: .semibold),
                .foregroundColor: (filled ? AereTheme.Swatch.onInk : .inkSecondary).resolved(dark: dark),
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: cap.midX - size.width / 2, y: cap.midY - size.height / 2 - (filled ? 0 : 1)), withAttributes: attributes)
        case .box:
            let side: CGFloat = 20
            let box = NSRect(x: face.minX + AgentQuestionFace.inset + (AgentQuestionFace.keySide - side) / 2, y: face.midY - side / 2,
                             width: side, height: side)
            let shape = ScribblePen.roughRoundedRect(box, radius: 6, seed: seed, wobble: 0.4, outline: false).cgPath
            ctx.addPath(shape)
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(shape)
            stroke(ctx, isLit || isPicked ? .ink : .inkSecondary, width: 1.5, dark: dark)
            guard isPicked else { return }
            ctx.addPath(ScribblePen.checkmark(in: NSRect(x: box.minX + 3, y: box.minY + 1, width: side - 1, height: side - 5), seed: seed).cgPath)
            stroke(ctx, .accent, width: AereTheme.marker, dark: dark)
        }
    }

    private func stroke(_ ctx: CGContext, _ swatch: AereTheme.Swatch, width: CGFloat, dark: Bool) {
        ctx.setStrokeColor(swatch.cgColor(dark: dark))
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

// MARK: - Skip

/// A button that is only its words until the pointer is on it.
final class AgentQuestionQuietButton: ScribbleNSButton {
    static let height: CGFloat = 30
    private static let font = AereTheme.nsBodyFont(size: 12.5, weight: .semibold)

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((title as NSString).size(withAttributes: [.font: Self.font]).width) + 22, height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let isLit = isEnabled && (isHovering || isHighlighted || showsKeyboardFocus)
        if isLit {
            ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 10, cornerHeight: 10, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.rowPicked.cgColor(dark: dark))
            ctx.fillPath()
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font, .foregroundColor: (isLit ? AereTheme.Swatch.ink : .inkSecondary).resolved(dark: dark),
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2 + (isHighlighted ? 1 : 0)),
                                 withAttributes: attributes)
    }
}

// MARK: - The person's own words

/// A field that says when the keyboard comes and goes.
private final class AgentQuestionField: NSTextField {
    var onFocus: ((Bool) -> Void)?
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?(true) }
        return became
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocus?(false)
    }
}

/// The same for a secret: what is typed doesn't show.
private final class AgentQuestionSecretField: NSSecureTextField {
    var onFocus: ((Bool) -> Void)?
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?(true) }
        return became
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocus?(false)
    }
}

/// The last row: a pencil (a lock for a secret) and a field for an answer that isn't among the choices.
final class AgentQuestionOwnAnswer: FlippedDrawnView, NSTextFieldDelegate {
    static let otherPlaceholder = "Something else…"
    static let onlyPlaceholder = "Type your answer…"
    static let secretNote = "Hidden as you type, never shown in the chat"

    let field: NSTextField
    let isSecret: Bool
    /// Return in the field.
    var onReturn: (() -> Void)?
    /// The words changed.
    var onType: (() -> Void)?
    /// ↑ in the field: back to the choices.
    var onUp: (() -> Void)?
    /// The keyboard came to the field or left it.
    var onFocus: ((Bool) -> Void)?
    private(set) var isFocused = false { didSet { if isFocused != oldValue { needsDisplay = true } } }
    private let note = NSTextField(labelWithString: AgentQuestionOwnAnswer.secretNote)
    private let seed: Int
    private let placeholder: String
    /// How big the chat is drawn (what is typed stays).
    var scale: CGFloat = 1 {
        didSet {
            guard scale != oldValue else { return }
            setFonts()
            needsLayout = true
            needsDisplay = true
        }
    }

    init(identifier: String, hasChoices: Bool, isSecret: Bool) {
        self.isSecret = isSecret
        seed = AereTheme.seed(for: identifier)
        let plain = AgentQuestionField(frame: .zero), hidden = AgentQuestionSecretField(frame: .zero)
        field = isSecret ? hidden : plain
        placeholder = hasChoices ? Self.otherPlaceholder : Self.onlyPlaceholder
        super.init(frame: .zero)
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 13.5, weight: .medium), multiline: false, placeholder: placeholder)
        ScribbleLabels.identify(field, identifier, label: hasChoices ? "Your own answer" : "Your answer")
        field.delegate = self
        let heard: (Bool) -> Void = { [weak self] isIn in
            self?.isFocused = isIn
            self?.onFocus?(isIn)
        }
        plain.onFocus = heard
        hidden.onFocus = heard
        addSubview(field)
        note.font = AereTheme.nsBodyFont(size: 11.5)
        note.textColor = AereTheme.Swatch.inkSecondary.nsColor
        note.lineBreakMode = .byTruncatingTail
        note.isHidden = !isSecret
        addSubview(note)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var words: String { field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func setFonts() {
        let font = AereTheme.nsBodyFont(size: 13.5 * scale, weight: .medium)
        field.font = font
        (field.currentEditor() as? NSTextView)?.font = font
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: font, .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        note.font = AereTheme.nsBodyFont(size: 11.5 * scale)
    }

    private var noteHeight: CGFloat { isSecret ? (20 * scale).rounded() : 0 }
    var preferredHeight: CGFloat {
        max(AgentQuestionFace.minHeight, (AgentQuestionFace.minHeight * scale).rounded()) + AgentQuestionFace.above + AgentQuestionFace.below + noteHeight
    }
    private var faceBounds: NSRect { NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - noteHeight) }

    override func layout() {
        super.layout()
        let face = AgentQuestionFace.rect(in: faceBounds)
        let height = ceil(field.intrinsicContentSize.height)
        // (A field draws its words 2 pt in from its sides.)
        field.frame = NSRect(x: AgentQuestionFace.textX - 2, y: floor(face.midY - height / 2), width: max(20, bounds.width - AgentQuestionFace.textX - 10),
                             height: height)
        note.frame = NSRect(x: AgentQuestionFace.textX - 2, y: faceBounds.maxY - 1, width: max(20, bounds.width - AgentQuestionFace.textX),
                            height: (16 * scale).rounded())
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(AgentQuestionFace.rect(in: faceBounds), cursor: .iBeam) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = AgentQuestionFace.draw(ctx, in: faceBounds, state: .still, isPicked: false, inkEdge: isFocused, dark: dark)
        let key = AgentQuestionFace.drawKey(ctx, in: face, filled: false, dark: dark)
        ctx.addPath((isSecret ? ScribbleGlyph.lock : .pen).path(in: key.insetBy(dx: 4, dy: 4).offsetBy(dx: 0, dy: -1), seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    // MARK: Keys

    func controlTextDidChange(_ notification: Notification) { onType?() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onReturn?()
            return true
        case #selector(NSResponder.moveUp(_:)):
            guard let onUp else { return false }
            onUp()
            return true
        default:
            return false
        }
    }
}

// MARK: - Option A (a4 v4): 2-line question clamp, inline artifact chip, and thread footer

/// Pure layout measurement for clamping a question label to `AgentQuestionText.clampedLines` lines.
enum AgentQuestionTextMeasure {
    struct Result: Equatable {
        var isTruncated: Bool
        var height: CGFloat
        var lineLimit: Int
    }

    static func measure(_ text: String, font: NSFont, width: CGFloat, isExpanded: Bool) -> Result {
        guard !text.isEmpty, width > 4 else { return Result(isTruncated: false, height: 0, lineLimit: 0) }
        let full = ceil((text as NSString).boundingRect(
            with: NSSize(width: width, height: 100_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        ).height)
        let twoLines = ceil((("A\nA" as NSString).boundingRect(
            with: NSSize(width: width, height: 100_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        ).height))
        let isTruncated = full > twoLines + 1
        if isTruncated, !isExpanded {
            return Result(isTruncated: true, height: twoLines, lineLimit: AgentQuestionText.clampedLines)
        }
        return Result(isTruncated: isTruncated, height: full, lineLimit: 0)
    }
}

/// Subtle accent link button (`More…` / `Less`) under a clamped question.
final class AgentQuestionMoreButton: ScribbleNSButton {
    var scale: CGFloat = 1 {
        didSet {
            guard scale != oldValue else { return }
            needsDisplay = true
        }
    }
    private var textFont: NSFont { AereTheme.nsBodyFont(size: 12 * scale, weight: .semibold) }
    var preferredHeight: CGFloat { ceil((18 * scale).rounded()) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        refusesFirstResponder = true
        title = AgentQuestionText.ClampState(isExpanded: false).toggleTitle
        setAccessibilityLabel(AgentQuestionText.ClampState(isExpanded: false).toggleAccessibilityLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ state: AgentQuestionText.ClampState) {
        title = state.toggleTitle
        setAccessibilityLabel(state.toggleAccessibilityLabel)
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let size = (title as NSString).size(withAttributes: [.font: textFont])
        return NSSize(width: ceil(size.width) + 4, height: preferredHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let color = AereTheme.Swatch.accent.resolved(dark: dark)
        var attributes: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: color]
        if isHovering || isHighlighted || showsKeyboardFocus {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            attributes[.underlineColor] = color
        }
        let size = (title as NSString).size(withAttributes: attributes)
        let origin = NSPoint(x: 0, y: floor(bounds.midY - size.height / 2))
        (title as NSString).draw(at: origin, withAttributes: attributes)
    }
}

/// Primary-ink pill button (`Open ↗`) inside `AgentQuestionArtifactRow`.
final class AgentQuestionOpenButton: ScribbleNSButton {
    var scale: CGFloat = 1 { didSet { if scale != oldValue { needsDisplay = true } } }
    private var textFont: NSFont { AereTheme.nsBodyFont(size: 11.5 * scale, weight: .bold) }
    var preferredHeight: CGFloat { (26 * scale).rounded() }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = "Open ↗"
        refusesFirstResponder = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
        let size = (title as NSString).size(withAttributes: [.font: textFont])
        return NSSize(width: ceil(size.width) + 20, height: preferredHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let radius = min(8, bounds.height / 2)
        let fill: AereTheme.Swatch = isHighlighted || isHovering ? .inkHover : .ink
        ctx.addPath(CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor(fill.cgColor(dark: dark))
        ctx.fillPath()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: textFont,
            .foregroundColor: AereTheme.Swatch.onInk.resolved(dark: dark),
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: floor(bounds.midX - size.width / 2), y: floor(bounds.midY - size.height / 2)),
                                 withAttributes: attributes)
    }
}

/// Option A compact inline artifact chip (`a4` v4): `[mini badge] a2 · Title · Open ↗`.
final class AgentQuestionArtifactRow: FlippedDrawnView {
    let artifact: AgentQuestionArtifact
    let openButton = AgentQuestionOpenButton(frame: .zero)
    var onOpen: ((UUID) -> Void)?
    var scale: CGFloat = 1 {
        didSet {
            guard scale != oldValue else { return }
            updateFonts()
            openButton.scale = scale
            needsLayout = true
            needsDisplay = true
        }
    }

    private let titleLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13, weight: .bold), selectable: false)
    private let metaLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11), swatch: .inkSecondary, selectable: false)
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    var preferredHeight: CGFloat { (54 * scale).rounded() + 3 }

    init(artifact: AgentQuestionArtifact, identifier: String = "aere.agentPane.question.artifact") {
        self.artifact = artifact
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: artifact.spokenLabel)
        ScribbleLabels.identify(openButton, "\(identifier).open", label: "Open \(artifact.handle), \(artifact.title)")
        titleLabel.stringValue = artifact.chipTitle
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        metaLabel.stringValue = artifact.metaLine
        metaLabel.maximumNumberOfLines = 1
        metaLabel.lineBreakMode = .byTruncatingTail
        openButton.target = self
        openButton.action = #selector(openPressed)
        [titleLabel, metaLabel, openButton].forEach(addSubview)
        updateFonts()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func updateFonts() {
        titleLabel.font = AereTheme.nsBodyFont(size: 13 * scale, weight: .bold)
        metaLabel.font = AereTheme.nsBodyFont(size: 11 * scale)
    }

    @objc private func openPressed() {
        onOpen?(artifact.id)
    }

    override func mouseDown(with event: NSEvent) {
        onOpen?(artifact.id)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func layout() {
        super.layout()
        let face = NSRect(x: 1, y: 1, width: max(1, bounds.width - 4), height: max(1, bounds.height - 4))
        let thumbW = (46 * scale).rounded()
        let openSize = openButton.intrinsicContentSize
        openButton.frame = NSRect(x: face.maxX - 10 - openSize.width, y: floor(face.midY - openSize.height / 2),
                                  width: openSize.width, height: openSize.height)
        let textX = face.minX + 10 + thumbW + 10
        let textWidth = max(20, openButton.frame.minX - 10 - textX)
        let titleH = ceil((17 * scale).rounded())
        let metaH = ceil((14 * scale).rounded())
        let totalH = titleH + metaH + 1
        let startY = floor(face.midY - totalH / 2)
        titleLabel.frame = NSRect(x: textX, y: startY, width: textWidth, height: titleH)
        metaLabel.frame = NSRect(x: textX, y: startY + titleH + 1, width: textWidth, height: metaH)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit === titleLabel || hit === metaLabel { return self }
        return hit
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = NSRect(x: 1, y: 1, width: max(1, bounds.width - 4), height: max(1, bounds.height - 4))
        let radius: CGFloat = 12
        // Subtle hard offset shadow matching a4 Option A `.art-chip`.
        ctx.addPath(CGPath(roundedRect: face.offsetBy(dx: 2.5, dy: 2.5), cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark).copy(alpha: dark ? 0.55 : 0.45) ?? .clear)
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: face, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor((isHovering ? AereTheme.Swatch.rowPicked : AereTheme.Swatch.field).cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: face.insetBy(dx: 0.75, dy: 0.75), cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        let thumbW = (46 * scale).rounded()
        let thumbH = (32 * scale).rounded()
        let thumb = NSRect(x: face.minX + 10, y: floor(face.midY - thumbH / 2), width: thumbW, height: thumbH)
        drawThumbnail(ctx, in: thumb, kind: artifact.kind.lowercased(), dark: dark)
    }

    private func drawThumbnail(_ ctx: CGContext, in rect: NSRect, kind: String, dark: Bool) {
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setStrokeColor(AereTheme.Swatch.rowEdge.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.strokePath()

        func miniBox(_ box: NSRect, bar: AereTheme.Swatch) {
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
            ctx.setLineWidth(0.9)
            ctx.strokePath()
            let stripe = NSRect(x: box.minX + 2, y: box.minY + 2, width: max(1, box.width - 4), height: 2.2)
            ctx.addPath(CGPath(roundedRect: stripe, cornerWidth: 1, cornerHeight: 1, transform: nil))
            ctx.setFillColor(bar.cgColor(dark: dark))
            ctx.fillPath()
        }

        switch kind {
        case "design", "slides":
            miniBox(NSRect(x: rect.minX + 4, y: rect.minY + 4, width: rect.width * 0.52, height: rect.height * 0.52), bar: .accent)
            miniBox(NSRect(x: rect.minX + rect.width * 0.63, y: rect.minY + 4, width: rect.width * 0.28, height: rect.height * 0.52), bar: .unread)
            miniBox(NSRect(x: rect.minX + 4, y: rect.maxY - 9, width: rect.width * 0.36, height: 5.5), bar: .inkSecondary)
        case "doc":
            let lineColor = AereTheme.Swatch.inkSecondary.cgColor(dark: dark)
            ctx.setFillColor(lineColor)
            for (idx, frac) in [0.72, 0.58, 0.42].enumerated() {
                let y = rect.minY + 8 + CGFloat(idx) * 6.5
                let bar = NSRect(x: rect.minX + 7, y: y, width: (rect.width - 14) * frac, height: 2.2)
                ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 1, cornerHeight: 1, transform: nil))
                ctx.fillPath()
            }
        case "diagram":
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(1.2)
            ctx.move(to: CGPoint(x: rect.minX + 16, y: rect.midY))
            ctx.addLine(to: CGPoint(x: rect.maxX - 16, y: rect.midY))
            ctx.strokePath()
            miniBox(NSRect(x: rect.minX + 5, y: rect.midY - 6, width: 13, height: 12), bar: .accent)
            miniBox(NSRect(x: rect.maxX - 18, y: rect.midY - 6, width: 13, height: 12), bar: .unread)
        case "image":
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: rect.minX + 7, y: rect.maxY - 7))
            ctx.addLine(to: CGPoint(x: rect.minX + 18, y: rect.midY - 2))
            ctx.addLine(to: CGPoint(x: rect.minX + 26, y: rect.maxY - 11))
            ctx.addLine(to: CGPoint(x: rect.minX + 33, y: rect.midY + 1))
            ctx.addLine(to: CGPoint(x: rect.maxX - 7, y: rect.maxY - 7))
            ctx.strokePath()
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fillEllipse(in: NSRect(x: rect.maxX - 15, y: rect.minY + 6, width: 5, height: 5))
        default:
            miniBox(NSRect(x: rect.minX + 4, y: rect.minY + 4, width: rect.width - 8, height: rect.height - 8), bar: .accent)
            ctx.setFillColor(AereTheme.Swatch.rowEdge.cgColor(dark: dark))
            ctx.fill(NSRect(x: rect.minX + 8, y: rect.minY + 13, width: rect.width - 16, height: 3))
            ctx.fill(NSRect(x: rect.minX + 8, y: rect.minY + 19, width: (rect.width - 16) * 0.65, height: 3))
        }
    }
}

/// Right-aligned `View thread ↗` link button (or primary pill for thread-only actions) for `AgentQuestionThreadFooter`.
final class AgentQuestionViewThreadButton: ScribbleNSButton {
    var scale: CGFloat = 1 { didSet { if scale != oldValue { needsDisplay = true } } }
    var isPrimary = false { didSet { if isPrimary != oldValue { needsDisplay = true } } }
    private var textFont: NSFont { AereTheme.nsBodyFont(size: 11.5 * scale, weight: isPrimary ? .bold : .semibold) }
    var preferredHeight: CGFloat { (isPrimary ? 26 * scale : 22 * scale).rounded() }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = "View thread ↗"
        refusesFirstResponder = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
        let size = (title as NSString).size(withAttributes: [.font: textFont])
        return NSSize(width: ceil(size.width) + (isPrimary ? 20 : 6), height: preferredHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isPrimary {
            let radius = min(8, bounds.height / 2)
            let fill: AereTheme.Swatch = isHighlighted || isHovering ? .inkHover : .ink
            ctx.addPath(CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setFillColor(fill.cgColor(dark: dark))
            ctx.fillPath()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: textFont,
                .foregroundColor: AereTheme.Swatch.onInk.resolved(dark: dark),
            ]
            let size = (title as NSString).size(withAttributes: attributes)
            (title as NSString).draw(at: NSPoint(x: floor(bounds.midX - size.width / 2), y: floor(bounds.midY - size.height / 2)),
                                     withAttributes: attributes)
            return
        }
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: textFont,
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ])
        let arrowRange = (title as NSString).range(of: "↗")
        if arrowRange.location != NSNotFound {
            text.addAttribute(.foregroundColor, value: AereTheme.Swatch.accent.resolved(dark: dark), range: arrowRange)
        }
        if isHovering || isHighlighted || showsKeyboardFocus {
            text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: text.length))
        }
        let size = text.size()
        text.draw(at: NSPoint(x: floor(bounds.maxX - size.width - 2), y: floor(bounds.midY - size.height / 2)))
    }
}

/// Quiet hairline bottom footer bar on question cards: `From <thread title>     View thread ↗`.
final class AgentQuestionThreadFooter: FlippedDrawnView {
    let threadTitle: String
    let viewButton = AgentQuestionViewThreadButton(frame: .zero)
    var onViewThread: (() -> Void)?
    var scale: CGFloat = 1 {
        didSet {
            guard scale != oldValue else { return }
            updateText()
            viewButton.scale = scale
            needsLayout = true
            needsDisplay = true
        }
    }

    private let fromLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)

    var preferredHeight: CGFloat { (viewButton.isPrimary ? 34 * scale : 28 * scale).rounded() }

    init(threadTitle: String, identifier: String = "aere.agentPane.question.viewThread",
         actionTitle: String = "View thread ↗", isPrimary: Bool = false) {
        self.threadTitle = threadTitle
        super.init(frame: .zero)
        fromLabel.maximumNumberOfLines = 1
        fromLabel.lineBreakMode = .byTruncatingTail
        viewButton.title = actionTitle
        viewButton.isPrimary = isPrimary
        let spokenAction = actionTitle.replacingOccurrences(of: " ↗", with: "")
        ScribbleLabels.identify(viewButton, identifier, label: "\(spokenAction) · \(threadTitle)")
        viewButton.target = self
        viewButton.action = #selector(viewPressed)
        [fromLabel, viewButton].forEach(addSubview)
        updateText()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func updateText() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let prefix = "From "
        let full = NSMutableAttributedString(string: prefix + threadTitle, attributes: [
            .font: AereTheme.nsBodyFont(size: 11.5 * scale),
            .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
        ])
        full.addAttributes([
            .font: AereTheme.nsBodyFont(size: 11.5 * scale, weight: .semibold),
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ], range: NSRange(location: (prefix as NSString).length, length: (threadTitle as NSString).length))
        fromLabel.attributedStringValue = full
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateText()
    }

    @objc private func viewPressed() { onViewThread?() }

    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        let topPad: CGFloat = 7
        let btnSize = viewButton.intrinsicContentSize
        let rowMid = topPad + (bounds.height - topPad) / 2
        viewButton.frame = NSRect(x: bounds.width - btnSize.width, y: floor(rowMid - btnSize.height / 2),
                                  width: btnSize.width, height: btnSize.height)
        let lineH = ceil((16 * scale).rounded())
        fromLabel.frame = NSRect(x: 0, y: floor(rowMid - lineH / 2),
                                 width: max(20, viewButton.frame.minX - 10), height: lineH)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.fill(NSRect(x: 0, y: 0, width: bounds.width, height: 1))
    }
}
