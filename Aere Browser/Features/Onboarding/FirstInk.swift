//
//  FirstInk.swift
//  Aere Browser
//
//  First Ink: the once-only welcome that plays over the whole screen the first time Aere opens. One red caret
//  appears; paper blooms out of it over every display and the windows on screen are redrawn in ink; the sketches
//  take Space colours and spiral into the Aere mark; then the paper folds down into the onboarding window, which
//  takes over on its welcome page with the mark already drawn.
//
//  Window outlines come from CGWindowList bounds only. That needs no Screen Recording permission and no pixels
//  are read: every sketched window is the same generic ink (outline, loops, scribbles), never its real content.
//  Skipped under Reduce Motion, the test hosts and `--no-first-ink`; any click or key skips it.
//

import AppKit
import CoreGraphics
import QuartzCore

// MARK: - Timing (pure, unit-tested)

nonisolated enum FirstInkTimeline {
    static let caretIn: Double = 0.1
    static let bloomStart: Double = 0.95
    static let bloomDuration: Double = 1.9
    static let colourStart: Double = 3.3
    static let gatherStart: Double = 3.55
    static let gatherDuration: Double = 1.25
    static let gatherStagger: Double = 0.09
    static let markStart: Double = 3.95
    static let markDuration: Double = 0.95
    static let foldStart: Double = 5.25
    static let foldDuration: Double = 1.1
    static var total: Double { foldStart + foldDuration }
    /// The welcome scene's local time the onboarding window starts at: its mark is fully drawn and the cursor is
    /// home, which is the overlay's last frame.
    static let welcomeHandoff: TimeInterval = 2.3

    /// Slow out of the caret, fast across the screen, settling at the edges.
    static func bloomEase(_ x: Double) -> Double {
        let p = min(1, max(0, x))
        return p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2
    }

    /// The paper's radius at `t` when the farthest point to cover is `reach` away.
    static func bloomRadius(at t: Double, reach: CGFloat) -> CGFloat {
        reach * CGFloat(bloomEase((t - bloomStart) / bloomDuration))
    }

    /// When the paper's edge reaches `distance`.
    static func reachTime(distance: CGFloat, reach: CGFloat) -> Double {
        guard reach > 0 else { return bloomStart }
        let want = Double(min(1, max(0, (distance + 24) / reach)))
        var lo = 0.0, hi = 1.0
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if bloomEase(mid) < want { lo = mid } else { hi = mid }
        }
        return bloomStart + bloomDuration * hi
    }

    /// 0…1 gather progress of the window at `index` of `count` (eased in: the sketches are pulled faster as they
    /// near the mark). However many windows there are, the last one is in before the paper folds.
    static func gather(at t: Double, index: Int, count: Int) -> Double {
        let stagger = min(gatherStagger, 0.4 / Double(max(1, count - 1)))
        let p = min(1, max(0, (t - gatherStart - Double(index) * stagger) / gatherDuration))
        return p * p
    }

    static func fold(at t: Double) -> Double { ScribbleEase.segment(t, foldStart, foldDuration) }
}

// MARK: - Geometry (pure, unit-tested). "Global" = y-down points from the top of the primary display (CGWindowList).

