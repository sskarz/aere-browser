//
//  ScribbleControls.swift
//  Aere Browser
//
//  Scribble controls (ScribbleNSButton, SpaceBezelView, and the ScribbleActionButton SwiftUI wrapper): the
//  AppKit views the browser chrome uses and E2E tests drive by identifier.
//
//  (2026-12-29, docs/design/cards-and-buttons.md) Outline and checker shadow belong to the card, not to every button on
//  it: a button is a solid face, ink for the one main action and a soft tint for the others, or no face at all until the
//  pointer is over it (`.bare`). Stop is a red hand-drawn ring everywhere.
//

import AppKit
import SwiftUI

// MARK: - AppKit button

class ScribbleNSButton: ScribbleDrawnButton {
    enum Style { case primary, secondary }
    /// How it is drawn: a solid face (ink when `.primary`), no face until the pointer is over it (also as one of a list's
    /// rows, icon and title at the left), the red ring of Stop, a small card with its checker shadow (a Space's colour chip),
    /// or (Settings) flat in a row, as a button or as a pop-up menu with its two arrows.
    enum Look { case solid, bare, row, stop, card, flat, popUp }

    var look: Look = .solid { didSet { if look != oldValue { needsDisplay = true; invalidateIntrinsicContentSize() } } }
    var style: Style = .secondary { didSet { if style != oldValue { needsDisplay = true } } }
    /// Draws a red hand-drawn loop around the button (selected state, e.g. the current Space).
    var isCircled = false { didSet { if isCircled != oldValue { needsDisplay = true } } }
    /// Optional face colour (Space chips); nil = card paper / ink for primary.
    var faceSwatch: AereTheme.Swatch? { didSet { if faceSwatch != oldValue { needsDisplay = true } } }
    var labelSwatch: AereTheme.Swatch? { didSet { if labelSwatch != oldValue { needsDisplay = true } } }
    /// (`.solid`, `.bare`) A hand-drawn icon before the title, or alone when the title is empty (then VoiceOver and the tooltip
    /// need a label of their own).
    var icon: ScribbleGlyph? { didSet { if icon != oldValue { needsDisplay = true; invalidateIntrinsicContentSize() } } }
    /// (`.solid`, `.bare`) What it says for a moment after a press ("Copied", see `flashDone`): its size has room for that too.
    var doneTitle: String? { didSet { if doneTitle != oldValue { invalidateIntrinsicContentSize() } } }
    var doneWork: DispatchWorkItem?
    var seed = 1 { didSet { if seed != oldValue { needsDisplay = true } } }
    /// Label size in points (13 by default; small pills such as a project's "Needs you" use less).
    var titleSize: CGFloat = 13 { didSet { if titleSize != oldValue { needsDisplay = true; invalidateIntrinsicContentSize() } } }
    /// Room kept between the face's edge and the label on each side before the label wraps (12 by default; a tight row
    /// of buttons, such as the agent monitor's, uses less).
    var labelInset: CGFloat = 12 { didSet { if labelInset != oldValue { needsDisplay = true } } }

