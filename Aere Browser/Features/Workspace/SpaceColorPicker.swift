//
//  SpaceColorPicker.swift
//  Aere Browser
//
//  The Space colour picker. Its layout and behaviour follow Arc's "Edit Theme Color" and Zen's gradient
//  generator (Zen's is open source and follows Arc's closely):
//  - a square dot pad: one large main dot and up to two smaller dots that follow it by a colour harmony
//    (complementary, split complementary, analogous, triadic). Auto / light / dark sit at the top of the pad;
//    + / − and the harmony switch at the bottom. Click the empty pad to add the first colour;
//  - pages of nine preset swatches with arrows;
//  - an intensity slider drawn as a wave that grows from a flat line, and a grain dial with 16 notches.
//  Every change previews live. A click outside keeps it (like Arc's popover); Esc puts the old colour back.
//  `aere.spaceColorPicker`.
//  (M15a) A hex row under the presets: the eyedropper (`aere.spaceColorEyedropper`, NSColorSampler: pick any
//  pixel on screen) and a hex field (`aere.spaceColorHex`; #RGB, RGB, #RRGGBB or RRGGBB, applied on Return; a bad
//  value shows `aere.spaceColorHexError` and changes nothing). Both set the main colour's hue and saturation (the
//  pad has no brightness: intensity and the light/dark mode decide how deep the tint is). Presets, hex, the
//  eyedropper and Esc crossfade the window to the new look (SpaceColorTransition.swift); dragging a dot doesn't.
//
//  It is drawn in Aere's Scribble language, not Zen's: a Scribble card with its title and red underline,
//  hand-drawn ink outlines and glyphs, hard checker shadows (the dots lift on drag), the paper dot grid,
//  ink threads joining the harmony, and the red accent only on the title and the chosen preset.
//

import AppKit
import SwiftUI

// MARK: - Shared drawing

private enum PickerInk {
    static func ink(_ dark: Bool, _ alpha: CGFloat = 1) -> CGColor {
        AereTheme.Swatch.ink.cgColor(dark: dark).copy(alpha: alpha)!
    }

    /// A hand-drawn circle (a loop that barely overshoots).
    static func circle(_ rect: CGRect, seed: Int) -> CGPath {
        ScribblePen.loop(in: rect, seed: seed, extraTurn: 0.06, tilt: 0, drift: 0.01, wobble: 0.03).cgPath
    }

    static func strokeStyle(_ ctx: CGContext, _ color: CGColor, width: CGFloat) {
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
    }
}

/// The picker's glyphs, hand-drawn like `ScribbleGlyph`, in a 16 × 16 box around the rect's centre.
enum SpaceColorGlyph {
    case plus, minus, harmony, auto, light, dark, chevronLeft, chevronRight, eyedropper