nonisolated enum FirstInkGeometry {
    /// An AppKit screen rect (y-up) in global y-down points.
    static func global(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A point on the gather spiral from `start` into `centre` (progress 0…1, turning `turn` radians on the way).
    static func spiral(from start: CGPoint, to centre: CGPoint, progress p: Double, turn: Double = 1.6) -> CGPoint {
        let dx = Double(start.x - centre.x), dy = Double(start.y - centre.y)
        let r0 = (dx * dx + dy * dy).squareRoot(), a0 = atan2(dy, dx)
        let r = r0 * (1 - p), a = a0 + turn * p
        return CGPoint(x: Double(centre.x) + cos(a) * r, y: Double(centre.y) + sin(a) * r)
    }

    /// The farthest any point of `rects` is from `centre`.
    static func reach(from centre: CGPoint, covering rects: [CGRect]) -> CGFloat {
        rects.flatMap { [CGPoint(x: $0.minX, y: $0.minY), CGPoint(x: $0.maxX, y: $0.minY),
                         CGPoint(x: $0.minX, y: $0.maxY), CGPoint(x: $0.maxX, y: $0.maxY)] }
            .map { hypot($0.x - centre.x, $0.y - centre.y) }.max() ?? 0
    }

    /// Distance from `point` to the nearest point of `rect` (0 inside).
    static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX), dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }

    /// The paper's wobbly edge: a circle that breathes a little, like a drop of ink spreading.
    static func blob(centre: CGPoint, radius: CGFloat, phase: Double) -> CGPath {
        let path = CGMutablePath()
        let n = 120
        for i in 0..<n {
            let a = Double(i) / Double(n) * 2 * .pi
            // Never inside `radius` (the sines dip to -0.026), so the full bloom still covers the farthest corner.
            let k = 1.026 + 0.014 * sin(5 * a + phase) + 0.008 * sin(9 * a - phase * 1.7) + 0.004 * sin(17 * a + phase * 0.6)
            let p = CGPoint(x: centre.x + CGFloat(cos(a) * k) * radius, y: centre.y + CGFloat(sin(a) * k) * radius)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }

    /// A hand-inked rounded rectangle as points (pen order from the top-left, overshooting the start a little).
    static func roughRect(_ rect: CGRect, radius r: CGFloat, seed: Int, jitter: CGFloat = 1.5) -> [CGPoint] {
        var pts: [CGPoint] = []
        func edge(_ a: CGPoint, _ b: CGPoint) {
            let n = max(2, Int(hypot(b.x - a.x, b.y - a.y) / 10))
            for i in 0..<n { pts.append(CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / CGFloat(n), y: a.y + (b.y - a.y) * CGFloat(i) / CGFloat(n))) }
        }
        func arc(_ c: CGPoint, _ a0: Double) {
            for i in 0..<6 { let a = a0 + Double(i) / 6 * .pi / 2; pts.append(CGPoint(x: c.x + CGFloat(cos(a)) * r, y: c.y + CGFloat(sin(a)) * r)) }
        }
        let x = rect.minX, y = rect.minY, w = rect.width, h = rect.height
        edge(CGPoint(x: x + r, y: y), CGPoint(x: x + w - r, y: y)); arc(CGPoint(x: x + w - r, y: y + r), -.pi / 2)
        edge(CGPoint(x: x + w, y: y + r), CGPoint(x: x + w, y: y + h - r)); arc(CGPoint(x: x + w - r, y: y + h - r), 0)
        edge(CGPoint(x: x + w - r, y: y + h), CGPoint(x: x + r, y: y + h)); arc(CGPoint(x: x + r, y: y + h - r), .pi / 2)
        edge(CGPoint(x: x, y: y + h - r), CGPoint(x: x, y: y + r)); arc(CGPoint(x: x + r, y: y + r), .pi)
        let extra = max(1, pts.count / 25)
        pts += pts.prefix(extra)
        var s: CGFloat = 0
        return pts.enumerated().map { i, p in
            if i > 0 { s += hypot(p.x - pts[i - 1].x, p.y - pts[i - 1].y) }
            let lift: CGFloat = i >= pts.count - extra ? 2 * CGFloat(i - pts.count + extra) / CGFloat(extra) : 0
            return CGPoint(x: p.x + CGFloat(ScribbleNoise.value(Double(s) / 70, seed: seed)) * jitter,
                           y: p.y + CGFloat(ScribbleNoise.value(Double(s) / 70, seed: seed &+ 17)) * jitter + lift)
        }
    }

    /// A slightly open hand loop (the sketches' traffic lights).
    static func loop(centre c: CGPoint, radius r: CGFloat, seed: Int) -> [CGPoint] {
        (0...32).map { i in
            let a = -0.8 * .pi + Double(i) / 32 * 2 * .pi * 1.1
            let k = 1 + 0.06 * sin(a * 2 + Double(seed)) + Double(i) / 32 * 0.07
            return CGPoint(x: c.x + CGFloat(cos(a) * k) * r, y: c.y + CGFloat(sin(a) * k) * r)
        }
    }

    /// Aere's "written text": a row of little loops.
    static func scribble(from p: CGPoint, length: CGFloat, radius r: CGFloat = 4.5) -> [CGPoint] {
        let loops = max(1, Int(length / (2 * r)))
        var pts: [CGPoint] = []
        for l in 0..<loops {
            for i in 0...8 {
                let a = Double.pi - Double(i) / 8 * .pi
                pts.append(CGPoint(x: p.x + CGFloat(l) * 2 * r + r + CGFloat(cos(a)) * r, y: p.y + CGFloat(sin(a)) * r * 0.9))
            }
        }
        return pts
    }

    /// The mark's cursor rect when the mark is drawn aspect-fit into `rect` (as AereBrowserMarkView.draw places it).
    static func markCursor(in rect: CGRect) -> CGRect {
        typealias Geo = AereBrowserMarkGeometry
        let bounds = Geo.drawingBounds(small: false)
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        let c = Geo.cursorRect(small: false, atX: 0)
        let ox = rect.midX - bounds.midX * scale, oy = rect.midY - bounds.midY * scale
        return CGRect(x: ox + c.minX * scale, y: oy + c.minY * scale, width: c.width * scale, height: c.height * scale)
    }

    static func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }
}

