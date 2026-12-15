//
//  AgentNibCursor.swift
//  Aere Browser
//
//  (2026-12-12, owner picked "Pen nib" from the cursor mockups) Where an agent acts in a tab it drives: a small ink pen
//  nib with a red tip, drawn over the page in the card slot (`aere.agentCursor`).
//    move  → the nib glides on a gentle arc from where it last was, leaving a dotted red ink trail that dries up
//            behind it
//    click → on arrival it presses down and draws a hand-drawn red loop around the spot, which then fades
//    type  → it writes on the field (a small bob), then rests where the typed text ends
//  The glide is short (≤ 0.18 s); the driver never waits for it (its click stays in the probe's main-actor turn).
//  A name chip in ink rides beside it ("Claude Code", with a dot in the session's colour). It stays a moment after
//  the agent's last action, then fades (instant removal under Reduce Motion and the test host: no glide, no loop).
//  Everything is Core Animation on shape layers, so the render server runs it at the display's rate.
//
//  `AgentNib` holds the cursor nib's geometry, also drawn by the monitor's cursor. (2026-12-13) The sidebar's agent
//  mark (`ScribbleGlyph.agent`) is no longer a nib: it is "Ink tap", the dot and stroke this pen leaves.
//

import AppKit
import QuartzCore
import SwiftUI

/// The pen nib, in its own coordinates: y-down, the writing tip at the origin, the body up and to the right.
nonisolated enum AgentNib {
    /// The nib's outline (closed).
    static func outline(scale s: CGFloat = 1) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: 4 * s, y: -17 * s))
        p.addQuadCurve(to: CGPoint(x: 13 * s, y: -29 * s), control: CGPoint(x: 6 * s, y: -24 * s))
        p.addLine(to: CGPoint(x: 22 * s, y: -20 * s))
        p.addQuadCurve(to: CGPoint(x: 17 * s, y: -6 * s), control: CGPoint(x: 17 * s, y: -13 * s))
        p.closeSubpath()
        return p
    }

    /// The slit from the tip to the breather hole.
    static func slit(scale s: CGFloat = 1) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0.6 * s, y: -0.6 * s))
        p.addLine(to: CGPoint(x: 9 * s, y: -10 * s))
        return p
    }

    /// The breather hole (filled).
    static func hole(scale s: CGFloat = 1) -> CGPath {
        CGPath(ellipseIn: CGRect(x: 8.3 * s, y: -14.2 * s, width: 4.4 * s, height: 4.4 * s), transform: nil)
    }

    /// The inked tip (filled red).
    static func tip(scale s: CGFloat = 1) -> CGPath {
        let p = CGMutablePath()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: 2.2 * s, y: -7.5 * s))
        p.addLine(to: CGPoint(x: 6.4 * s, y: -4.2 * s))
        p.closeSubpath()
        return p
    }

    /// The nib's bounding box in its own coordinates, at scale 1 (tip at the origin).
    static let bounds = CGRect(x: 0, y: -29, width: 22, height: 29)
}

/// What the agent is doing where the cursor shows.
nonisolated enum AgentCursorAction: String, Sendable {
    case click
    case type
    /// After typing: the nib moves to where the text ends and rests there.
    case rest
}

/// The agent's pen nib over the page. It fills its slot (so it can glide anywhere in it) and never takes a click.
@MainActor
final class AgentNibCursorView: NSView {
    /// How long the nib stays after the agent's last action before it fades.
    static let linger: TimeInterval = 1.2
    static let fadeOut: TimeInterval = 0.2
    /// The nib's size on screen (the geometry is drawn at 1 = 29 pt tall; this is a little larger).
    static let nibScale: CGFloat = 1.15
    /// Glide length: proportional to distance, kept within Aere's quick motion range.
    static func glideDuration(distance: CGFloat) -> TimeInterval {
        min(0.18, max(0.1, TimeInterval(distance) / 2400))
    }

    var colorHex = "#2F6FDE" { didSet { if colorHex != oldValue { restyle() } } }
    var agentName = "" { didSet { if agentName != oldValue { layoutChip() } } }
    /// Tests: where the tip is (or is gliding to), in the slot's coordinates; nil before the first show.
    private(set) var tipPoint: CGPoint?
    private(set) var lastAction: AgentCursorAction = .click

