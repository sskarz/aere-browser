//
//  AereBrowserMark.swift
//  Aere Browser
//
//  The live in-app logo. An AppKit NSView that draws AereBrowserMarkGeometry with CoreGraphics, so it is
//  crisp at any size, follows light/dark appearance, renders off-screen for E2E bitmap checks, and is
//  discoverable by identifier in the view tree (pure SwiftUI views inside NSHostingView are not, in-process).
//
//  Modes:
//    .still    the icon pose (About, sidebar footer). Never animates.
//    .working  loading indicator (24 fps): the three traffic-light loops blink smaller in turn like a typing
//              indicator, and the cursor glides across the blank page and back.
//    .hero     start page, two rounds of 8.4 s, then it rests on the finished drawing: the pen draws the traffic
//              lights, then the window; the cursor appears, the line boils for a beat, the cursor "types" across
//              the page, the lights ripple once, it holds and fades.
//  Below 40 pt it switches to the small cut (no shadow, heavier line). Under Reduce Motion (system setting or
//  `--reduce-motion`) every mode draws the still pose.
//
//  Animation is driven by an NSView display link capped at the mode's frame rate, and only runs while the
//  view is shown (not hidden, nor inside a hidden view) in a window that is on screen (occlusion-aware). Behind another
//  app the hero rests at its next finished drawing already, and goes on from there when Aere is in front.
//  Each frame's time is read in draw(_:), so cacheDisplay(in:to:) at two moments captures two different frames.
//

import AppKit
import QuartzCore
import SwiftUI

final class AereBrowserMarkView: ScribbleDrawnView {
    enum Mode: String {
        case still, working, hero
    }

    var mode: Mode = .still {
        didSet {
            guard mode != oldValue else { return }
            startTime = CACurrentMediaTime()
            restTime = nil
            updateAnimationState()
            needsDisplay = true
        }
    }

    /// Draw the checkerboard shadow (display cut only).
    var showsShadow = true { didSet { needsDisplay = true } }

    /// Overrides the system/launch-flag Reduce Motion check (tests and previews).
    var reduceMotionOverride: Bool? {
        didSet {
            updateAnimationState()
            needsDisplay = true
        }
    }

    /// When the mode started. Tests move it.
    var startTime = CACurrentMediaTime()
    private var displayLink: CADisplayLink?
    private var observers: [NSObjectProtocol] = []
    /// The hero's moment to stop, in seconds since `startTime`: after its rounds, or sooner behind another app.
    private var restTime: Double?
    /// When the mark was hidden or taken out of its window, or made (a start page made ahead waits outside one).
    private var awaySince: Double? = CACurrentMediaTime()

    /// Whether Aere is the app in front. Tests replace it; their host is always behind the person's apps.
    static var isAppActive: () -> Bool = AereLaunchOptions.current.isXCTestHost ? { true } : { NSApp.isActive }

    /// Whether frames are currently changing over time.
    var isAnimating: Bool { mode != .still && !reduceMotion }
    /// Whether the hero stands still on its finished drawing.
    var isResting: Bool { restTime.map { elapsed >= $0 } ?? false }
    /// Seconds since the mode started (tests read it).
    var elapsed: Double { CACurrentMediaTime() - startTime }
    /// Whether a display link is currently scheduled (M7: tests check nothing ticks while idle).
    var hasDisplayLink: Bool { displayLink != nil }