// MARK: - The sketched windows

/// One window on screen, redrawn in ink. Paths are in points relative to the window's centre.
struct FirstInkSketch {
    let frame: CGRect
    let outer: [CGPoint]
    let inner: [CGPoint]
    let loops: [[CGPoint]]
    let lines: [[CGPoint]]
    let colour: AereTheme.Swatch
    var reach: Double = 0

    var centre: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    init(frame: CGRect, index: Int) {
        self.frame = frame
        let w = frame.width, h = frame.height
        let local = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        outer = FirstInkGeometry.roughRect(local.insetBy(dx: 1, dy: 1), radius: 18, seed: 100 + index * 7)
        inner = FirstInkGeometry.roughRect(local.insetBy(dx: 9, dy: 9), radius: 11, seed: 200 + index * 7, jitter: 1.1)
        loops = (0..<3).map { FirstInkGeometry.loop(centre: CGPoint(x: local.minX + 30 + CGFloat($0) * 19, y: local.minY + 28),
                                                     radius: 5.5, seed: 300 + index * 3 + $0) }
        var lines: [[CGPoint]] = []
        let left = local.minX + 28, top = local.minY + 62
        let headline = min(w * 0.4, 260)
        if h > 110 {
            lines.append(FirstInkGeometry.roughRect(CGRect(x: left, y: top - 1, width: headline, height: 2), radius: 1, seed: 400 + index, jitter: 0.6))
        }
        let rows = max(0, min(6, Int((h - 110) / 30)))
        for r in 0..<rows {
            let len = max(40, min(w - 70, w * [0.62, 0.78, 0.55, 0.7, 0.48, 0.66][r % 6]))
            lines.append(FirstInkGeometry.scribble(from: CGPoint(x: left, y: top + 32 + CGFloat(r) * 30), length: len))
        }
        self.lines = lines
        let palette: [AereTheme.Swatch] = [.init(light: 0x8DB6E6, dark: 0x4C6E9E), .init(light: 0xF2C14E, dark: 0xA8842F),
                                           .init(light: 0xA3CF95, dark: 0x3F6B48), .init(light: 0xC3B1EA, dark: 0x6A5A93),
                                           .init(light: 0xEE9378, dark: 0xA65A47)]
        colour = palette[index % palette.count]
    }

    /// Ordinary app windows on screen, back to front, in global y-down points (bounds only; no names, no pixels).
    static func windowsOnScreen(limit: Int = 14) -> [CGRect] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        let rects: [CGRect] = info.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) != me }) ?? false,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  rect.width >= 120, rect.height >= 80 else { return nil }
            return rect
        }
        return Array(rects.prefix(limit).reversed())
    }
}

// MARK: - Controller