    func draw(in ctx: CGContext, rect: CGRect, color: CGColor, seed: Int) {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let path = CGMutablePath()
        ctx.saveGState()
        PickerInk.strokeStyle(ctx, color, width: 1.6)
        ctx.setFillColor(color)
        switch self {
        case .plus, .minus:
            ScribblePen.stroke(path, CGPoint(x: c.x - 6, y: c.y + 0.3), CGPoint(x: c.x + 6, y: c.y - 0.3), seed: seed)
            if self == .plus {
                ScribblePen.stroke(path, CGPoint(x: c.x - 0.3, y: c.y - 6), CGPoint(x: c.x + 0.3, y: c.y + 6), seed: seed &+ 1)
            }
            ctx.addPath(path)
            ctx.strokePath()
        case .harmony:
            ctx.addPath(PickerInk.circle(CGRect(x: c.x - 5.5, y: c.y - 5.5, width: 11, height: 11), seed: seed))
            ctx.setLineWidth(1.2)
            ctx.strokePath()
            for k in 0..<3 {
                let a = -Double.pi / 2 + Double(k) * 2 * Double.pi / 3
                let p = CGPoint(x: c.x + 5.5 * CGFloat(cos(a)), y: c.y + 5.5 * CGFloat(sin(a)))
                ctx.fillEllipse(in: CGRect(x: p.x - 2.4, y: p.y - 2.4, width: 4.8, height: 4.8))
            }
        case .auto:
            // A circle with its right half coloured in by marker hatching.
            let disc = CGRect(x: c.x - 6.5, y: c.y - 6.5, width: 13, height: 13)
            ctx.saveGState()
            ctx.addEllipse(in: disc)
            ctx.clip()
            ctx.clip(to: CGRect(x: c.x, y: disc.minY - 1, width: 8, height: 15))
            ctx.addPath(ScribblePen.zigzag(in: disc.insetBy(dx: -1, dy: -1), spacing: 2.6, seed: seed, slant: 0.5).cgPath)
            ctx.setLineWidth(1.3)
            ctx.strokePath()
            ctx.restoreGState()
            ctx.addPath(PickerInk.circle(disc, seed: seed))
            ctx.strokePath()
        case .light:
            ctx.addPath(PickerInk.circle(CGRect(x: c.x - 3.4, y: c.y - 3.4, width: 6.8, height: 6.8), seed: seed))
            for k in 0..<8 {
                let a = Double(k) * Double.pi / 4 + 0.1
                ScribblePen.stroke(path, CGPoint(x: c.x + 5.6 * CGFloat(cos(a)), y: c.y + 5.6 * CGFloat(sin(a))),
                                   CGPoint(x: c.x + 7.8 * CGFloat(cos(a)), y: c.y + 7.8 * CGFloat(sin(a))), seed: seed &+ k, wobble: 0.15)
            }
            ctx.addPath(path)
            ctx.setLineWidth(1.4)
            ctx.strokePath()
        case .dark:
            // A crescent: the far side of one circle, back along the near side of a second one offset up-right.
            let r: CGFloat = 6.5, o = CGPoint(x: c.x + 3.6, y: c.y - 2.6)
            var points: [CGPoint] = []
            for i in 0...28 {
                let a = 0.585 + (4.45 - 0.585) * Double(i) / 28
                points.append(CGPoint(x: c.x + r * CGFloat(cos(a)), y: c.y + r * CGFloat(sin(a))))
            }
            for i in 0...16 {
                let a = 3.73 - (3.73 - 1.32) * Double(i) / 16
                points.append(CGPoint(x: o.x + r * CGFloat(cos(a)), y: o.y + r * CGFloat(sin(a))))
            }
            let moon = ScribblePen.curve(through: points).cgPath
            ctx.addPath(moon)
            ctx.fillPath()
            ctx.addPath(moon)
            ctx.setLineWidth(1.1)
            ctx.strokePath()
        case .eyedropper:
            // (M15a) The shared pipette glyph, in the picker's 16 pt box.
            ctx.addPath(ScribbleGlyph.eyedropper.path(in: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18), seed: seed))
            ctx.setLineWidth(1.5)
            ctx.strokePath()
        case .chevronLeft, .chevronRight:
            let s: CGFloat = self == .chevronLeft ? 1 : -1
            ScribblePen.stroke(path, CGPoint(x: c.x + 3 * s, y: c.y - 6), CGPoint(x: c.x - 3 * s, y: c.y), seed: seed)
            ScribblePen.stroke(path, CGPoint(x: c.x - 3 * s, y: c.y), CGPoint(x: c.x + 3 * s, y: c.y + 6), seed: seed &+ 1)
            ctx.addPath(path)
            ctx.setLineWidth(1.8)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

/// The picker's own views: flipped, take the first click, never drag the window, redrawn when the appearance changes.
class SpaceColorControlView: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A slider the picker draws itself (intensity, grain): accessibility role slider, value the percentage.
class SpaceColorSliderView: SpaceColorControlView {
    private let maximum: Double
    var value: Double {
        didSet {
            value = min(max(value, 0), maximum)
            setAccessibilityValue(NSNumber(value: Int((value * 100).rounded())))
            needsDisplay = true
        }
    }
    var onChange: ((Double) -> Void)?

    /// A change the user made: sets `next` and reports it, unless it is the value already shown.
    func userSet(_ next: Double) {
        guard next != value else { return }
        value = next
        onChange?(value)
    }

    init(identifier: String, label: String, value: Double, maximum: Double) {
        self.value = value
        self.maximum = maximum
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityValue(NSNumber(value: Int((value * 100).rounded())))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The borderless, flipped, hover-tracking button the picker's icon and preset buttons share.
class SpaceColorHoverButton: NSButton {
    fileprivate var isHovering = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?

    init(size: CGFloat, identifier: String, label: String, target: AnyObject?, action: Selector?) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        self.target = target
        self.action = action
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityValue("")
        toolTip = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A borderless 28 pt Scribble icon button: hover shows a faint hand-drawn box (like `ScribbleIconButton`),
/// "on" adds an ink outline, pressed sinks by 1 pt, disabled draws the glyph in faint ink. Value "selected" while on.
final class SpaceColorIconButton: SpaceColorHoverButton {
    let glyph: SpaceColorGlyph
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            setAccessibilityValue(isOn ? "selected" : "")
            needsDisplay = true
        }
    }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    private let seed: Int

    init(_ glyph: SpaceColorGlyph, identifier: String, label: String, target: AnyObject?, action: Selector?) {
        self.glyph = glyph
        seed = AereTheme.seed(for: identifier)
        super.init(size: 28, identifier: identifier, label: label, target: target, action: action)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let sink: CGFloat = isHighlighted ? 1 : 0
        let box = bounds.insetBy(dx: 2, dy: 2).offsetBy(dx: sink, dy: sink)
        if isOn || ((isHovering || isHighlighted) && isEnabled) {
            ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 7, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: isOn ? 0.55 : 0.4)!)
            ctx.fillPath()
        }
        if isOn {
            ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 7, seed: seed, wobble: 0.5, outline: true).cgPath)
            PickerInk.strokeStyle(ctx, PickerInk.ink(dark), width: AereTheme.hairline)
            ctx.strokePath()
        }
        let color = (isEnabled ? AereTheme.Swatch.ink : AereTheme.Swatch.inkFaint).cgColor(dark: dark)
        glyph.draw(in: ctx, rect: box, color: color, seed: seed)
    }
}

// MARK: - Dot pad

/// One colour on the pad: a colour disc in a paper ring, outlined in hand-drawn ink, on a hard checker shadow
/// that grows while it is dragged (the dot lifts off the paper). The main colour is larger.
final class SpaceColorDotView: SpaceColorControlView {
    let index: Int
    var fill = SpaceRGB(r: 1, g: 1, b: 1) { didSet { needsDisplay = true } }
    var isDragging = false { didSet { needsDisplay = true } }
    var diameter: CGFloat { index == 0 ? 38 : 24 }
    var ring: CGFloat { index == 0 ? 4.5 : 3 }
    /// Room for the shadow on every side, so the frame stays centred on the colour's point.
    static let margin: CGFloat = 6

    init(index: Int) {
        self.index = index
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.spaceColorDot.\(index)", label: index == 0 ? "Main colour" : "Colour \(index + 1)")
        setAccessibilityElement(true)
        setAccessibilityRole(.handle)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // The pad handles the mouse.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = 31 &+ index
        let lift: CGFloat = isDragging ? 2 : 0
        let d = diameter
        let disc = CGRect(x: bounds.midX - d / 2 - lift / 2, y: bounds.midY - d / 2 - lift / 2, width: d, height: d)
        let offset = (index == 0 ? 3 : 2) + lift
        ScribbleTexture.fillChecker(ctx, area: CGPath(ellipseIn: disc.offsetBy(dx: offset, dy: offset), transform: nil),
                                    color: PickerInk.ink(dark), cell: AereTheme.checkerCell)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillEllipse(in: disc)
        ctx.setFillColor(fill.cgColor)
        ctx.fillEllipse(in: disc.insetBy(dx: ring, dy: ring))
        ctx.addPath(PickerInk.circle(disc, seed: seed))
        PickerInk.strokeStyle(ctx, PickerInk.ink(dark), width: index == 0 ? AereTheme.line : 1.3)
        ctx.strokePath()
    }
}

