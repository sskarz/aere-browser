//
//  ScribbleCards.swift
//  Aere Browser
//
//  AppKit helpers shared by the M4 panels (Space editor, profiles, archive drawer): the card painter
//  (hard checker shadow + paper face + wobbly ink outline), the red title underline, a boxed text field,
//  and label factories. All colours come from AereTheme swatches.
//

import AppKit
import SwiftUI

enum ScribbleCardPainter {
    /// Checker shadow, card face and ink outline for `rect` (the face; the shadow sits `offset` below-right).
    /// `anchored` (#643): the outline's tail / second pass / wobble depend only on the distance from a corner, for
    /// cards whose width changes while they are on screen (a sidebar row during a sidebar drag).
    static func drawCard(_ ctx: CGContext, rect: CGRect, seed: Int, dark: Bool,
                         radius: CGFloat = AereTheme.cornerRadius, offset: CGFloat = AereTheme.shadowOffset,
                         face: AereTheme.Swatch = .card, lineWidth: CGFloat = AereTheme.line, wobble: CGFloat = 0.6,
                         anchored: Bool = false, line: AereTheme.Swatch = .ink) {
        if offset > 0 {
            let shadow = ScribblePen.roughRoundedRect(rect.offsetBy(dx: offset, dy: offset), radius: radius, seed: seed,
                                                      wobble: wobble, outline: false, anchored: anchored).cgPath
            ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark),
                                        cell: AereTheme.checkerCell)
        }
        ctx.addPath(ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, wobble: wobble, outline: false, anchored: anchored).cgPath)
        ctx.setFillColor(face.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, wobble: wobble, outline: true, anchored: anchored).cgPath)
        ctx.setStrokeColor(line.cgColor(dark: dark))
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    private static func underlinePath(under textFrame: CGRect, textWidth: CGFloat, seed: Int) -> CGPath {
        let width = min(textFrame.width, textWidth + 6)
        return ScribblePen.underline(in: CGRect(x: textFrame.minX - 2, y: textFrame.maxY - 1, width: width, height: 6), seed: seed).cgPath
    }

    /// The same underline as a layer, for one that writes itself.
    static func underlineLayer(under textFrame: CGRect, textWidth: CGFloat, seed: Int, dark: Bool) -> CAShapeLayer {
        let ink = ToastMotion.shapeLayer(stroke: AereTheme.Swatch.accent.cgColor(dark: dark))
        ink.path = underlinePath(under: textFrame, textWidth: textWidth, seed: seed)
        return ink
    }

    /// The red marker underline under a title (the one accent per card).
    static func drawUnderline(_ ctx: CGContext, under textFrame: CGRect, textWidth: CGFloat, seed: Int, dark: Bool) {
        ctx.addPath(underlinePath(under: textFrame, textWidth: textWidth, seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }

    /// A notice's hand-drawn mark at the left of `face`: a tick through `tickX` (start, bend, end) for success, else a
    /// vertical stroke at `problemX`, in `color` with the marker's width.
    static func drawStatusMark(_ ctx: CGContext, success: Bool, in face: CGRect, tickX: (CGFloat, CGFloat, CGFloat),
                               problemX: CGFloat, seed: Int, color: CGColor) {
        let midY = face.midY
        let points: [CGPoint]
        if success {
            points = ScribblePen.linePoints(from: CGPoint(x: tickX.0, y: midY), to: CGPoint(x: tickX.1, y: midY + 4), seed: seed,
                                            wobble: 0.3, step: 2)
                + ScribblePen.linePoints(from: CGPoint(x: tickX.1, y: midY + 4), to: CGPoint(x: tickX.2, y: midY - 6),
                                         seed: seed + 1, wobble: 0.3, step: 3)
        } else {
            points = ScribblePen.linePoints(from: CGPoint(x: problemX, y: face.minY + 9),
                                            to: CGPoint(x: problemX, y: face.maxY - 9), seed: seed, wobble: 0.4, step: 4)
        }
        ctx.addPath(ScribblePen.curve(through: points).cgPath)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(AereTheme.marker)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

enum ScribbleLabels {
    static func title(_ text: String, size: CGFloat = 19) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = AereTheme.nsTitleFont(size: size, weight: .bold)
        label.textColor = AereTheme.Swatch.ink.nsColor
        return label
    }

    static func body(_ text: String, size: CGFloat = 12, swatch: AereTheme.Swatch = .inkSecondary,
                     weight: NSFont.Weight = .regular) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = AereTheme.nsBodyFont(size: size, weight: weight)
        label.textColor = swatch.nsColor
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    /// Makes `field` a bare ink text field (its box is drawn around it): no border, bezel, background or focus ring;
    /// one scrolling line or (`multiline`) wrapped lines; a `placeholder` in the secondary ink and the same font.
    static func makePlain(_ field: NSTextField, font: NSFont, multiline: Bool, placeholder: String? = nil) {
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = AereTheme.Swatch.ink.nsColor
        field.cell?.usesSingleLineMode = !multiline
        if multiline {
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.lineBreakMode = .byWordWrapping
            field.maximumNumberOfLines = 0
        } else {
            field.cell?.isScrollable = true
            field.lineBreakMode = .byTruncatingTail
        }
        if field is NSSecureTextField {
            // (Play-test) A long key's dots ran out of the field and over the card beside it: AppKit neither shortens nor
            // clips them.
            field.lineBreakMode = .byClipping
            field.clipsToBounds = true
        }
        if let placeholder {
            field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
                .font: font, .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
            ])
        }
    }

    static func identify(_ view: NSView, _ identifier: String, label: String? = nil) {
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.setAccessibilityIdentifier(identifier)
        if let label { view.setAccessibilityLabel(label) }
    }
}