/// Plays First Ink over every screen, then hands over to the onboarding window.
@MainActor
final class FirstInkController {
    /// Whether this launch should play it: first-run onboarding only, once per Mac, never under tests or Reduce
    /// Motion, and not when the app was opened for an app's sign-in (those windows stay on top). A forced
    /// `--show-onboarding` launch plays it only with `--first-ink` (play-tests); `--no-first-ink` always wins.
    static func shouldPlay(options: AereLaunchOptions, arguments: [String] = ProcessInfo.processInfo.arguments,
                           alreadyShown: Bool = false, launchedForSignIn: Bool = false,
                           reduceMotion: Bool? = nil, underTests: Bool? = nil) -> Bool {
        if arguments.contains("--no-first-ink") { return false }
        if underTests ?? (options.isXCTestHost || options.isUITesting || options.isNonIntrusiveTesting) { return false }
        if (reduceMotion ?? AereTheme.reduceMotion) || NSScreen.screens.isEmpty { return false }
        if arguments.contains("--first-ink") { return true }
        if options.showOnboarding || alreadyShown || launchedForSignIn { return false }
        return true
    }

    private let landingFrame: CGRect     // the onboarding window, global
    private let landingMark: CGRect      // its welcome-page mark, global
    private let dark: Bool
    private let onDone: (_ skipped: Bool) -> Void
    private var overlays: [NSWindow] = []
    private var sketches: [FirstInkSketch] = []
    private var finished = false
    private(set) var startTime: CFTimeInterval = 0

    init(windowFrame: CGRect, markRect: CGRect, dark: Bool, onDone: @escaping (_ skipped: Bool) -> Void) {
        let primary = NSScreen.screens.first?.frame.height ?? 0
        landingFrame = FirstInkGeometry.global(windowFrame, primaryHeight: primary)
        landingMark = FirstInkGeometry.global(markRect, primaryHeight: primary)
        self.dark = dark
        self.onDone = onDone
    }

    func play() {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return finish(skipped: false) }
        let h0 = primary.frame.height
        let globals = screens.map { FirstInkGeometry.global($0.frame, primaryHeight: h0) }
        let home = screens.first(where: { FirstInkGeometry.global($0.frame, primaryHeight: h0).intersects(landingFrame) }) ?? primary
        let homeRect = FirstInkGeometry.global(home.frame, primaryHeight: h0)
        let centre = CGPoint(x: homeRect.midX, y: homeRect.midY)
        let reach = FirstInkGeometry.reach(from: centre, covering: globals)

        sketches = FirstInkSketch.windowsOnScreen().enumerated().map { i, rect in
            var s = FirstInkSketch(frame: rect, index: i)
            s.reach = FirstInkTimeline.reachTime(distance: FirstInkGeometry.distance(from: centre, to: rect), reach: reach)
            return s
        }
        // Far windows gather first, so the ones in the middle are pulled in last, over the mark.
        let order = sketches.indices.sorted {
            hypot(sketches[$0].centre.x - centre.x, sketches[$0].centre.y - centre.y)
                > hypot(sketches[$1].centre.x - centre.x, sketches[$1].centre.y - centre.y)
        }
        var rank = [Int](repeating: 0, count: sketches.count)
        for (r, i) in order.enumerated() { rank[i] = r }