/// The square pad (`aere.spaceColorPad`), a paper card on its own checker shadow with the dot grid, a faint
/// dashed rim where saturation is full, and ink threads from the main dot to the others. The angle around the
/// centre is the hue (red at the top, clockwise), the distance from the centre the saturation. It holds the dots, the scheme buttons (top) and the colour
/// buttons (bottom); the card wires the buttons. Accessibility value: the colour summary, or "empty".
final class SpaceColorPadView: SpaceColorControlView {
    private(set) var stops: [SpaceColor.Stop] = []
    private(set) var dots: [SpaceColorDotView] = []
    /// Dragging or clicking the pad moves (or, on an empty pad, places) the main colour.
    var onPrimaryMoved: ((SpaceColor.Stop) -> Void)?
    /// A click on another colour makes it the main one.
    var onPromote: ((Int) -> Void)?

    let schemeButtons: [SpaceColorIconButton]
    let addButton: SpaceColorIconButton
    let removeButton: SpaceColorIconButton
    let harmonyButton: SpaceColorIconButton
    let emptyLabel: NSTextField = {
        let label = ScribbleLabels.body("Click to add a colour", size: 15, swatch: .inkSecondary)
        label.font = NSFont(name: "Noteworthy-Bold", size: 15) ?? AereTheme.nsBodyFont(size: 14, weight: .semibold)
        return label
    }()

    private var pressedDot: Int?
    private var draggingPrimary = false
    private var moved = false
    private var summary: String?

    init(target: AnyObject, scheme: Selector, add: Selector, remove: Selector, harmony: Selector) {
        schemeButtons = SpaceColor.Mode.allCases.map { mode in
            let glyph: SpaceColorGlyph = switch mode {
            case .auto: .auto
            case .light: .light
            case .dark: .dark
            }
            return SpaceColorIconButton(glyph, identifier: "aere.spaceColorMode.\(mode.rawValue)", label: mode.displayName,
                                        target: target, action: scheme)
        }
        addButton = SpaceColorIconButton(.plus, identifier: "aere.spaceColorAdd", label: "Add colour", target: target, action: add)
        removeButton = SpaceColorIconButton(.minus, identifier: "aere.spaceColorRemove", label: "Remove colour",
                                            target: target, action: remove)
        harmonyButton = SpaceColorIconButton(.harmony, identifier: "aere.spaceColorHarmony", label: "Change colour harmony",
                                             target: target, action: harmony)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.spaceColorPad", label: "Colour pad")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.identify(emptyLabel, "aere.spaceColorEmptyHint")
        emptyLabel.alignment = .center
        for view in schemeButtons + [addButton, removeButton, harmonyButton] { addSubview(view) }
        addSubview(emptyLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(stops: [SpaceColor.Stop], summary: String?) {
        self.stops = stops
        self.summary = summary
        if dots.count != stops.count {
            dots.forEach { $0.removeFromSuperview() }
            dots = stops.indices.map { SpaceColorDotView(index: $0) }
            // The main dot is added last so it draws on top; the buttons stay above every dot.
            for dot in dots.reversed() { addSubview(dot, positioned: .below, relativeTo: schemeButtons[0]) }
        }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        for (dot, stop) in zip(dots, stops) { dot.fill = SpaceColor.dotColor(stop, dark: dark) }
        emptyLabel.isHidden = !stops.isEmpty
        setAccessibilityValue(summary ?? "empty")
        needsLayout = true
        needsDisplay = true
    }

    // MARK: Geometry

    /// The pad's face; its checker shadow sits below-right of it.
    var faceRect: CGRect {
        let off = AereTheme.compactShadowOffset
        return CGRect(x: 1, y: 1, width: max(1, bounds.width - off - 2), height: max(1, bounds.height - off - 2))
    }
    var center: CGPoint { CGPoint(x: faceRect.midX, y: faceRect.midY) }
    /// Saturation 1 sits this far from the centre (the main dot stays inside the pad).
    var radius: CGFloat { max(20, min(faceRect.width, faceRect.height) / 2 - 26) }

    func point(for stop: SpaceColor.Stop) -> CGPoint {
        let angle = 2 * Double.pi * stop.hue
        let distance = radius * CGFloat(stop.saturation)
        return CGPoint(x: center.x + distance * CGFloat(sin(angle)), y: center.y - distance * CGFloat(cos(angle)))
    }

    func stop(at point: CGPoint) -> SpaceColor.Stop {
        let dx = Double(point.x - center.x), dy = Double(center.y - point.y)
        var hue = atan2(dx, dy) / (2 * Double.pi)
        if hue < 0 { hue += 1 }
        return SpaceColor.Stop(hue: hue, saturation: min(1, hypot(dx, dy) / Double(radius)))
    }

    override func layout() {
        super.layout()
        for (dot, stop) in zip(dots, stops) {
            let p = point(for: stop)
            let side = dot.diameter + 2 * SpaceColorDotView.margin
            dot.frame = NSRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side)
        }
        let size: CGFloat = 28, gap: CGFloat = 4
        func row(_ buttons: [NSView], y: CGFloat) {
            let width = CGFloat(buttons.count) * size + CGFloat(buttons.count - 1) * gap
            for (i, button) in buttons.enumerated() {
                button.frame = NSRect(x: bounds.midX - width / 2 + CGFloat(i) * (size + gap), y: y, width: size, height: size)
            }
        }
        row(schemeButtons, y: faceRect.minY + 8)
        row([addButton, removeButton, harmonyButton], y: faceRect.maxY - 8 - size)
        emptyLabel.frame = NSRect(x: faceRect.minX, y: center.y - 12, width: faceRect.width, height: 24)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        moved = false
        // The main dot wins ties (it is on top).
        let hit = dots.indices.filter {
            hypot(dots[$0].frame.midX - p.x, dots[$0].frame.midY - p.y) <= dots[$0].diameter / 2 + 3
        }
        if let index = hit.first, index != 0 {
            pressedDot = index
            draggingPrimary = false
            return
        }
        pressedDot = nil
        draggingPrimary = true
        if hit.isEmpty { onPrimaryMoved?(stop(at: p)) }  // a click on the pad brings the main colour there
        dots.first?.isDragging = true  // after the move: a first colour's dot only exists from then
    }

    override func mouseDragged(with event: NSEvent) {
        guard draggingPrimary else { return }
        moved = true
        onPrimaryMoved?(stop(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
        if draggingPrimary, moved { onPrimaryMoved?(stop(at: convert(event.locationInWindow, from: nil))) }
        if let pressedDot { onPromote?(pressedDot) }
        dots.first?.isDragging = false
        draggingPrimary = false
        pressedDot = nil
    }

    // MARK: Drawing

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        show(stops: stops, summary: summary)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.spaceColorPad")
        let face = faceRect
        let radius: CGFloat = AereTheme.compactCornerRadius
        let off = AereTheme.compactShadowOffset
        ScribbleTexture.fillChecker(ctx, area: ScribblePen.roughRoundedRect(face.offsetBy(dx: off, dy: off), radius: radius,
                                                                            seed: seed, wobble: 0.5, outline: false).cgPath,
                                    color: PickerInk.ink(dark), cell: AereTheme.checkerCell)
        let body = ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.5, outline: false).cgPath
        ctx.addPath(body)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fillPath()

        ctx.saveGState()
        ctx.addPath(body)
        ctx.clip()
        // The paper dot grid, tighter than the window's so it reads as a pad.
        if let tile = ScribbleTexture.dots(AereTheme.Swatch.dots.cgColor(dark: dark), spacing: 9, dot: 1.5,
                                           scale: window?.backingScaleFactor ?? 2) {
            ctx.draw(tile, in: CGRect(x: face.minX, y: face.minY, width: 9, height: 9), byTiling: true)
        }
        // Full saturation: a faint dashed pencil circle.
        let rim = CGRect(x: center.x - self.radius, y: center.y - self.radius, width: 2 * self.radius, height: 2 * self.radius)
        ctx.addPath(PickerInk.circle(rim, seed: seed &+ 3))
        PickerInk.strokeStyle(ctx, AereTheme.Swatch.inkFaint.cgColor(dark: dark), width: 1.1)
        ctx.setLineDash(phase: 0, lengths: [2, 5])
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        // The harmony: ink threads from the main colour to the others.
        if stops.count > 1 {
            let path = CGMutablePath()
            let main = point(for: stops[0])
            for (i, stop) in stops.enumerated().dropFirst() {
                ScribblePen.stroke(path, main, point(for: stop), seed: seed &+ 7 &+ i, wobble: 0.6)
            }
            ctx.addPath(path)
            PickerInk.strokeStyle(ctx, PickerInk.ink(dark, 0.55), width: 1.3)
            ctx.setLineDash(phase: 0, lengths: [4, 4])
            ctx.strokePath()
        }
        ctx.restoreGState()

        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.5, outline: true).cgPath)
        PickerInk.strokeStyle(ctx, PickerInk.ink(dark), width: AereTheme.line * 0.85)
        ctx.strokePath()
    }
}

