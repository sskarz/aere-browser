//
//  PlumeView.swift
//  Aere Browser
//
//  (Plume, 2026-12-18) Plume, Aere's voice helper, drawn at the page card's bottom-left corner: an ink drop whose tip
//  curls into a quill feather with the pen nib's red tip (mockup: project files voice-mascot/). Beside it a paper
//  bubble shows the words as they are heard, then what Plume did.
//    resting    eyes closed, breathing slowly (still under Reduce Motion and tests)
//    listening  eyes open, feather up, two ink rings either side
//    thinking   eyes look up, feather curls
//    done       happy eyes; the bubble says what it did
//    confused / failed  eyes open, feather droops; the bubble says why
//  Core Animation shape layers only (like the agent nib cursor), so the render server draws it.
//    `aere.plume`        the mascot (a button: click to talk / stop); accessibility value = the state code
//    `aere.plume.line`   the bubble's text
//

import AppKit
import QuartzCore

final class PlumeView: NSView {
    static let mascotSize: CGFloat = 44
    static let bubbleMaxWidth: CGFloat = 340
    static let height: CGFloat = 52

    var onClick: (() -> Void)?
    private(set) var state: PlumeState = .off

    private let mascot = PlumeMascotView()
    private let bubble = NSView()
    let lineLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .medium)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        ScribbleLabels.identify(mascot, "aere.plume", label: "Plume")
        mascot.setAccessibilityElement(true)
        mascot.setAccessibilityRole(.button)
        mascot.setAccessibilityHelp("Hold Control and Option, or click, to talk to Aere")
        mascot.onPress = { [weak self] in self?.onClick?() }
        ScribbleLabels.identify(lineLabel, "aere.plume.line")
        lineLabel.setAccessibilityElement(true)
        bubble.wantsLayer = true
        bubble.layer?.cornerRadius = 10
        bubble.layer?.borderWidth = 1.5
        bubble.isHidden = true
        bubble.addSubview(lineLabel)
        addSubview(bubble)
        addSubview(mascot)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// The width it needs: the mascot, plus the bubble while it has words.
    func preferredWidth(maxWidth: CGFloat) -> CGFloat {
        guard !bubble.isHidden else { return Self.mascotSize + 4 }
        let text = min(Self.bubbleMaxWidth, ceil(lineLabel.intrinsicContentSize.width))
        return min(maxWidth, Self.mascotSize + 10 + text + 24)
    }

    func show(_ new: PlumeState) {
        state = new
        let oldWidth = isHidden ? -1 : preferredWidth(maxWidth: .greatestFiniteMagnitude)
        isHidden = new == .off
        mascot.pose = PlumeMascotView.Pose(new)
        mascot.setAccessibilityValue(new.code)
        lineLabel.stringValue = new.line
        bubble.isHidden = new.line.isEmpty
        needsLayout = true
        // The window lays Plume out again only when its width changes (not for every word heard).
        let newWidth = isHidden ? -1 : preferredWidth(maxWidth: .greatestFiniteMagnitude)
        if newWidth != oldWidth { superview?.needsLayout = true }
    }

    override func layout() {
        super.layout()
        let size = Self.mascotSize
        mascot.frame = NSRect(x: 0, y: bounds.height - size, width: size, height: size)
        let bubbleX = size + 10
        let bubbleHeight: CGFloat = 30
        bubble.frame = NSRect(x: bubbleX, y: bounds.height - size / 2 - bubbleHeight / 2,
                              width: max(0, bounds.width - bubbleX - 2), height: bubbleHeight)
        lineLabel.frame = NSRect(x: 12, y: (bubbleHeight - 18) / 2, width: max(0, bubble.frame.width - 24), height: 18)
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        bubble.layer?.backgroundColor = AereTheme.Swatch.card.cgColor(dark: dark)
        bubble.layer?.borderColor = AereTheme.Swatch.ink.cgColor(dark: dark)
    }

    /// Only the mascot and the bubble take clicks; the rest of the frame lets them through to the page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// The ink drop itself.
final class PlumeMascotView: NSView {
    enum Pose: Equatable {
        case resting, listening, thinking, happy, puzzled

        init(_ state: PlumeState) {
            switch state {
            case .off, .resting: self = .resting
            case .listening, .asking: self = .listening
            case .thinking: self = .thinking
            case .done: self = .happy
            case .confused, .failed: self = .puzzled
            }
        }
    }

    var onPress: (() -> Void)?
    var pose: Pose = .resting { didSet { if pose != oldValue { redraw() } } }