        let big = min(2.0, homeRect.height * 0.36 / max(1, landingMark.height))
        let bigMark = CGRect(x: centre.x - landingMark.width * big / 2, y: centre.y - landingMark.height * big / 2,
                             width: landingMark.width * big, height: landingMark.height * big)
        let scene = FirstInkScene(centre: centre, reach: reach, everything: globals.reduce(CGRect.null) { $0.union($1) },
                                  bigMark: bigMark, landingMark: landingMark, landingFrame: landingFrame,
                                  sketches: sketches, rank: rank, dark: dark)
        startTime = CACurrentMediaTime()
        for screen in screens {
            let window = FirstInkWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.level = .screenSaver
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.animationBehavior = .none
            window.setAccessibilityElement(false)
            let view = FirstInkView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.scene = scene
            view.origin = CGPoint(x: screen.frame.minX, y: h0 - screen.frame.maxY)
            view.startTime = startTime
            view.onTick = { [weak self] t in self?.tick(t) }
            view.onSkip = { [weak self] in self?.finish(skipped: true) }
            window.contentView = view
            window.setFrame(screen.frame, display: false)
            window.orderFrontRegardless()
            overlays.append(window)
        }
        if let key = overlays.first(where: { $0.screen == home }) ?? overlays.first {
            key.makeKey()
            key.makeFirstResponder(key.contentView)
        }
        // A safety net: if the display link never runs (display asleep), still hand over.
        DispatchQueue.main.asyncAfter(deadline: .now() + FirstInkTimeline.total + 2) { [weak self] in
            MainActor.assumeIsolated { self?.finish(skipped: false) }
        }
    }

    private func view(of window: NSWindow?) -> FirstInkView? { window?.contentView as? FirstInkView }

    private func tick(_ t: Double) {
        if t >= FirstInkTimeline.total { finish(skipped: false) }
    }

    /// Hands over to onboarding (which orders its window in), then lets the overlay go.
    private func finish(skipped: Bool) {
        guard !finished else { return }
        finished = true
        overlays.forEach { view(of: $0)?.stop(); $0.ignoresMouseEvents = true }
        onDone(skipped)
        let windows = overlays
        overlays = []
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = skipped ? 0.2 : 0.25
            windows.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: {
            MainActor.assumeIsolated { windows.forEach { $0.orderOut(nil); $0.close() } }
        })
    }
}

/// Borderless overlay that can take the click or key that skips.
private final class FirstInkWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// Everything a frame needs, shared by the overlay on each screen.
struct FirstInkScene {
    let centre: CGPoint
    let reach: CGFloat
    let everything: CGRect
    let bigMark: CGRect
    let landingMark: CGRect
    let landingFrame: CGRect
    let sketches: [FirstInkSketch]
    let rank: [Int]
    let dark: Bool
}

// MARK: - Drawing

final class FirstInkView: NSView {
    var scene: FirstInkScene?
    /// This screen's top-left in global y-down points.
    var origin: CGPoint = .zero
    var startTime: CFTimeInterval = 0
    var onTick: ((Double) -> Void)?
    var onSkip: (() -> Void)?
    private var link: CADisplayLink?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, link == nil else { return }
        let link = displayLink(target: self, selector: #selector(step(_:)))
        // Each frame redraws a whole screen on the CPU: 60 fps is plenty, even on ProMotion displays.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        needsDisplay = true
        onTick?(CACurrentMediaTime() - startTime)
    }

    /// The first click skips even when Aere isn't the active app yet.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onSkip?() }
    override func rightMouseDown(with event: NSEvent) { onSkip?() }
    override func keyDown(with event: NSEvent) { onSkip?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let scene else { return }
        let t = CACurrentMediaTime() - startTime
        let scale = window?.backingScaleFactor ?? 2
        ctx.saveGState()
        ctx.translateBy(x: -origin.x, y: -origin.y)
        FirstInkPainter(ctx: ctx, scene: scene, t: t, scale: scale).draw()
        ctx.restoreGState()
    }
}

/// Draws one frame in global y-down points.
private struct FirstInkPainter {
    let ctx: CGContext
    let scene: FirstInkScene
    let t: Double
    let scale: CGFloat

    typealias T = FirstInkTimeline
    private var ink: CGColor { AereTheme.Swatch.ink.cgColor(dark: scene.dark) }
    private var paper: CGColor { AereTheme.Swatch.paper.cgColor(dark: scene.dark) }
    private var card: CGColor { AereTheme.Swatch.card.cgColor(dark: scene.dark) }
    private var accent: CGColor { AereTheme.Swatch.accent.cgColor(dark: scene.dark) }