/// A view drawn in `draw(_:)` with colours that follow the appearance: it redraws when its effective appearance
/// changes (Light / Dark, a Space's sidebar mode).
class ScribbleDrawnView: NSView {
    // Subclasses that remove observers in a `nonisolated deinit` override this one (NSView's is nonisolated too).
    nonisolated deinit {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A flipped `ScribbleDrawnView` (y grows downward).
class FlippedDrawnView: ScribbleDrawnView {
    override var isFlipped: Bool { true }
}

/// A row that hovers and acts on a click released inside it (or VoiceOver's press): flipped, clickable while the
/// window is inactive, never drags the window; its labels and pictures never take the click (`passesClick(to:)`).
class PressableRowView: ScribbleDrawnView {
    private(set) var isHovering = false { didSet { needsDisplay = true } }
    private var isPressed = false
    private var trackingArea: NSTrackingArea?

    /// The row's action; `pointer` is true for a click, false for VoiceOver's press.
    func activate(byPointer pointer: Bool) {}

    /// A subview under the pointer that keeps the click (a button in the row).
    func passesClick(to view: NSView) -> Bool { false }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return passesClick(to: hit) ? hit : self
    }

    override func accessibilityPerformPress() -> Bool {
        activate(byPointer: false)
        return true
    }

    override func mouseDown(with event: NSEvent) { isPressed = true }

    override func mouseUp(with event: NSEvent) {
        defer { isPressed = false }
        guard isPressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        activate(byPointer: true)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea)
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { isHovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }
}

/// A button drawn in `draw(_:)` that redraws when its effective appearance changes (as `ScribbleDrawnView`).
class ScribbleDrawnButton: NSButton {
    /// (Managing things) For a button that removes something at once (with Undo): only the first click of a double-click
    /// counts. The next row slides under the pointer, so the second would remove that one too. Keys and VoiceOver press
    /// as always. (`BrowserWindow.sendEvent` drops the click: a button that overrides `mouseDown` itself gets AppKit's
    /// old tracking loop.)
    var removesAtOnce = false

    /// The keyboard came here with a key press (Tab), so the control draws a line round itself. A click, or a window that
    /// just opened, doesn't.
    private(set) var showsKeyboardFocus = false { didSet { if showsKeyboardFocus != oldValue { needsDisplay = true } } }

    private static var isMovingByKeyboard: Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
        return !event.modifierFlags.contains(.command)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        showsKeyboardFocus = became && Self.isMovingByKeyboard
        return became
    }

    override func resignFirstResponder() -> Bool {
        showsKeyboardFocus = false
        return super.resignFirstResponder()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A Scribble text input: a plain NSTextField inside a hand-drawn paper box. The identifier goes on the
/// field itself, so tests type into it directly.
final class ScribbleFieldBox: ScribbleDrawnView {
    let field: NSTextField

    /// `isSecret`: what is typed shows as dots (a key).
    init(identifier: String, placeholder: String, isSecret: Bool = false) {
        field = isSecret ? NSSecureTextField(string: "") : NSTextField(string: "")
        super.init(frame: .zero)
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 14), multiline: false, placeholder: placeholder)
        ScribbleLabels.identify(field, identifier, label: placeholder)
        // Only Return acts: leaving a field (Tab, a click elsewhere) must not send a half-filled form.
        field.cell?.sendsActionOnEndEditing = false
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let height = field.fittingSize.height
        field.frame = NSRect(x: 10, y: (bounds.height - height) / 2, width: bounds.width - 20, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1, dy: 1), seed: AereTheme.seed(for: field.identifier?.rawValue ?? "field"),
                                     dark: dark, radius: 8, offset: 0, face: .paper, lineWidth: AereTheme.hairline,
                                     wobble: 0.4)
    }
}

extension ScribbleNSButton {
    /// A configured Scribble button (title, style, identifier, target/action).
    static func make(_ title: String, identifier: String, style: Style = .secondary, target: AnyObject?,
                     action: Selector?) -> ScribbleNSButton {
        let button = ScribbleNSButton(frame: .zero)
        button.title = title
        button.style = style
        button.seed = AereTheme.seed(for: identifier)
        button.target = target
        button.action = action
        ScribbleLabels.identify(button, identifier, label: title)
        return button
    }
}