    private var reduceMotion: Bool { reduceMotionOverride ?? AereTheme.reduceMotion }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Aere Browser")
    }

    deinit {
        MainActor.assumeIsolated {
            displayLink?.invalidate()
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        if let window {
            let changes: [(Notification.Name, AnyObject?)] = [
                (NSWindow.didChangeOcclusionStateNotification, window),
                (NSApplication.didBecomeActiveNotification, nil), (NSApplication.didResignActiveNotification, nil),
            ]
            observers = changes.map { name, object in
                NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateAnimationState() }
                }
            }
            cameBack()
        } else {
            wentAway()
        }
        updateAnimationState()
    }

    // A hidden mark (itself or an ancestor: a collapsed sidebar's address pill, a Space preview's rows kept hidden in
    // the window, a folded monitor card) draws nothing, so it holds no display link. AppKit calls these for an
    // ancestor's change too.
    override func viewDidHide() {
        super.viewDidHide()
        wentAway()
        updateAnimationState()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        cameBack()
        updateAnimationState()
    }

    private func wentAway() {
        if awaySince == nil { awaySince = CACurrentMediaTime() }
    }

    /// A window keeps its start page, taken out or hidden while a tab shows: each time it comes back, it draws again.
    /// A Space slide that lands only moves it to another place, within a moment: that goes on.
    private func cameBack() {
        let away = awaySince.map { CACurrentMediaTime() - $0 } ?? 0
        awaySince = nil
        guard isResting || away > 0.25 || isSlidingIn else { return }
        startTime = CACurrentMediaTime()
        restTime = nil
        needsDisplay = true
    }

    /// Whether a Space slide is bringing this start page in. Its drawing waits, finished, until the slide lands: fingers can
    /// hold a slide for as long as they like, and the empty moment before a redraw must not come in with it.
    private var isSlidingIn: Bool {
        guard mode == .hero else { return false }
        return sequence(first: superview, next: { $0?.superview }).contains { ($0 as? TabPaneView)?.isPassive == true }
    }

    /// Decides when the hero rests, always on a finished drawing: after its rounds, or at the next one behind another app.
    private func updateRest() {
        guard mode == .hero, isAnimating else {
            restTime = nil
            return
        }
        guard Self.isAppActive() else {
            restTime = min(restTime ?? Self.heroEnd, Self.heroRest(after: elapsed))
            return
        }
        // In front again: the rounds that are left, from the drawing it rested on.
        if let restTime, restTime < Self.heroEnd, isResting {
            startTime = CACurrentMediaTime() - (restTime / Self.heroCycle).rounded() * Self.heroCycle
        }
        restTime = Self.heroEnd
    }

    private func updateAnimationState() {
        updateRest()
        let onScreen = window.map { $0.occlusionState.contains(.visible) || !$0.isVisible || isTestHost } ?? false
        let shouldRun = isAnimating && !isResting && window != nil && onScreen && !isHiddenOrHasHiddenAncestor
        if shouldRun {
            if displayLink == nil {
                let link = displayLink(target: self, selector: #selector(tick))
                let fps = Float(mode == .hero ? 30 : 24)
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: fps, preferred: fps)
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
            displayLink?.isPaused = false
        } else {
            displayLink?.invalidate()
            displayLink = nil
        }
        // A window covered halfway through the drawing comes back on the finished one.
        if mode == .hero, !shouldRun { needsDisplay = true }
        setAccessibilityLabel(mode == .working ? "Loading" : "Aere Browser")
    }

    /// Under the E2E test host, windows sit behind the user's apps (fully occluded) by design; keep animating
    /// there so motion can be verified.
    private var isTestHost: Bool { AereLaunchOptions.current.isXCTestHost }

    @objc private func tick(_ link: CADisplayLink) {
        if isSlidingIn { startTime = CACurrentMediaTime() }
        needsDisplay = true
        if isResting { updateAnimationState() }
    }

    // MARK: Drawing

    struct Frame {
        /// Fraction of the line drawn so far (pen order).
        var drawn: CGFloat = 1
        var opacity: CGFloat = 1
        var cursorOn = true
        /// 0 = cursor at its home position on the left of the page, 1 = at the right.
        var cursorTravel: CGFloat = 0
        /// Radius multipliers for the three traffic-light loops.
        var loopScale: [CGFloat] = [1, 1, 1]
        var boil: Int?
    }

    /// One ripple through the three loops at phase `p` (radians): each loop shrinks by up to `amount` in turn,
    /// like lights blinking. (Shrinking, not swelling, so the first loop can never touch the window's top edge.)
    static func ripple(_ p: Double, amount: Double) -> [CGFloat] {
        (0..<3).map { i in CGFloat(1 - amount * max(0, sin(p - Double(i) * 0.9))) }
    }

    /// The hero's round in seconds. It starts at `heroFinished`: a new window opens on the finished mark (cursor home,
    /// blinking), which fades and redraws a moment later, instead of an empty card waiting for the pen.
    static let heroCycle = 8.4
    private static let heroFinished = 6.5, heroFade = 7.1
    /// Two rounds, then it rests (Sanskar's choice, 2026-12-25).
    static let heroEnd = 2 * heroCycle

    /// The first moment from `t` (seconds since the hero started) on which the drawing stands finished.
    static func heroRest(after t: Double) -> Double {
        let local = (t + heroFinished).truncatingRemainder(dividingBy: heroCycle)
        guard local < heroFinished || local >= heroFade else { return t }
        return t + (heroFinished - local + heroCycle).truncatingRemainder(dividingBy: heroCycle)
    }

    /// The frame to draw at `time` seconds since the mode started.
    static func frame(mode: Mode, time t: Double, reduceMotion: Bool) -> Frame {
        var f = Frame()
        guard !reduceMotion else { return f }
        switch mode {
        case .still:
            break
        case .working:
            f.loopScale = ripple(t * 2 * .pi / 1.1, amount: 0.45)
            f.cursorTravel = CGFloat(0.5 - 0.5 * cos(t * 2 * .pi / 2.2))
        case .hero:
            let local = (t + heroFinished).truncatingRemainder(dividingBy: heroCycle)
            f.drawn = CGFloat(ScribbleEase.easeOut(ScribbleEase.linear(local, 0.3, 1.9)))
            if local > 2.3 && local < 2.9 { f.boil = Int(local * 8) % 3 }
            // Types across the page, then returns home.
            let typed = ScribbleEase.linear(local, 3.0, 1.6) * 0.62
            let back = ScribbleEase.segment(local, 5.8, 0.7) * 0.62
            f.cursorTravel = CGFloat(typed - back)
            if local > 4.6 && local < 5.8 {
                f.loopScale = ripple((local - 4.6) / 1.2 * 2 * .pi, amount: 0.4)
            }
            f.opacity = CGFloat(1 - ScribbleEase.segment(local, heroFade, 0.6))
            let typing = local > 2.2 && local < 4.6
            f.cursorOn = local > 2.2 && (typing || Int(local / 0.53) % 2 == 0)
        }
        return f
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let resting = isResting
        var frame = Self.frame(mode: mode, time: resting ? restTime ?? elapsed : elapsed, reduceMotion: reduceMotion)
        // The cursor may be between two blinks where the hero stops.
        if resting { frame.cursorOn = true }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        Self.draw(frame: frame, in: ctx, rect: bounds, dark: dark, showsShadow: showsShadow)
    }

    /// Draws one frame of the mark aspect-fit into `rect` (y-down context).
    static func draw(frame: Frame, in ctx: CGContext, rect: CGRect, dark: Bool, showsShadow: Bool) {
        typealias Geo = AereBrowserMarkGeometry
        let small = rect.height < 40 || rect.width < 40
        let bounds = Geo.drawingBounds(small: small)
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        guard scale > 0 else { return }

        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let accent = AereTheme.Swatch.accent.cgColor(dark: dark)

        var points = Geo.linePoints(loopScale: frame.loopScale, jitter: frame.boil.map { boil in
            { s in
                CGPoint(x: 4 * ScribbleNoise.value(Double(s) * 140, seed: boil &* 31 &+ 5),
                        y: 4 * ScribbleNoise.value(Double(s) * 170, seed: boil &* 37 &+ 9))
            }
        })
        if frame.drawn < 1 {
            points = Array(points.prefix(max(0, Int(CGFloat(points.count) * frame.drawn))))
        }

        ctx.saveGState()
        ctx.translateBy(x: rect.midX - bounds.midX * scale, y: rect.midY - bounds.midY * scale)
        ctx.scaleBy(x: scale, y: scale)
        ctx.setAlpha(frame.opacity)

        let lineWidth = small ? Geo.smallStroke : Geo.stroke
        let shadow = showsShadow && !small
        let off = Geo.shadowOffset
        let cellInCanvas = AereTheme.checkerCell / scale

        if points.count > 1 {
            let line = CGMutablePath()
            line.addLines(between: points)
            if shadow {
                let outline = line.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 2)
                var t = CGAffineTransform(translationX: off, y: off)
                if let shifted = outline.copy(using: &t) {
                    ScribbleTexture.fillChecker(ctx, area: shifted, color: ink, cell: cellInCanvas)
                }
            }
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(line)
            ctx.strokePath()
        }

        if frame.cursorOn {
            let cursor = Geo.cursorRect(small: small, atX: frame.cursorTravel)
            if shadow {
                ScribbleTexture.fillChecker(ctx, area: CGPath(rect: cursor.offsetBy(dx: off, dy: off), transform: nil),
                                            color: ink, cell: cellInCanvas)
            }
            ctx.setFillColor(accent)
            ctx.fill(cursor)
        }
        ctx.restoreGState()
    }
}

// MARK: - SwiftUI

/// The Aere Browser mark for SwiftUI layouts (backed by AereBrowserMarkView).
struct AereBrowserMark: NSViewRepresentable {
    var mode: AereBrowserMarkView.Mode = .still
    var showsShadow = true
    var identifier = "aere.logoMark"

    func makeNSView(context: Context) -> AereBrowserMarkView {
        let view = AereBrowserMarkView()
        update(view)
        return view
    }

    func updateNSView(_ view: AereBrowserMarkView, context: Context) {
        update(view)
    }

    private func update(_ view: AereBrowserMarkView) {
        view.mode = mode
        view.showsShadow = showsShadow
        ScribbleLabels.identify(view, identifier)
    }
}