    func draw() {
        let fold = CGFloat(T.fold(at: t))
        // The desktop dims while the caret waits, and comes back as the paper folds away.
        let dim = CGFloat(ScribbleEase.segment(t, 0, 0.6)) * (1 - fold)
        if dim > 0 {
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.3 * dim))
            ctx.fill(scene.everything.insetBy(dx: -10, dy: -10))
        }
        let bloom = FirstInkTimeline.bloomRadius(at: t, reach: scene.reach)
        if t >= T.bloomStart, bloom > 0 {
            let paperPath: CGPath
            if fold > 0 {
                let from = scene.everything.insetBy(dx: -40, dy: -40)
                let rect = FirstInkGeometry.lerp(from, scene.landingFrame, fold)
                paperPath = CGPath(roundedRect: rect, cornerWidth: 16 * fold, cornerHeight: 16 * fold, transform: nil)
            } else {
                paperPath = FirstInkGeometry.blob(centre: scene.centre, radius: bloom, phase: (t - T.bloomStart) * 1.6)
            }
            ctx.saveGState()
            ctx.addPath(paperPath)
            ctx.clip()
            ctx.setFillColor(paper)
            ctx.fill(scene.everything.insetBy(dx: -40, dy: -40))
            if let dots = ScribbleTexture.dots(AereTheme.Swatch.dots.cgColor(dark: scene.dark), scale: scale) {
                ctx.draw(dots, in: CGRect(x: 0, y: 0, width: AereTheme.dotSpacing, height: AereTheme.dotSpacing), byTiling: true)
            }
            drawMark()
            for (i, sketch) in scene.sketches.enumerated() { drawSketch(sketch, rank: scene.rank[i]) }
            ctx.restoreGState()
            // The inked edge of the spreading paper.
            let p = Double(bloom / max(1, scene.reach))
            if fold == 0, p < 1 {
                let fade = CGFloat(p < 0.75 ? 1 : 1 - (p - 0.75) / 0.25)
                ctx.setStrokeColor(ink.copy(alpha: fade) ?? ink)
                ctx.setLineWidth(CGFloat(16 - 12 * p))
                ctx.addPath(paperPath)
                ctx.strokePath()
            }
        }
        drawCaret()
    }

    /// The red caret: blinks in the middle of the screen, then drops into the mark as it lands.
    private func drawCaret() {
        guard t >= T.caretIn, t < T.markStart + T.markDuration else { return }
        let pop = CGFloat(ScribbleEase.easeOut(ScribbleEase.linear(t, T.caretIn, 0.25)))
        let home = CGRect(x: scene.centre.x - 6, y: scene.centre.y - 48, width: 12, height: 96)
        let target = FirstInkGeometry.markCursor(in: scene.bigMark)
        let drop = CGFloat(ScribbleEase.segment(t, T.markStart + T.markDuration - 0.4, 0.4))
        var rect = FirstInkGeometry.lerp(home, target, drop)
        rect = CGRect(x: rect.minX, y: rect.midY - rect.height / 2 * pop, width: rect.width, height: rect.height * pop)
        let blinking = t > 0.5 && t < T.bloomStart
        if blinking && Int((t - 0.5) / 0.22) % 2 == 1 { return }
        ctx.setFillColor(accent)
        ctx.fill(rect)
    }

    /// The Aere mark draws itself as the windows arrive, then shrinks onto the welcome page's mark.
    private func drawMark() {
        guard t >= T.markStart else { return }
        var frame = AereBrowserMarkView.Frame()
        frame.drawn = CGFloat(ScribbleEase.segment(t, T.markStart, T.markDuration))
        frame.cursorOn = t >= T.markStart + T.markDuration
        let landed = T.markStart + T.markDuration
        if t > landed && t < landed + 0.5 {
            frame.loopScale = AereBrowserMarkView.ripple((t - landed) / 0.5 * 2 * .pi, amount: 0.3)
        }
        let rect = FirstInkGeometry.lerp(scene.bigMark, scene.landingMark, CGFloat(T.fold(at: t)))
        AereBrowserMarkView.draw(frame: frame, in: ctx, rect: rect, dark: scene.dark, showsShadow: true)
    }

    private func drawSketch(_ s: FirstInkSketch, rank: Int) {
        let g = T.gather(at: t, index: rank, count: scene.sketches.count)
        guard t >= s.reach - 0.12, g < 1 else { return }
        let target = CGPoint(x: scene.bigMark.midX, y: scene.bigMark.midY)
        let at = FirstInkGeometry.spiral(from: s.centre, to: target, progress: g)
        let size = 1 - 0.93 * CGFloat(pow(g, 0.85))
        let alpha = CGFloat(g < 0.78 ? 1 : 1 - (g - 0.78) / 0.22)

        // ink thread trailing the sketch into the mark
        if g > 0 {
            let path = CGMutablePath()
            let from = max(0, g - 0.38)
            for i in 0...24 {
                let p = FirstInkGeometry.spiral(from: s.centre, to: target, progress: from + (g - from) * Double(i) / 24)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            ctx.setStrokeColor(ink.copy(alpha: alpha) ?? ink)
            ctx.setLineWidth(2.5)
            ctx.setLineCap(.round)
            ctx.addPath(path)
            ctx.strokePath()
        }

        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.translateBy(x: at.x, y: at.y)
        ctx.rotate(by: CGFloat(1.2 * g))
        ctx.scaleBy(x: size, y: size)
        let local = CGRect(x: -s.frame.width / 2, y: -s.frame.height / 2, width: s.frame.width, height: s.frame.height)
        let fill = CGFloat(ScribbleEase.segment(t, s.reach + 0.25, 0.35))
        if fill > 0 {
            // checker shadow, Space-colour bezel (as they gather), card
            let lift: CGFloat = 8 + 6 * CGFloat(ScribbleEase.segment(t, T.gatherStart - 0.2, 0.3))
            // Tile resolution in quarter steps, so a shrinking window reuses a few cached tiles, not one per frame.
            if let checker = ScribbleTexture.checker(ink, scale: max(0.5, (scale * size * 4).rounded() / 4)) {
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: local.offsetBy(dx: lift, dy: lift), cornerWidth: 18, cornerHeight: 18, transform: nil))
                ctx.clip()
                ctx.setAlpha(alpha * fill)
                ctx.draw(checker, in: CGRect(x: 0, y: 0, width: AereTheme.checkerCell * 2, height: AereTheme.checkerCell * 2), byTiling: true)
                ctx.restoreGState()
            }
            let colour = CGFloat(ScribbleEase.segment(t, T.colourStart + Double(rank) * 0.07, 0.22))
            ctx.setFillColor(card.copy(alpha: fill) ?? card)
            ctx.addPath(CGPath(roundedRect: local, cornerWidth: 18, cornerHeight: 18, transform: nil))
            ctx.fillPath()
            if colour > 0 {
                ctx.setFillColor(s.colour.cgColor(dark: scene.dark).copy(alpha: colour) ?? card)
                ctx.addPath(CGPath(roundedRect: local, cornerWidth: 18, cornerHeight: 18, transform: nil))
                ctx.fillPath()
                ctx.setFillColor(card)
                ctx.addPath(CGPath(roundedRect: local.insetBy(dx: 9, dy: 9), cornerWidth: 11, cornerHeight: 11, transform: nil))
                ctx.fillPath()
            }
        }
        ctx.setStrokeColor(ink)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        stroke(s.outer, ScribbleEase.segment(t, s.reach - 0.12, 0.75), width: 3)
        stroke(s.inner, ScribbleEase.segment(t, s.reach + 0.05, 0.65), width: 1.8)
        for (i, loop) in s.loops.enumerated() { stroke(loop, ScribbleEase.linear(t, s.reach + 0.25 + Double(i) * 0.07, 0.22), width: 2) }
        for (i, line) in s.lines.enumerated() { stroke(line, ScribbleEase.easeOut(ScribbleEase.linear(t, s.reach + 0.35 + Double(i) * 0.04, 0.45)), width: 2) }
        ctx.restoreGState()
    }

    private func stroke(_ points: [CGPoint], _ fraction: Double, width: CGFloat) {
        let n = Int(Double(points.count) * min(1, max(0, fraction)))
        guard n > 1 else { return }
        ctx.setLineWidth(width)
        ctx.addLines(between: Array(points.prefix(n)))
        ctx.strokePath()
    }
}