    private let canvas = CALayer()
    private let body = CAShapeLayer()
    private let shine = CAShapeLayer()
    private let feather = CAShapeLayer()
    private let tip = CAShapeLayer()
    private let eyes = CAShapeLayer()      // eye whites (open) or closed-eye strokes
    private let pupils = CAShapeLayer()
    private let rings = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(canvas)
        for shape in [rings, body, shine, feather, tip, eyes, pupils] { canvas.addSublayer(shape) }
        feather.fillColor = nil
        feather.lineWidth = 2.2
        feather.lineCap = .round
        shine.fillColor = nil
        shine.lineWidth = 1.3
        shine.lineCap = .round
        rings.fillColor = nil
        rings.lineWidth = 1.4
        rings.lineCap = .round
        redraw()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeCanvas()
    }

    override func layout() {
        super.layout()
        placeCanvas()
        redraw()
    }

    /// The drawing is y-down: flip the canvas only when the backing layer isn't already (as the agent nib cursor does).
    private func placeCanvas() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.isGeometryFlipped = !(layer?.contentsAreFlipped() ?? false)
        canvas.frame = bounds
        for shape in [rings, body, shine, feather, tip, eyes, pupils] { shape.frame = canvas.bounds }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    /// The drawing in a 44 pt box, y down (the mockup's 120-unit drop scaled by 0.36, nudged to fit the feather).
    private func redraw() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let paper = AereTheme.Swatch.card.cgColor(dark: dark)
        let red = AereTheme.Swatch.accent.cgColor(dark: dark)
        let s: CGFloat = 0.36
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (y - 6) * s) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let drop = CGMutablePath()
        drop.move(to: p(60, 22))
        drop.addCurve(to: p(31, 75), control1: p(53, 37), control2: p(31, 53))
        drop.addCurve(to: p(60, 105), control1: p(31, 93), control2: p(44, 105))
        drop.addCurve(to: p(89, 75), control1: p(76, 105), control2: p(89, 93))
        drop.addCurve(to: p(60, 22), control1: p(89, 53), control2: p(67, 37))
        drop.closeSubpath()
        body.path = drop
        body.fillColor = ink

        let gleam = CGMutablePath()
        gleam.move(to: p(58, 96))
        gleam.addQuadCurve(to: p(78, 90), control: p(70, 99))
        shine.path = gleam
        shine.strokeColor = paper.copy(alpha: 0.3)

        // The feather: straight up when listening, curled when thinking, drooping when puzzled.
        let quill = CGMutablePath()
        quill.move(to: p(60, 22))
        let end: CGPoint
        switch pose {
        case .listening:
            quill.addCurve(to: p(70, -2), control1: p(60, 12), control2: p(64, 4))
            end = p(70, -2)
        case .thinking:
            quill.addCurve(to: p(74, 12), control1: p(58, 10), control2: p(70, 4))
            quill.addCurve(to: p(68, 14), control1: p(78, 20), control2: p(66, 22))
            end = p(68, 14)
        case .puzzled:
            quill.addCurve(to: p(84, 22), control1: p(64, 14), control2: p(76, 12))
            end = p(84, 22)
        case .resting, .happy:
            quill.addCurve(to: p(80, 8), control1: p(62, 12), control2: p(70, 6))
            end = p(80, 8)
        }
        feather.path = quill
        feather.strokeColor = ink
        tip.path = CGPath(ellipseIn: CGRect(x: end.x - 1.6, y: end.y - 1.6, width: 3.2, height: 3.2), transform: nil)
        tip.fillColor = red

        // Eyes.
        let whites = CGMutablePath()
        let dots = CGMutablePath()
        switch pose {
        case .resting, .happy:
            let up: CGFloat = pose == .happy ? -1 : 1  // happy = ^ ^, resting = closed ‿ ‿
            for x in [CGFloat(44), 64] {
                whites.move(to: p(x, 74))
                whites.addQuadCurve(to: p(x + 12, 74), control: p(x + 6, 74 + 6 * up))
            }
            eyes.path = whites
            eyes.fillColor = nil
            eyes.strokeColor = paper
            eyes.lineWidth = 1.2
            eyes.lineCap = .round
            pupils.path = nil
        case .listening, .thinking, .puzzled:
            for x in [CGFloat(50), 70] {
                whites.addEllipse(in: CGRect(origin: p(x - 6, 64), size: CGSize(width: 12 * s, height: 16 * s)))
            }
            let look: (CGFloat, CGFloat) = pose == .thinking ? (-3, -4) : (1, 2)
            for x in [CGFloat(50), 70] {
                let c = p(x + look.0, 72 + look.1)
                dots.addEllipse(in: CGRect(x: c.x - 3.4 * s, y: c.y - 3.4 * s, width: 6.8 * s, height: 6.8 * s))
            }
            eyes.path = whites
            eyes.fillColor = paper
            eyes.strokeColor = nil
            pupils.path = dots
            pupils.fillColor = ink
        }

        // Ink rings while listening.
        if pose == .listening {
            let ring = CGMutablePath()
            ring.move(to: p(20, 52)); ring.addQuadCurve(to: p(20, 92), control: p(8, 72))
            ring.move(to: p(100, 52)); ring.addQuadCurve(to: p(100, 92), control: p(112, 72))
            rings.path = ring
            rings.strokeColor = ink
        } else {
            rings.path = nil
        }
        CATransaction.commit()
        animate()
    }

    /// Breathing while resting, a ring pulse while listening; nothing under Reduce Motion or tests.
    private func animate() {
        canvas.removeAllAnimations()
        rings.removeAllAnimations()
        guard !AereTheme.reduceMotion, !AereLaunchOptions.current.isXCTestHost else { return }
        switch pose {
        case .resting:
            let breathe = CABasicAnimation(keyPath: "transform.scale")
            breathe.fromValue = 1.0
            breathe.toValue = 1.04
            breathe.duration = 1.6
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            canvas.add(breathe, forKey: "breathe")
        case .listening:
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1.0
            pulse.toValue = 0.25
            pulse.duration = 0.5
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            rings.add(pulse, forKey: "pulse")
        default:
            break
        }
    }
}