// MARK: - Wave slider

/// Intensity (Arc's squiggle): a pill track holding a line that becomes a sine wave as the value grows, dark up
/// to the thumb and faint after it; the thumb is a pill that grows with the value. Accessibility: a slider
/// whose value is the percentage; increment / decrement move 10 %.
final class SpaceColorWaveSlider: SpaceColorSliderView {
    init() {
        super.init(identifier: "aere.spaceColorIntensity", label: "Intensity", value: 0.5, maximum: 1)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Where the value runs: 0 at `minX`, 1 at `maxX`.
    var trackRect: CGRect { CGRect(x: 16, y: bounds.midY - 11, width: max(1, bounds.width - 32), height: 22) }

    private func set(fromX x: CGFloat) {
        let track = trackRect
        userSet(min(max(Double((x - track.minX) / track.width), 0), 1))
    }

    override func mouseDown(with event: NSEvent) { set(fromX: convert(event.locationInWindow, from: nil).x) }
    override func mouseDragged(with event: NSEvent) { set(fromX: convert(event.locationInWindow, from: nil).x) }

    override func accessibilityPerformIncrement() -> Bool {
        value += 0.1
        onChange?(value)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        value -= 0.1
        onChange?(value)
        return true
    }

    /// The wave: 13 half-periods across the track, amplitude `value × 7` pt, with a pen's small unevenness
    /// (Zen morphs a line into a sine).
    private func wavePath(in track: CGRect) -> CGPath {
        let amplitude = CGFloat(value) * 7
        let steps = max(2, Int((track.width / 2).rounded()))
        var points: [CGPoint] = []
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = track.minX + t * track.width
            let wobble = CGFloat(ScribbleNoise.wobble(Double(x) / 30, seed: 5)) * 0.5
            let y = track.midY - amplitude * CGFloat(sin(Double(t) * 13 * Double.pi)) + wobble
            points.append(CGPoint(x: x, y: y))
        }
        return ScribblePen.curve(through: points).cgPath
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.spaceColorIntensity")
        // The track: a boxed paper field, like Aere's text fields.
        let box = CGRect(x: 2, y: bounds.midY - 13, width: bounds.width - 4, height: 26)
        ScribbleCardPainter.drawCard(ctx, rect: box, seed: seed, dark: dark, radius: 13, offset: 0, face: .paper,
                                     lineWidth: AereTheme.hairline, wobble: 0.4)

        let track = trackRect
        let thumbX = track.minX + track.width * CGFloat(value)
        let wave = wavePath(in: track)
        let parts: [(CGRect, CGColor, CGFloat)] = [
            (CGRect(x: 0, y: 0, width: thumbX, height: bounds.height), PickerInk.ink(dark), 2.2),
            (CGRect(x: thumbX, y: 0, width: bounds.width - thumbX, height: bounds.height),
             AereTheme.Swatch.inkFaint.cgColor(dark: dark), 1.8),
        ]
        for (clip, color, width) in parts {
            ctx.saveGState()
            ctx.clip(to: clip)
            ctx.addPath(wave)
            PickerInk.strokeStyle(ctx, color, width: width)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // The thumb: an ink capsule on a hard checker shadow; it grows a little with the value.
        let w = 9 + 4 * CGFloat(value), h = min(bounds.height - 6, 26 + 8 * CGFloat(value))
        let thumb = CGRect(x: thumbX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        ScribbleTexture.fillChecker(ctx, area: CGPath(roundedRect: thumb.offsetBy(dx: 2, dy: 2), cornerWidth: w / 2,
                                                      cornerHeight: w / 2, transform: nil),
                                    color: PickerInk.ink(dark), cell: AereTheme.checkerCell)
        let body = ScribblePen.roughRoundedRect(thumb, radius: w / 2, seed: seed &+ 1, wobble: 0.3, outline: false).cgPath
        ctx.addPath(body)
        ctx.setFillColor(PickerInk.ink(dark))
        ctx.fillPath()
    }
}

// MARK: - Grain dial

/// Grain (Arc's dial): 16 notches round a face showing the grain, and a small handle on the ring. Drag to
/// turn it (snapping to sixteenths, top = none); a click steps one notch. Accessibility: a slider (percentage)
/// whose increment / decrement move one notch.
final class SpaceColorGrainDial: SpaceColorSliderView {
    static let notches = 16
    private var dragged = false

    init() {
        super.init(identifier: "aere.spaceColorGrain", label: "Grain", value: 0,
                   maximum: Double(Self.notches - 1) / Double(Self.notches))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    var ringRadius: CGFloat { min(bounds.width, bounds.height) / 2 - 4 }

    /// The point on the ring for a value (0 at the top, clockwise).
    func point(for value: Double) -> CGPoint {
        let a = -Double.pi / 2 + value * 2 * Double.pi
        return CGPoint(x: center.x + ringRadius * CGFloat(cos(a)), y: center.y + ringRadius * CGFloat(sin(a)))
    }

    private func commit(_ next: Double) {
        let stepped = (next * Double(Self.notches)).rounded() / Double(Self.notches)
        userSet(stepped >= 1 ? 0 : stepped)
    }

    override func mouseDown(with event: NSEvent) { dragged = false }

    override func mouseDragged(with event: NSEvent) {
        dragged = true
        let p = convert(event.locationInWindow, from: nil)
        var turn = atan2(Double(p.y - center.y), Double(p.x - center.x)) / (2 * Double.pi) + 0.25
        if turn < 0 { turn += 1 }
        commit(turn)
    }

    override func mouseUp(with event: NSEvent) {
        if !dragged { step(1, wraps: true) }
        dragged = false
    }

    private func step(_ notches: Int, wraps: Bool) {
        let n = Double(Self.notches)
        var next = (value * n).rounded() + Double(notches)
        if wraps { next = next.truncatingRemainder(dividingBy: n) } else { next = min(max(next, 0), n - 1) }
        userSet(next / n)
    }

    override func accessibilityPerformIncrement() -> Bool {
        step(1, wraps: false)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        step(-1, wraps: false)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.spaceColorGrain")
        let n = Self.notches
        let active = Int((value * Double(n)).rounded())
        // 16 hand-drawn tick marks round the ring, inked up to the value.
        let lit = CGMutablePath(), unlit = CGMutablePath()
        for k in 0..<n {
            let a = -Double.pi / 2 + Double(k) / Double(n) * 2 * Double.pi
            let inner = ringRadius - (k % 4 == 0 ? 5 : 3), outer = ringRadius + 1
            let p0 = CGPoint(x: center.x + inner * CGFloat(cos(a)), y: center.y + inner * CGFloat(sin(a)))
            let p1 = CGPoint(x: center.x + outer * CGFloat(cos(a)), y: center.y + outer * CGFloat(sin(a)))
            ScribblePen.stroke(k >= 1 && k <= active ? lit : unlit, p0, p1, seed: seed &+ k, wobble: 0.1)
        }
        ctx.addPath(unlit)
        PickerInk.strokeStyle(ctx, AereTheme.Swatch.inkFaint.cgColor(dark: dark), width: 1.4)
        ctx.strokePath()
        ctx.addPath(lit)
        PickerInk.strokeStyle(ctx, PickerInk.ink(dark), width: 1.6)
        ctx.strokePath()

        // The face: a paper knob on its checker shadow, showing the grain (stronger as the value grows).
        let side = min(bounds.width, bounds.height) * 0.56
        let face = CGRect(x: center.x - side / 2 - 1, y: center.y - side / 2 - 1, width: side, height: side)
        let off = AereTheme.compactShadowOffset
        ScribbleTexture.fillChecker(ctx, area: CGPath(ellipseIn: face.offsetBy(dx: off, dy: off), transform: nil),
                                    color: PickerInk.ink(dark), cell: AereTheme.checkerCell)
        ctx.saveGState()
        ctx.addEllipse(in: face)
        ctx.clip()
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(face)
        if active > 0, let tile = SpaceBackdrop.grainTile(scale: window?.backingScaleFactor ?? 2) {
            ctx.setAlpha(CGFloat(0.3 + 0.7 * value))
            ctx.setBlendMode(dark ? .screen : .multiply)
            ctx.draw(tile, in: CGRect(x: face.minX, y: face.minY, width: 64, height: 64), byTiling: true)
        }
        ctx.restoreGState()
        ctx.addPath(PickerInk.circle(face, seed: seed))
        PickerInk.strokeStyle(ctx, PickerInk.ink(dark), width: AereTheme.line * 0.85)
        ctx.strokePath()

        // The pointer: a short ink stroke on the knob's edge, aimed at the current notch.
        let a = -Double.pi / 2 + value * 2 * Double.pi
        let r0 = side / 2 - 8, r1 = side / 2 - 1
        let pointer = CGMutablePath()
        ScribblePen.stroke(pointer, CGPoint(x: face.midX + r0 * CGFloat(cos(a)), y: face.midY + r0 * CGFloat(sin(a))),
                           CGPoint(x: face.midX + r1 * CGFloat(cos(a)), y: face.midY + r1 * CGFloat(sin(a))), seed: seed &+ 40,
                           wobble: 0.1)
        ctx.addPath(pointer)
        PickerInk.strokeStyle(ctx, PickerInk.ink(dark), width: 3)
        ctx.strokePath()
    }
}

// MARK: - Preset swatch

/// A preset: a 26 pt disc of its colours. `aere.spaceColorPreset.<key>`, value "selected".
final class SpaceColorSwatchButton: SpaceColorHoverButton {
    let preset: SpaceColor.Preset
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            setAccessibilityValue(isChosen ? "selected" : "")
            needsDisplay = true
        }
    }

    init(preset: SpaceColor.Preset, target: AnyObject?, action: Selector?) {
        self.preset = preset
        super.init(size: 30, identifier: "aere.spaceColorPreset.\(preset.key)", label: preset.name, target: target, action: action)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: preset.key)
        let sink: CGFloat = isHighlighted ? 1 : 0
        let size: CGFloat = isHovering && !isHighlighted ? 24 : 22
        let disc = CGRect(x: bounds.midX - size / 2 + sink, y: bounds.midY - size / 2 + sink, width: size, height: size)
        SpaceBackdrop.fillDisc(ctx, in: disc, color: preset.color, dark: preset.color.isDark(systemDark: dark))
        ctx.addPath(PickerInk.circle(disc, seed: seed))
        PickerInk.strokeStyle(ctx, PickerInk.ink(dark), width: 1.3)
        ctx.strokePath()
        if isChosen {
            // Circled in red, like the current Space's dot.
            ctx.addPath(ScribblePen.loop(in: bounds.insetBy(dx: 1.5, dy: 1.5), seed: seed &+ 11).cgPath)
            PickerInk.strokeStyle(ctx, AereTheme.Swatch.accent.cgColor(dark: dark), width: AereTheme.marker * 0.8)
            ctx.strokePath()
        }
    }
}

