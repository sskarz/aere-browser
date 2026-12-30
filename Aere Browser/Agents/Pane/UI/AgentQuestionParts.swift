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

    /// Where the words stand from (0, 0) in a row `width` wide.
    private func words(width: CGFloat) -> Words {
        // At the right: the arrow of a choice one press picks.
        let room = max(40, width - AgentQuestionFace.textX - (key == .box ? 12 : 34))
        func size(_ text: String, _ font: NSFont) -> NSSize {
            let found = (text as NSString).boundingRect(with: NSSize(width: room, height: 2_000),
                                                        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
            return NSSize(width: min(room, ceil(found.width) + 1), height: ceil(found.height))
        }
        let labelFont = labelFont, tagWidth = tagWidth, tagHeight = tagHeight
        let label = size(title, labelFont)
        var words = Words(label: NSRect(origin: .zero, size: label), height: label.height)
        if isRecommended {
            // Beside a one-line label when it fits, else under it.
            let oneLine = ceil((title as NSString).size(withAttributes: [.font: labelFont]).width) + 1
            if oneLine + 8 + tagWidth <= room {
                words.tag = NSRect(x: oneLine + 7, y: floor((label.height - tagHeight) / 2), width: tagWidth, height: tagHeight)
            } else {
                words.tag = NSRect(x: 0, y: label.height + 2, width: min(room, tagWidth), height: tagHeight)
                words.height += tagHeight + 4
            }
        }
        if !detail.isEmpty {
            let below = size(detail, detailFont)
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
        write(title, labelFont, .ink, in: words.label)
        if let rect = words.detail { write(detail, detailFont, .inkSecondary, in: rect) }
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