    private(set) var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // (AppKit's own is "Button", which an icon alone would show.)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isBordered = false
    }

    override var isFlipped: Bool { true }

    /// The height of a flat button.
    static let flatHeight: CGFloat = 28

    override var intrinsicContentSize: NSSize {
        switch look {
        case .solid, .bare, .row, .stop: solidSize(titled: title)
        case .card: size(titled: title)
        case .flat, .popUp: flatSize
        }
    }

    /// The size of the card with `text` for its title.
    func size(titled text: String) -> NSSize {
        let text = (text as NSString).size(withAttributes: [.font: titleFont])
        return NSSize(width: ceil(text.width) + 30 + AereTheme.shadowOffset, height: 30 + AereTheme.shadowOffset)
    }

    var titleFont: NSFont { AereTheme.nsBodyFont(size: titleSize, weight: style == .primary ? .semibold : .medium) }

    /// The narrowest frame width that draws `text` (the title when nil) on one line, without wrapping (see `draw`).
    func oneLineWidth(for text: String? = nil) -> CGFloat {
        let size = ((text ?? title) as NSString).size(withAttributes: [.font: titleFont])
        return ceil(size.width) + 2 * labelInset + AereTheme.shadowOffset + 3 + 1 + iconRoom
    }

    /// (PR agent commands) The button's size when it may be at most `maxWidth` wide: a title too long for one line wraps
    /// and the button grows taller (a permission card's "Yes, and don't ask again for …" never gets cut off).
    func fittingSize(maxWidth: CGFloat) -> NSSize {
        let one = intrinsicContentSize
        guard one.width > maxWidth else { return one }
        let text = (title as NSString).boundingRect(with: NSSize(width: max(20, maxWidth - 30 - AereTheme.shadowOffset - iconRoom), height: 400),
                                                    options: [.usesLineFragmentOrigin], attributes: [.font: titleFont])
        return NSSize(width: maxWidth, height: max(one.height, ceil(text.height) + 14 + AereTheme.shadowOffset))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: hoverScope)
    }

    /// When the pointer lights it up. A panel that floats over other apps' windows says `.activeAlways`.
    var hoverScope: NSTrackingArea.Options { .activeInActiveApp }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        switch look {
        case .solid, .bare, .row: return drawSolid(ctx, dark: dark)
        case .stop: return drawStop(ctx, dark: dark)
        case .flat, .popUp: return drawFlat(ctx, dark: dark, hovering: isHovering)
        case .card: break
        }
        let off = AereTheme.shadowOffset
        let face = CGRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3)
        let pressed = isHighlighted
        let shift: CGFloat = pressed ? off - 1 : (isHovering && isEnabled ? -1 : 0)
        let faceRect = face.offsetBy(dx: shift, dy: shift)
        let radius = AereTheme.compactCornerRadius

        // Shadow stays put; the face moves over it.
        let fillShape = ScribblePen.roughRoundedRect(face.offsetBy(dx: off, dy: off), radius: radius, seed: seed,
                                                     wobble: 0.7, outline: false).cgPath
        ScribbleTexture.fillChecker(ctx, area: fillShape, color: AereTheme.Swatch.ink.cgColor(dark: dark),
                                    cell: AereTheme.checkerCell)

        let body = ScribblePen.roughRoundedRect(faceRect, radius: radius, seed: seed, wobble: 0.7, outline: false).cgPath
        let faceColor: CGColor = {
            if let faceSwatch { return (pressed ? faceSwatch : faceSwatch).cgColor(dark: dark) }
            return style == .primary ? AereTheme.Swatch.ink.cgColor(dark: dark) : AereTheme.Swatch.card.cgColor(dark: dark)
        }()
        ctx.addPath(body)
        ctx.setFillColor(faceColor)
        ctx.fillPath()

        if pressed && style == .primary {
            ctx.saveGState()
            ctx.addPath(body)
            ctx.clip()
            let zig = ScribblePen.zigzag(in: faceRect.insetBy(dx: 2, dy: 2), spacing: 9, seed: seed).cgPath
            ctx.addPath(zig)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(3.4)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            ctx.restoreGState()
        }

        let outline = ScribblePen.roughRoundedRect(faceRect, radius: radius, seed: seed, wobble: 0.7, outline: true).cgPath
        ctx.addPath(outline)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        if isCircled {
            let loop = ScribblePen.loop(in: faceRect.insetBy(dx: -5, dy: -5), seed: seed &+ 11).cgPath
            ctx.addPath(loop)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.marker)
            ctx.strokePath()
        }

        let labelColor: NSColor = {
            if let labelSwatch { return labelSwatch.resolved(dark: dark) }
            return style == .primary ? AereTheme.Swatch.onInk.resolved(dark: dark) : AereTheme.Swatch.ink.resolved(dark: dark)
        }()
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: labelColor]
        let size = (title as NSString).size(withAttributes: attributes)
        let room = faceRect.width - 2 * labelInset
        if size.width > room, room > 20 {
            // (PR agent commands) Too long for one line (`fittingSize`): wrapped, centred.
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            var wrapped = attributes
            wrapped[.paragraphStyle] = paragraph
            let text = (title as NSString).boundingRect(with: NSSize(width: room, height: 400), options: [.usesLineFragmentOrigin],
                                                        attributes: wrapped)
            let box = CGRect(x: faceRect.midX - room / 2, y: faceRect.midY - ceil(text.height) / 2, width: room, height: ceil(text.height))
            (title as NSString).draw(with: box, options: [.usesLineFragmentOrigin], attributes: wrapped)
            return
        }
        let point = CGPoint(x: faceRect.midX - size.width / 2, y: faceRect.midY - size.height / 2)
        (title as NSString).draw(at: point, withAttributes: attributes)
    }
}

/// SwiftUI wrapper for ScribbleNSButton (identifier-addressable, pressable by E2E tests).
struct ScribbleActionButton: NSViewRepresentable {
    let title: String
    let identifier: String
    var style: ScribbleNSButton.Style = .secondary
    var isCircled = false
    var face: AereTheme.Swatch? = nil
    var label: AereTheme.Swatch? = nil
    /// Return presses it (the one button a card is about).
    var isDefault = false
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeNSView(context: Context) -> ScribbleNSButton {
        let button = ScribbleNSButton(frame: .zero)
        button.target = context.coordinator
        button.action = #selector(Coordinator.handleClick)
        update(button, context: context)
        return button
    }

    func updateNSView(_ button: ScribbleNSButton, context: Context) {
        update(button, context: context)
    }

    private func update(_ button: ScribbleNSButton, context: Context) {
        context.coordinator.action = action
        button.title = title
        button.style = style
        button.isCircled = isCircled
        button.faceSwatch = face
        button.labelSwatch = label
        button.keyEquivalent = isDefault ? "\r" : ""
        button.seed = AereTheme.seed(for: identifier)
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityLabel(title)
        button.invalidateIntrinsicContentSize()
    }

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func handleClick() { action() }
    }
}

