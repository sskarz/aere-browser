//
//  HistorySwipeBadgeView.swift
//  Aere Browser
//
//  (Ink Nudge) The ink arrow badge of a back / forward swipe: a 44 pt paper disc with a rough ink outline on a hard
//  checker shadow (like the other Scribble controls), an arrow that draws itself as the fingers travel, and, once the
//  swipe is past its commit point, an ink fill (the arrow turns paper) with a red hand-drawn loop round it.
//
//  Layer-hosting: the disc, shadow and outline are one small bitmap; the ink fill, the arrow and the loop are shape
//  layers so the arrow's `strokeEnd` follows the fingers and the loop can draw itself (`AereMotion` runs). Everything
//  moves on `content` (the ride-in and the pop out), never on the view's own layer, so AppKit's layout never fights it.
//

import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class HistorySwipeBadgeView: NSView {
    /// The disc's diameter (points).
    static let diameter: CGFloat = 44
    /// The view's side: the disc, its shadow and the red loop round it.
    static let side: CGFloat = 76
    /// How far the badge rides in (points) as progress goes 0 → the commit point.
    static let travel: CGFloat = 50
    /// The pop when the swipe commits.
    static let popScale: CGFloat = 1.25

    let direction: HistorySwipeDirection
    /// The layer every movement is applied to (tests read its transform and opacity).
    let content = CALayer()
    private let face = CALayer()
    let fill = CAShapeLayer()
    let arrow = CAShapeLayer()
    let loop = CAShapeLayer()

    /// 0…1 as last set (tests).
    private(set) var progress: CGFloat = 0
    private(set) var isArmed = false

    init(direction: HistorySwipeDirection) {
        self.direction = direction
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        let root = CALayer()
        layer = root
        wantsLayer = true
        root.masksToBounds = false
        content.frame = root.bounds
        content.masksToBounds = false
        root.addSublayer(content)
        for sub in [face, fill, arrow, loop] as [CALayer] {
            sub.frame = content.bounds
            content.addSublayer(sub)
        }
        let disc = Self.discRect(in: content.bounds)
        fill.path = CGPath(ellipseIn: disc.insetBy(dx: 1, dy: 1), transform: nil)
        fill.opacity = 0
        let seed = AereTheme.seed(for: direction == .back ? "history.back" : "history.forward")
        arrow.path = Self.arrowPath(in: disc, direction: direction, seed: seed)
        arrow.fillColor = nil
        arrow.lineWidth = AereTheme.marker
        arrow.lineCap = .round
        arrow.lineJoin = .round
        arrow.strokeEnd = 0
        loop.path = ScribblePen.loop(in: disc.insetBy(dx: -8, dy: -7), seed: seed &+ 7, extraTurn: 0.18).cgPath
        loop.fillColor = nil
        loop.lineWidth = AereTheme.marker * 0.9
        loop.lineCap = .round
        loop.lineJoin = .round
        loop.strokeEnd = 0
        disableActions()
        ScribbleLabels.identify(self, "aere.historySwipe.badge",
                                label: direction == .back ? "Swipe back" : "Swipe forward")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        updateAccessibilityValue()
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The disc inside the view, a little up and left so its shadow (down-right) fits too.
    static func discRect(in bounds: CGRect) -> CGRect {
        let d = diameter
        return CGRect(x: bounds.midX - d / 2 - 1.5, y: bounds.midY - d / 2 + 1.5, width: d, height: d)
    }

    /// The arrow across the disc, pointing the way history goes (left = back), drawn shaft first, then the head, so
    /// `strokeEnd` draws it the way a pen would.
    static func arrowPath(in disc: CGRect, direction: HistorySwipeDirection, seed: Int) -> CGPath {
        let half: CGFloat = 10
        let tip = direction == .back ? CGPoint(x: disc.midX - half, y: disc.midY) : CGPoint(x: disc.midX + half, y: disc.midY)
        let tail = direction == .back ? CGPoint(x: disc.midX + half, y: disc.midY) : CGPoint(x: disc.midX - half, y: disc.midY)
        return ScribblePen.arrow(from: tail, to: tip, bend: 0.6, head: 7, seed: seed).cgPath
    }

    // MARK: State

    /// The arrow drawn to `progress` (0…1). Reduce Motion: the arrow is whole and the badge fades in with the
    /// progress instead (`opacity` is the caller's).
    func setProgress(_ value: CGFloat, drawsArrow: Bool) {
        progress = min(1, max(0, value))
        disableActions {
            arrow.strokeEnd = drawsArrow ? progress : 1
        }
        updateAccessibilityValue()
    }

    /// Ink fill + paper arrow + red loop (armed) or the plain badge. The caller animates (`armSteps`) or not.
    func setArmed(_ armed: Bool) {
        isArmed = armed
        disableActions {
            fill.opacity = armed ? 1 : 0
            loop.strokeEnd = armed ? 1 : 0
            arrow.strokeColor = arrowColor
        }
        updateAccessibilityValue()
    }

    /// The `AereMotion` steps that draw the arm (or un-arm) after `setArmed` set the end state.
    func armSteps(from wasArmed: Bool) -> [AereMotion.Step] {
        let dark = isDark
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark), paper = AereTheme.Swatch.card.cgColor(dark: dark)
        return [
            .init(layer: fill, keyPath: "opacity", from: Float(wasArmed ? 1 : 0), to: Float(isArmed ? 1 : 0)),
            .init(layer: loop, keyPath: "strokeEnd", from: CGFloat(wasArmed ? 1 : 0), to: CGFloat(isArmed ? 1 : 0)),
            .init(layer: arrow, keyPath: "strokeColor", from: wasArmed ? paper : ink, to: isArmed ? paper : ink),
        ]
    }

    /// Where `content` sits for `progress` (points along x; 0 = the resting spot).
    func rideInOffset(for progress: CGFloat) -> CGFloat {
        let away = (1 - min(1, max(0, progress))) * Self.travel
        return direction == .back ? -away : away
    }

    /// The transform for a ride-in offset and a scale about the disc's centre.
    func transform(offset: CGFloat, scale: CGFloat = 1) -> CATransform3D {
        let disc = Self.discRect(in: content.bounds)
        var t = CATransform3DMakeTranslation(offset + disc.midX, disc.midY, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        return CATransform3DTranslate(t, -disc.midX, -disc.midY, 0)
    }

    /// Moves `content` at once (no implicit animation).
    func place(offset: CGFloat, opacity: Float) {
        disableActions {
            content.transform = transform(offset: offset)
            content.opacity = opacity
        }
    }

    /// `content`'s ride-in offset as set (tests).
    var contentOffset: CGFloat { content.transform.m41 - (1 - content.transform.m11) * Self.discRect(in: content.bounds).midX }

    // MARK: Look

    private var isDark: Bool { AereTheme.Swatch.isDark(effectiveAppearance) }
    private var arrowColor: CGColor {
        (isArmed ? AereTheme.Swatch.card : AereTheme.Swatch.ink).cgColor(dark: isDark)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyColors()
    }

    private func applyColors() {
        let dark = isDark
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        disableActions {
            for sub in [layer, content, face, fill, arrow, loop].compactMap({ $0 }) { sub.contentsScale = scale }
            face.contents = Self.faceImage(side: Self.side, scale: scale, dark: dark,
                                           seed: AereTheme.seed(for: "history.badge"))
            fill.fillColor = AereTheme.Swatch.ink.cgColor(dark: dark)
            arrow.strokeColor = arrowColor
            loop.strokeColor = AereTheme.Swatch.accent.cgColor(dark: dark)
        }
    }

    /// The paper disc on its checker shadow, with its rough ink outline (bottom-left origin, like the layers).
    static func faceImage(side: CGFloat, scale: CGFloat, dark: Bool, seed: Int) -> CGImage? {
        let px = Int((side * scale).rounded())
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let disc = discRect(in: CGRect(x: 0, y: 0, width: side, height: side))
        let off = AereTheme.compactShadowOffset
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        // Down-right in a bottom-left-origin context.
        ScribbleTexture.fillChecker(ctx, area: CGPath(ellipseIn: disc.offsetBy(dx: off, dy: -off), transform: nil),
                                    color: ink, cell: AereTheme.checkerCell)
        ctx.addEllipse(in: disc)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.loop(in: disc, seed: seed, extraTurn: 0.06, tilt: 0, drift: 0.02, wobble: 0.02).cgPath)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        return ctx.makeImage()
    }

    // MARK: Helpers

    private func disableActions(_ body: () -> Void = {}) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private func updateAccessibilityValue() {
        let percent = Int((progress * 100).rounded())
        setAccessibilityValue("\(direction == .back ? "back" : "forward") \(percent)%\(isArmed ? " armed" : "")")
    }
}