// MARK: - Reusable Scribble Colour Picker Controls

/// Aere's original Scribble colour picker controls, embeddable inside `SpaceEditorCard` (Option A) and wrapped by
/// standalone `SpaceColorPickerCard`.
final class SpaceColorPickerControls: ScribbleDrawnView, NSTextFieldDelegate {
    /// The colours on the pad (0–3; none = the Space keeps its preset theme).
    private(set) var stops: [SpaceColor.Stop]
    private(set) var harmony: SpaceColor.Harmony?
    private(set) var intensity: Double
    private(set) var grain: Double
    private(set) var mode: SpaceColor.Mode
    private(set) var page = 0

    /// What the Space would get: nil while the pad is empty.
    var color: SpaceColor? {
        stops.isEmpty ? nil : SpaceColor(stops: stops, harmony: harmony, intensity: intensity, grain: grain, mode: mode)
    }

    /// Every change, for live preview. Second parameter is `true` for instant jumps (preset, hex, eyedropper) that fade.
    var onChange: ((SpaceColor?, Bool) -> Void)?

    /// Desired pad height (`nil` = square pad matching width). Option A Studio Card uses `196`.
    var padHeight: CGFloat?

    private(set) var pad: SpaceColorPadView!
    let waveSlider = SpaceColorWaveSlider()
    let grainDial = SpaceColorGrainDial()
    private let intensityLabel = ScribbleLabels.body("Intensity", size: 12, weight: .semibold)
    private let grainLabel: NSTextField = {
        let label = ScribbleLabels.body("Grain", size: 12, weight: .semibold)
        label.alignment = .center
        return label
    }()
    private(set) var swatches: [SpaceColorSwatchButton] = []
    private(set) var previousPageButton: SpaceColorIconButton!
    private(set) var nextPageButton: SpaceColorIconButton!