// MARK: - Space bezel

/// The thin Arc-style frame around the browser, tinted with the current Space's face colour and inked. With a
/// custom colour the window's root view paints the blend behind it, so the frame is only its ink edge.
/// Accessibility value: the theme's raw value, or "custom".
final class SpaceBezelView: NSView {
    var theme: SpaceTheme = .paper {
        didSet {
            repaint()
            updateAccessibilityValue()
        }
    }
    var spaceColor: SpaceColor? {
        didSet {
            guard spaceColor != oldValue else { return }
            repaint()
            updateAccessibilityValue()
        }
    }

    private func updateAccessibilityValue() {
        setAccessibilityValue(spaceColor == nil ? theme.rawValue : "custom")
    }
    var thickness: CGFloat = 8 {
        didSet {
            strips?.depth = Self.stripDepth(thickness: thickness)
            repaint()
        }
    }

    private static func stripDepth(thickness: CGFloat) -> CGFloat { thickness + AereTheme.cornerRadius + 4 }

    /// (M15a) The previous Space look fading out over this one (BrowserRootView.showSpaceLook).
    var colorFade: (look: SpaceLook, alpha: CGFloat)? {
        didSet { repaint() }
    }

    /// (#470) The next Space's look over the ring while a swipe or slide blends to it (its opacity is the blend).
    private(set) var lookOverlay: SpaceLookOverlayView?

    func setLookOverlay(_ overlay: SpaceLookOverlayView?) {
        lookOverlay?.removeFromSuperview()
        lookOverlay = overlay
        guard let overlay else { return }
        overlay.frame = bounds
        addSubview(overlay)
    }

    /// (M17 pass 2) The ring is drawn in strips along the edges (`EdgeStripsView`), not in a window-sized bitmap.
    private var strips: EdgeStripsView?
    /// (Tests) Redraws asked of the ring's strips.
    var stripRedrawRequests: Int { strips?.redrawRequests ?? 0 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Space bezel")
        // The ring, its corner arcs (cornerRadius past the thickness) and the inner stroke.
        let strips = EdgeStripsView(depth: Self.stripDepth(thickness: thickness)) { [weak self] ctx, _, _ in
            self?.drawRing(ctx)
        }
        strips.frame = bounds
        addSubview(strips)
        self.strips = strips
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    // Clicks pass through to the content inside the bezel.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Redraws the ring. It must go to the strips directly: this view draws nothing itself, and a layer-backed view
    /// that draws nothing reads `needsDisplay` back as false right after `needsDisplay = true`, so the old
    /// `override var needsDisplay { didSet { if needsDisplay { strips.redraw() } } }` never reached them and the ring
    /// kept the previous Space's colour until a resize (#422).
    func repaint() {
        strips?.redraw()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        repaint()
    }

    private func drawRing(_ ctx: CGContext) {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let outer = CGPath(rect: bounds, transform: nil)
        let innerRect = bounds.insetBy(dx: thickness, dy: thickness)
        let inner = CGPath(roundedRect: innerRect, cornerWidth: AereTheme.cornerRadius,
                           cornerHeight: AereTheme.cornerRadius, transform: nil)
        if spaceColor == nil {
            let ring = CGMutablePath()
            ring.addPath(outer)
            ring.addPath(inner)
            ctx.addPath(ring)
            ctx.setFillColor(theme.face.cgColor(dark: dark))
            ctx.fillPath(using: .evenOdd)
        }
        if let fade = colorFade, fade.alpha > 0 {
            // The old frame: its theme face, or its blend (which the root view paints behind a custom colour).
            ctx.saveGState()
            let ring = CGMutablePath()
            ring.addPath(outer)
            ring.addPath(inner)
            ctx.addPath(ring)
            ctx.clip(using: .evenOdd)
            SpaceBackdrop.fade(ctx, alpha: fade.alpha) {
                if let color = fade.look.color {
                    SpaceBackdrop.fill(ctx, rect: bounds, canvas: bounds, color: color,
                                       dark: color.isDark(systemDark: dark), scale: window?.backingScaleFactor ?? 2)
                } else {
                    ctx.setFillColor(fade.look.theme.face.cgColor(dark: dark))
                    ctx.fill(bounds)
                }
            }
            ctx.restoreGState()
        }
        ctx.addPath(inner)
        ctx.setStrokeColor(spaceColor == nil ? theme.outline.cgColor(dark: dark) : AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.strokePath()
    }

}

extension NSView {
    /// Keeps one enter / exit tracking area over the visible rect in `slot`. AppKit moves it along with the view
    /// (`.inVisibleRect`), so one that is there stays: a new one in its place never hears that the pointer left the
    /// old one, and a row that moved away under a still pointer stayed lit (#2348).
    func refreshHoverArea(_ slot: inout NSTrackingArea?, active: NSTrackingArea.Options = .activeInKeyWindow) {
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, active, .inVisibleRect]
        if let slot {
            if slot.options == options, trackingAreas.contains(slot) { return }
            removeTrackingArea(slot)
        }
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        slot = area
    }
}