    private let root = CALayer()
    private let trail = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let nib = CALayer()
    private let nibShadow = CALayer()
    private let nibShadowMask = CAShapeLayer()
    private let nibFace = CAShapeLayer()
    private let nibSlit = CAShapeLayer()
    private let nibHole = CAShapeLayer()
    private let nibTip = CAShapeLayer()
    private let chip = CALayer()
    private let chipShadow = CALayer()
    private let chipFace = CAShapeLayer()
    private let chipDot = CAShapeLayer()
    private let chipText = CATextLayer()
    private var lingerTimer: Timer?
    private var showCount = 0

    /// The nib's layer box, with the tip `tipInset` from its bottom-left corner.
    private static let tipInset = CGPoint(x: 3, y: 3)

    init() {
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
        wantsLayer = true
        layer?.masksToBounds = false
        buildLayers()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var animates: Bool { !(AereLaunchOptions.current.isXCTestHost || AereTheme.reduceMotion) }
    private var dark: Bool { AereTheme.Swatch.isDark(effectiveAppearance) }

    // MARK: Layers

    private func buildLayers() {
        guard let host = layer else { return }
        root.anchorPoint = .zero
        host.addSublayer(root)
        for shape in [trail, ring] {
            shape.fillColor = nil
            shape.lineCap = .round
            shape.lineJoin = .round
            root.addSublayer(shape)
        }
        // Round dots, one every 7 pt.
        trail.lineWidth = 3
        trail.lineDashPattern = [0.01, 7]
        trail.strokeStart = 1
        trail.strokeEnd = 1
        ring.lineWidth = 2.6
        ring.opacity = 0

        let s = Self.nibScale
        let box = AgentNib.bounds
        nib.bounds = CGRect(x: 0, y: 0, width: box.width * s + Self.tipInset.x + 4, height: box.height * s + Self.tipInset.y + 4)
        // The tip is the layer's position.
        nib.anchorPoint = CGPoint(x: Self.tipInset.x / nib.bounds.width, y: 1 - Self.tipInset.y / nib.bounds.height)
        root.addSublayer(nib)
        let place = CGAffineTransform(translationX: Self.tipInset.x, y: nib.bounds.height - Self.tipInset.y)
        func shape(_ path: CGPath) -> CGPath {
            var t = place
            return path.copy(using: &t) ?? path
        }
        // Hard checker shadow, 3 pt down and right.
        nibShadow.frame = nib.bounds.offsetBy(dx: 3, dy: 3)
        nibShadowMask.path = shape(AgentNib.outline(scale: s))
        nibShadow.mask = nibShadowMask
        nib.addSublayer(nibShadow)
        nibFace.path = shape(AgentNib.outline(scale: s))
        nibFace.lineWidth = 1.8
        nibFace.lineJoin = .round
        nibSlit.path = shape(AgentNib.slit(scale: s))
        nibSlit.lineWidth = 1.4
        nibSlit.lineCap = .round
        nibSlit.fillColor = nil
        nibHole.path = shape(AgentNib.hole(scale: s))
        nibTip.path = shape(AgentNib.tip(scale: s))
        for part in [nibFace, nibSlit, nibHole, nibTip] { nib.addSublayer(part) }

        chip.anchorPoint = .zero
        chip.addSublayer(chipShadow)
        chip.addSublayer(chipFace)
        chip.addSublayer(chipDot)
        chipText.fontSize = 11
        chipText.font = AereTheme.nsBodyFont(size: 11, weight: .semibold)
        chipText.alignmentMode = .left
        chip.addSublayer(chipText)
        // A sibling of the nib (not a sublayer) so the press, bob and drop don't shake the label.
        root.addSublayer(chip)
        chip.opacity = 0
        nib.opacity = 0
        restyle()
        layoutChip()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        placeRoot()
        restyle()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        restyle()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeRoot()
    }

    override func layout() {
        super.layout()
        placeRoot()
    }

    /// Draw y-down in the slot's coordinates, whatever the backing layer's own flip.
    private func placeRoot() {
        withoutActions {
            root.isGeometryFlipped = !(layer?.contentsAreFlipped() ?? false)
            root.frame = bounds
        }
    }

    /// A checkerboard image filling `size` (symmetric, so it reads the same in a flipped layer tree).
    private static func checkerImage(size: CGSize, color: CGColor, scale: CGFloat) -> CGImage? {
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ScribbleTexture.fillChecker(ctx, area: CGPath(rect: CGRect(origin: .zero, size: size), transform: nil), color: color,
                                    cell: AereTheme.checkerCell)
        return ctx.makeImage()
    }

    private func restyle() {
        let dark = self.dark
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let card = AereTheme.Swatch.card.cgColor(dark: dark)
        let accent = AereTheme.Swatch.accent.cgColor(dark: dark)
        let scale = window?.backingScaleFactor ?? 2
        let nibChecker = Self.checkerImage(size: nibShadow.bounds.size, color: ink, scale: scale)
        let chipChecker = Self.checkerImage(size: chipShadow.bounds.size, color: AereTheme.Swatch.ink.cgColor(dark: false),
                                            scale: scale)
        withoutActions {
            chipText.contentsScale = scale
            trail.strokeColor = accent
            ring.strokeColor = accent
            nibShadow.contentsScale = scale
            nibShadow.contents = nibChecker
            nibShadow.backgroundColor = nibChecker == nil ? ink.copy(alpha: 0.5) : nil
            nibFace.fillColor = card
            nibFace.strokeColor = ink
            nibSlit.strokeColor = ink
            nibHole.fillColor = ink
            nibTip.fillColor = accent
            chipShadow.contentsScale = scale
            chipShadow.contents = chipChecker
            chipShadow.backgroundColor = chipChecker == nil ? AereTheme.Swatch.ink.cgColor(dark: false).copy(alpha: 0.5) : nil
            // The chip sits on the web page, not on Aere's chrome: always dark ink with a paper edge, so it reads on
            // light and dark pages alike (a dark-mode chip turned light grey and vanished on white pages).
            chipFace.fillColor = AereTheme.Swatch.ink.cgColor(dark: false)
            chipFace.strokeColor = AereTheme.Swatch.card.cgColor(dark: false)
            chipText.foregroundColor = AereTheme.Swatch.onInk.cgColor(dark: false)
            chipDot.fillColor = AgentMarking.color(colorHex).cgColor
        }
    }

    private func layoutChip() {
        withoutActions {
            chip.isHidden = agentName.isEmpty
            guard !agentName.isEmpty else { return }
            chipText.string = agentName
            let font = AereTheme.nsBodyFont(size: 11, weight: .semibold)
            let textWidth = ceil((agentName as NSString).size(withAttributes: [.font: font]).width)
            let size = CGSize(width: textWidth + 26, height: 20)
            // Beside the nib, a little below the tip's height, clear of the nib's body (placed by `chipOrigin(for:)`).
            chip.bounds = CGRect(origin: .zero, size: size)
            let box = CGRect(origin: .zero, size: size)
            let face = CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil)
            chipFace.path = face
            chipFace.lineWidth = 1.4
            let mask = CAShapeLayer()
            mask.path = face
            chipShadow.frame = box.offsetBy(dx: 2.5, dy: 2.5)
            chipShadow.mask = mask
            chipDot.path = CGPath(ellipseIn: CGRect(x: 8, y: size.height / 2 - 3.5, width: 7, height: 7), transform: nil)
            chipText.frame = CGRect(x: 19, y: (size.height - 14) / 2, width: textWidth + 4, height: 15)
        }
        restyle()
    }