    // (M15a) Hex entry and the eyedropper.
    let hexBox = ScribbleFieldBox(identifier: "aere.spaceColorHex", placeholder: "#RRGGBB")
    let hexError = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private(set) var eyedropperButton: SpaceColorIconButton!
    /// The last change was a colour applied at once (preset, hex, eyedropper): the window crossfades to it.
    private(set) var lastChangeFades = false
    /// Hex values the field refused (tests).
    private(set) var refusedHexCount = 0
    /// The value typed or picked for the main colour: the field keeps showing it (not the dot's full-strength
    /// colour) while the main colour is still that one.
    private var enteredHex: (stop: SpaceColor.Stop, text: String)?

    init(color: SpaceColor?, padHeight: CGFloat? = nil) {
        let start = color?.normalized
        stops = start?.stops ?? []
        harmony = start?.harmony
        intensity = start?.intensity ?? 0.55
        grain = start?.grain ?? 0.25
        mode = start?.mode ?? .auto
        self.padHeight = padHeight
        super.init(frame: .zero)

        pad = SpaceColorPadView(target: self, scheme: #selector(schemeClicked(_:)), add: #selector(addClicked),
                                remove: #selector(removeClicked), harmony: #selector(harmonyClicked))
        pad.onPrimaryMoved = { [weak self] stop in self?.movePrimary(to: stop) }
        pad.onPromote = { [weak self] index in self?.promote(index) }
        previousPageButton = SpaceColorIconButton(.chevronLeft, identifier: "aere.spaceColorPagePrevious",
                                                  label: "Previous presets", target: self, action: #selector(previousPage))
        nextPageButton = SpaceColorIconButton(.chevronRight, identifier: "aere.spaceColorPageNext", label: "Next presets",
                                              target: self, action: #selector(nextPage))
        waveSlider.onChange = { [weak self] value in
            self?.intensity = value
            self?.changed()
        }
        grainDial.onChange = { [weak self] value in
            self?.grain = value
            self?.changed()
        }
        eyedropperButton = SpaceColorIconButton(.eyedropper, identifier: "aere.spaceColorEyedropper",
                                                label: "Pick a colour from the screen", target: self,
                                                action: #selector(eyedropperClicked))
        hexBox.field.delegate = self
        hexBox.field.font = AereTheme.nsBodyFont(size: 13)
        ScribbleLabels.identify(hexError, "aere.spaceColorHexError")
        hexError.isHidden = true
        for view: NSView in [pad, previousPageButton, nextPageButton, waveSlider, grainDial, intensityLabel, grainLabel,
                             eyedropperButton, hexBox, hexError] {
            addSubview(view)
        }
        showPage(SpaceColor.presetPages.firstIndex { $0.contains { $0.color == start } } ?? 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Presets

    func showPage(_ index: Int) {
        page = min(max(index, 0), SpaceColor.presetPages.count - 1)
        swatches.forEach { $0.removeFromSuperview() }
        swatches = SpaceColor.presetPages[page].map {
            SpaceColorSwatchButton(preset: $0, target: self, action: #selector(swatchClicked(_:)))
        }
        swatches.forEach(addSubview)
        previousPageButton.isEnabled = page > 0
        nextPageButton.isEnabled = page < SpaceColor.presetPages.count - 1
        refresh()
        needsLayout = true
    }

    @objc private func previousPage() { showPage(page - 1) }
    @objc private func nextPage() { showPage(page + 1) }

    @objc private func swatchClicked(_ sender: SpaceColorSwatchButton) {
        let preset = sender.preset.color
        stops = preset.stops
        harmony = preset.harmony
        intensity = preset.intensity
        grain = preset.grain
        mode = preset.mode
        changed(fades: true)
    }

    // MARK: Hex and eyedropper (M15a)

    /// Sets the main colour from a sRGB value (hue and saturation; the pad has no brightness).
    func applyColor(_ rgb: SpaceRGB) {
        let hsb = rgb.hsb
        let stop = SpaceColor.Stop(hue: hsb.h, saturation: hsb.s)
        if stops.isEmpty { stops = [stop] } else { stops[0] = stop }
        enteredHex = (stop, rgb.hexString)
        changed(fades: true)
    }

    /// Applies the hex field (Return). A bad value shows why and changes nothing.
    @discardableResult
    func applyHexField() -> Bool {
        guard let rgb = SpaceColorPickerCard.parseHex(hexBox.field.stringValue) else {
            refusedHexCount += 1
            showHexError(Self.hexHint)
            AereSound.beep()
            return false
        }
        showHexError(nil)
        hexBox.field.stringValue = rgb.hexString
        applyColor(rgb)
        return true
    }

    private static let hexHint = "Use #RRGGBB or #RGB"

    private func showHexError(_ message: String?) {
        hexError.stringValue = message ?? ""
        hexError.isHidden = message == nil
        hexBox.field.setAccessibilityValue(hexBox.field.stringValue)
    }

    /// Live check while typing: complain only about characters that can never become a colour.
    func controlTextDidChange(_ notification: Notification) {
        var text = hexBox.field.stringValue.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        showHexError(text.allSatisfy(SpaceColorPickerCard.isASCIIHexDigit) && text.count <= 6 ? nil : Self.hexHint)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === hexBox.field, commandSelector == #selector(NSResponder.insertNewline(_:)) {
            applyHexField()
            return true
        }
        // Delegate Escape / Tab / other commands up to the enclosing OverlayCardView so Esc always reverts & dismisses.
        var node = superview
        while let view = node {
            if let card = view as? OverlayCardView {
                return card.control(control, textView: textView, doCommandBy: commandSelector)
            }
            node = view.superview
        }
        return false
    }

    @objc private func eyedropperClicked() {
        let answer: (NSColor?) -> Void = { [weak self] color in
            guard let self, let color, let srgb = color.usingColorSpace(.sRGB) else { return }
            let rgb = SpaceRGB(r: Double(srgb.redComponent), g: Double(srgb.greenComponent), b: Double(srgb.blueComponent))
            self.hexBox.field.stringValue = rgb.hexString
            self.showHexError(nil)
            self.applyColor(rgb)
        }
        if let hook = SpaceColorPickerCard.colorSamplerHook {
            hook(answer)
        } else if AereLaunchOptions.current.isXCTestHost {
            SpaceColorPickerCard.refusedSamplerRuns += 1
        } else {
            NSColorSampler().show { color in
                MainActor.assumeIsolated { answer(color) }
            }
        }
    }

    // MARK: Pad

    private func movePrimary(to stop: SpaceColor.Stop) {
        if stops.isEmpty {
            stops = [stop]
        } else if harmony == nil, stops.count > 1 {
            let dh = stop.hue - stops[0].hue, ds = stop.saturation - stops[0].saturation
            stops = stops.enumerated().map { i, s in
                i == 0 ? stop : SpaceColor.Stop(hue: s.hue + dh, saturation: s.saturation + ds)
            }
        } else {
            stops[0] = stop
        }
        changed()
    }

    private func promote(_ index: Int) {
        guard stops.indices.contains(index), index > 0 else { return }
        stops.swapAt(0, index)
        changed()
    }

    @objc private func addClicked() {
        guard (1..<SpaceColor.maxStops).contains(stops.count) else { return }
        let next = stops.count + 1
        harmony = harmony == .singleAnalogous && next == 3 ? .analogous : SpaceColor.Harmony.options(forCount: next).first
        stops.append(stops[0])
        changed()
    }

    @objc private func removeClicked() {
        guard !stops.isEmpty else { return }
        stops.removeLast()
        harmony = stops.count == 2 ? (harmony == .analogous ? .singleAnalogous : SpaceColor.Harmony.options(forCount: 2).first) : nil
        changed()
    }

    @objc private func harmonyClicked() {
        let options = SpaceColor.Harmony.options(forCount: stops.count)
        guard !options.isEmpty else { return }
        let current = harmony.flatMap { options.firstIndex(of: $0) } ?? -1
        harmony = options[(current + 1) % options.count]
        changed()
    }

    @objc private func schemeClicked(_ sender: SpaceColorIconButton) {
        guard let index = pad.schemeButtons.firstIndex(of: sender) else { return }
        mode = SpaceColor.Mode.allCases[index]
        changed()
    }

    // MARK: Changes

    /// Re-applies the harmony, redraws everything and notifies. `fades`: a colour applied at once (M15a).
    private func changed(fades: Bool = false) {
        lastChangeFades = fades
        if let color { stops = color.stops }
        refresh()
        onChange?(color, fades)
    }

    private func refresh() {
        guard pad != nil else { return }
        let color = self.color
        pad.show(stops: stops, summary: color?.summary)
        for (button, m) in zip(pad.schemeButtons, SpaceColor.Mode.allCases) { button.isOn = m == mode }
        pad.addButton.isEnabled = (1..<SpaceColor.maxStops).contains(stops.count)
        pad.removeButton.isEnabled = !stops.isEmpty
        pad.harmonyButton.isEnabled = stops.count > 1
        pad.harmonyButton.setAccessibilityValue(harmony?.rawValue ?? "")
        waveSlider.value = intensity
        grainDial.value = grain
        for swatch in swatches { swatch.isChosen = color == swatch.preset.color }
        if hexBox.field.currentEditor() == nil {
            if let main = stops.first, let entered = enteredHex, abs(main.hue - entered.stop.hue) < 1e-6,
               abs(main.saturation - entered.stop.saturation) < 1e-6 {
                hexBox.field.stringValue = entered.text
            } else {
                hexBox.field.stringValue = stops.first.map { SpaceColor.dotColor($0, dark: false).hexString } ?? ""
            }
            showHexError(nil)
        }
    }

    // MARK: Layout

    static let presetRow: CGFloat = 30
    static let captionRow: CGFloat = 18
    static let controlsRow: CGFloat = 72
    static let hexRow: CGFloat = 30
    static let gap: CGFloat = 12

    static var belowPadHeight: CGFloat {
        gap + presetRow + gap + hexRow + gap + captionRow + controlsRow
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        (padHeight ?? width) + Self.belowPadHeight
    }

    override func layout() {
        super.layout()
        let x: CGFloat = 0, width = bounds.width
        let desiredPadH = padHeight ?? min(width, max(160, bounds.height - Self.belowPadHeight))
        pad.frame = NSRect(x: x, y: 0, width: width, height: desiredPadH)
        var y = pad.frame.maxY + Self.gap

        previousPageButton.frame = NSRect(x: x, y: y + 1, width: 28, height: 28)
        nextPageButton.frame = NSRect(x: x + width - 28, y: y + 1, width: 28, height: 28)
        let left = previousPageButton.frame.maxX + 2, right = nextPageButton.frame.minX - 2
        let step = (right - left - 30) / CGFloat(max(1, swatches.count - 1))
        for (i, swatch) in swatches.enumerated() {
            swatch.frame = NSRect(x: left + CGFloat(i) * step, y: y, width: 30, height: 30)
        }
        y += Self.presetRow + Self.gap

        eyedropperButton.frame = NSRect(x: x, y: y + 1, width: 28, height: 28)
        hexBox.frame = NSRect(x: eyedropperButton.frame.maxX + 6, y: y, width: 112, height: Self.hexRow)
        hexError.frame = NSRect(x: hexBox.frame.maxX + 10, y: y + (Self.hexRow - 16) / 2,
                                width: max(0, x + width - hexBox.frame.maxX - 10), height: 16)
        y += Self.hexRow + Self.gap

        let dial: CGFloat = 72
        let dialX = x + width - dial
        intensityLabel.frame = NSRect(x: x + 2, y: y, width: 120, height: 16)
        grainLabel.frame = NSRect(x: dialX, y: y, width: dial, height: 16)
        y += Self.captionRow
        grainDial.frame = NSRect(x: dialX, y: y, width: dial, height: dial)
        waveSlider.frame = NSRect(x: x, y: y + (dial - 44) / 2, width: dialX - 16 - x, height: 44)
    }
}

// MARK: - Standalone Card (kept for standalone callers & legacy tests)

final class SpaceColorPickerCard: OverlayCardView {
    let theme: SpaceTheme
    let controls: SpaceColorPickerControls

    var stops: [SpaceColor.Stop] { controls.stops }
    var harmony: SpaceColor.Harmony? { controls.harmony }
    var intensity: Double { controls.intensity }
    var grain: Double { controls.grain }
    var mode: SpaceColor.Mode { controls.mode }
    var page: Int { controls.page }
    var color: SpaceColor? { controls.color }

    var pad: SpaceColorPadView! { controls.pad }
    var waveSlider: SpaceColorWaveSlider { controls.waveSlider }
    var grainDial: SpaceColorGrainDial { controls.grainDial }
    var swatches: [SpaceColorSwatchButton] { controls.swatches }
    var previousPageButton: SpaceColorIconButton! { controls.previousPageButton }
    var nextPageButton: SpaceColorIconButton! { controls.nextPageButton }
    var hexBox: ScribbleFieldBox { controls.hexBox }
    var hexError: NSTextField { controls.hexError }
    var eyedropperButton: SpaceColorIconButton! { controls.eyedropperButton }
    var lastChangeFades: Bool { controls.lastChangeFades }
    var refusedHexCount: Int { controls.refusedHexCount }

    /// Every change, for the live preview.
    var onChange: ((SpaceTheme, SpaceColor?) -> Void)?
    /// The card left the window, however it went.
    var onClosed: (() -> Void)?

    /// (Tests) Answers the eyedropper instead of `NSColorSampler` (nil = the user cancelled). Under the XCTest host
    /// without a hook the eyedropper does nothing: a real sampler would take over the owner's screen.
    static var colorSamplerHook: ((@escaping (NSColor?) -> Void) -> Void)?
    /// Eyedropper presses that showed no sampler (XCTest host, no hook).
    fileprivate(set) static var refusedSamplerRuns = 0

    init(spaceName: String, theme: SpaceTheme, color: SpaceColor?) {
        self.theme = theme
        controls = SpaceColorPickerControls(color: color, padHeight: nil)
        super.init(identifier: "aere.spaceColorPicker", title: "\(spaceName) Colour")
        controls.onChange = { [weak self] next, _ in
            guard let self else { return }
            self.setAccessibilityValue(next?.summary ?? self.theme.rawValue)
            self.onChange?(self.theme, next)
        }
        addSubview(controls)
        setAccessibilityValue(color?.summary ?? theme.rawValue)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { focus(self) }  // so Esc reaches the card
    }

    override func overlayDidDismiss() { onClosed?() }

    func showPage(_ index: Int) { controls.showPage(index) }
    func applyColor(_ rgb: SpaceRGB) { controls.applyColor(rgb) }
    @discardableResult func applyHexField() -> Bool { controls.applyHexField() }

    /// "#3A7BD5", "3a7bd5", "#36C" or "36c" (spaces around it are ignored); nil for anything else.
    static func parseHex(_ text: String) -> SpaceRGB? {
        var digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 3 || digits.count == 6, digits.allSatisfy(isASCIIHexDigit) else { return nil }
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        return UInt32(digits, radix: 16).map(SpaceRGB.init(hex:))
    }

    /// (M15a QA, #315) 0-9, a-f, A-F only. `Character.isHexDigit` also takes fullwidth forms, which the live check
    /// let through and Return then refused.
    nonisolated static func isASCIIHexDigit(_ character: Character) -> Bool {
        character.isASCII && character.isHexDigit
    }

    private static let faceWidth: CGFloat = 364
    private var aboveContent: CGFloat { 16 + titleLabel.fittingSize.height + 14 }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let off = AereTheme.shadowOffset
        let side = Self.faceWidth - 2 * Self.padding
        return NSSize(width: min(Self.faceWidth + off + 2, maxWidth),
                      height: aboveContent + controls.preferredHeight(forWidth: side) + Self.padding + off + 2)
    }

    override func layout() {
        super.layout()
        let content = contentRect
        controls.frame = content
    }
}
