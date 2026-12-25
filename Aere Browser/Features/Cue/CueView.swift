//
//  CueView.swift
//  Aere Browser
//
//  (2026-12-18) Cue, Aere's voice helper, drawn at the page card's bottom-left corner: a little index card with a red
//  top rule and a face (Sanskar picked it from the mockups in project files voice-mascot/v2/). Beside it a paper
//  bubble shows the words as they are heard, then what Cue did.
//    resting    eyes closed, a slow sway (still under Reduce Motion and tests)
//    listening  eyes open, the words it hears scribble onto its lines
//    thinking   eyes look up, the card flips
//    done       happy eyes and a red check stamp; the bubble says what it did
//    confused / failed  tilted, a red "?"; the bubble says why
//  Core Animation shape layers only (like the agent nib cursor), so the render server draws it.
//    `aere.cue`        the mascot (a button: click to talk / stop); accessibility value = the state code
//    `aere.cue.line`   the bubble's text
//

import AppKit
import QuartzCore

final class CueView: NSView {
    static let mascotSize: CGFloat = 44
    static let bubbleMaxWidth: CGFloat = 340
    static let height: CGFloat = 52

    var onClick: (() -> Void)?
    private(set) var state: CueState = .off

    private let mascot = CueMascotView()
    private let bubble = NSView()
    let lineLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .medium)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        ScribbleLabels.identify(mascot, "aere.cue", label: "Cue")
        mascot.setAccessibilityElement(true)
        mascot.setAccessibilityRole(.button)
        mascot.setAccessibilityHelp("Hold Control and Option, or click, to talk to Aere")
        mascot.onPress = { [weak self] in self?.onClick?() }
        ScribbleLabels.identify(lineLabel, "aere.cue.line")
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

    /// The width it needs: the mascot, plus the bubble while it has words. `layout()` gives the bubble everything after
    /// the mascot and its 10 pt gap but 2 pt, and the words its width less 12 pt a side, so all of that is added here
    /// (without the 2 pt every line was cut short: "Pressed “Sign…", play-test 2026-12-18).
    func preferredWidth(maxWidth: CGFloat) -> CGFloat {
        guard !bubble.isHidden else { return Self.mascotSize + 4 }
        let text = min(Self.bubbleMaxWidth, ceil(lineLabel.intrinsicContentSize.width))
        return min(maxWidth, Self.mascotSize + 10 + text + 24 + 2)
    }

    /// A new width from the window (the words changed) lays the bubble out again at once.
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }

    func show(_ new: CueState) {
        state = new
        let oldWidth = isHidden ? -1 : preferredWidth(maxWidth: .greatestFiniteMagnitude)
        isHidden = new == .off
        mascot.pose = CueMascotView.Pose(new)
        mascot.setAccessibilityValue(new.code)
        lineLabel.stringValue = new.line
        bubble.isHidden = new.line.isEmpty
        needsLayout = true
        // The window lays Cue out again only when its width changes (not for every word heard).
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

/// Cue, the little index card (picked by Sanskar 2026-12-18 from the mockups in project files voice-mascot/v2/).
final class CueMascotView: NSView {
    enum Pose: Equatable {
        case resting, listening, thinking, happy, puzzled

        init(_ state: CueState) {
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
    var pose: Pose = .resting {
        didSet {
            guard pose != oldValue else { return }
            redraw()
            animate()
        }
    }

    private let canvas = CALayer()
    private let card = CALayer()           // tilts and flips as one piece
    private let sheet = CAShapeLayer()     // the card itself
    private let rule = CAShapeLayer()      // its red top rule
    private let eyes = CAShapeLayer()      // eye whites (open) or closed / happy strokes
    private let pupils = CAShapeLayer()
    private let scribble = CAShapeLayer()  // the words it hears, written onto its lines
    private let stamp = CAShapeLayer()     // red check stamp when done
    private let question = CAShapeLayer()  // red "?" when it didn't get it

    private var cardShapes: [CAShapeLayer] { [sheet, rule, eyes, pupils, scribble] }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(canvas)
        canvas.addSublayer(card)
        for shape in cardShapes { card.addSublayer(shape) }
        canvas.addSublayer(stamp)
        canvas.addSublayer(question)
        for shape in [rule, scribble, stamp, question] {
            shape.fillColor = nil
            shape.lineCap = .round
            shape.lineJoin = .round
        }
        redraw()
        animate()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
    override func menu(for event: NSEvent) -> NSMenu? { AereTips.menu() }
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
        let transform = card.transform
        card.transform = CATransform3DIdentity
        card.frame = bounds
        card.transform = transform
        for shape in cardShapes { shape.frame = card.bounds }
        stamp.frame = Self.stampRect
        question.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    /// The stamp's own box: centred on the card's lower right (the mockup's (16, 10) from the card centre, × 0.6).
    private static let stampRect = CGRect(x: 22 + 16 * 0.6 - 8, y: 25 + 10 * 0.6 - 8, width: 16, height: 16)

    /// Tilt in degrees for each pose (the mockup's), applied around the box's centre.
    private var tilt: CGFloat {
        switch pose {
        case .resting, .happy: return -4
        case .listening: return -2
        case .thinking: return 0
        case .puzzled: return 6
        }
    }

    /// The drawing in a 44 pt box, y down: the mockup's 60 x 42 card scaled by 0.6, centred a little low.
    private func redraw() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let paper = AereTheme.Swatch.card.cgColor(dark: dark)
        let red = AereTheme.Swatch.accent.cgColor(dark: dark)
        let s: CGFloat = 0.6
        let centre = CGPoint(x: 22, y: 25)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: centre.x + x * s, y: centre.y + y * s) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        sheet.path = CGPath(roundedRect: CGRect(origin: p(-30, -21), size: CGSize(width: 60 * s, height: 42 * s)),
                            cornerWidth: 5 * s, cornerHeight: 5 * s, transform: nil)
        sheet.fillColor = paper
        sheet.strokeColor = ink
        sheet.lineWidth = 1.5

        let line = CGMutablePath()
        line.move(to: p(-28, -12))
        line.addLine(to: p(28, -12))
        rule.path = line
        rule.strokeColor = red.copy(alpha: 0.8)
        rule.lineWidth = 1

        // Eyes (r 4.2): closed when resting, ^ ^ when done, open otherwise; pupils look up while thinking.
        let r: CGFloat = 4.2
        let marks = CGMutablePath()
        let dots = CGMutablePath()
        switch pose {
        case .resting, .happy:
            let happy = pose == .happy
            let y: CGFloat = happy ? -3 : -4
            for x in [CGFloat(-9), 9] {
                marks.move(to: p(x - r, y))
                marks.addQuadCurve(to: p(x + r, y), control: p(x, y + (happy ? -r * 1.3 : r * 0.9) * 2 / 2))
            }
            eyes.path = marks
            eyes.fillColor = nil
            eyes.strokeColor = ink
            eyes.lineWidth = 1.6
            eyes.lineCap = .round
            pupils.path = nil
        case .listening, .thinking, .puzzled:
            let look: (CGFloat, CGFloat) = pose == .listening ? (0, -1) : (2, -2)
            for x in [CGFloat(-9), 9] {
                marks.addEllipse(in: CGRect(x: p(x - r, 0).x, y: p(0, -6 - r * 1.25).y,
                                            width: 2 * r * s, height: 2.5 * r * s))
                let c = p(x + look.0, -6 + look.1)
                dots.addEllipse(in: CGRect(x: c.x - 0.55 * r * s, y: c.y - 0.55 * r * s,
                                           width: 1.1 * r * s, height: 1.1 * r * s))
            }
            eyes.path = marks
            eyes.fillColor = ink
            eyes.strokeColor = nil
            pupils.path = dots
            pupils.fillColor = paper
        }

        // While listening, two wavy lines of "writing" under the face.
        if pose == .listening {
            let words = CGMutablePath()
            for row in 0..<2 {
                let y = CGFloat(8 + row * 8)
                words.move(to: p(-20, y))
                for step in 0..<4 {
                    let x = CGFloat(-20 + step * 10)
                    words.addQuadCurve(to: p(x + 10, y), control: p(x + 5, y + (step % 2 == 0 ? -3 : 3)))
                }
            }
            scribble.path = words
            scribble.strokeColor = ink.copy(alpha: 0.55)
            scribble.lineWidth = 1.2
        } else {
            scribble.path = nil
        }

        // Done: a red check stamp on the card's lower right, drawn in its own small layer so it lands in place.
        if pose == .happy {
            let mark = CGMutablePath()
            let c = CGPoint(x: Self.stampRect.width / 2, y: Self.stampRect.height / 2)
            mark.addEllipse(in: CGRect(x: c.x - 11 * s, y: c.y - 11 * s, width: 22 * s, height: 22 * s))
            mark.move(to: CGPoint(x: c.x - 5 * s, y: c.y))
            mark.addLine(to: CGPoint(x: c.x - 1.5 * s, y: c.y + 4 * s))
            mark.addLine(to: CGPoint(x: c.x + 5.5 * s, y: c.y - 4 * s))
            stamp.path = mark
            stamp.strokeColor = red
            stamp.lineWidth = 1.5
        } else {
            stamp.path = nil
        }

        // Didn't get it: a small red "?" over the card's top right.
        if pose == .puzzled {
            let q = CGMutablePath()
            let o = CGPoint(x: 37, y: 6)
            let k: CGFloat = 0.32
            func qp(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x * k, y: o.y + y * k) }
            q.move(to: qp(-7, -6))
            q.addQuadCurve(to: qp(3, -18), control: qp(-7, -18))
            q.addQuadCurve(to: qp(13, -8), control: qp(13, -18))
            q.addQuadCurve(to: qp(4, 3), control: qp(13, -1))
            q.addQuadCurve(to: qp(1, 11), control: qp(1, 5))
            q.addEllipse(in: CGRect(x: o.x + 1 * k - 1, y: o.y + 20 * k - 1, width: 2, height: 2))
            question.path = q
            question.strokeColor = red
            question.lineWidth = 1.4
        } else {
            question.path = nil
        }

        card.transform = CATransform3DMakeRotation(tilt * .pi / 180, 0, 0, 1)
        CATransaction.commit()
    }

    /// A slow sway while resting, words written in while listening, a flip while thinking, the stamp landing when
    /// done; nothing under Reduce Motion or tests.
    private func animate() {
        card.removeAllAnimations()
        scribble.removeAllAnimations()
        stamp.removeAllAnimations()
        guard !AereTheme.reduceMotion, !AereLaunchOptions.current.isXCTestHost else { return }
        let base = tilt * .pi / 180
        switch pose {
        case .resting:
            let sway = CABasicAnimation(keyPath: "transform.rotation.z")
            sway.fromValue = base - 2 * .pi / 180
            sway.toValue = base + 2 * .pi / 180
            sway.duration = 1.9
            sway.autoreverses = true
            sway.repeatCount = .infinity
            sway.isRemovedOnCompletion = false
            sway.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            card.add(sway, forKey: "sway")
        case .listening:
            let write = CABasicAnimation(keyPath: "strokeEnd")
            write.fromValue = 0
            write.toValue = 1
            write.duration = 1.4
            write.repeatCount = .infinity
            write.isRemovedOnCompletion = false
            write.timingFunction = CAMediaTimingFunction(name: .easeOut)
            scribble.add(write, forKey: "write")
        case .thinking:
            let flip = CAKeyframeAnimation(keyPath: "transform.scale.x")
            flip.values = [1, 0.06, 1, 1]
            flip.keyTimes = [0, 0.25, 0.5, 1]
            flip.duration = 1.1
            flip.repeatCount = .infinity
            flip.isRemovedOnCompletion = false
            flip.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
            card.add(flip, forKey: "flip")
        case .happy:
            let land = CAAnimationGroup()
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 1.6
            grow.toValue = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            land.animations = [grow, fade]
            land.duration = 0.28
            land.timingFunction = CAMediaTimingFunction(name: .easeOut)
            stamp.add(land, forKey: "land")
        case .puzzled:
            break
        }
    }
}