    /// Where the name chip is now (tests).
    var chipFrame: CGRect { chip.isHidden ? .zero : CGRect(origin: chip.position, size: chip.bounds.size) }

    /// The chip's top-left corner for a tip at `tip`: right of the nib, or (review) left of the tip when it would run
    /// past the right edge, and always inside the view, so it never draws over the browser's chrome.
    func chipOrigin(for tip: CGPoint) -> CGPoint {
        let size = chip.bounds.size
        var x = tip.x + 24 * Self.nibScale
        if x + size.width > bounds.maxX { x = tip.x - 8 - size.width }
        x = max(bounds.minX, min(x, bounds.maxX - size.width))
        let y = max(bounds.minY, min(tip.y - 12, bounds.maxY - size.height))
        return CGPoint(x: x, y: y)
    }

    // MARK: Showing

    /// Moves the nib to `point` (slot coordinates, y-down) for `action`, gliding from where it was. Answers how long the
    /// glide takes to arrive (0 without one).
    @discardableResult
    func show(at point: CGPoint, action: AgentCursorAction) -> TimeInterval {
        showCount += 1
        lastAction = action
        setAccessibilityValue("\(Int(point.x.rounded())),\(Int(point.y.rounded()))")
        // A fade-out in flight (AppKit's opacity animation on the backing layer) stops here, or it would keep playing.
        layer?.removeAnimation(forKey: "opacity")
        alphaValue = 1
        let previous = tipPoint
        let from = (nib.opacity > 0 && previous != nil) ? (nib.presentation()?.position ?? previous!) : nil
        tipPoint = point
        // Typing right after the click that focused the field: same spot, so the nib keeps its glide and just writes.
        let sameSpot = previous.map { hypot($0.x - point.x, $0.y - point.y) < 2 } ?? false
        lingerTimer?.invalidate()
        guard animates else {
            withoutActions {
                nib.removeAllAnimations()
                nib.position = point
                nib.opacity = 1
                chip.position = chipOrigin(for: point)
                chip.opacity = 1
            }
            scheduleLinger(after: 0)
            return 0
        }
        var arrival: TimeInterval = 0
        var glided = false
        let now = CACurrentMediaTime()
        if action == .type, sameSpot, nib.opacity > 0 {
            // Still arriving from the click (or already there): write once it lands.
            let landing = nib.animation(forKey: "glide").map { $0.beginTime + $0.duration - now } ?? 0
            nib.removeAnimation(forKey: "bob")
            write(from: now + max(0, landing))
            scheduleLinger(after: max(0, landing))
            return 0
        }
        withoutActions {
            nib.removeAnimation(forKey: "bob")
            nib.position = point
            nib.opacity = 1
            chip.position = chipOrigin(for: point)
            chip.opacity = 1
        }
        if let from, hypot(point.x - from.x, point.y - from.y) > 2 {
            let distance = hypot(point.x - from.x, point.y - from.y)
            let duration = Self.glideDuration(distance: distance)
            let curve = arc(from: from, to: point)
            let ease = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1)
            let glide = CAKeyframeAnimation(keyPath: "position")
            glide.path = curve
            glide.calculationMode = .paced
            glide.duration = duration
            glide.timingFunction = ease
            glide.beginTime = now
            nib.add(glide, forKey: "glide")
            let chipGlide = CAKeyframeAnimation(keyPath: "position")
            // The chip follows the nib's curve at its place beside the landing point (right of it, or flipped left).
            let landing = chipOrigin(for: point)
            var shift = CGAffineTransform(translationX: landing.x - point.x, y: landing.y - point.y)
            chipGlide.path = curve.copy(using: &shift)
            chipGlide.calculationMode = .paced
            chipGlide.duration = duration
            chipGlide.timingFunction = ease
            chipGlide.beginTime = now
            chip.add(chipGlide, forKey: "glide")
            // The ink trail: dots appear behind the nib and dry up a beat later.
            withoutActions {
                trail.path = curve
                trail.strokeStart = 1
                trail.strokeEnd = 1
                trail.opacity = 1
            }
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            draw.fromValue = 0
            draw.toValue = 1
            draw.duration = duration
            draw.timingFunction = ease
            let dry = CABasicAnimation(keyPath: "strokeStart")
            dry.fromValue = 0
            dry.toValue = 1
            dry.beginTime = now + duration * 0.35
            dry.duration = duration + 0.12
            dry.fillMode = .backwards
            dry.timingFunction = ease
            trail.add(draw, forKey: "draw")
            trail.add(dry, forKey: "dry")
            arrival = duration
            glided = true
        } else if from == nil {
            // The first show: the nib drops in where it acts.
            let drop = CABasicAnimation(keyPath: "transform.scale")
            drop.fromValue = 0.7
            drop.toValue = 1
            drop.duration = 0.14
            drop.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.12
            nib.add(drop, forKey: "drop")
            nib.add(fade, forKey: "fadeIn")
            chip.add(fade, forKey: "fadeIn")
            arrival = 0.12
        }
        switch action {
        case .click:
            press(at: now + arrival)
            drawLoop(around: point, at: now + arrival)
        case .type:
            withoutActions { ring.opacity = 0 }
            ring.removeAllAnimations()
            write(from: now + arrival)
        case .rest:
            // The focus click's loop sits at the field's centre: it goes as the nib moves on to the end of the text.
            if ring.animation(forKey: "show") != nil {
                let current = ring.presentation()?.opacity ?? 0
                ring.removeAllAnimations()
                let out = CABasicAnimation(keyPath: "opacity")
                out.fromValue = current
                out.toValue = 0
                out.duration = 0.12
                ring.add(out, forKey: "out")
            }
        }
        scheduleLinger(after: arrival)
        return glided ? arrival : 0
    }

    /// A short press on arrival: the nib dips toward the page and springs back.
    private func press(at time: CFTimeInterval) {
        let press = CAKeyframeAnimation(keyPath: "transform.scale")
        press.values = [1, 0.86, 1.04, 1]
        press.keyTimes = [0, 0.4, 0.75, 1]
        press.duration = 0.2
        press.beginTime = time
        nib.add(press, forKey: "press")
    }

    /// The hand-drawn red loop around the click, drawn on in 0.2 s, held, then faded.
    private func drawLoop(around point: CGPoint, at time: CFTimeInterval) {
        withoutActions {
            ring.removeAllAnimations()
            ring.path = loopPath(around: point, seed: showCount)
            ring.strokeEnd = 1
            ring.opacity = 0
        }
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = 0.2
        draw.beginTime = time
        draw.fillMode = .backwards
        draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let show = CAKeyframeAnimation(keyPath: "opacity")
        show.values = [1, 1, 0]
        show.keyTimes = [0, 0.6, 1]
        show.duration = 0.9
        show.beginTime = time
        show.fillMode = .backwards
        ring.add(draw, forKey: "draw")
        ring.add(show, forKey: "show")
    }

    /// Writing: the nib bobs on the field while the text goes in (until the next action or the linger ends).
    private func write(from time: CFTimeInterval) {
        let bob = CAKeyframeAnimation(keyPath: "transform.translation.y")
        bob.values = [0, -1.8, 0, 1.2, 0]
        bob.duration = 0.18
        bob.repeatDuration = Self.linger
        bob.beginTime = time
        nib.add(bob, forKey: "bob")
    }

    private func scheduleLinger(after arrival: TimeInterval) {
        lingerTimer = Timer.scheduledTimer(withTimeInterval: arrival + Self.linger, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fade() }
        }
    }

    private func fade() {
        lingerTimer = nil
        guard animates else { removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeOut
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.alphaValue == 0 else { return }
                self.removeFromSuperview()
            }
        })
    }

    override func removeFromSuperview() {
        lingerTimer?.invalidate()
        lingerTimer = nil
        super.removeFromSuperview()
    }

    // MARK: Paths

    /// A gentle arc from `a` to `b`, bowed to the right of travel by about a fifth of the distance.
    private func arc(from a: CGPoint, to b: CGPoint) -> CGPath {
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let dx = b.x - a.x, dy = b.y - a.y
        let control = CGPoint(x: mid.x - dy * 0.18, y: mid.y + dx * 0.18)
        let path = CGMutablePath()
        path.move(to: a)
        path.addQuadCurve(to: b, control: control)
        return path
    }

    private func loopPath(around point: CGPoint, seed: Int) -> CGPath {
        let rect = CGRect(x: point.x - 22, y: point.y - 15, width: 44, height: 30)
        return ScribblePen.loop(in: rect, seed: AereTheme.seed(for: "agentCursor") &+ seed).cgPath
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}
